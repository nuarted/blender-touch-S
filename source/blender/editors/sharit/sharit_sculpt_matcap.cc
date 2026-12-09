/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Touch: Sculpt Mode's matcap (plan decision 33, step 2).
 *
 * While the window's active object is in Sculpt Mode, the Solid 3D views show the sculpting
 * matcap, which is what SHARiT's sculpt renderer draws (`sharit_sculpt_engine.cc`); when it is
 * not, each view gets back the lighting it had.
 *
 * It follows the mode's state, read each tick of the main loop, not the mode's two functions:
 * the mode is also left and entered by undo, redo, a file load, a script or another mode, and
 * the views' shading is interface data that none of those put back. Blender's own files are
 * not touched for it.
 *
 * Three rules:
 * - only what the entry set is given back: a view is restored only if it still shows the
 *   sculpting matcap;
 * - a lighting chosen while sculpting stays (the matcap is applied once, on the change);
 * - a view that already showed a matcap, the user's own, is left alone.
 *
 * The matcap is Touch's presentation, not the file's data: around a save the views get their
 * own lighting back and take the matcap again right after (#matcap_save_pre, #matcap_save_post),
 * so a file saved in Sculpt Mode opens anywhere with the user's lighting; before a load the
 * lighting is given back while the views still exist (#matcap_load_pre), for a load that keeps
 * the interface.
 *
 * Known limits: a write that does not run the save callbacks (the auto-save, `quit.blend`) is
 * written with the matcap; a 3D view made while sculpting (a split copies the matcap) has
 * nothing saved and keeps the matcap after Sculpt Mode is left.
 */

#include <cstdint>

#include "BLI_listbase.hh"
#include "BLI_string.hh"
#include "BLI_vector.hh"

#include "DNA_object_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_view3d_types.h"
#include "DNA_windowmanager_types.h"

#include "BKE_callbacks.hh"
#include "BKE_context.hh"
#include "BKE_layer.hh"
#include "BKE_main.hh"
#include "BKE_studiolight.h"

#include "WM_api.hh"
#include "WM_types.hh"

#include "sharit_internal.hh"

namespace blender::ed::sharit {

#define SCULPT_MATCAP "clay_studio.exr"

/** What a view showed before the matcap. `view` is the view's address kept as a number, not as
 * a pointer: it only says which view it was, is compared with the views that exist now and can
 * not be read through, so a view freed since (the screen closed) is harmless. A file load drops
 * them all (#matcap_load_post). `lifted`: the view has its own lighting back for the time of a
 * save. */
struct MatcapSaved {
  uintptr_t view;
  eV3DShadingLightingMode light;
  char matcap[sizeof(View3DShading::matcap)];
  bool lifted = false;
};

static Vector<MatcapSaved> &matcap_saved()
{
  static Vector<MatcapSaved> saved;
  return saved;
}

/** The matcap is on for Sculpt Mode (the state the tick compares with). */
static bool g_matcap_applied = false;

/** A file was loaded: its views are other views, and it says itself which mode it is in. An
 * undo or a redo keeps the views, so the saved lighting stays valid across them. */
static void matcap_load_post(Main * /*bmain*/,
                             PointerRNA ** /*pointers*/,
                             int /*pointers_num*/,
                             void * /*arg*/)
{
  matcap_saved().clear();
  g_matcap_applied = false;
}

template<typename Fn> static void foreach_view3d(Main &bmain, const Fn &fn)
{
  for (bScreen &screen : bmain.screens) {
    for (ScrArea &area : screen.areabase) {
      for (SpaceLink &link : area.spacedata) {
        if (link.spacetype == SPACE_VIEW3D) {
          fn(*reinterpret_cast<View3D *>(&link));
        }
      }
    }
  }
}

static bool shows_sculpt_matcap(const View3D &v3d)
{
  return v3d.shading.light == V3D_LIGHTING_MATCAP && STREQ(v3d.shading.matcap, SCULPT_MATCAP);
}

static void matcap_apply(Main &bmain)
{
  Vector<MatcapSaved> &saved = matcap_saved();
  saved.clear();
  if (BKE_studiolight_find(SCULPT_MATCAP, STUDIOLIGHT_TYPE_MATCAP) == nullptr) {
    return;
  }
  foreach_view3d(bmain, [&](View3D &v3d) {
    if (v3d.shading.type != OB_SOLID || v3d.shading.light == V3D_LIGHTING_MATCAP) {
      return;
    }
    MatcapSaved item;
    item.view = uintptr_t(&v3d);
    item.light = eV3DShadingLightingMode(v3d.shading.light);
    STRNCPY(item.matcap, v3d.shading.matcap);
    saved.append(item);
    v3d.shading.light = V3D_LIGHTING_MATCAP;
    STRNCPY(v3d.shading.matcap, SCULPT_MATCAP);
  });
  if (!saved.is_empty()) {
    WM_main_add_notifier(NC_SPACE | ND_SPACE_VIEW3D, nullptr);
  }
}

static void matcap_give_back(Main &bmain)
{
  Vector<MatcapSaved> &saved = matcap_saved();
  bool changed = false;
  foreach_view3d(bmain, [&](View3D &v3d) {
    for (const MatcapSaved &item : saved) {
      if (item.view == uintptr_t(&v3d) && shows_sculpt_matcap(v3d)) {
        v3d.shading.light = item.light;
        STRNCPY(v3d.shading.matcap, item.matcap);
        changed = true;
      }
    }
  });
  saved.clear();
  if (changed) {
    WM_main_add_notifier(NC_SPACE | ND_SPACE_VIEW3D, nullptr);
  }
}

/** A file is about to be written: the views show their own lighting while it is, and what was
 * saved for them is kept. No notifier: nothing is drawn before #matcap_save_post. */
static void matcap_save_pre(Main *bmain,
                            PointerRNA ** /*pointers*/,
                            int /*pointers_num*/,
                            void * /*arg*/)
{
  if (bmain == nullptr || matcap_saved().is_empty()) {
    return;
  }
  foreach_view3d(*bmain, [&](View3D &v3d) {
    for (MatcapSaved &item : matcap_saved()) {
      if (item.view == uintptr_t(&v3d) && shows_sculpt_matcap(v3d)) {
        v3d.shading.light = item.light;
        STRNCPY(v3d.shading.matcap, item.matcap);
        item.lifted = true;
      }
    }
  });
}

/** The file was written, or the write failed: the matcap is back before the next frame. */
static void matcap_save_post(Main *bmain,
                             PointerRNA ** /*pointers*/,
                             int /*pointers_num*/,
                             void * /*arg*/)
{
  if (bmain == nullptr) {
    return;
  }
  foreach_view3d(*bmain, [&](View3D &v3d) {
    for (MatcapSaved &item : matcap_saved()) {
      if (item.lifted && item.view == uintptr_t(&v3d)) {
        v3d.shading.light = V3D_LIGHTING_MATCAP;
        STRNCPY(v3d.shading.matcap, SCULPT_MATCAP);
      }
    }
  });
  for (MatcapSaved &item : matcap_saved()) {
    item.lifted = false;
  }
}

/** A file is about to be loaded: the lighting goes back now, while the views exist. A load that
 * keeps the interface keeps these views, and #matcap_load_post forgets what was saved for them.
 * If the load fails, the tick finds Sculpt Mode without the matcap and applies it again. */
static void matcap_load_pre(Main *bmain,
                            PointerRNA ** /*pointers*/,
                            int /*pointers_num*/,
                            void * /*arg*/)
{
  if (bmain != nullptr) {
    matcap_give_back(*bmain);
  }
  g_matcap_applied = false;
}

/** `sharit_sculpt_divide.mm`: see there (the file is kept in the app by this one use). */
void sculpt_divide_panel_keep();

void sculpt_matcap_tick(bContext *C)
{
  static bool registered = false;
  if (!registered) {
    registered = true;
    sculpt_divide_panel_keep();
    static bCallbackFuncStore load_post = {nullptr, nullptr, matcap_load_post, nullptr, false};
    BKE_callback_add(&load_post, BKE_CB_EVT_LOAD_POST);
    static bCallbackFuncStore load_pre = {nullptr, nullptr, matcap_load_pre, nullptr, false};
    BKE_callback_add(&load_pre, BKE_CB_EVT_LOAD_PRE);
    static bCallbackFuncStore save_pre = {nullptr, nullptr, matcap_save_pre, nullptr, false};
    BKE_callback_add(&save_pre, BKE_CB_EVT_SAVE_PRE);
    static bCallbackFuncStore save_post = {nullptr, nullptr, matcap_save_post, nullptr, false};
    BKE_callback_add(&save_post, BKE_CB_EVT_SAVE_POST);
    static bCallbackFuncStore save_fail = {nullptr, nullptr, matcap_save_post, nullptr, false};
    BKE_callback_add(&save_fail, BKE_CB_EVT_SAVE_POST_FAIL);
  }
  Main *bmain = CTX_data_main(C);
  wmWindowManager *wm = CTX_wm_manager(C);
  if (bmain == nullptr || wm == nullptr) {
    return;
  }
  bool sculpting = false;
  if (U.interface_style.style == USER_INTERFACE_STYLE_TOUCH) {
    if (wmWindow *win = static_cast<wmWindow *>(wm->windows.first())) {
      Scene *scene = WM_window_get_active_scene(win);
      ViewLayer *view_layer = WM_window_get_active_view_layer(win);
      if (scene != nullptr && view_layer != nullptr) {
        BKE_view_layer_synced_ensure(*bmain, scene, view_layer);
        const Object *ob = BKE_view_layer_active_object_get(view_layer);
        sculpting = ob != nullptr && (ob->mode & OB_MODE_SCULPT) != 0;
      }
    }
  }
  if (sculpting == g_matcap_applied) {
    return;
  }
  g_matcap_applied = sculpting;
  if (sculpting) {
    matcap_apply(*bmain);
  }
  else {
    matcap_give_back(*bmain);
  }
}

}  // namespace blender::ed::sharit
