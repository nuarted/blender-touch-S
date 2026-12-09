/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Classic Touch's layout checked from inside (development only, bench-only: not part of the
 * product's code). The layout's tick (`sharit_touch_layout.mm`, #touch_layout_tick) calls the
 * `..._if_asked` functions here; what the two files share is in
 * `sharit_touch_layout_private.hh`. Each serves a request file in `Documents/` and writes to
 * `Documents/run/`:
 * - `touch_overlap_check_request`: the overlap check and its input cases
 *   (`touch_overlap_check.txt`, `touch_overlap_<state>.png`);
 * - `touch_region_check_request`: every point of the 3D view navigates (`touch_region_check.txt`);
 * - `touch_mode_check_request`: the mode switch (`touch_mode_check.txt`);
 * - `touch_nav_check_request`: GHOST's touch navigation self-test (`touch_nav_check.txt`);
 * - `touch_mode_measure_request`: the measure of a mode (`touch_mode_measure.txt`);
 * - `touch_puck_request`, `touch_modelist_request`: the puck and the mode list read;
 * - `touch_sidebar_request`, `touch_header_request`, `touch_shelf_request`: "tag|step" requests
 *   (`touch_sidebar.txt`, `touch_header.txt`, `touch_shelf.txt`);
 * - `touch_anchor_check_request`: Blender's popups open beside their native control
 *   (`touch_anchor_check.txt`).
 *
 * Compiled with ARC.
 */

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#include <map>
#include <set>
#include <algorithm>
#include <functional>
#include <set>
#include <mutex>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_report.hh"
#include "BKE_icons.hh"
#include "BKE_layer.hh"
#include "BKE_main.hh"
#include "BKE_object.hh"
#include "BKE_screen.hh"
#include "ED_info.hh"
#include "ED_screen_types.hh"

#import <UIKit/UIGestureRecognizerSubclass.h>
#include "BKE_wm_runtime.hh"
#include "BKE_workspace.hh"

#include "BLI_listbase.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_math_vector.hh"
#include "BLI_path_utils.hh"
#include "BLI_rect.hh"

#include "DEG_depsgraph.hh"

#include "DNA_action_types.h"
#include "DNA_layer_types.h"
#include "DNA_object_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_view3d_types.h"
#include "DNA_windowmanager_types.h"
#include "DNA_workspace_types.h"

#include "ED_screen.hh"
#include "ED_undo.hh"
#include "UI_interface.hh"

#include "BPY_extern_run.hh"

#include "IMB_imbuf.hh"
#include "IMB_imbuf_types.hh"
#include "interface_intern.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_running_tool.hh"

#include "RNA_access.hh"
#include "RNA_enum_types.hh"

#include "ED_object.hh"
#include "RNA_path.hh"
#include "RNA_prototypes.hh"

#include "WM_api.hh"
#include "WM_toolsystem.hh"
#include "gizmo/WM_gizmo_api.hh"
#include "gizmo/WM_gizmo_types.hh"
#include "WM_types.hh"
#include "wm_event_system.hh"

#include "GHOST_ISystem.hh"

#include "sharit_door.hh"
#include "sharit_field_trace.hh"
#include "sharit_internal.hh"
#include "sharit_asset_shelf.hh"
#include "sharit_header.hh"
#include "sharit_pane_bar.hh"
#include "sharit_panel_bind.hh"
#include "sharit_panel_desc.hh"

#import "SKButton.h"
#import "SKGlass.h"
#import "SKItems.h"
#import "SKLabel.h"
#import "SKMenus.h"
#import "SKModifiers.h"
#import "SKNumberField.h"
#import "SKPopover.h"
#import "SKPuck.h"
#import "SKTabRail.h"
#import "SKTheme.h"

#if !__has_feature(objc_arc)
#  error "This file must be compiled with ARC."
#endif

/** The on-screen keyboard's bar, for the anchor check (`GHOST_WindowIOS.mm`). */
extern "C" void GHOST_iosKeyboardBarState(double r_state[6]);
extern "C" void GHOST_iosKeyboardDev(const char *text);
extern "C" bool GHOST_iosDevKey(const char *text, const char *key);
#include "sharit_touch_layout_private.hh"

using namespace blender;
using namespace blender::ed::sharit;
using namespace blender::ed::sharit::touch_layout_private;

namespace blender::ed::sharit {

/* -------------------------------------------------------------------- */
/** \name Overlap check (development: `Documents/touch_overlap_check_request`)
 *
 * The user: "There shouldn't be any UI elements overlapping each other." For each dock state
 * (closed, Outliner only, Properties only, both) every native control's frame is compared with
 * Blender's UI in the main window: every shown region (the dock's editors, the status bar, a
 * redo panel...), and in the 3D view itself the navigation gizmo, its buttons and the view text
 * (the view's own picture runs under the native controls by design). Any intersection fails.
 * A picture of each state goes to `Documents/run/touch_overlap_<state>.png`.
 * \{ */

static FILE *g_overlap_out = nullptr;
static int g_overlap_fail = 0;
/** What the check turned on to see Blender's overlays, put back afterwards. */
static struct {
  bool saved = false;
  View3D *v3d = nullptr;
  decltype(View3D::flag2) flag2{};
  decltype(View3D::gizmo_flag) gizmo_flag{};
  decltype(View3DOverlay::flag) overlay_flag{};
  decltype(UserDef::uiflag) uiflag{};
} g_overlap_restore;

/** The main 3D view's navigation gizmo, its buttons and its text shown (as by default). */
/** What the overlap check's input cases change in the user's scene and view (selection, the
 * active object, the view's rotation), put back at its end. */
static struct {
  bool saved = false;
  std::vector<std::pair<Base *, bool>> selection;
  Base *active = nullptr;
  float viewquat[4] = {1.0f, 0.0f, 0.0f, 0.0f};
} g_overlap_scene;

static void overlap_save_scene(bContext *C)
{
  const MainView mv = main_view(C);
  ViewLayer *view_layer = mv.win ? WM_window_get_active_view_layer(mv.win) : nullptr;
  if (!view_layer || !mv.region) {
    return;
  }
  BKE_view_layer_synced_ensure(*CTX_data_main(C), mv.scene, view_layer);
  g_overlap_scene.selection.clear();
  for (Base &base : *BKE_view_layer_object_bases_get(view_layer)) {
    g_overlap_scene.selection.emplace_back(&base, (base.flag & BASE_SELECTED) != 0);
  }
  g_overlap_scene.active = view_layer->basact;
  const float *q = static_cast<RegionView3D *>(mv.region->regiondata)->viewquat;
  for (int k = 0; k < 4; k++) {
    g_overlap_scene.viewquat[k] = q[k];
  }
  g_overlap_scene.saved = true;
}

static void overlap_restore_scene(bContext *C)
{
  const MainView mv = main_view(C);
  ViewLayer *view_layer = mv.win ? WM_window_get_active_view_layer(mv.win) : nullptr;
  if (!g_overlap_scene.saved || !view_layer || !mv.region) {
    return;
  }
  for (auto &it : g_overlap_scene.selection) {
    for (Base &base : *BKE_view_layer_object_bases_get(view_layer)) {
      if (&base == it.first) {
        base.flag = it.second ? (base.flag | BASE_SELECTED) : (base.flag & ~BASE_SELECTED);
      }
    }
  }
  view_layer->basact = g_overlap_scene.active;
  float *q = static_cast<RegionView3D *>(mv.region->regiondata)->viewquat;
  for (int k = 0; k < 4; k++) {
    q[k] = g_overlap_scene.viewquat[k];
  }
  DEG_id_tag_update(&mv.scene->id, ID_RECALC_SELECT);
  WM_main_add_notifier(NC_SCENE | ND_OB_SELECT, mv.scene);
  ED_region_tag_redraw(mv.region);
  g_overlap_scene.saved = false;
}

static void overlap_show_overlays(bContext *C)
{
  const MainView mv = main_view(C);
  if (mv.v3d == nullptr) {
    return;
  }
  overlap_save_scene(C);
  View3D *v3d = mv.v3d;
  g_overlap_restore.saved = true;
  g_overlap_restore.v3d = v3d;
  g_overlap_restore.flag2 = v3d->flag2;
  g_overlap_restore.gizmo_flag = v3d->gizmo_flag;
  g_overlap_restore.overlay_flag = v3d->overlay.flag;
  g_overlap_restore.uiflag = U.uiflag;
  v3d->flag2 &= ~V3D_HIDE_OVERLAYS;
  v3d->gizmo_flag &= ~(V3D_GIZMO_HIDE | V3D_GIZMO_HIDE_NAVIGATE);
  v3d->overlay.flag &= ~V3D_OVERLAY_HIDE_TEXT;
  U.uiflag |= USER_SHOW_GIZMO_NAVIGATE;
  if (mv.area) {
    ED_area_tag_redraw(mv.area);
  }
}

static void overlap_restore_overlays(bContext *C)
{
  const MainView mv = main_view(C);
  if (g_overlap_restore.saved && mv.v3d == g_overlap_restore.v3d && mv.v3d) {
    mv.v3d->flag2 = g_overlap_restore.flag2;
    mv.v3d->gizmo_flag = g_overlap_restore.gizmo_flag;
    mv.v3d->overlay.flag = g_overlap_restore.overlay_flag;
    if (mv.area) {
      ED_area_tag_redraw(mv.area);
    }
  }
  if (g_overlap_restore.saved) {
    U.uiflag = g_overlap_restore.uiflag;
  }
  g_overlap_restore.saved = false;
}

/** Off for the mode measure: it runs in the workspace it finds, which may hide the gizmo. */
static bool g_overlap_gizmo_required = true;

static void overlap_measure(bContext *C, const char *state)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  wmWindow *win = wm ? wm->windows.first() : nullptr;
  std::vector<NamedRect> natives = native_rects(win);
  {
    /* The native Outliner's search (its magnifier, or the open field). */
    std::vector<std::pair<std::string, rcti>> search;
    outliner_search_rects(win, search);
    for (auto &it : search) {
      natives.push_back({it.first, it.second});
    }
  }
  const std::vector<NamedRect> blenders = blender_rects(win);
  int hits = 0;
  int gizmos = 0;
  for (const NamedRect &b : blenders) {
    gizmos += b.name.rfind("3D view gizmo", 0) == 0 ? 1 : 0;
  }
  if (gizmos < 2 && g_overlap_gizmo_required) {
    /* The navigation gizmo and its buttons must be there to be checked. */
    fprintf(g_overlap_out, "[FAIL] %s: the 3D view's navigation gizmo wasn't measured (%d parts)\n",
            state, gizmos);
    hits++;
  }
  for (const NamedRect &n : natives) {
    for (const NamedRect &b : blenders) {
      if (n.name.rfind("outliner search", 0) == 0 &&
          b.name.find("(editor 3,") != std::string::npos)
      {
        continue; /* The native Outliner covers Blender's Outliner region by design. */
      }
      if (BLI_rcti_isect(&n.rect, &b.rect, nullptr)) {
        fprintf(g_overlap_out, "[FAIL] %s: %s overlaps %s\n", state, n.name.c_str(),
                b.name.c_str());
        hits++;
      }
    }
  }
  /* The Outliner's search against SHARiT's other native controls. */
  for (const NamedRect &a : natives) {
    if (a.name.rfind("outliner search", 0) != 0) {
      continue;
    }
    for (const NamedRect &b : natives) {
      if (b.name.rfind("outliner search", 0) != 0 && BLI_rcti_isect(&a.rect, &b.rect, nullptr)) {
        fprintf(g_overlap_out, "[FAIL] %s: %s overlaps %s\n", state, a.name.c_str(),
                b.name.c_str());
        hits++;
      }
    }
  }
  /* The dock floats over the 3D view: its overlays (gizmo, buttons, text) stay clear of it. */
  for (const NamedRect &a : blenders) {
    if (a.name.rfind("3D view", 0) != 0) {
      continue;
    }
    if (!g_overlap_gizmo_required && a.name.rfind("3D view gizmo", 0) == 0) {
      continue; /* The mode measure's workspace may hide the gizmo (its last place is stale). */
    }
    for (const NamedRect &b : blenders) {
      if (b.name.rfind("Blender region", 0) == 0 && BLI_rcti_isect(&a.rect, &b.rect, nullptr)) {
        fprintf(g_overlap_out, "[FAIL] %s: %s under %s\n", state, a.name.c_str(),
                b.name.c_str());
        hits++;
      }
    }
  }
  fprintf(g_overlap_out, "%s %s: %d native controls, %d Blender UI parts, %d overlaps\n",
          hits ? "[FAIL]" : "[ok]  ", state, int(natives.size()), int(blenders.size()), hits);
  if (natives.empty() || blenders.empty()) {
    fprintf(g_overlap_out, "[FAIL] %s: nothing measured\n", state);
    hits++;
  }
  /* What was measured, for the report. */
  for (const NamedRect &b : blenders) {
    fprintf(g_overlap_out, "       %s: %d..%d x %d..%d\n", b.name.c_str(), b.rect.xmin,
            b.rect.xmax, b.rect.ymin, b.rect.ymax);
  }
  fflush(g_overlap_out);
  g_overlap_fail += hits;
}

static void overlap_check_step(int i);

/** A Pencil or mouse event (no finger flags), added as Blender's own event simulation adds one:
 * with the press position and time kept, so a press and moves become a drag. */
static void overlap_stroke_event(wmWindow *win, const int type, const int val, const int xy[2])
{
  WM_ios_touch_note_event(0);
  WM_ios_script_driven_mark();
  wmEvent event = *win->runtime->eventstate;
  event.type = wmEventType(type);
  event.val = val;
  event.flag = eWM_EventFlag(0);
  event.tablet.ios_touch = 0;
  for (int k = 0; k < 2; k++) {
    event.prev_xy[k] = win->runtime->eventstate->xy[k];
    event.xy[k] = xy[k];
  }
  const bool simulating = (G.f & G_FLAG_EVENT_SIMULATE) != 0;
  G.f |= G_FLAG_EVENT_SIMULATE;
  WM_event_add_simulate(win, &event);
  if (!simulating) {
    G.f &= ~G_FLAG_EVENT_SIMULATE;
  }
}

/** Selected objects, counted in the main 3D view's context (the queue's context has none). */
static int overlap_selected_count(bContext *C)
{
  const MainView mv = main_view(C);
  if (mv.win == nullptr) {
    return 0;
  }
  CTX_wm_window_set(C, mv.win);
  CTX_wm_area_set(C, mv.area);
  CTX_wm_region_set(C, mv.region);
  int n = 0;
  for (const PointerRNA &ptr : CTX_data_collection_get(C, "selected_objects")) {
    (void)ptr;
    n++;
  }
  CTX_wm_area_set(C, nullptr);
  CTX_wm_region_set(C, nullptr);
  return n;
}

static bool overlap_modal_running(wmWindow *win, const char *idname)
{
  for (wmEventHandler &handler : win->runtime->modalhandlers) {
    if (handler.type == WM_HANDLER_TYPE_OP) {
      wmEventHandler_Op &op_handler = reinterpret_cast<wmEventHandler_Op &>(handler);
      if (op_handler.op && STREQ(op_handler.op->type->idname, idname)) {
        return true;
      }
    }
  }
  return false;
}

/** The dock's input (dock open, both editors): a drag started in the 3D view and carried over
 * the dock keeps going in the view (a window modal operator, as a sculpt stroke is); a tap on
 * the dock never reaches the view. */
static void overlap_input_checks(const int stage)
{
  static float quat_over_dock[4];
  static int dock_xy[2], view_xy[2];
  static int selected_before = 0;
  static std::string stroke_op;
  auto next = [stage](const double seconds) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(seconds * NSEC_PER_SEC)),
                   dispatch_get_main_queue(),
                   ^{
                     overlap_input_checks(stage + 1);
                   });
  };
  switch (stage) {
    case 0:
      enqueue_edit(nullptr, [](bContext *C) {
        frame_dock_part_set(SPACE_OUTLINER, true);
        frame_dock_part_set(SPACE_PROPERTIES, true);
        ScrArea *area = nullptr;
        PointerRNA ptr = dock_properties_ptr(&area);
        if (ptr.data) {
          RNA_enum_set_identifier(C, &ptr, "context", "OBJECT");
        }
      });
      next(2.0);
      return;
    case 1:
      /* Press in the empty view left of the dock, move onto the dock. */
      enqueue_edit(nullptr, [](bContext *C) {
        wmWindow *win = CTX_wm_manager(C)->windows.first();
        /* At rest (popups closed) the main window keeps no temporary region. The one logged on
         * 2026-11-19 (type 3, 0x0) was the touch-region check's own, added for its passive-region
         * case; none has been logged since. */
        if (bScreen *screen = WM_window_get_active_screen(win)) {
          int strays = 0;
          for (const ARegion &region : screen->regionbase) {
            if (screen->tool_tip == nullptr || screen->tool_tip->region != &region) {
              strays++;
              fprintf(g_overlap_out, "[info] temporary region at rest: type %d, %dx%d\n",
                      int(region.regiontype), int(region.winx), int(region.winy));
            }
          }
          fprintf(g_overlap_out, "%s input: the main window has no stray temporary region at "
                                 "rest (%d)\n",
                  strays ? "[FAIL]" : "[ok]  ", strays);
          g_overlap_fail += strays ? 1 : 0;
        }
        rcti dock;
        if (!frame_dock_area(SPACE_PROPERTIES, &dock)) {
          fprintf(g_overlap_out, "[FAIL] input: no Properties in the dock\n");
          g_overlap_fail++;
          return;
        }
        view_xy[0] = dock.xmin - int(300.0f * UI_SCALE_FAC);
        view_xy[1] = BLI_rcti_cent_y(&dock);
        dock_xy[0] = BLI_rcti_cent_x(&dock);
        dock_xy[1] = BLI_rcti_cent_y(&dock);
        overlap_event(win, MOUSEMOVE, KM_NOTHING, view_xy, 0);
        /* The view's rotate drag, started there as its key map's middle button does (a window
         * modal operator, as a sculpt stroke is). */
        const MainView mv = main_view(C);
        if (mv.area && mv.region) {
          win->runtime->eventstate->type = MIDDLEMOUSE;
          win->runtime->eventstate->val = KM_PRESS;
          /* On the iPad the view's drag is a two-finger one (one finger orbits by touch). */
          const eWM_EventFlag flag = win->runtime->eventstate->flag;
          win->runtime->eventstate->flag = WM_EVENT_MULTITOUCH_TWO_FINGERS;
          CTX_wm_window_set(C, win);
          CTX_wm_area_set(C, mv.area);
          CTX_wm_region_set(C, mv.region);
          WM_operator_name_call(C, "VIEW3D_OT_rotate", wm::OpCallContext::InvokeDefault, nullptr,
                                nullptr);
          win->runtime->eventstate->flag = flag;
          CTX_wm_area_set(C, nullptr);
          CTX_wm_region_set(C, nullptr);
        }
        const int mid[2] = {(view_xy[0] + dock_xy[0]) / 2, view_xy[1]};
        overlap_event(win, MOUSEMOVE, KM_NOTHING, mid, 0);
        overlap_event(win, MOUSEMOVE, KM_NOTHING, dock_xy, 0);
      });
      next(0.5);
      return;
    case 2:
      enqueue_edit(nullptr, [](bContext *C) {
        wmWindow *win = CTX_wm_manager(C)->windows.first();
        const MainView mv = main_view(C);
        const bool running = overlap_modal_running(win, "VIEW3D_OT_rotate");
        fprintf(g_overlap_out, "%s input: a drag from the 3D view onto the dock is still the view's "
                               "(its rotate operator runs)\n",
                running ? "[ok]  " : "[FAIL]");
        g_overlap_fail += running ? 0 : 1;
        if (mv.region) {
          const float *q = static_cast<RegionView3D *>(mv.region->regiondata)->viewquat;
          for (int k = 0; k < 4; k++) {
            quat_over_dock[k] = q[k];
          }
        }
        /* Further over the dock. */
        const int further[2] = {dock_xy[0] + int(60.0f * UI_SCALE_FAC),
                                dock_xy[1] + int(60.0f * UI_SCALE_FAC)};
        overlap_event(win, MOUSEMOVE, KM_NOTHING, further, 0);
      });
      next(0.5);
      return;
    case 3:
      enqueue_edit(nullptr, [](bContext *C) {
        wmWindow *win = CTX_wm_manager(C)->windows.first();
        const MainView mv = main_view(C);
        bool moved = false;
        if (mv.region) {
          const float *q = static_cast<RegionView3D *>(mv.region->regiondata)->viewquat;
          for (int k = 0; k < 4; k++) {
            moved = moved || q[k] != quat_over_dock[k];
          }
        }
        fprintf(g_overlap_out, "%s input: moving over the dock keeps rotating the view\n",
                moved ? "[ok]  " : "[FAIL]");
        g_overlap_fail += moved ? 0 : 1;
        int here[2] = {win->runtime->eventstate->xy[0], win->runtime->eventstate->xy[1]};
        overlap_event(win, MIDDLEMOUSE, KM_RELEASE, here, 0);
      });
      next(0.5);
      return;
    case 4:
      enqueue_edit(nullptr, [](bContext *C) {
        wmWindow *win = CTX_wm_manager(C)->windows.first();
        const bool running = overlap_modal_running(win, "VIEW3D_OT_rotate");
        fprintf(g_overlap_out, "%s input: releasing over the dock ends it\n",
                running ? "[FAIL]" : "[ok]  ");
        g_overlap_fail += running ? 1 : 0;
        /* Everything selected, then a finger tap on the dock's Properties, low down. */
        {
          wmOperatorType *ot = WM_operatortype_find("OBJECT_OT_select_all", false);
          PointerRNA ptr = WM_operator_properties_create_ptr(ot);
          RNA_enum_set_identifier(C, &ptr, "action", "SELECT");
          const MainView mv = main_view(C);
          CTX_wm_window_set(C, mv.win);
          CTX_wm_area_set(C, mv.area);
          CTX_wm_region_set(C, mv.region);
          WM_operator_name_call_ptr(C, ot, wm::OpCallContext::ExecDefault, &ptr, nullptr);
          CTX_wm_area_set(C, nullptr);
          CTX_wm_region_set(C, nullptr);
          WM_operator_properties_free(&ptr);
        }
        selected_before = overlap_selected_count(C);
        rcti dock;
        if (frame_dock_area(SPACE_PROPERTIES, &dock)) {
          const int tap[2] = {BLI_rcti_cent_x(&dock), dock.ymin + int(30.0f * UI_SCALE_FAC)};
          overlap_event(win, MOUSEMOVE, KM_NOTHING, tap, WM_IOS_TOUCH_FINGER | WM_IOS_TOUCH_CONTACT);
          WM_ios_touch_note_button(WM_IOS_TOUCH_FINGER, true);
          overlap_event(win, LEFTMOUSE, KM_PRESS, tap, WM_IOS_TOUCH_FINGER);
          WM_ios_touch_note_button(WM_IOS_TOUCH_FINGER, false);
          overlap_event(win, LEFTMOUSE, KM_RELEASE, tap, WM_IOS_TOUCH_FINGER);
        }
      });
      next(0.8);
      return;
    case 5:
      enqueue_edit(nullptr, [](bContext *C) {
        wmWindow *win = CTX_wm_manager(C)->windows.first();
        const int selected = overlap_selected_count(C);
        bScreen *screen = WM_window_get_active_screen(win);
        const MainView mv = main_view(C);
        const bool view_active = screen && mv.region && screen->active_region == mv.region;
        const bool ok = selected == selected_before && selected_before > 0 && !view_active;
        fprintf(g_overlap_out, "%s input: a tap on the dock never reaches the 3D view (%d of %d "
                               "still selected, the view %s the active region)\n",
                ok ? "[ok]  " : "[FAIL]", selected, selected_before, view_active ? "is" : "isn't");
        g_overlap_fail += ok ? 0 : 1;
        /* A stroke (the Pencil's, or a mouse drag: in Classic Touch a finger drag orbits, which
         * the cases above cover) pressed in the empty view left of the dock, then carried onto
         * it. It runs whatever the active tool does on a drag (Object mode: the select box). */
        rcti dock;
        if (frame_dock_area(SPACE_PROPERTIES, &dock)) {
          view_xy[0] = dock.xmin - int(260.0f * UI_SCALE_FAC);
          view_xy[1] = dock.ymin + BLI_rcti_size_y(&dock) / 3;
          dock_xy[0] = BLI_rcti_cent_x(&dock);
          dock_xy[1] = view_xy[1];
          overlap_stroke_event(win, MOUSEMOVE, KM_NOTHING, view_xy);
          overlap_stroke_event(win, LEFTMOUSE, KM_PRESS, view_xy);
          for (int k = 1; k <= 4; k++) {
            const int step[2] = {view_xy[0] + (k * int(60.0f * UI_SCALE_FAC)), view_xy[1] - k * 8};
            overlap_stroke_event(win, MOUSEMOVE, KM_NOTHING, step);
          }
        }
      });
      next(0.6);
      return;
    case 6: {
      enqueue_edit(nullptr, [](bContext *C) {
        wmWindow *win = CTX_wm_manager(C)->windows.first();
        /* Its modal operator (whichever the tool runs), then the finger onto the dock. */
        std::string running;
        for (wmEventHandler &handler : win->runtime->modalhandlers) {
          if (handler.type == WM_HANDLER_TYPE_OP) {
            wmEventHandler_Op &op_handler = reinterpret_cast<wmEventHandler_Op &>(handler);
            if (op_handler.op) {
              running = op_handler.op->type->idname;
              break;
            }
          }
        }
        stroke_op = running;
        fprintf(g_overlap_out, "%s input: a one-finger stroke in the 3D view starts its drag (%s)\n",
                running.empty() ? "[FAIL]" : "[ok]  ", running.empty() ? "none" : running.c_str());
        g_overlap_fail += running.empty() ? 1 : 0;
        overlap_stroke_event(win, MOUSEMOVE, KM_NOTHING, dock_xy);
        const int further[2] = {dock_xy[0] + int(40.0f * UI_SCALE_FAC), dock_xy[1] - 20};
        overlap_stroke_event(win, MOUSEMOVE, KM_NOTHING, further);
      });
      next(0.6);
      return;
    }
    case 7:
      enqueue_edit(nullptr, [](bContext *C) {
        wmWindow *win = CTX_wm_manager(C)->windows.first();
        const bool still = !stroke_op.empty() && overlap_modal_running(win, stroke_op.c_str());
        /* A box gesture's corner follows the finger onto the dock. */
        bool follows = true;
        if (wmGesture *gesture = win->runtime->gesture.first()) {
          if (gesture->type == WM_GESTURE_RECT && gesture->customdata) {
            const rcti *rect = static_cast<const rcti *>(gesture->customdata);
            follows = std::max(rect->xmin, rect->xmax) + gesture->winrct.xmin >= dock_xy[0];
          }
        }
        fprintf(g_overlap_out, "%s input: carried under the dock, the stroke is still the 3D view's "
                               "(%s running%s)\n",
                still && follows ? "[ok]  " : "[FAIL]", stroke_op.c_str(),
                follows ? "" : ", but its box stopped at the dock");
        g_overlap_fail += still && follows ? 0 : 1;
        int here[2] = {win->runtime->eventstate->xy[0], win->runtime->eventstate->xy[1]};
        overlap_stroke_event(win, LEFTMOUSE, KM_RELEASE, here);
      });
      next(0.6);
      return;
    case 8:
      enqueue_edit(nullptr, [](bContext *C) {
        wmWindow *win = CTX_wm_manager(C)->windows.first();
        const bool running = !stroke_op.empty() && overlap_modal_running(win, stroke_op.c_str());
        fprintf(g_overlap_out, "%s input: lifting the finger over the dock ends the stroke\n",
                running ? "[FAIL]" : "[ok]  ");
        g_overlap_fail += running ? 1 : 0;
      });
      overlap_check_step(7);
      return;
  }
}

static void overlap_check_step(const int i)
{
  static const char *states[] = {
      "closed", "outliner", "properties", "both", "scene_tab", "outliner_search"};
  if (i == 6) {
    overlap_input_checks(0);
    return;
  }
  if (i >= 7) {
    outliner_search_set_open(false);
    enqueue_edit(nullptr, [](bContext *C) {
      frame_dock_set(false);
      overlap_restore_overlays(C);
      overlap_restore_scene(C);
      fprintf(g_overlap_out, "[overlap] %s (%d overlaps)\n[overlap] done\n",
              g_overlap_fail ? "FAIL" : "PASS", g_overlap_fail);
      fclose(g_overlap_out);
      g_overlap_out = nullptr;
    });
    return;
  }
  const char *state = states[i];
  const bool outliner = i == 1 || i == 3 || i == 5, properties = i >= 2;
  enqueue_edit(nullptr, [outliner, properties, i](bContext *C) {
    close_blender_popups(C);
    if (i == 0) {
      overlap_show_overlays(C);
    }
    frame_dock_part_set(SPACE_OUTLINER, outliner);
    frame_dock_part_set(SPACE_PROPERTIES, properties);
    if (i >= 2) {
      /* Properties on its Object tab; in the scene-tab state on Render (its strip shows). */
      ScrArea *area = nullptr;
      PointerRNA ptr = dock_properties_ptr(&area);
      if (ptr.data) {
        RNA_enum_set_identifier(C, &ptr, "context", i == 4 ? "RENDER" : "OBJECT");
      }
    }
    /* The Outliner's search open (last state), else closed: once the native Outliner is there
     * again (it is made on its region's next draw). */
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(1.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(),
                   ^{
                     outliner_search_set_open(i == 5);
                   });
  });
  /* Laid out, drawn, the chrome published and the overlays moved: then measured. */
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(2.5 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{
                   enqueue_edit(nullptr, [state](bContext *C) { overlap_measure(C, state); });
                   if (i == 4) {
                     /* The single Scene tab: one rail button, the labelled strip; a strip tab
                      * picked (the second, Output) is Properties' tab. */
                     NSString *problem = [g_layout sk_sceneTabProblem];
                     const NSUInteger tabs = [g_layout sk_sceneTabCount];
                     [g_layout sk_sceneTabPicked:1];
                     enqueue_edit(nullptr, [problem, tabs](bContext *C) {
                       ScrArea *area = nullptr;
                       PointerRNA ptr = dock_properties_ptr(&area);
                       const char *now = nullptr;
                       if (ptr.data) {
                         PropertyRNA *prop = RNA_struct_find_property(&ptr, "context");
                         RNA_property_enum_identifier(C, &ptr, prop,
                                                      RNA_property_enum_get(&ptr, prop), &now);
                       }
                       const bool picked = now && !is_scene_tab_first(now) && is_scene_tab(now);
                       fprintf(g_overlap_out,
                               "%s scene tab: one Scene button in the rail, %lu labelled tabs in "
                               "the strip over Properties%s%s\n",
                               problem ? "[FAIL]" : "[ok]  ", (unsigned long)tabs,
                               problem ? ": " : "", problem ? problem.UTF8String : "");
                       fprintf(g_overlap_out, "%s scene tab: picking the strip's second tab shows "
                                              "it in Properties (%s)\n",
                               picked ? "[ok]  " : "[FAIL]", now ? now : "none");
                       g_overlap_fail += (problem ? 1 : 0) + (picked ? 0 : 1);
                     });
                   }
                   dispatch_after(
                       dispatch_time(DISPATCH_TIME_NOW, int64_t(0.6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(),
                       ^{
                         NSString *docs = [NSSearchPathForDirectoriesInDomains(
                             NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
                         write_screenshot([docs
                             stringByAppendingPathComponent:
                                 [NSString stringWithFormat:@"run/touch_overlap_%s.png", state]]);
                         overlap_check_step(i + 1);
                       });
                 });
}

extern "C" bool GHOST_iosTouchNavCheck(const char *out_path);

/* -------------------------------------------------------------------- */
/** \name Touch region check (development: `Documents/touch_region_check_request`)
 *
 * Once, one-finger drags on the 3D view became tool drags (region flags 0): the hidden
 * layout's editor edges were finger edge zones, and any temporary region (a tooltip) stopped
 * navigation. For every workspace whose main editor is a 3D view (style 1, dock closed), a grid
 * of points over the full-window 3D view, native controls and the status bar left out, must all
 * navigate (Navigate3D), the old Layout edge (x 2200-2320 px) among them; then with a passive
 * temporary region on the screen (no handler, as a tooltip), they still must.
 * \{ */

static FILE *g_region_out = nullptr;
static int g_region_fail = 0;
static std::vector<std::string> g_region_workspaces;
static std::string g_region_start_ws;

/** Points of the main 3D view (window pixels, y up) that must navigate, and how many don't. */
static int region_check_points(wmWindow *win, const char *label, std::string &r_misses)
{
  GHOST_ISystem::TouchRegionFlagsFn fn = GHOST_ISystem::getTouchRegionFlagsCallback();
  bScreen *screen = WM_window_get_active_screen(win);
  ScrArea *main = screen ? frame_main_area(screen) : nullptr;
  if (!fn || !main || main->spacetype != SPACE_VIEW3D) {
    return -1;
  }
  const std::vector<NamedRect> natives = native_rects(win);
  const int win_h = WM_window_native_pixel_y(win);
  std::vector<std::pair<int, int>> points;
  for (int fy = 10; fy <= 90; fy += 8) {
    for (int fx = 3; fx <= 97; fx += 4) {
      points.emplace_back(main->totrct.xmin + BLI_rcti_size_x(&main->totrct) * fx / 100,
                          main->totrct.ymin + BLI_rcti_size_y(&main->totrct) * fy / 100);
    }
  }
  for (int x = 2200; x <= 2320; x += 20) {
    for (int fy = 20; fy <= 80; fy += 20) {
      points.emplace_back(x, main->totrct.ymin + BLI_rcti_size_y(&main->totrct) * fy / 100);
    }
  }
  int tested = 0, misses = 0;
  for (const auto &pt : points) {
    bool skip = false;
    for (const NamedRect &n : natives) {
      rcti padded = n.rect;
      BLI_rcti_pad(&padded, 4, 4);
      skip = skip || BLI_rcti_isect_pt(&padded, pt.first, pt.second);
    }
    /* Blender's own regions over the view (its toolbar, header, asset shelf outside Object
     * mode) are Blender's to touch, not navigation. */
    for (const ARegion &region : main->regionbase) {
      if (region.regiontype != RGN_TYPE_WINDOW && region.runtime->visible && region.winx > 8 &&
          region.winy > 8)
      {
        rcti padded = region.winrct;
        BLI_rcti_pad(&padded, 8, 8);
        skip = skip || BLI_rcti_isect_pt(&padded, pt.first, pt.second);
      }
    }
    if (skip || !BLI_rcti_isect_pt(&main->totrct, pt.first, pt.second)) {
      continue;
    }
    tested++;
    const int flags = fn(static_cast<GHOST_IWindow *>(win->runtime->ghostwin), pt.first,
                         win_h - 1 - pt.second);
    if (!(flags & GHOST_kTouchRegionNavigate3D)) {
      misses++;
      if (misses <= 6) {
        char buf[48];
        snprintf(buf, sizeof(buf), " (%d,%d: flags %d)", pt.first, pt.second, flags);
        r_misses += buf;
      }
    }
  }
  fprintf(g_region_out, "%s %s: %d of %d points navigate%s\n", misses ? "[FAIL]" : "[ok]  ",
          label, tested - misses, tested, r_misses.c_str());
  fflush(g_region_out);
  return misses;
}

static void region_check_step(const size_t i)
{
  auto later = [](const double seconds, void (^block)(void)) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(seconds * NSEC_PER_SEC)),
                   dispatch_get_main_queue(),
                   block);
  };
  if (i >= g_region_workspaces.size()) {
    /* A passive temporary region on the screen (no handler): fingers still navigate. */
    enqueue_edit(nullptr, [](bContext *C) {
      wmWindow *win = CTX_wm_manager(C)->windows.first();
      bScreen *screen = WM_window_get_active_screen(win);
      ARegion *passive = BKE_area_region_new();
      passive->regiontype = RGN_TYPE_TEMPORARY;
      BLI_addtail(&screen->regionbase, passive);
      std::string misses;
      const int n = region_check_points(win, "with a passive temporary region (as a tooltip)",
                                        misses);
      g_region_fail += n > 0 ? 1 : 0;
      BLI_remlink(&screen->regionbase, passive);
      BKE_area_region_free(nullptr, passive);
      MEM_delete(passive);
      /* Back to the workspace it started in. */
      for (WorkSpace &ws : CTX_data_main(C)->workspaces) {
        if (g_region_start_ws == ws.id.name + 2) {
          workspace_switch(C, win, &ws);
        }
      }
      fprintf(g_region_out, "[touch-region] %s\n[touch-region] done\n",
              g_region_fail ? "FAIL" : "PASS");
      fclose(g_region_out);
      g_region_out = nullptr;
    });
    return;
  }
  const std::string name = g_region_workspaces[i];
  enqueue_edit(nullptr, [name](bContext *C) {
    wmWindow *win = CTX_wm_manager(C)->windows.first();
    close_blender_popups(C);
    frame_dock_set(false);
    for (WorkSpace &ws : CTX_data_main(C)->workspaces) {
      if (name == ws.id.name + 2) {
        CTX_wm_window_set(C, win);
        workspace_switch(C, win, &ws);
      }
    }
  });
  later(2.0, ^{
    enqueue_edit(nullptr, [name](bContext *C) {
      wmWindow *win = CTX_wm_manager(C)->windows.first();
      std::string misses;
      const int n = region_check_points(win, ("workspace " + name).c_str(), misses);
      if (n < 0) {
        fprintf(g_region_out, "[info] workspace %s: its main editor isn't a 3D view (skipped)\n",
                name.c_str());
      }
      g_region_fail += n > 0 ? 1 : 0;
    });
    later(0.5, ^{
      region_check_step(i + 1);
    });
  });
}

void touch_layout_private::touch_region_check_if_asked()
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 1.0 || g_region_out) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_region_check_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  unlink(request.c_str());
  g_region_out = fopen((documents_dir() + "/run/touch_region_check.txt").c_str(), "w");
  g_region_fail = 0;
  fprintf(g_region_out, "[touch-region] finger drags on the 3D view navigate (style %d)\n",
          int(U.interface_style.style));
  g_region_workspaces.clear();
  enqueue_edit(nullptr, [](bContext *C) {
    wmWindow *win = CTX_wm_manager(C)->windows.first();
    if (WorkSpace *cur = WM_window_get_active_workspace(win)) {
      g_region_start_ws = cur->id.name + 2;
    }
    for (WorkSpace &ws : CTX_data_main(C)->workspaces) {
      g_region_workspaces.emplace_back(ws.id.name + 2);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      region_check_step(0);
    });
  });
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Mode check (development: `Documents/touch_mode_check_request`)
 *
 * Once, the mode button showed words, its list lost the other modes, and switching
 * sometimes failed. With a mesh active: every mode it allows is listed; Object, Edit, Sculpt,
 * Vertex Paint, Weight Paint, Texture Paint and back to Object switch, twice (the object's mode
 * and the button's icon checked each time); pictures of the button and the open list; with no
 * active object, only Object, and nothing breaks.
 * \{ */

static FILE *g_mode_out = nullptr;
static int g_mode_fail = 0;

static void mode_ck(const bool ok, const std::string &what)
{
  fprintf(g_mode_out, "%s %s\n", ok ? "[ok]  " : "[FAIL]", what.c_str());
  fflush(g_mode_out);
  g_mode_fail += ok ? 0 : 1;
}

static int mode_value(const std::string &id)
{
  for (const EnumPropertyItem *item = rna_enum_object_mode_items; item->identifier; item++) {
    if (id == item->identifier) {
      return item->value;
    }
  }
  return -1;
}

static void mode_check_step(const size_t i)
{
  static const std::vector<std::string> sequence = {
      "EDIT", "SCULPT", "VERTEX_PAINT", "WEIGHT_PAINT", "TEXTURE_PAINT", "OBJECT",
      "EDIT", "SCULPT", "VERTEX_PAINT", "WEIGHT_PAINT", "TEXTURE_PAINT", "OBJECT"};
  auto later = [](const double seconds, void (^block)(void)) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(seconds * NSEC_PER_SEC)),
                   dispatch_get_main_queue(),
                   block);
  };
  if (i < sequence.size()) {
    const std::string mode = sequence[i];
    switch_mode(mode);
    later(1.2, ^{
      enqueue_edit(nullptr, [mode](bContext *C) {
        Object *ob = main_active_object(C);
        const int want = mode_value(mode);
        const std::string icon = mode_icon(want);
        const std::string shown = g_layout.modeButton.icon ? g_layout.modeButton.icon.UTF8String :
                                                             "";
        mode_ck(ob && int(ob->mode) == want && shown == icon,
                "switch to " + mode + ": mode " + std::to_string(ob ? int(ob->mode) : -1) +
                    ", button icon " + shown + " (want " + icon + ")");
      });
      later(0.2, ^{
        mode_check_step(i + 1);
      });
    });
    return;
  }
  if (i == sequence.size()) {
    /* Pictures: the button, then the open list. */
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask,
                                                          YES) firstObject];
    write_screenshot([docs stringByAppendingPathComponent:@"run/touch_mode_button.png"]);
    [g_layout sk_modeMenu];
    later(1.0, ^{
      write_screenshot([docs stringByAppendingPathComponent:@"run/touch_mode_menu.png"]);
      [SKPopover dismissCurrentAnimated:NO];
      later(0.5, ^{
        mode_check_step(i + 1);
      });
    });
    return;
  }
  /* No active object: only Object, nothing breaks. */
  enqueue_edit(nullptr, [](bContext *C) {
    const MainView mv = main_view(C);
    ViewLayer *view_layer = mv.win ? WM_window_get_active_view_layer(mv.win) : nullptr;
    Base *before = view_layer ? view_layer->basact : nullptr;
    if (view_layer) {
      view_layer->basact = nullptr;
    }
    NSArray<SKEnumItem *> *items = mode_items(C);
    mode_ck(items.count == 1 && [items.firstObject.identifier isEqualToString:@"OBJECT"],
            "no active object: only Object is listed (" + std::to_string(int(items.count)) +
                " items)");
    switch_mode("OBJECT");
    if (view_layer) {
      view_layer->basact = before;
    }
  });
  later(1.0, ^{
    fprintf(g_mode_out, "[ok]   no active object: switching to Object did nothing harmful\n");
    fprintf(g_mode_out, "[mode] %s\n[mode] done\n", g_mode_fail ? "FAIL" : "PASS");
    fclose(g_mode_out);
    g_mode_out = nullptr;
  });
}

void touch_layout_private::touch_mode_check_if_asked()
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 1.0 || g_mode_out || g_layout == nil) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_mode_check_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  unlink(request.c_str());
  g_mode_out = fopen((documents_dir() + "/run/touch_mode_check.txt").c_str(), "w");
  g_mode_fail = 0;
  fprintf(g_mode_out, "[mode] the mode button and its list (style %d)\n",
          int(U.interface_style.style));
  enqueue_edit(nullptr, [](bContext *C) {
    close_blender_popups(C);
    NSArray<SKEnumItem *> *items = mode_items(C);
    std::string listed;
    for (SKEnumItem *item in items) {
      listed += std::string(" ") + item.identifier.UTF8String;
    }
    bool all = true;
    for (const char *m : {"OBJECT", "EDIT", "SCULPT", "VERTEX_PAINT", "WEIGHT_PAINT",
                          "TEXTURE_PAINT"})
    {
      bool found = false;
      for (SKEnumItem *item in items) {
        found = found || [item.identifier isEqualToString:@(m)];
      }
      all = all && found;
    }
    mode_ck(all, "a mesh active: every mode is listed (" + listed + " )");
    bool icons = true;
    for (SKEnumItem *item in items) {
      icons = icons && item.icon.length > 0;
    }
    mode_ck(icons, "each listed mode has its icon");
    mode_ck(g_layout.modeButton.title.length == 0, "the mode button shows no words");
    dispatch_async(dispatch_get_main_queue(), ^{
      mode_check_step(0);
    });
  });
}

/** \} */

/** The operator Blender registered last before the touch navigation self-test. */
static const void *g_nav_last_before = nullptr;

/** Development: GHOST's touch navigation self-test (`Documents/touch_nav_check_request`, report
 * `Documents/run/touch_nav_check.txt`): one-finger orbit after stuck and multi-finger touches. */
void touch_layout_private::touch_nav_check_if_asked()
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 1.0) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_nav_check_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  unlink(request.c_str());
  const std::string out = documents_dir() + "/run/touch_nav_check.txt";
  /* The operator Blender registered last, before: a drag taken for a "held" one would run the
   * active tool (a select box) once its events are handled. */
  /* Blender's own popups closed first (the splash after a relaunch): with one open, fingers act
   * as the mouse there, as they should. */
  enqueue_edit(nullptr, [](bContext *C) { close_blender_popups(C); });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.5 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{
                   enqueue_edit(nullptr, [out](bContext *C) {
                     g_nav_last_before = CTX_wm_manager(C)->runtime->operators.last();
                     GHOST_iosTouchNavCheck(out.c_str());
                   });
                 });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(2.0 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{
                   enqueue_edit(nullptr, [out](bContext *C) {
                     wmWindowManager *wm = CTX_wm_manager(C);
                     bool box = false;
                     for (wmOperator &op : wm->runtime->operators) {
                       box = box || STREQ(op.type->idname, "VIEW3D_OT_select_box");
                     }
                     const void *last_now = wm->runtime->operators.last();
                     wmWindow *win = wm->windows.first();
                     bool box_modal = false;
                     for (wmEventHandler &handler : win->runtime->modalhandlers) {
                       if (handler.type == WM_HANDLER_TYPE_OP) {
                         wmEventHandler_Op &h = reinterpret_cast<wmEventHandler_Op &>(handler);
                         box_modal = box_modal ||
                                     (h.op && STREQ(h.op->type->idname, "VIEW3D_OT_select_box"));
                       }
                     }
                     const bool new_box = (last_now != g_nav_last_before && box) || box_modal;
                     if (FILE *f = fopen(out.c_str(), "a")) {
                       fprintf(f, "%s no select box ran during the one-finger drags\n",
                               new_box ? "[FAIL]" : "[ok]  ");
                       fprintf(f, "[touch-nav-ops] %s\n[touch-nav-ops] done\n",
                               new_box ? "FAIL" : "PASS");
                       fclose(f);
                     }
                   });
                 });
}

void touch_layout_private::overlap_check_if_asked()
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 1.0 || g_overlap_out) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_overlap_check_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  unlink(request.c_str());
  g_overlap_out = fopen((documents_dir() + "/run/touch_overlap_check.txt").c_str(), "w");
  g_overlap_fail = 0;
  fprintf(g_overlap_out, "[overlap] native controls against Blender's UI, each dock state "
                         "(style %d, frame %s, layout %s)\n",
          int(U.interface_style.style), frame_active() ? "on" : "off",
          g_layout ? "shown" : "missing");
  if (g_layout == nil) {
    fprintf(g_overlap_out, "[overlap] FAIL (no touch layout)\n[overlap] done\n");
    fclose(g_overlap_out);
    g_overlap_out = nullptr;
    return;
  }
  overlap_check_step(0);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Mode measure (development: `Documents/touch_mode_measure_request`)
 *
 * The modes check (a script that puts a throwaway object in Object, Edit and Sculpt mode) asks
 * for this in each mode. With the dock and the drawer open: the overlap measure (no native
 * control over any of Blender's UI), Blender's own regions of the 3D view clear of the dock and
 * the drawer, finger drags beside those regions navigate and on them don't, and (where Blender's
 * toolbar shows) a finger tap on one of its tools picks that tool. The request "reset" closes the
 * dock and the drawer again. Lines go to `run/touch_mode_measure.txt`, ending in
 * "[measure] done <state>".
 * \{ */

static std::string main_view_tool(bContext *C)
{
  std::string tool;
  in_main_view(C, [&](const MainView &) {
    if (bToolRef *tref = WM_toolsystem_ref_from_context(C)) {
      tool = tref->idname;
    }
  });
  return tool;
}

static void mode_measure_finish(FILE *out, const std::string &state)
{
  fprintf(out, "[measure] done %s\n", state.c_str());
  fclose(out);
}

static void mode_measure(bContext *C, const std::string &state_in)
{
  /* A copy: the block below outlives the caller's string. */
  const std::string state = state_in;
  FILE *out = fopen((documents_dir() + "/run/touch_mode_measure.txt").c_str(), "a");
  if (out == nullptr) {
    return;
  }
  wmWindow *win = CTX_wm_manager(C)->windows.first();
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  ScrArea *main = screen ? frame_main_area(screen) : nullptr;
  if (main == nullptr || main->spacetype != SPACE_VIEW3D || g_overlap_out != nullptr) {
    fprintf(out, "[FAIL] %s: no main 3D view to measure (or the overlap check is running)\n",
            state.c_str());
    mode_measure_finish(out, state);
    return;
  }
  /* 1. Native controls against Blender's UI. */
  const int fail_before = g_overlap_fail;
  g_overlap_out = out;
  g_overlap_gizmo_required = false;
  overlap_measure(C, state.c_str());
  g_overlap_gizmo_required = true;
  g_overlap_out = nullptr;
  g_overlap_fail = fail_before;

  /* 2. Blender's own regions of the view against the dock and the drawer. */
  std::vector<const ARegion *> own;
  int under = 0;
  for (const ARegion &region : main->regionbase) {
    if (region.regiontype == RGN_TYPE_WINDOW || !region.runtime->visible || region.winx <= 8 ||
        region.winy <= 8)
    {
      continue;
    }
    own.push_back(&region);
    ED_screen_areas_iter (win, screen, area) {
      if (frame_area_floats(area) && BLI_rcti_isect(&area->totrct, &region.winrct, nullptr)) {
        fprintf(out, "[FAIL] %s: Blender's region %d is under the floating editor %d\n",
                state.c_str(), int(region.regiontype), int(area->spacetype));
        under++;
      }
    }
  }
  fprintf(out, "%s %s: %d of Blender's own regions show over the 3D view, %d under the dock or "
               "the drawer\n",
          under ? "[FAIL]" : "[ok]  ", state.c_str(), int(own.size()), under);

  /* 3. Fingers: beside the regions a drag navigates; on them it is Blender's (no navigation). */
  if (GHOST_ISystem::TouchRegionFlagsFn fn = GHOST_ISystem::getTouchRegionFlagsCallback()) {
    const std::vector<NamedRect> natives = native_rects(win);
    const int win_h = WM_window_native_pixel_y(win);
    int free_points = 0, free_miss = 0, own_points = 0, own_miss = 0;
    for (int fy = 6; fy <= 94; fy += 4) {
      for (int fx = 3; fx <= 97; fx += 3) {
        const int x = main->totrct.xmin + BLI_rcti_size_x(&main->totrct) * fx / 100;
        const int y = main->totrct.ymin + BLI_rcti_size_y(&main->totrct) * fy / 100;
        bool skip = false, on_own = false;
        for (const NamedRect &n : natives) {
          rcti padded = n.rect;
          BLI_rcti_pad(&padded, 6, 6);
          skip = skip || BLI_rcti_isect_pt(&padded, x, y);
        }
        ED_screen_areas_iter (win, screen, area) {
          if (frame_area_floats(area)) {
            rcti padded = area->totrct;
            BLI_rcti_pad(&padded, 6, 6);
            skip = skip || BLI_rcti_isect_pt(&padded, x, y);
          }
        }
        for (const ARegion *region : own) {
          rcti inner = region->winrct, outer = region->winrct;
          BLI_rcti_pad(&inner, -8, -8);
          BLI_rcti_pad(&outer, 8, 8);
          if (BLI_rcti_isect_pt(&inner, x, y)) {
            on_own = true;
          }
          else if (BLI_rcti_isect_pt(&outer, x, y)) {
            skip = true; /* On its edge: either answer. */
          }
        }
        if (skip) {
          continue;
        }
        const int flags = fn(static_cast<GHOST_IWindow *>(win->runtime->ghostwin), x,
                             win_h - 1 - y);
        const bool navigates = (flags & GHOST_kTouchRegionNavigate3D) != 0;
        if (on_own) {
          own_points++;
          own_miss += navigates ? 1 : 0;
        }
        else {
          free_points++;
          free_miss += navigates ? 0 : 1;
        }
      }
    }
    fprintf(out, "%s %s: finger drags on the free 3D view navigate (%d of %d points)\n",
            free_miss || free_points == 0 ? "[FAIL]" : "[ok]  ", state.c_str(),
            free_points - free_miss, free_points);
    /* Blender's header and toolbar draw only part of their rectangle (the rest is see-through
     * and navigates, as on the desktop), so this one is reported, not judged. */
    fprintf(out, "[info] %s: of %d points on Blender's own regions, %d navigate\n", state.c_str(),
            own_points, own_miss);
  }

  /* 3b. No reopen arrow of Blender's own regions in the main 3D view (once a "<"
   * by the right column, a ">" by the view's text): none of its regions has an action zone. */
  {
    const MainView mv_az = main_view(C);
    int arrows = 0;
    std::string which;
    if (mv_az.area) {
      for (const AZone &az : mv_az.area->actionzones) {
        if (az.type == AZONE_REGION) {
          arrows++;
          which += " region " + std::to_string(az.region ? int(az.region->regiontype) : -1);
        }
      }
    }
    fprintf(out, "%s %s: no reopen arrow of Blender's regions in the main 3D view (%d)%s\n",
            arrows == 0 ? "[ok]  " : "[FAIL]", state.c_str(), arrows, which.c_str());
  }
  /* 4. The native tool column: every group of Blender's list has its button, with Blender's
   * icon, and a tap on one makes its tool the active one. */
  {
    char dock[200];
    const bool dock_ok = frame_dock_bottom_check(dock, int(sizeof(dock)));
    fprintf(out, "%s %s: %s\n", dock_ok ? "[ok]  " : "[FAIL]", state.c_str(), dock);
  }
  BOOL column_ok = NO;
  NSString *summary = [g_layout sk_toolsSummary:&column_ok];
  fprintf(out, "%s %s: %s\n", column_ok ? "[ok]  " : "[FAIL]", state.c_str(), summary.UTF8String);
  BOOL group_ok = NO;
  NSString *group = [g_layout sk_modeGroupSummary:&group_ok];
  fprintf(out, "%s %s: %s\n", group_ok ? "[ok]  " : "[FAIL]", state.c_str(), group.UTF8String);
  BOOL row_ok = NO;
  NSString *row = [g_layout sk_topRowSummary:&row_ok];
  fprintf(out, "%s %s: %s\n", row_ok ? "[ok]  " : "[FAIL]", state.c_str(), row.UTF8String);
  const bool edit_mesh = std::string(CTX_data_mode_string(C)) == "mesh_edit";
  const MainView mv_now = main_view(C);
  const int select_before = (mv_now.scene && mv_now.scene->toolsettings) ?
                                int(mv_now.scene->toolsettings->selectmode) :
                                0;
  if (edit_mesh) {
    [g_layout sk_selectModeTapForCheck:1]; /* Edge. */
  }
  const std::string tool_before = main_view_tool(C);
  const std::string tool_want = [g_layout sk_toolTapForCheck:tool_before];
  if (NSString *note = [g_layout sk_scrollNote]) {
    fprintf(out, "%s %s: %s\n", [g_layout sk_scrollOk] ? "[ok]  " : "[FAIL]", state.c_str(),
            note.UTF8String);
  }
  if (tool_want.empty()) {
    fprintf(out, "[FAIL] %s: no tool button to tap in the native column\n", state.c_str());
    mode_measure_finish(out, state);
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.8 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{
                   enqueue_edit(nullptr, [out, state, tool_before, tool_want, edit_mesh,
                                          select_before](bContext *C2) {
                     const std::string now = main_view_tool(C2);
                     fprintf(out, "%s %s: a tap on \"%s\" in the native column picks it (the tool "
                                  "was %s, is %s)\n",
                             now == tool_want ? "[ok]  " : "[FAIL]", state.c_str(),
                             tool_want.c_str(), tool_before.c_str(), now.c_str());
                     if (now != tool_before && !tool_before.empty()) {
                       set_tool(tool_before); /* As it was. */
                     }
                     if (mode_paint_path(CTX_data_mode_string(C2)) != nullptr) {
                       /* A brush mode: the brush's other settings are the dock's Tool tab (the
                        * arrow after Strength that opened it is gone). The tab is there and
                        * opens; then the dock and its tab as they were. */
                       const bool dock_was = frame_dock_part_open(SPACE_PROPERTIES);
                       frame_dock_part_set(SPACE_PROPERTIES, true);
                       ScrArea *area = nullptr;
                       PointerRNA ptr = dock_properties_ptr(&area);
                       PropertyRNA *prop = ptr.data ? RNA_struct_find_property(&ptr, "context") :
                                                      nullptr;
                       const char *is = "";
                       int before = 0;
                       if (prop) {
                         before = RNA_property_enum_get(&ptr, prop);
                         RNA_enum_set_identifier(C2, &ptr, "context", "TOOL");
                         RNA_property_enum_identifier(C2, &ptr, prop,
                                                      RNA_property_enum_get(&ptr, prop), &is);
                       }
                       const bool tool_tab = prop && STREQ(is, "TOOL");
                       fprintf(out, "%s %s: the dock's Tool tab is there and opens (Properties is "
                                    "on \"%s\")\n",
                               tool_tab ? "[ok]  " : "[FAIL]", state.c_str(), is);
                       if (prop) {
                         RNA_property_enum_set(&ptr, prop, before);
                       }
                       if (!dock_was) {
                         frame_dock_part_set(SPACE_PROPERTIES, false);
                       }
                       if (area) {
                         ED_area_tag_redraw(area);
                       }
                     }
                     if (edit_mesh) {
                       const MainView mv2 = main_view(C2);
                       const int select_now = (mv2.scene && mv2.scene->toolsettings) ?
                                                  int(mv2.scene->toolsettings->selectmode) :
                                                  0;
                       fprintf(out, "%s %s: a tap on Edge in the select-mode group sets Blender's "
                                    "select mode (was %d, is %d)\n",
                               select_now == SCE_SELECT_EDGE ? "[ok]  " : "[FAIL]", state.c_str(),
                               select_before, select_now);
                       const char *back = (select_before & SCE_SELECT_VERTEX) ? "VERT" :
                                          (select_before & SCE_SELECT_EDGE)   ? "EDGE" :
                                                                                "FACE";
                       const std::string type = back;
                       queue_operator("MESH_OT_select_mode", {{"type", quoted(type)}}, false);
                     }
                     mode_measure_finish(out, state);
                   });
                 });
}

void touch_layout_private::puck_request_if_asked()
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 0.5 || g_layout == nil) {
    return;
  }
  last = now;
  NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
      firstObject];
  NSString *request = [docs stringByAppendingPathComponent:@"touch_puck_request"];
  if (![NSFileManager.defaultManager fileExistsAtPath:request]) {
    return;
  }
  NSString *text = [[NSString stringWithContentsOfFile:request
                                              encoding:NSUTF8StringEncoding
                                                 error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  [NSFileManager.defaultManager removeItemAtPath:request error:nil];
  NSArray<NSString *> *parts = [text ?: @"" componentsSeparatedByString:@"|"];
  NSString *tag = parts.count ? parts[0] : @"";
  NSString *what = parts.count > 1 ? parts[1] : @"read";
  NSString *answer = [g_layout sk_puckRequest:what];
  NSString *out = [docs stringByAppendingPathComponent:@"run/touch_puck.txt"];
  NSString *line = [NSString stringWithFormat:@"[puck] %@ %@: %@\n[puck] done %@\n", tag, what,
                                              answer, tag];
  NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:out];
  if (fh == nil) {
    [line writeToFile:out atomically:YES encoding:NSUTF8StringEncoding error:nil];
  }
  else {
    [fh seekToEndOfFile];
    [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [fh closeFile];
  }
}

/** Development (`Documents/touch_modelist_request` holding a tag): the mode list the mode
 * button would show for the active object now, to `run/touch_modelist.txt`. */
void touch_layout_private::modelist_request_if_asked(bContext *C)
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 0.4) {
    return;
  }
  last = now;
  NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
      firstObject];
  NSString *request = [docs stringByAppendingPathComponent:@"touch_modelist_request"];
  if (![NSFileManager.defaultManager fileExistsAtPath:request]) {
    return;
  }
  NSString *tag = [[NSString stringWithContentsOfFile:request
                                             encoding:NSUTF8StringEncoding
                                                error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  [NSFileManager.defaultManager removeItemAtPath:request error:nil];
  const std::string list = mode_list_for_check(C);
  NSString *out = [docs stringByAppendingPathComponent:@"run/touch_modelist.txt"];
  NSString *line = [NSString stringWithFormat:@"[modes] %@: %s\n", tag ?: @"", list.c_str()];
  NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:out];
  if (fh == nil) {
    [line writeToFile:out atomically:YES encoding:NSUTF8StringEncoding error:nil];
  }
  else {
    [fh seekToEndOfFile];
    [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [fh closeFile];
  }
}

/** Development: a request file `Documents/<name>` holding "tag|step", taken (removed) when there
 * is one, at most every 0.4 s per name; and an answer line appended to `run/<file>`. */
static bool take_request(const char *name, std::string *r_tag, std::string *r_step)
{
  static std::map<std::string, double> last;
  const double now = CACurrentMediaTime();
  if (now - last[name] < 0.4) {
    return false;
  }
  last[name] = now;
  const std::string path = documents_dir() + "/" + name;
  NSString *request = [NSString stringWithUTF8String:path.c_str()];
  if (![NSFileManager.defaultManager fileExistsAtPath:request]) {
    return false;
  }
  NSString *text = [[NSString stringWithContentsOfFile:request
                                              encoding:NSUTF8StringEncoding
                                                 error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  [NSFileManager.defaultManager removeItemAtPath:request error:nil];
  NSArray<NSString *> *parts = [text ?: @"" componentsSeparatedByString:@"|"];
  *r_tag = parts.count ? parts[0].UTF8String : "";
  *r_step = parts.count > 1 ? parts[1].UTF8String : "read";
  return true;
}

static void answer_request(const char *file, const std::string &line)
{
  /* Written one pass of the edit queue later: a step's own edits (a tap's, queued) run first, so
   * a check reading Blender's values on the answer sees them (else toggles seemed lost and
   * the view layer picker seemed not to switch). */
  const std::string path = documents_dir() + "/run/" + file;
  enqueue_edit(nullptr, [path, line](bContext *) {
    if (FILE *out = fopen(path.c_str(), "a")) {
      fprintf(out, "%s\n", line.c_str());
      fclose(out);
    }
  });
}

/** Development (`Documents/touch_sidebar_request`, "tag|step"; `sidebar_check.sh`): the main
 * editor's sidebar from the Editors list. Steps: "ws:<name>", "on" /
 * "off" (the switch, as a tap), "dock:on" / "dock:off", "bflag:<0|1>" (Blender's own switch for
 * it) and "read": shown with content (its tabs), its size, 10 pt beside the dock, nothing native
 * over it, and no reopen arrow of Blender's regions anywhere in the main editor ("FAIL" in the
 * line where one is off). Answers in `run/touch_sidebar.txt`. */
static std::string sidebar_measure(bContext *C)
{
  wmWindow *win = CTX_wm_manager(C)->windows.first();
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  ScrArea *main = screen ? frame_main_area(screen) : nullptr;
  UIWindow *uiwin = blender_window();
  if (main == nullptr || uiwin == nil) {
    return "no main editor";
  }
  const ARegion *bar = BKE_area_find_region_type(main, RGN_TYPE_UI);
  const int win_w = WM_window_native_pixel_x(win);
  const CGFloat s = CGFloat(win_w) / MAX(uiwin.bounds.size.width, 1.0);
  WorkSpace *ws = WM_window_get_active_workspace(win);
  std::string out = std::string("workspace ") + (ws ? ws->id.name + 2 : "-") + ", Blender's switch " +
                    ((bar && !(bar->flag & RGN_FLAG_HIDDEN)) ? "on" : "off") + ", frame's switch " +
                    (frame_blender_region_shown(RGN_TYPE_UI) ? "on" : "off");
  auto ck = [&](const bool ok, const std::string &what) {
    out += std::string(ok ? "; ok: " : "; FAIL: ") + what;
  };
  /* No reopen arrow ever: an action zone of a region that is hidden or too small. */
  int arrows = 0;
  std::string which;
  for (const AZone &az : main->actionzones) {
    if (az.type == AZONE_REGION && az.region &&
        (az.region->flag & (RGN_FLAG_HIDDEN | RGN_FLAG_TOO_SMALL)))
    {
      arrows++;
      which += " " + std::to_string(int(az.region->regiontype));
    }
  }
  ck(arrows == 0, "no reopen arrow (" + std::to_string(arrows) + which + ")");
  const bool shown = bar && bar->runtime->visible && !(bar->flag & RGN_FLAG_TOO_SMALL) &&
                     bar->winx > 8;
  if (!shown) {
    return out + "; not shown";
  }
  char buf[300];
  const int tabs = BLI_listbase_count(&bar->runtime->panels_category);
  snprintf(buf, sizeof(buf), "shown, %.0f x %.0f pt, %d tabs", bar->winx / s, bar->winy / s,
           tabs);
  out += std::string("; ") + buf;
  ck(bar->winx / s >= 150.0 && bar->winy / s >= 200.0, "a usable size");
  if (main->spacetype == SPACE_VIEW3D) {
    ck(tabs >= 3, "its tabs (Item, Tool, View)");
  }
  rcti dock;
  if (frame_dock_open() && (frame_dock_area(SPACE_PROPERTIES, &dock) ||
                            frame_dock_area(SPACE_OUTLINER, &dock)))
  {
    /* Its neighbour on the right: the dock, or the dock's tab rail standing beside it. */
    int right = dock.xmin;
    const char *what = "the dock";
    for (const NamedRect &n : native_rects(win)) {
      if (n.name.find("TabRail") != std::string::npos && n.rect.xmin > bar->winrct.xmin &&
          n.rect.xmin < right)
      {
        right = n.rect.xmin;
        what = "the dock's tab rail";
      }
    }
    const CGFloat gap = (right - (bar->winrct.xmax + 1)) / s;
    snprintf(buf, sizeof(buf), "beside the dock, %.1f pt from %s", gap, what);
    ck(gap >= 6.0 && gap <= 12.5, buf);
  }
  else if (frame_dock_open()) {
    out += "; no dock editor in this workspace";
  }
  std::string over;
  for (const NamedRect &n : native_rects(win)) {
    if (n.name.find("puck") == std::string::npos && BLI_rcti_isect(&n.rect, &bar->winrct, nullptr))
    {
      over += (over.empty() ? "" : ", ") + n.name;
    }
  }
  ck(over.empty(), "nothing native over it" + (over.empty() ? std::string() : " (" + over + ")"));
  return out;
}

void touch_layout_private::sidebar_request_if_asked(bContext *C)
{
  std::string tag, step;
  if (!take_request("touch_sidebar_request", &tag, &step)) {
    return;
  }
  std::string answer = "done";
  wmWindow *win = CTX_wm_manager(C)->windows.first();
  const ARegion *bar = nullptr;
  if (bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr) {
    if (ScrArea *main = frame_main_area(screen)) {
      bar = BKE_area_find_region_type(main, RGN_TYPE_UI);
    }
  }
  if (step.rfind("ws:", 0) == 0) {
    answer = "no such workspace";
    for (WorkSpace &ws : CTX_data_main(C)->workspaces) {
      if (step.substr(3) == ws.id.name + 2 && win) {
        close_blender_popups(C);
        CTX_wm_window_set(C, win);
        workspace_switch(C, win, &ws);
        answer = "switched";
      }
    }
  }
  else if (step == "on" || step == "off") {
    if ((bar && bar->runtime->visible) != (step == "on")) {
      editors_list_pick(C, "r:sidebar");
    }
  }
  else if (step == "toolbar:read") {
    const MainView mv = main_view(C);
    /* TB's check: the main editor's toolbar, and whether the Editors list offers its switch. */
    const ARegion *tools = mv.area ? BKE_area_find_region_type(mv.area, RGN_TYPE_TOOLS) : nullptr;
    answer = std::string(tools == nullptr        ? "no toolbar" :
                         tools->runtime->visible ? "toolbar shown" :
                                                   "toolbar hidden") +
             (toolbar_entry_wanted(mv) ? ", entry offered" : ", no entry");
  }
  else if (step == "toolbar:on" || step == "toolbar:off") {
    const MainView mv = main_view(C);
    const ARegion *tools = mv.area ? BKE_area_find_region_type(mv.area, RGN_TYPE_TOOLS) : nullptr;
    if ((tools && tools->runtime->visible) != (step == "toolbar:on")) {
      editors_list_pick(C, "r:toolbar");
    }
    answer = "picked";
  }
  else if (step == "dock:on" || step == "dock:off") {
    frame_dock_set(step == "dock:on");
  }
  else if (step.rfind("bflag:", 0) == 0) {
    queue_set(Root::View3D, "show_region_ui", atoi(step.c_str() + 6), true);
  }
  else {
    answer = sidebar_measure(C);
  }
  answer_request("touch_sidebar.txt", "[sidebar] " + tag + " " + step + ": " + answer);
}

/** Development (`Documents/touch_header_request`, "tag|step"; `header_check.sh`): the main
 * editor's described header. Steps: "ws:<name>"; "main:image" (the screen's first Image Editor
 * fills the window, as the Editors list's Full Screen does), "main:home"; "tap:<item>" (a tap on
 * an item's control: "<group>/<row>", "<group>/<row>/chevron", "<group>/<row>/<segment>");
 * "close" (the kit's popover and Blender's popups); "read" (the items shown with their state and
 * frame, Blender's header region, the editor's top against the groups' bottom, an open popover).
 * Answers in `run/touch_header.txt`. */
static std::string header_measure(bContext *C)
{
  std::string out;
  wmWindow *win = CTX_wm_manager(C)->windows.first();
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  ScrArea *main = screen ? frame_main_area(screen) : nullptr;
  if (main == nullptr) {
    return "no main editor FAIL";
  }
  WorkSpace *ws = WM_window_get_active_workspace(win);
  out += std::string("workspace ") + (ws ? ws->id.name + 2 : "?") + ", main editor type " +
         std::to_string(int(main->spacetype));
  SHEditorHeader *header = [g_layout editorHeader];
  out += header ? ", native header shown" : ", no native header";
  const ARegion *bheader = BKE_area_find_region_type(main, RGN_TYPE_HEADER);
  const bool blender_header = bheader && bheader->runtime->visible &&
                              BLI_rcti_size_y(&bheader->winrct) > 1;
  out += blender_header ? ", Blender's header shown" : ", Blender's header hidden";
  if (header && blender_header) {
    out += " FAIL (both headers)";
  }
  /* (Another editor's own tool region and sidebar: closed by the frame while it is the main
   * editor, the Movie Clip editor's with its panels in the dock.) */
  if (main->spacetype != SPACE_VIEW3D) {
    for (const std::pair<int, const char *> &r :
         {std::pair<int, const char *>{RGN_TYPE_TOOLS, "tool region"}, {RGN_TYPE_UI, "sidebar"}})
    {
      if (const ARegion *region = BKE_area_find_region_type(main, r.first)) {
        const bool shows = region->runtime->visible && BLI_rcti_size_x(&region->winrct) > 1 &&
                           BLI_rcti_size_y(&region->winrct) > 1;
        out += std::string(", Blender's ") + r.second + (shows ? " shown" : " hidden");
      }
    }
  }
  if (header) {
    /* The editor starts below the groups (nothing of it under them). */
    CGFloat groups_bottom = 0.0;
    for (UIView *stack in @[ header.leading, header.trailing ]) {
      for (UIView *g in ((UIStackView *)stack).arrangedSubviews) {
        if (!g.hidden) {
          groups_bottom = MAX(groups_bottom, CGRectGetMaxY([g convertRect:g.bounds toView:nil]));
        }
      }
    }
    ARegion *region = BKE_area_find_region_type(main, RGN_TYPE_WINDOW);
    UIWindow *uiwin = blender_window();
    if (region && uiwin) {
      const CGRect f = native_region_frame(win, region, uiwin);
      char buf[160];
      snprintf(buf, sizeof(buf), ", groups end at %.0f pt, the editor starts at %.0f pt%s", groups_bottom,
               CGRectGetMinY(f), CGRectGetMinY(f) + 0.5 < groups_bottom ? " FAIL (under the groups)" : "");
      out += buf;
    }
  }
  UIView *pop = SKPopover.currentContent;
  out += pop ? std::string(", popover open: ") + NSStringFromClass([pop class]).UTF8String :
               ", no popover";
  NSString *status = [g_layout statusText];
  if (status) {
    NSString *over = [g_layout statusOverlaps];
    out += over.length ? std::string(", capsule over [") + over.UTF8String + "]" : ", capsule clear";
  }
  out += status ? std::string(", status '") + status.UTF8String + "'" : ", no status";
  /* (Where a text that doesn't show is lost: what the frame holds for the main editor from
   * Blender's `ED_area_status_text`, and the modal operator running in the window.) */
  const char *stored = frame_area_status_text(main);
  out += stored ? std::string(", stored '") + stored + "'" : ", none stored";
  std::string modal_name = "none";
  for (wmEventHandler &handler : win->runtime->modalhandlers) {
    if (handler.type == WM_HANDLER_TYPE_OP) {
      const wmOperator *op = reinterpret_cast<wmEventHandler_Op &>(handler).op;
      modal_name = op ? op->type->idname : "(a handler without an operator)";
      break;
    }
  }
  out += ", modal " + modal_name;
  SKButton *redo = [g_layout redoButton];
  out += (redo && !redo.hidden) ? std::string(", redo '") + (redo.title.UTF8String ?: "") + "'" :
                                  ", no redo";
  /* (Blender's own last redo operator, to tell a late capsule from a kept operator.) */
  const wmOperator *last_redo = WM_operator_last_redo(C);
  out += std::string(", Blender's last redo ") + (last_redo ? last_redo->type->idname : "none");
  out += "\n";
  if (header) {
    out += [header checkSummary].UTF8String;
  }
  return out;
}

void touch_layout_private::header_request_if_asked(bContext *C)
{
  std::string tag, step;
  if (!take_request("touch_header_request", &tag, &step)) {
    return;
  }
  std::string answer = "done";
  wmWindow *win = CTX_wm_manager(C)->windows.first();
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (step.rfind("ws:", 0) == 0) {
    answer = "no such workspace";
    for (WorkSpace &ws : CTX_data_main(C)->workspaces) {
      if (step.substr(3) == ws.id.name + 2 && win) {
        close_blender_popups(C);
        CTX_wm_window_set(C, win);
        workspace_switch(C, win, &ws);
        answer = "switched";
      }
    }
  }
  else if (step == "main:image") {
    answer = "no Image Editor in this workspace";
    if (screen) {
      for (ScrArea &area : screen->areabase) {
        if (area.spacetype == SPACE_IMAGE) {
          frame_main_area_set(&area);
          answer = "the Image Editor fills the window";
          break;
        }
      }
    }
  }
  else if (step == "main:home") {
    frame_main_area_set(nullptr);
  }
  else if (step == "drawer:open" || step == "drawer:close") {
    /* The drawer opened or closed as its button does ("was open" / "was closed": for the check to
     * put it back). */
    answer = frame_drawer_open() ? "was open" : "was closed";
    frame_drawer_set(step == "drawer:open");
  }
  else if (step == "drawer:timeline") {
    /* The workspace's first Timeline (a Dope Sheet in Timeline mode) as the drawer's editor. */
    answer = "no Timeline in this workspace";
    if (screen) {
      for (ScrArea &area : screen->areabase) {
        const SpaceAction *saction = area.spacetype == SPACE_ACTION ?
                                         reinterpret_cast<const SpaceAction *>(area.spacedata.first()) :
                                         nullptr;
        if (saction && saction->mode == SACTCONT_TIMELINE && &area != frame_main_area(screen)) {
          frame_drawer_area_set(&area);
          answer = "the Timeline is the drawer's editor";
          break;
        }
      }
    }
  }
  else if (step == "drawer:read") {
    /* The drawer's Timeline header (`header_dopesheet_editor` in its bar): shown or not, the
     * bar's frame, Blender's own header region of the drawer's area, and the items. */
    UIView *bar = [g_layout drawerHeaderBar];
    ScrArea *drawer = screen ? frame_drawer_area(screen, nullptr) : nullptr;
    const ARegion *hdr = drawer ? BKE_area_find_region_type(drawer, RGN_TYPE_HEADER) : nullptr;
    char buf[200];
    snprintf(buf, sizeof(buf), "%s, bar %.0f,%.0f %.0fx%.0f, drawer editor %d, Blender's header %s",
             (bar && !bar.hidden) ? "shown" : "not shown", bar.frame.origin.x, bar.frame.origin.y,
             bar.frame.size.width, bar.frame.size.height, drawer ? int(drawer->spacetype) : -1,
             hdr == nullptr ? "none" : (hdr->runtime->visible && hdr->winy > 1) ? "visible" : "hidden");
    answer = buf;
    if (bar && !bar.hidden) {
      std::string items = [[g_layout drawerHeader] checkSummary].UTF8String ?: "";
      for (char &c : items) {
        if (c == '\n') {
          c = '|';
        }
      }
      answer += "; " + items;
    }
  }
  else if (step.rfind("tap:", 0) == 0 || step.rfind("dtap:", 0) == 0) {
    /* "tap:" the main editor's header item, "dtap:" the drawer's. */
    const bool in_drawer = step[0] == 'd';
    SHEditorHeader *header = in_drawer ? [g_layout drawerHeader] : [g_layout editorHeader];
    UIControl *control = header ? [header controlForItem:@(step.c_str() + (in_drawer ? 5 : 4))] :
                                  nil;
    if (control == nil || control.hidden || control.window == nil) {
      answer = "no such item shown FAIL";
    }
    else if ([control isKindOfClass:[SKToggleButton class]]) {
      SKToggleButton *t = (SKToggleButton *)control;
      t.value = !t.value;
      [t sendActionsForControlEvents:UIControlEventValueChanged];
      answer = "tapped (toggle)";
    }
    else {
      [control sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
      answer = "tapped";
    }
  }
  else if (step.rfind("set:", 0) == 0) {
    /* "set:<group>/<row>:<IDENTIFIER>": an enum item of the header set to that choice, by the
     * edit its menu's pick makes (the mode, the view). */
    const std::string rest = step.substr(4);
    const size_t colon = rest.rfind(':');
    SHEditorHeader *header = [g_layout editorHeader];
    const bool ok = header && colon != std::string::npos &&
                    [header devPickEnum:@(rest.substr(0, colon).c_str())
                             identifier:@(rest.substr(colon + 1).c_str())];
    answer = ok ? "set" : "no such enum item or choice shown FAIL";
  }
  else if (step == "close") {
    [SKPopover dismissCurrentAnimated:NO];
    close_blender_popups(C);
  }
  else if (step.rfind("finger:", 0) == 0) {
    /* A finger on Blender's window through the pointer path, one part at a time, so a check can
     * read while it is down (the modal header text during a gizmo drag): "finger:down:<x>,<y>"
     * (the move a touch begins with, then the press), "finger:move:<x>,<y>", "finger:up:<x>,<y>",
     * in window pixels from the bottom left. */
    int xy[2] = {0, 0};
    const size_t at = step.rfind(':');
    if (win == nullptr || sscanf(step.c_str() + at + 1, "%d,%d", &xy[0], &xy[1]) != 2) {
      answer = "no window or no x,y FAIL";
    }
    else if (step.rfind("finger:down:", 0) == 0) {
      check_event(win, MOUSEMOVE, KM_NOTHING, xy, WM_IOS_TOUCH_FINGER | WM_IOS_TOUCH_CONTACT);
      check_event(win, LEFTMOUSE, KM_PRESS, xy, WM_IOS_TOUCH_FINGER | WM_IOS_TOUCH_CONTACT);
      answer = "down";
    }
    else if (step.rfind("finger:move:", 0) == 0) {
      check_event(win, MOUSEMOVE, KM_NOTHING, xy, WM_IOS_TOUCH_FINGER | WM_IOS_TOUCH_CONTACT);
      answer = "moved";
    }
    else if (step.rfind("finger:up:", 0) == 0) {
      check_event(win, LEFTMOUSE, KM_RELEASE, xy, WM_IOS_TOUCH_FINGER);
      answer = "up";
    }
    else {
      answer = "unknown finger step FAIL";
    }
  }
  else if (step == "redo:add" || step == "redo:undo") {
    /* The redo capsule's check: an operator run as a menu runs it (Add > Mesh > Cube: kept for
     * redo, which a script's call isn't), and Blender's undo of it. */
    answer = "no main 3D view FAIL";
    in_main_view(C, [&](const MainView &mv) {
      if (mv.v3d == nullptr) {
        return;
      }
      if (step == "redo:add") {
        const wmOperatorStatus status = WM_operator_name_call(
            C, "MESH_OT_primitive_cube_add", wm::OpCallContext::ExecDefault, nullptr, nullptr);
        answer = (status & OPERATOR_FINISHED) ? "added a cube" : "Add Cube didn't finish FAIL";
      }
      else {
        /* (As Blender's `ed.undo` does: the step back, and the operators kept for redo are
         * forgotten, so its redo panel goes.) */
        ED_undo_pop(C);
        WM_operator_stack_clear(CTX_wm_manager(C));
        answer = "undone";
      }
    });
  }
  else if (step == "redo:tap") {
    SKButton *redo = [g_layout redoButton];
    if (redo == nil || redo.hidden || redo.window == nil) {
      answer = "no redo capsule shown FAIL";
    }
    else {
      [redo sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
      answer = "tapped";
    }
  }
  else if (step.rfind("assign:", 0) == 0) {
    /* A native ID row's assignment Blender would drop without a word, for its check. */
    answer = dev_assign_brush_texture(C, step.substr(7));
  }
  else if (step == "info:read") {
    /* The native information sheet (About; `sharit_info_sheet.mm`), for its check. */
    answer = info_sheet_dev_state() + (popups_info_dialog_open() ?
                                           "; Blender's dialog open under it" :
                                           "; no dialog of Blender's open");
  }
  else if (step == "info:text") {
    answer = info_sheet_dev_text();
  }
  else if (step == "info:close") {
    answer = info_sheet_dev_cancel() ? "closed" : "no info sheet FAIL";
  }
  else if (step == "info:guard") {
    /* Its check's last step: neither the sheet nor a popup of Blender's stays (a build
     * without the sheet shows Blender's own About: closed through Blender's own path). */
    const bool up = info_sheet_showing() || popups_info_dialog_open();
    close_blender_popups(C);
    info_sheet_close();
    answer = up ? "was up, closed" : "clear";
  }
  else if (step.rfind("welcome:", 0) == 0) {
    /* The native welcome sheet (`sharit_welcome.mm`), for its check. */
    answer = welcome_dev_step(C, step.substr(8));
  }
  else if (step == "rows:plain") {
    /* A plain set's rows against the same rows in a card, for the rows host's check: one row
     * of the scene's own (its frame), measured at 320 pt in the main view's region. */
    answer = "no main 3D view FAIL";
    in_main_view(C, [&](const MainView &mv) {
      if (mv.scene == nullptr) {
        return;
      }
      const char *rows =
          "\"sections\": [{\"id\": \"SHARIT_PT_rows_check\", \"hide_header\": true, "
          "\"rows\": [{\"prop\": \"frame_current\"}]}]}";
      panel_set_register("sharit_rows_check_plain",
                         std::string("{\"root\": \"node\", \"needs\": \"\", \"plain\": true, ") +
                             rows);
      panel_set_register("sharit_rows_check_card",
                         std::string("{\"root\": \"node\", \"needs\": \"\", ") + rows);
      const PointerRNA scene_ptr = RNA_id_pointer_create(&mv.scene->id);
      const float plain = panel_rows_height(
          "sharit_rows_check_plain", scene_ptr, mv.win, mv.area, mv.region, 320.0f);
      const float card = panel_rows_height(
          "sharit_rows_check_card", scene_ptr, mv.win, mv.area, mv.region, 320.0f);
      const CGFloat row = [SKTheme rowHeightForTraits:blender_window().traitCollection];
      /* And a direction's ball (the scene's light direction): its row takes the ball's height,
       * three rows in a plain set, the kit's own size in a card. */
      const char *ball_rows =
          "\"sections\": [{\"id\": \"SHARIT_PT_rows_check_ball\", \"hide_header\": true, "
          "\"rows\": [{\"prop\": \"display.light_direction\", \"text\": \"-\"}]}]}";
      panel_set_register("sharit_rows_check_ball_plain",
                         std::string("{\"root\": \"node\", \"needs\": \"\", \"plain\": true, ") +
                             ball_rows);
      panel_set_register("sharit_rows_check_ball_card",
                         std::string("{\"root\": \"node\", \"needs\": \"\", ") + ball_rows);
      const float ball_plain = panel_rows_height(
          "sharit_rows_check_ball_plain", scene_ptr, mv.win, mv.area, mv.region, 320.0f);
      const float ball_card = panel_rows_height(
          "sharit_rows_check_ball_card", scene_ptr, mv.win, mv.area, mv.region, 320.0f);
      char text[160];
      snprintf(text,
               sizeof(text),
               "plain %.0f, card %.0f, a kit row %.0f; ball plain %.0f, card %.0f",
               plain,
               card,
               row,
               ball_plain,
               ball_card);
      answer = text;
    });
  }
  else if (step == "rows:header") {
    /* A section header's touch area, for its check: a card set with one titled section, built
     * off screen as a node's inspector builds one; the header's own height, how tall the span
     * is in which the header says a point is its own, and what a touch two points above the
     * header reaches. */
    answer = "no main 3D view FAIL";
    in_main_view(C, [&](const MainView &mv) {
      if (mv.scene == nullptr) {
        return;
      }
      panel_set_register(
          "sharit_rows_check_header",
          "{\"root\": \"node\", \"needs\": \"\", \"sections\": [{\"id\": "
          "\"SHARIT_PT_rows_check_header\", \"title\": \"Header Check\", \"rows\": [{\"prop\": "
          "\"frame_current\"}]}]}");
      const PointerRNA scene_ptr = RNA_id_pointer_create(&mv.scene->id);
      UIView *host = (__bridge_transfer UIView *)panel_rows_view(
          "sharit_rows_check_header", scene_ptr, mv.win, mv.area, mv.region, 320.0f);
      if (host == nil) {
        answer = "no rows view FAIL";
        return;
      }
      [host layoutIfNeeded];
      Class header_class = NSClassFromString(@"SKSectionHeader");
      UIView *header = nil;
      NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:host];
      while (queue.count && header == nil) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (header_class && [v isKindOfClass:header_class] && !v.hidden) {
          header = v;
        }
        [queue addObjectsFromArray:v.subviews];
      }
      if (header == nil) {
        answer = "no section header in the set FAIL";
        return;
      }
      const CGFloat h = header.bounds.size.height, x = CGRectGetMidX(header.bounds);
      CGFloat span = 0.0;
      for (CGFloat y = -30.0; y < h + 30.0; y += 0.5) {
        span += [header pointInside:CGPointMake(x, y) withEvent:nil] ? 0.5 : 0.0;
      }
      UIView *above = [host hitTest:[header convertPoint:CGPointMake(x, -2.0) toView:host]
                          withEvent:nil];
      const bool above_is_header = above != nil && (above == header || [above isDescendantOfView:header]);
      char text[160];
      snprintf(text, sizeof(text), "header %.1f pt tall, touch %.1f pt, 2 pt above it: %s", h, span,
               above_is_header ? "the header" :
               above ? NSStringFromClass(above.class).UTF8String :
                       "nothing");
      answer = text;
    });
  }
  else if (step == "rows:curve") {
    /* A curve in a plain set (a node's body), for its check: the scene's view-settings curve
     * (there once Use Curves is on), its rows' height at 320 pt as a node would be told it. With
     * no point selected the point's rows don't show; with one they do. */
    answer = "no main 3D view FAIL";
    in_main_view(C, [&](const MainView &mv) {
      if (mv.scene == nullptr) {
        return;
      }
      panel_set_register(
          "sharit_rows_check_curve_plain",
          "{\"root\": \"node\", \"needs\": \"\", \"plain\": true, \"sections\": [{\"id\": "
          "\"SHARIT_PT_rows_check_curve\", \"hide_header\": true, \"rows\": [{\"curve\": "
          "\"view_settings.curve_mapping\"}]}]}");
      const PointerRNA scene_ptr = RNA_id_pointer_create(&mv.scene->id);
      const float height = panel_rows_height(
          "sharit_rows_check_curve_plain", scene_ptr, mv.win, mv.area, mv.region, 320.0f);
      const CGFloat row = [SKTheme rowHeightForTraits:blender_window().traitCollection];
      char text[96];
      snprintf(text, sizeof(text), "curve plain %.0f, a kit row %.0f", height, row);
      answer = text;
    });
  }
  else if (step == "dialog:read") {
    /* The native operator alert (`sharit_dialogs.mm`), for its check. */
    answer = dialog_dev_state();
  }
  else if (step == "dialog:ok" || step == "dialog:cancel") {
    answer = dialog_dev_press(step == "dialog:ok") ? "pressed" : "no alert shown FAIL";
  }
  else if (step == "settings:read") {
    /* An operator's settings dialog as a native sheet (`sharit_settings_sheet.mm`). */
    answer = settings_sheet_dev_state();
  }
  else if (step.rfind("settings:set:", 0) == 0) {
    const std::string rest = step.substr(13);
    const size_t colon = rest.find(':');
    answer = colon == std::string::npos ?
                 "bad settings step FAIL" :
                 settings_sheet_dev_set(rest.substr(0, colon), rest.substr(colon + 1));
  }
  else if (step == "settings:ok" || step == "settings:cancel") {
    answer = settings_sheet_dev_press(step == "settings:ok") ? "pressed" :
                                                               "no settings sheet FAIL";
  }
  else if (step == "viewtext:read") {
    /* The main 3D view's native readouts (`sharit_view_text.mm`), for their check. */
    answer = view_text_dev_state();
  }
  else if (step == "search:grid:open") {
    /* A preview grid search, for the grid's check (`sharit_popups.mm`). */
    answer = search_grid_dev_open(C);
  }
  else if (step == "search:grid:picked") {
    answer = search_grid_dev_picked();
  }
  else if (step == "search:read") {
    /* One of Blender's searches as a native list (`sharit_search_list.mm`), for its check. */
    answer = search_list_dev_state();
  }
  else if (step.rfind("search:pick:", 0) == 0) {
    answer = search_list_dev_pick(atoi(step.c_str() + 12)) ? "picked" : "no such row to pick FAIL";
  }
  else if (step == "search:cancel") {
    answer = search_list_dev_cancel() ? "cancelled" : "no search list FAIL";
  }
  else if (step == "statusbar:read" || step == "statusbar:cancel") {
    /* Blender's own status bar (any style that draws it), for the running-jobs hook's check: the
     * job its bar shows, read from the bar's own buttons (the label before the progress bar, the
     * bar's text and factor, the close button after it); "cancel" presses that close button as
     * a click does. */
    answer = "no status bar drawn FAIL";
    ScrArea *bar = nullptr;
    if (win) {
      /* (A global area: the window's, not one of the screen's own; the hook's first land looked
       * in the screen's and found none, 11-24.) */
      for (ScrArea &a : win->global_areas.areabase) {
        if (a.spacetype == SPACE_STATUSBAR) {
          bar = &a;
        }
      }
    }
    ARegion *region = bar ? BKE_area_find_region_type(bar, RGN_TYPE_HEADER) : nullptr;
    if (region != nullptr && region->runtime->visible) {
      std::string label, name, percent;
      ui::Button *close = nullptr;
      float factor = -1.0f;
      for (ui::Block &block : region->runtime->uiblocks) {
        for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
          if (but->type == ui::ButtonType::Label && !but->str.empty()) {
            label = but->str;
          }
          else if (but->type == ui::ButtonType::Progress && factor < 0.0f) {
            name = label;
            percent = but->str;
            factor = static_cast<const ui::ButtonProgress *>(but.get())->progress_factor;
          }
          else if (factor >= 0.0f && close == nullptr && but->type == ui::ButtonType::But &&
                   but->icon == ICON_PANEL_CLOSE)
          {
            close = but.get();
          }
        }
      }
      if (factor < 0.0f) {
        answer = "bar: no job";
      }
      else if (step == "statusbar:cancel") {
        if (close == nullptr) {
          answer = "bar: the job has no close button FAIL";
        }
        else {
          wmWindow *prev_win = CTX_wm_window(C);
          ScrArea *prev_area = CTX_wm_area(C);
          ARegion *prev_region = CTX_wm_region(C);
          CTX_wm_window_set(C, win);
          CTX_wm_area_set(C, bar);
          CTX_wm_region_set(C, region);
          ui::button_execute(C, region, close);
          CTX_wm_window_set(C, prev_win);
          CTX_wm_area_set(C, prev_area);
          CTX_wm_region_set(C, prev_region);
          /* The button's function is only queued by that (Blender runs such functions at the
           * end of its interface handlers' next pass; a real click is itself such a pass). With
           * no finger on the screen no pass came and the job ran on (the hook's second land,
           * 11-24): a pointer move makes one, as after a question's button (`sharit_popups.mm`). */
          {
            /* (A move over the status bar itself, so it is that region's handler that passes,
             * wherever the pointer was left; then one where the pointer really is.) */
            wmEvent event = *win->runtime->eventstate;
            event.type = MOUSEMOVE;
            event.val = KM_NOTHING;
            event.flag = eWM_EventFlag(0);
            event.xy[0] = BLI_rcti_cent_x(&region->winrct);
            event.xy[1] = BLI_rcti_cent_y(&region->winrct);
            event.prev_xy[0] = event.xy[0];
            event.prev_xy[1] = event.xy[1];
            event.custom = 0;
            event.customdata = nullptr;
            event.customdata_free = false;
            event.utf8_buf[0] = '\0';
            WM_event_add(win, &event);
          }
          WM_event_add_mousemove(win);
          answer = "bar: close pressed";
        }
      }
      else {
        char buf[64];
        snprintf(buf, sizeof(buf), "' %s (%.3f), close button %s", percent.c_str(), factor,
                 close ? "yes" : "no");
        answer = "bar: job '" + name + buf;
      }
    }
  }
  else if (step == "job:read" || step == "job:cancel") {
    /* The same job as the native progress capsule will be told it (the running-jobs hook). */
    std::string name;
    float progress = 0.0f;
    bool active = false, can_cancel = false;
    if (!ui::running_job_native(C, name, progress, active, can_cancel)) {
      answer = "native: no job";
    }
    else if (step == "job:cancel") {
      ui::running_job_native_cancel(C);
      answer = "native: cancel asked";
    }
    else {
      char buf[64];
      snprintf(buf, sizeof(buf), "' %d%% (%.3f), %s, cancel %s", int(progress * 100), progress,
               active ? "running" : "stopping", can_cancel ? "yes" : "no");
      answer = "native: job '" + name + buf;
    }
  }
  else if (step == "status:read") {
    /* In place of the status bar (the report and job capsules), for their check. */
    answer = std::string(g_layout ? [g_layout sk_statusState].UTF8String : "no layout") +
             (g_error_unread ? "; an error waits unread" : "; no error waits") +
             (frame_status_bar_hidden() ? "; Blender's bar hidden" : "; Blender's bar SHOWN");
  }
  else if (step.rfind("status:report:", 0) == 0) {
    /* A report as Blender makes one for the window ("status:report:<INFO|WARNING|ERROR>:<text>"). */
    const std::string rest = step.substr(14);
    const size_t colon = rest.find(':');
    const std::string type = rest.substr(0, colon);
    const std::string text = colon == std::string::npos ? "" : rest.substr(colon + 1);
    WM_global_report(type == "ERROR" ? RPT_ERROR : type == "WARNING" ? RPT_WARNING : RPT_INFO,
                     text.c_str());
    answer = "reported";
  }
  else if (step.rfind("status:forget:", 0) == 0) {
    /* A check's own reports out of the session's list again (as Blender's Delete Reports frees
     * them), so nothing test-only stays in the reports a person opens: those whose text starts
     * with what follows. The banner's timer and the waiting error go with them. */
    const std::string prefix = step.substr(14);
    int removed = 0;
    if (ReportList *reports = prefix.empty() ? nullptr : CTX_wm_reports(C)) {
      std::scoped_lock lock(*reports->lock);
      for (Report *report = reports->list.first(), *next = nullptr; report; report = next) {
        next = report->next;
        if (report->message && std::string(report->message).rfind(prefix, 0) == 0) {
          BLI_remlink(&reports->list, report);
          MEM_delete(report->message);
          MEM_delete(report);
          removed++;
        }
      }
    }
    if (g_error_unread && g_error_text_starts(prefix)) {
      g_error_unread = false;
    }
    answer = "forgot " + std::to_string(removed);
  }
  else if (step == "status:tap") {
    answer = (g_layout && [g_layout sk_statusTapReport]) ? "tapped" : "no report capsule FAIL";
  }
  else if (step == "status:cancel") {
    answer = (g_layout && [g_layout sk_statusTapCancel]) ? "cancel tapped" :
                                                           "no job capsule with a Cancel FAIL";
  }
  else if (step == "status:hints:on" || step == "status:hints:off") {
    /* The key hints as with a hardware keyboard attached (none is in a check). */
    g_hints_forced = step == "status:hints:on";
    answer = g_hints_forced ? "hints forced on" : "hints as the keyboard says";
  }
  else if (step == "status:reports" || step == "status:statistics") {
    /* As the Menus list's two entries. */
    if (step == "status:reports") {
      status_reports_show();
    }
    else {
      status_statistics_show();
    }
    answer = "asked";
  }
  else if (step == "status:close") {
    if ([SKPopover.currentContent.accessibilityLabel isEqualToString:@"Reports"] ||
        [SKPopover.currentContent.accessibilityLabel isEqualToString:@"Statistics"])
    {
      [SKPopover dismissCurrentAnimated:NO];
      answer = "closed";
    }
    else {
      answer = "no reports list FAIL";
    }
  }
  else if (step == "frames:read") {
    /* The frames given to the other native views (#touch_layout_native_rects), for
     * their check: each view's name and resting frame in window pixels, and how many change
     * notices have been posted. */
    wmWindowManager *frames_wm = CTX_wm_manager(C);
    const std::vector<NativeRect> rects = touch_layout_native_rects(
        frames_wm ? frames_wm->windows.first() : nullptr);
    answer = std::to_string(rects.size()) + " frames:";
    for (const NativeRect &r : rects) {
      char buf[64];
      snprintf(buf, sizeof(buf), " %d,%d %dx%d;", r.rect.xmin, r.rect.ymin,
               BLI_rcti_size_x(&r.rect) + 1, BLI_rcti_size_y(&r.rect) + 1);
      answer += " [" + r.name + "]" + buf;
    }
    answer += " notices " + std::to_string(touch_layout_frames_notices());
  }
  else if (step == "pie:read") {
    /* A pie of Blender's as the kit's pie (`sharit_popups.mm`), for its check. */
    answer = pie_dev_state();
  }
  else if (step.rfind("pie:point:", 0) == 0) {
    answer = pie_dev_point(step.substr(10), false) ? "pointed" : "no pie or no such direction FAIL";
  }
  else if (step.rfind("pie:pick:", 0) == 0) {
    answer = pie_dev_point(step.substr(9), true) ? "let go" : "no pie or no such direction FAIL";
  }
  else if (step == "pie:cancel") {
    answer = pie_dev_cancel() ? "cancelled" : "no pie shown FAIL";
  }
  else if (step == "popups:cancel") {
    /* The newest native popup (a menu) cancelled, as a tap outside it does. */
    answer = popups_dev_cancel_last() ? "cancelled" : "no native popup up FAIL";
  }
  else if (step == "popups:read") {
    /* (And how many of Blender's popups count as drawn by Blender, the ones native views step
     * aside for: none while only natively shown ones are open.) */
    rcti way[1];
    bool other_window = false;
    answer = std::to_string(popups_hidden_count()) + " of Blender's popups open unseen, " +
             std::to_string(popups_rebuilt_count()) + " rebuilt by Blender since, " +
             std::to_string(popups_blender_rects(way, 1, &other_window)) +
             " in the way of native views";
  }
  else if (step.rfind("dialog:button:", 0) == 0) {
    /* A question with Blender's own buttons ("Save changes before closing?"): one by name. */
    answer = dialog_dev_press_button(step.substr(14)) ? "pressed" : "no such button shown FAIL";
  }
  else if (step == "dialog:guard") {
    /* The land tests' last step: nothing asked may be left up. */
    const std::string state = dialog_dev_state();
    answer = dialog_dev_cancel_stranded() ? "stranded (" + state + "), cancelled FAIL" : "clear";
  }
  else if (step == "dialog:load") {
    answer = dialog_dev_load_pre() ? "withdrawn as before a file load" : "no alert shown FAIL";
  }
  else if (step == "dialog:undo") {
    /* The confirmations' check: Blender's undo of what a confirmed operator did, as `ed.undo`
     * does it (the step back, and the operators kept for redo forgotten). */
    answer = "no main 3D view FAIL";
    in_main_view(C, [&](const MainView &mv) {
      if (mv.v3d == nullptr) {
        return;
      }
      ED_undo_pop(C);
      WM_operator_stack_clear(CTX_wm_manager(C));
      answer = "undone";
    });
  }
  else {
    answer = header_measure(C);
  }
  answer_request("touch_header.txt", "[header] " + tag + " " + step + ": " + answer);
}

/** Development (`Documents/touch_shelf_request`, "tag|step"; `shelf_check.sh`): the asset shelf
 * in the drawer's slot. Steps: "ws:<name>", "pick:<id>" (an Editors
 * list pick, as a tap: "d:shelf", "d:0"...), "close" (the drawer button), "choice:editor" (the
 * slot's choice back to an editor), "dock:on" / "dock:off", "drag:<dy>" (the divider's resize
 * given a drag, up negative), "set:<pt>" (the slot's height), "tile:<i>", "tab:<i>",
 * "search:<text>" (as a tap on a tile or a tab, text typed in the search field) and "read" (the
 * measures, "FAIL" in the line where one is off). Answers in `run/touch_shelf.txt`. */
static std::string shelf_measure(bContext *C)
{
  wmWindow *win = CTX_wm_manager(C)->windows.first();
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  ScrArea *main = screen ? frame_main_area(screen) : nullptr;
  UIWindow *uiwin = blender_window();
  if (main == nullptr || uiwin == nil || g_layout == nil) {
    return "no main editor";
  }
  const int win_w = WM_window_native_pixel_x(win), win_h = WM_window_native_pixel_y(win);
  const CGFloat s = CGFloat(win_w) / MAX(uiwin.bounds.size.width, 1.0);
  Object *ob = main_active_object(C);
  WorkSpace *ws = WM_window_get_active_workspace(win);
  rcti drawer_rect;
  ScrArea *drawer = frame_drawer_area(screen, &drawer_rect);
  const bool editor_shown = drawer && !frame_area_hidden(drawer) &&
                            BLI_rcti_size_y(&drawer->totrct) > 8;
  const ARegion *blender_shelf = BKE_area_find_region_type(main, RGN_TYPE_ASSET_SHELF);
  SHAssetShelfView *view = [g_layout shelfView];
  char buf[512];
  snprintf(buf, sizeof(buf), "workspace %s, mode %s, polls %s, slot %s, ",
           ws ? ws->id.name + 2 : "-", ob ? mode_icon(int(ob->mode)).c_str() : "-",
           (blender_shelf && !(blender_shelf->flag & RGN_FLAG_POLL_FAILED)) ? "yes" : "no",
           frame_shelf_shown() ? "shelf" :
           editor_shown        ? "editor" :
                                 "empty");
  std::string out = buf;
  if (!frame_shelf_shown() || view == nil) {
    return out + "shelf not shown";
  }
  const CGRect f = view.frame; /* Points, the host view's (the window's). */
  snprintf(buf, sizeof(buf), "shown, height %.1f pt, row %.1f pt; %s", frame_shelf_height_pt(),
           frame_shelf_row_pt(), view.checkState.UTF8String);
  out += buf;
  auto ck = [&](const bool ok, const std::string &what) {
    out += std::string(ok ? "; ok: " : "; FAIL: ") + what;
  };
  const CGFloat w_pt = win_w / s, h_pt = win_h / s;
  snprintf(buf, sizeof(buf), "the shelf %.1f..%.1f of %.1f pt wide", CGRectGetMinX(f),
           CGRectGetMaxX(f), w_pt);
  ck(CGRectGetMinX(f) <= 2.0 && CGRectGetMaxX(f) >= w_pt - 2.0, buf);
  const CGFloat base_pt = CGFloat(frame_drawer_base_pt());
  snprintf(buf, sizeof(buf),
           "flush on the status bar (bottom %.1f pt from the window's bottom, the status bar's top "
           "%.1f pt)",
           h_pt - CGRectGetMaxY(f), base_pt);
  ck(fabs((h_pt - CGRectGetMaxY(f)) - base_pt) <= 2.0, buf);
  ck(blender_shelf == nullptr || !blender_shelf->runtime->visible ||
         (blender_shelf->flag & RGN_FLAG_TOO_SMALL),
     "Blender's own shelf hidden");
  ck(!editor_shown, "the slot's editor off screen meanwhile");
  /* Nothing native over it (but its own divider), nor the dock's editors. */
  rcti pane;
  BLI_rcti_init(&pane, int(CGRectGetMinX(f) * s), int(CGRectGetMaxX(f) * s) - 1,
                win_h - int(CGRectGetMaxY(f) * s), win_h - int(CGRectGetMinY(f) * s) - 1);
  std::string over;
  for (const NamedRect &n : native_rects(win)) {
    if (n.name.find("Asset shelf") == std::string::npos &&
        BLI_rcti_isect(&n.rect, &pane, nullptr))
    {
      over += (over.empty() ? "" : ", ") + n.name;
    }
  }
  for (const int spacetype : {int(SPACE_OUTLINER), int(SPACE_PROPERTIES)}) {
    rcti dock;
    if (frame_dock_part_open(spacetype) && frame_dock_area(spacetype, &dock) &&
        BLI_rcti_isect(&dock, &pane, nullptr))
    {
      over += std::string(over.empty() ? "" : ", ") +
              (spacetype == SPACE_OUTLINER ? "the dock's Outliner" : "the dock's Properties");
    }
  }
  ck(over.empty(), "nothing native over it" + (over.empty() ? std::string() : " (" + over + ")"));
  if (frame_dock_open()) {
    char text[200];
    const bool ok = frame_dock_bottom_check(text, sizeof(text));
    ck(ok, text);
  }
  UIView *divider = g_layout.drawerDivider;
  const bool divider_shown = divider && !divider.hidden;
  snprintf(buf, sizeof(buf), "the divider on its top edge (%.1f pt, edge %.1f pt)",
           divider_shown ? CGRectGetMidY(divider.frame) : -1.0, CGRectGetMinY(f));
  ck(divider_shown && fabs(CGRectGetMidY(divider.frame) - CGRectGetMinY(f)) <= 1.5, buf);
  return out;
}

void touch_layout_private::shelf_request_if_asked(bContext *C)
{
  std::string tag, step;
  if (g_layout == nil || !take_request("touch_shelf_request", &tag, &step)) {
    return;
  }
  std::string answer = "done";
  wmWindow *win = CTX_wm_manager(C)->windows.first();
  if (step.rfind("ws:", 0) == 0) {
    answer = "no such workspace";
    for (WorkSpace &ws : CTX_data_main(C)->workspaces) {
      if (step.substr(3) == ws.id.name + 2 && win) {
        close_blender_popups(C);
        CTX_wm_window_set(C, win);
        workspace_switch(C, win, &ws);
        answer = "switched";
      }
    }
  }
  else if (step.rfind("pick:", 0) == 0) {
    editors_list_pick(C, step.substr(5));
  }
  else if (step == "close") {
    frame_drawer_set(false);
  }
  else if (step == "choice:editor") {
    frame_drawer_shelf_set(false);
  }
  else if (step == "dock:on" || step == "dock:off") {
    frame_dock_set(step == "dock:on");
  }
  else if (step.rfind("drag:", 0) == 0) {
    BOOL ok = NO;
    NSString *probe = [g_layout sk_drawerDragProbe:CGFloat(atof(step.c_str() + 5)) ok:&ok];
    answer = std::string(ok ? "ok: " : "FAIL: ") + probe.UTF8String;
  }
  else if (step.rfind("dragsteps:", 0) == 0) {
    /* A stepped drag on the divider: the answer once it has settled (about 1.5 s). */
    [g_layout sk_drawerDragSteps:CGFloat(atof(step.c_str() + 10))
                            done:^(NSString *summary, BOOL ok) {
                              answer_request("touch_shelf.txt",
                                             "[shelf] " + tag + " " + step + ": " +
                                                 (ok ? "ok: " : "FAIL: ") + summary.UTF8String);
                            }];
    return;
  }
  else if (step.rfind("set:", 0) == 0) {
    frame_drawer_height_set(float(atof(step.c_str() + 4)));
  }
  else if (step.rfind("tile:", 0) == 0 || step.rfind("tab:", 0) == 0 ||
           step.rfind("search:", 0) == 0)
  {
    SHAssetShelfView *view = [g_layout shelfView];
    if (view == nil) {
      answer = "shelf not shown";
    }
    else if (step[1] == 'i') {
      answer = [view checkTapTile:atoi(step.c_str() + 5)] ? "tapped" : "no such tile";
    }
    else if (step[1] == 'a') {
      answer = [view checkTapTab:atoi(step.c_str() + 4)] ? "tapped" : "no such tab";
    }
    else {
      [view checkSearch:[NSString stringWithUTF8String:step.c_str() + 7]];
    }
  }
  else {
    answer = shelf_measure(C);
  }
  answer_request("touch_shelf.txt", "[shelf] " + tag + " " + step + ": " + answer);
}

void touch_layout_private::mode_measure_if_asked()
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 0.5) {
    return;
  }
  last = now;
  NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
      firstObject];
  NSString *request = [docs stringByAppendingPathComponent:@"touch_mode_measure_request"];
  if (![NSFileManager.defaultManager fileExistsAtPath:request]) {
    return;
  }
  NSString *text = [[NSString stringWithContentsOfFile:request
                                              encoding:NSUTF8StringEncoding
                                                 error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  [NSFileManager.defaultManager removeItemAtPath:request error:nil];
  const std::string state = text.length ? text.UTF8String : "mode";
  if (state == "reset") {
    enqueue_edit(nullptr, [](bContext *) {
      frame_dock_set(false);
      frame_drawer_set(false);
      if (FILE *out = fopen((documents_dir() + "/run/touch_mode_measure.txt").c_str(), "a")) {
        mode_measure_finish(out, "reset");
      }
    });
    return;
  }
  enqueue_edit(nullptr, [](bContext *C) {
    close_blender_popups(C);
    frame_dock_set(true);
    frame_drawer_set(true);
  });
  /* One more redraw of the view once Blender's regions have their sizes (the navigation gizmo
   * takes its place from the visible rectangle when the view draws, as on any orbit). */
  for (const double at : {1.2, 2.0, 2.8}) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(at * NSEC_PER_SEC)),
                   dispatch_get_main_queue(),
                   ^{
                     enqueue_edit(nullptr, [](bContext *C) {
                       const MainView mv = main_view(C);
                       if (mv.region) {
                         mv.region->runtime->visible_rect = rcti{};
                         ED_region_tag_redraw(mv.region);
                       }
                     });
                   });
  }
  /* Laid out, drawn and the chrome published: then measured. */
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(3.6 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{
                   enqueue_edit(nullptr, [state](bContext *C) { mode_measure(C, state); });
                 });
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Anchor check (development: `Documents/touch_anchor_check_request`)
 *
 * Every native control that opens one of Blender's own popups, as far as it shows in the mode:
 * after a touch in the far corner of the screen the control is tapped; the popup must open on
 * screen beside the control (not at the corner), the control must still show, a tap inside the
 * popup must leave it open and a tap outside must close it. Lines go to
 * `run/touch_anchor_check.txt`, ending in "[anchor] done <tag>".
 * \{ */

static void anchor_after(const double seconds, std::function<void(bContext *)> fn)
{
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(seconds * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{
                   enqueue_edit(nullptr, fn);
                 });
}

static void anchor_check_step(FILE *out, const std::string &tag, const size_t i)
{
  /* (-=S=- 12-05: Snapping's, Proportional Editing's, Gizmos', Overlays' and Shading's
   * popovers open on their buttons' holds, which this check's tap doesn't make: not here.) */
  static const char *names[] = {"Transform Orientation", "Selectability & Visibility",
                                "Mode Overlays",
                                "Mesh Options", "Color Attributes", "Vertex Groups",
                                "Sculpt Snapping", "Auto-Masking", "Texture Slots", "Texture Masking",
                                "Stroke Placement", "Drawing Plane", "Layers", "Guides",
                                "Brushes"}; /* (No Search button since 12-06.) */
  if (i >= ARRAY_SIZE(names)) {
    enqueue_edit(nullptr, [out, tag](bContext *C) {
      popups_close_blender(C);
      fprintf(out, "[anchor] done %s\n", tag.c_str());
      fclose(out);
    });
    return;
  }
  const std::string name = names[i];
  UIControl *control = [g_layout sk_controlNamed:ns(name)];
  if (control == nil) {
    fprintf(out, "[info] %s: \"%s\" doesn't show in this mode\n", tag.c_str(), name.c_str());
    anchor_check_step(out, tag, i + 1);
    return;
  }
  /* The far corner touched first (where the popup used to open), then the control. */
  enqueue_edit(nullptr, [](bContext *C) {
    popups_close_blender(C);
    wmWindow *win = CTX_wm_manager(C)->windows.first();
    win->runtime->eventstate->xy[0] = WM_window_native_pixel_x(win) - 12;
    win->runtime->eventstate->xy[1] = 90;
  });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.5 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{
                   [control sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
                 });
  anchor_after(1.6, [out, tag, name, control, i](bContext *C) {
    wmWindow *win = CTX_wm_manager(C)->windows.first();
    UIWindow *uiwin = blender_window();
    const int w = WM_window_native_pixel_x(win), h = WM_window_native_pixel_y(win);
    const double s = double(w) / MAX(double(uiwin.bounds.size.width), 1.0);
    const CGRect frame = [control convertRect:control.bounds toView:native_container()];
    rcti cr;
    BLI_rcti_init(&cr, int(CGRectGetMinX(frame) * s), int(CGRectGetMaxX(frame) * s),
                  h - int(CGRectGetMaxY(frame) * s), h - int(CGRectGetMinY(frame) * s));
    rcti rects[4];
    bool other = false;
    const int n = popups_blender_rects(rects, 4, &other);
    const char *what = name.c_str();
    /* SHARiT's own popover (the kit's: the top row's popovers made native): beside the control,
     * on screen, the control still showing; then closed (no Blender popup to tap in). */
    if (UIView *content = n < 1 ? SKPopover.currentContent : nil) {
      UIView *root = native_container();
      const CGRect pf = [content convertRect:content.bounds toView:root];
      const CGRect cf = [control convertRect:control.bounds toView:root];
      const bool on_screen = CGRectContainsRect(CGRectInset(root.bounds, -1.0, -1.0), pf);
      const bool adjoins = CGRectIntersectsRect(CGRectInset(cf, -64.0, -64.0), pf);
      const CGRect ov = CGRectIntersection(cf, pf);
      const bool covers = !CGRectIsNull(ov) &&
                          ov.size.width * ov.size.height > cf.size.width * cf.size.height / 3.0;
      fprintf(out,
              "%s %s: \"%s\": its native popover opens beside it and on screen (control "
              "%.0f..%.0f x %.0f..%.0f pt, popover %.0f..%.0f x %.0f..%.0f pt%s%s%s)\n",
              on_screen && adjoins && !covers ? "[ok]  " : "[FAIL]", tag.c_str(), what,
              CGRectGetMinX(cf), CGRectGetMaxX(cf), CGRectGetMinY(cf), CGRectGetMaxY(cf),
              CGRectGetMinX(pf), CGRectGetMaxX(pf), CGRectGetMinY(pf), CGRectGetMaxY(pf),
              on_screen ? "" : ", off screen", adjoins ? "" : ", away from the control",
              covers ? ", over the control" : "");
      fprintf(out, "%s %s: \"%s\": the control still shows beside its popover\n",
              control.alpha > 0.5 && !control.hidden ? "[ok]  " : "[FAIL]", tag.c_str(), what);
      if (name == "Search") {
        /* Blender's search as a native list (11-23): it is there to be typed in, so Blender's
         * own text entry is open under it (its hidden field has the keyboard). */
        double kb[6] = {0.0};
        GHOST_iosKeyboardBarState(kb);
        fprintf(out, "%s %s: \"%s\": opens in text entry (%s; %s)\n",
                kb[4] > 0.5 && search_list_showing() ? "[ok]  " : "[FAIL]", tag.c_str(), what,
                kb[4] > 0.5 ? "typing" : "not typing",
                search_list_showing() ? "the native search list" : "NOT the search list");
      }
      [SKPopover dismissCurrentAnimated:NO];
      anchor_check_step(out, tag, i + 1);
      return;
    }
    if (n < 1) {
      fprintf(out, "[FAIL] %s: \"%s\": no popup opened\n", tag.c_str(), what);
      anchor_check_step(out, tag, i + 1);
      return;
    }
    const rcti pr = rects[0];
    const bool on_screen = pr.xmin >= 0 && pr.ymin >= 0 && pr.xmax <= w && pr.ymax <= h;
    rcti near = cr;
    BLI_rcti_pad(&near, int(64.0 * s), int(64.0 * s));
    const bool adjoins = BLI_rcti_isect(&near, &pr, nullptr);
    rcti overlap;
    const bool covers = BLI_rcti_isect(&cr, &pr, &overlap) &&
                        BLI_rcti_size_x(&overlap) * BLI_rcti_size_y(&overlap) >
                            BLI_rcti_size_x(&cr) * BLI_rcti_size_y(&cr) / 3;
    fprintf(out, "%s %s: \"%s\": its popup opens beside it and on screen (control %d..%d x "
                 "%d..%d, popup %d..%d x %d..%d%s%s%s)\n",
            on_screen && adjoins && !covers ? "[ok]  " : "[FAIL]", tag.c_str(), what, cr.xmin,
            cr.xmax, cr.ymin, cr.ymax, pr.xmin, pr.xmax, pr.ymin, pr.ymax,
            on_screen ? "" : ", off screen", adjoins ? "" : ", away from the control",
            covers ? ", over the control" : "");
    fprintf(out, "%s %s: \"%s\": the control still shows beside its popup\n",
            control.alpha > 0.5 && !control.hidden ? "[ok]  " : "[FAIL]", tag.c_str(), what);
    if (name == "Brushes" || name == "Search") {
      /* The brush popup opens with nothing being typed (no text bar over its grid); the search
       * popup, which is there to be typed in, opens in text entry. */
      const bool entry = popups_text_entry(C, false, nullptr) != 0;
      const bool want = name == "Search";
      fprintf(out, "%s %s: \"%s\": opens %s text entry (%s)\n", entry == want ? "[ok]  " : "[FAIL]",
              tag.c_str(), what, want ? "in" : "without", entry ? "typing" : "not typing");
      int reason = 0, asked = 0;
      popups_skip_report(&reason, &asked);
      fprintf(out, "[info] %s: \"%s\": skip test asked %d times, last answer from its return %d, "
                   "hardware keyboard %s\n",
              tag.c_str(), what, asked, reason,
              SKMenuBuilder.hardwareKeyboardAttached ? "attached" : "none");
    }
    if (name == "Mesh Options" || name == "Overlays" || name == "Brushes") {
      NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask,
                                                            YES) firstObject];
      NSString *file = [[ns(name) lowercaseString] stringByReplacingOccurrencesOfString:@" "
                                                                             withString:@"_"];
      write_screenshot([docs stringByAppendingPathComponent:
                                 [NSString stringWithFormat:@"run/anchor_%@.png", file]]);
    }
    /* A tap inside the popup, on its edge padding (no control there). */
    const int inside[2] = {pr.xmin + 5, pr.ymax - 5};
    const bool stays = name != "Search"; /* (Blender's search closes on any click off an item.) */
    if (name == "Brushes") {
      /* A tap on its search field starts text entry; a picture of where the text bar sits; then
       * the entry is ended for the taps that follow. */
      rcti field;
      popups_text_entry(C, false, &field);
      if (!BLI_rcti_is_empty(&field)) {
        const int at[2] = {BLI_rcti_cent_x(&field), BLI_rcti_cent_y(&field)};
        anchor_tap(win, at);
      }
      anchor_after(1.2, [out, tag, name, i, pr](bContext *C2) {
        wmWindow *win2 = CTX_wm_manager(C2)->windows.first();
        const bool entry = popups_text_entry(C2, false, nullptr) != 0;
        fprintf(out, "%s %s: \"%s\": a tap on its search field starts text entry\n",
                entry ? "[ok]  " : "[FAIL]", tag.c_str(), name.c_str());
        NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                                                              NSUserDomainMask, YES) firstObject];
        /* Typed as the keyboard types; the bar on the keyboard isn't there for this field (it
         * stays in view above the keys), so nothing lies across the grid. */
        GHOST_iosKeyboardDev("cl");
        anchor_after(0.7, [out, tag, name, pr, docs](bContext *C3) {
          wmWindow *win3 = CTX_wm_manager(C3)->windows.first();
          double kb[6] = {0.0};
          GHOST_iosKeyboardBarState(kb);
          if (kb[4] > 0.5) {
            const bool fine = kb[0] < 0.5 || kb[2] <= 0.0 || kb[3] < 0.5 || kb[1] + 8.0 >= kb[2];
            fprintf(out,
                    "%s %s: \"%s\": typing in its search field, the keyboard's bar is %s (field's "
                    "lower edge %.0f, keys' top %.0f, docked %d)\n",
                    fine ? "[ok]  " : "[FAIL]", tag.c_str(), name.c_str(), kb[0] > 0.5 ? "on" : "off",
                    kb[1], kb[2], int(kb[3]));
          }
          else {
            fprintf(out, "[info] %s: \"%s\": no on-screen keyboard entry to check the bar with\n",
                    tag.c_str(), name.c_str());
          }
          write_screenshot([docs stringByAppendingPathComponent:@"run/anchor_brushes_search.png"]);
          popups_text_entry(C3, true, nullptr);
          const int inside2[2] = {pr.xmin + 5, pr.ymax - 5};
          anchor_tap(win3, inside2);
        });
      });
    }
    else if (stays) {
      anchor_tap(win, inside);
    }
    anchor_after(name == "Brushes" ? 3.0 : 0.7, [out, tag, name, i](bContext *C2) {
      wmWindow *win2 = CTX_wm_manager(C2)->windows.first();
      rcti r2[4];
      bool o2 = false;
      const int still = popups_blender_rects(r2, 4, &o2);
      if (name != "Search") {
        fprintf(out, "%s %s: \"%s\": a tap inside leaves it open\n", still ? "[ok]  " : "[FAIL]",
                tag.c_str(), name.c_str());
      }
      /* A tap outside it: the middle of the view's left half, or right half when it is there. */
      const int w2 = WM_window_native_pixel_x(win2), h2 = WM_window_native_pixel_y(win2);
      int outside[2] = {w2 / 3, h2 / 2};
      if (still && BLI_rcti_isect_pt_v(&r2[0], outside)) {
        outside[0] = (w2 * 2) / 3;
      }
      anchor_tap(win2, outside);
      anchor_after(0.7, [out, tag, name, i](bContext *) {
        rcti r3[4];
        bool o3 = false;
        const int left = popups_blender_rects(r3, 4, &o3);
        fprintf(out, "%s %s: \"%s\": a tap outside closes it\n", left ? "[FAIL]" : "[ok]  ",
                tag.c_str(), name.c_str());
        anchor_check_step(out, tag, i + 1);
      });
    });
  });
}

void touch_layout_private::anchor_check_if_asked()
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 0.5 || g_layout == nil) {
    return;
  }
  last = now;
  NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
      firstObject];
  NSString *request = [docs stringByAppendingPathComponent:@"touch_anchor_check_request"];
  if (![NSFileManager.defaultManager fileExistsAtPath:request]) {
    return;
  }
  NSString *text = [[NSString stringWithContentsOfFile:request
                                              encoding:NSUTF8StringEncoding
                                                 error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  [NSFileManager.defaultManager removeItemAtPath:request error:nil];
  FILE *out = fopen((documents_dir() + "/run/touch_anchor_check.txt").c_str(), "a");
  if (out == nullptr) {
    return;
  }
  anchor_check_step(out, text.length ? text.UTF8String : "anchor", 0);
}

/** \} */

}  // namespace blender::ed::sharit
