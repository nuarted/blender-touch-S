/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- beta 1.04 on Android: the brush pie (the iPad's `GHOST_NativeUIIOS.mm` Sculpt Pie, its
 * palettes in `SharitBrushPie.java`), Sculpt Mode's, Edit Mesh's and Grease Pencil Draw Mode's.
 * Blender only activates what is picked and reports the pie's context and current entry, as
 * `wm_ios_native_ui.cc` does for the iPad.
 *
 * Blender -> Java: `brushpie\t<context>\t<current>\t<select mode>` (context sculpt, edit_mesh,
 * gpencil_draw or empty; current `tool:<idname>` or `brush:<relative>`).
 * Java -> Blender: `brushpie\tbrush\t<relative>`, `brushpie\ttool\t<idname>`,
 * `brushpie\top\t<idname>\t<key=value,...>`, `brushpie\tprevious`, `brushpie\tselect\t<VERT|EDGE|FACE>`.
 */

#include <sstream>
#include <string>

#include "DNA_object_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_windowmanager_types.h"
#include "DNA_workspace_types.h"

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_paint.hh"
#include "BKE_screen.hh"

#include "RNA_access.hh"

#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_sculpt.hh"

#include "WM_api.hh"
#include "WM_toolsystem.hh"
#include "WM_types.hh"

#include "DNA_asset_types.h"

extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit::android {

static const char *pie_context(const Object *ob)
{
  if (ob == nullptr) {
    return "";
  }
  if (ob->mode == OB_MODE_SCULPT) {
    return "sculpt";
  }
  if (ob->type == OB_MESH && (ob->mode & OB_MODE_EDIT)) {
    return "edit_mesh";
  }
  if (ob->type == OB_GREASE_PENCIL && ob->mode == OB_MODE_PAINT_GREASE_PENCIL) {
    return "gpencil_draw";
  }
  return "";
}

/** Runs `fn` with the main 3D View's window region as the context's (as a tap there would). */
template<typename Fn> static void in_view3d(bContext *C, Fn fn)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  wmWindow *win = wm ? wm->windows.first() : nullptr;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  ScrArea *area = screen ? frame_main_area(screen) : nullptr;
  ARegion *region = area ? BKE_area_find_region_type(area, RGN_TYPE_WINDOW) : nullptr;
  wmWindow *old_win = CTX_wm_window(C);
  ScrArea *old_area = CTX_wm_area(C);
  ARegion *old_region = CTX_wm_region(C);
  if (win) {
    CTX_wm_window_set(C, win);
  }
  if (area && area->spacetype == SPACE_VIEW3D) {
    CTX_wm_area_set(C, area);
    CTX_wm_region_set(C, region);
  }
  fn();
  CTX_wm_window_set(C, old_win);
  CTX_wm_area_set(C, old_area);
  CTX_wm_region_set(C, old_region);
}

static std::string current_entry(bContext *C, Object *ob)
{
  std::string out;
  in_view3d(C, [&]() {
    const bToolRef *tref = WM_toolsystem_ref_from_context(C);
    const StringRefNull tool = tref ? StringRefNull(tref->idname) : StringRefNull("");
    if (!tool.is_empty() && tool != "builtin.brush" && !tool.startswith("builtin_brush.")) {
      out = "tool:" + std::string(tool);
      return;
    }
    Scene *scene = CTX_data_scene(C);
    ViewLayer *view_layer = CTX_data_view_layer(C);
    Paint *paint = (scene && view_layer && G_MAIN) ?
                       BKE_paint_get_active(*G_MAIN, scene, view_layer) :
                       nullptr;
    const AssetWeakReference *ref = paint ? paint->brush_asset_reference : nullptr;
    if (ref && ref->relative_asset_identifier) {
      out = std::string("brush:") + ref->relative_asset_identifier;
    }
  });
  (void)ob;
  return out;
}

void brushpie_tick(bContext *C)
{
  static std::string told;
  std::string now;
  /* (Read in the main window's 3D View: the tick's own context has no window.) */
  in_view3d(C, [&]() {
    Object *ob = CTX_data_active_object(C);
    const char *context = pie_context(ob);
    now = std::string("brushpie\t") + context;
    if (context[0]) {
      now += "\t" + current_entry(C, ob);
      const ToolSettings *ts = CTX_data_tool_settings(C);
      const short mode = ts ? ts->selectmode : SCE_SELECT_VERTEX;
      now += std::string("\t") + ((mode & SCE_SELECT_VERTEX) ? "VERT" :
                                   (mode & SCE_SELECT_EDGE)   ? "EDGE" :
                                                                "FACE");
    }
  });
  if (now != told) {
    told = now;
    GHOST_android_sharit_ui(now.c_str());
  }
}

static void set_props(bContext *C, PointerRNA &p, const std::string &props)
{
  std::istringstream in(props);
  std::string pair;
  while (std::getline(in, pair, ',')) {
    const size_t eq = pair.find('=');
    if (eq == std::string::npos) {
      continue;
    }
    const std::string key = pair.substr(0, eq), value = pair.substr(eq + 1);
    PropertyRNA *prop = RNA_struct_find_property(&p, key.c_str());
    if (prop == nullptr) {
      continue;
    }
    switch (RNA_property_type(prop)) {
      case PROP_ENUM:
        RNA_enum_set_identifier(C, &p, key.c_str(), value.c_str());
        break;
      case PROP_BOOLEAN:
        RNA_property_boolean_set(&p, prop, value == "1" || value == "true");
        break;
      case PROP_INT:
        RNA_property_int_set(&p, prop, std::atoi(value.c_str()));
        break;
      case PROP_FLOAT:
        RNA_property_float_set(&p, prop, float(std::atof(value.c_str())));
        break;
      case PROP_STRING:
        RNA_property_string_set(&p, prop, value.c_str());
        break;
      default:
        break;
    }
  }
}

bool brushpie_command(bContext *C, const std::string &command)
{
  if (command.rfind("brushpie\t", 0) != 0) {
    return false;
  }
  std::vector<std::string> f;
  {
    std::istringstream in(command);
    std::string part;
    while (std::getline(in, part, '\t')) {
      f.push_back(part);
    }
  }
  if (f.size() < 2) {
    return true;
  }
  const std::string &verb = f[1];
  const std::string arg = f.size() > 2 ? f[2] : "";
  in_view3d(C, [&]() {
    Object *ob = CTX_data_active_object(C);
    if (verb == "brush" && !arg.empty()) {
      sharit_sculpt::brush_asset_activate(C, "ESSENTIALS", "", arg.c_str());
    }
    else if (verb == "tool" && !arg.empty()) {
      sharit_sculpt::tool_set(C, ob, arg.c_str());
    }
    else if (verb == "previous") {
      sharit_sculpt::tool_previous(C, ob);
    }
    else if (verb == "select" && !arg.empty()) {
      if (ob && ob->type == OB_MESH && (ob->mode & OB_MODE_EDIT)) {
        wmOperatorType *ot = WM_operatortype_find("MESH_OT_select_mode", true);
        if (ot) {
          PointerRNA p = WM_operator_properties_create_ptr(ot);
          RNA_enum_set_identifier(C, &p, "type", arg.c_str());
          RNA_boolean_set(&p, "use_extend", false);
          RNA_boolean_set(&p, "use_expand", false);
          WM_operator_name_call_ptr(C, ot, wm::OpCallContext::ExecRegionWin, &p, nullptr);
          WM_operator_properties_free(&p);
        }
      }
    }
    else if (verb == "op" && !arg.empty()) {
      char bl_idname[OP_MAX_TYPENAME];
      WM_operator_bl_idname(bl_idname, arg.c_str());
      wmOperatorType *ot = WM_operatortype_find(bl_idname, true);
      if (ot) {
        PointerRNA p = WM_operator_properties_create_ptr(ot);
        set_props(C, p, f.size() > 3 ? f[3] : "");
        WM_operator_name_call_ptr(C, ot, wm::OpCallContext::InvokeDefault, &p, nullptr);
        WM_operator_properties_free(&p);
      }
    }
  });
  WM_main_add_notifier(NC_SCENE | ND_TOOLSETTINGS, nullptr);
  return true;
}

}  // namespace blender::ed::sharit::android
