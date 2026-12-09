/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Self-test of the native panels (development only, bench-only: not part of the product's code).
 * Serves `Documents/sharit_panels_selftest_request`, report
 * `Documents/run/sharit_panels_selftest.txt`, ending in "[selftest] done", and the rows written
 * for the parity check, `Documents/run/sharit_panels_rows.txt`. The panels' tick
 * (`sharit_panels.mm`) calls #selftest_poll here; what the two files share is in
 * `sharit_panels_private.hh`.
 *
 * (Not `sharit_panel_check.mm`: that one is the self-test of Preferences as a panel.)
 *
 * Compiled with ARC.
 */

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#include <atomic>
#include <dlfcn.h>
#include <mach/mach.h>
#include <pthread.h>

#include <chrono>
#include <cmath>
#include <functional>
#include <map>
#include <set>
#include <string>
#include <sys/stat.h>
#include <vector>

#include "BLT_translation.hh"

#include "DNA_ID.h"
#include "DNA_brush_types.h"
#include "DNA_collection_types.h"
#include "DNA_colorband_types.h"
#include "DNA_constraint_types.h"
#include "DNA_light_types.h"
#include "DNA_material_types.h"
#include "DNA_world_types.h"
#include "DNA_mesh_types.h"
#include "DNA_modifier_types.h"
#include "DNA_node_tree_interface_types.h"
#include "DNA_node_types.h"
#include "DNA_object_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_sequence_types.h"
#include "SEQ_select.hh"
#include "DNA_space_types.h"
#include "DNA_texture_types.h"
#include "DNA_workspace_types.h"
#include "DNA_windowmanager_types.h"

#include "BLI_compiler_attrs.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_utildefines.hh"

#include "MEM_guardedalloc.h"

#include "BPY_extern_run.hh"

#include "BKE_callbacks.hh"
#include "BKE_collection.hh"
#include "BKE_compute_contexts.hh"
#include "BKE_context.hh"
#include "BKE_volume.hh"

#include "BLI_rect.hh"
#include "BKE_appdir.hh"
#include "BKE_brush.hh"
#include "BKE_colorband.hh"
#include "BKE_layer.hh"
#include "BKE_paint.hh"
#include "BKE_lib_id.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_mesh.hh"
#include "BKE_modifier.hh"
#include "BKE_node.hh"
#include "BKE_node_runtime.hh"
#include "BKE_icons.hh"
#include "BKE_idprop.hh"
#include "BKE_screen.hh"
#include "BKE_studiolight.h"
#include "BKE_undo_system.hh"
#include "BKE_wm_runtime.hh"

#include "ED_buttons.hh"
#include "ED_screen.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_panels.hh"
#include "ED_undo.hh"
#include "ED_view3d.hh"

#include "IMB_imbuf.hh"
#include "IMB_imbuf_types.hh"

#include "MOD_nodes.hh"
#include "NOD_eval_log.hh"
#include "NOD_node_declaration.hh"
#include "NOD_shader.h"
#include "NOD_geometry_nodes_execute.hh"
#include "NOD_geometry_nodes_srna.hh"
#include "NOD_socket_usage_inference.hh"
#include "NOD_socket_usage_inference_fwd.hh"
#include "SEQ_effects.hh"

#include "IMB_colormanagement.hh"

#include "RNA_access.hh"
#include "RNA_enum_types.hh"
#include "RNA_path.hh"
#include "RNA_prototypes.hh"

#include "UI_interface.hh"
#include "UI_interface_icons.hh"

#include "regions/interface_regions_intern.hh"

#include "WM_api.hh"
#include "WM_toolsystem.hh"
#include "WM_message.hh"
#include "WM_sharit.hh"
#include "WM_types.hh"

#import "SKGlass.h"
#import "SKButton.h"
#import "SKColorPicker.h"
#import "SKColorRamp.h"
#import "SKColorViews.h"
#import "SKHaptics.h"
#import "SKImageViews.h"
#import "SKItems.h"
#import "SKLabel.h"
#import "SKListView.h"
#import "SKMenus.h"
#import "SKMisc.h"
#import "SKNormalSphere.h"
#import "SKModifiers.h"
#import "SKNumberField.h"
#import "SKNumberPad.h"
#import "SKPanel.h"
#import "SKPopover.h"
#import "SKPullDown.h"
#import "SKSearchList.h"
#import "SKCurveView.h"
#import "SKSegmented.h"
#import "SKSwitch.h"
#import "SKTextField.h"
#import "SKTheme.h"

/* (Blender's texture users of a Properties editor: read for the native user menu.) */
#include "../space_buttons/buttons_intern.hh"

#include "sharit_curve_bind.hh"
#include "sharit_door.hh"
#include "sharit_field_trace.hh"
#include "sharit_panel_bind.hh"
#include "sharit_panel_desc.hh"
#include "sharit_internal.hh"
#include "sharit_panels_private.hh"

#if !__has_feature(objc_arc)
#  error "sharit_panels_check.mm must be compiled with -fobjc-arc"
#endif

extern "C" void GHOST_iosHaptic(int kind);
extern "C" void GHOST_iosHapticSetPoint(void *view, double x, double y);
extern "C" void GHOST_iosPerfWake();

using namespace blender;
using namespace blender::ed::sharit;
using namespace blender::ed::sharit::panels_private;

/* -------------------------------------------------------------------- */
/** \name Self-test (development: `Documents/sharit_panels_selftest_request`)
 * \{ */

static void selftest_run(bContext *C);

void blender::ed::sharit::panels_private::selftest_poll(bContext *C)
{
  static double last_check = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last_check < 1.0) {
    return;
  }
  last_check = now;
  const std::string request = documents_dir() + "/sharit_panels_selftest_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  /* Give the Properties editor a few frames to show the native panel first. */
  static int waited = 0;
  trace("panels self-test request: %d host(s), waited %d", int(hosts().size()), waited);
  if (hosts().empty() && waited++ < 8) {
    return;
  }
  waited = 0;
  unlink(request.c_str());
  selftest_run(C);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Self-test Body
 *
 * Runs the native panel's own code paths with a real context and checks Blender's data after
 * each: the parity of rows against the description, a number edit with undo, Ctrl snapping and
 * Shift precision math, keyframe states and colors, a driver, the context-menu operators
 * through the active-property hook, a condition switching rows, pinch scale, and timings.
 * \{ */

static FILE *g_selftest_out = nullptr;
static int g_selftest_fail = 0;

static void st_log(const char *fmt, ...) ATTR_PRINTF_FORMAT(1, 2);
static void st_log(const char *fmt, ...)
{
  va_list args;
  va_start(args, fmt);
  if (g_selftest_out) {
    vfprintf(g_selftest_out, fmt, args);
    fputc('\n', g_selftest_out);
    fflush(g_selftest_out);
  }
  va_end(args);
}

static void st_check(bool ok, const char *what)
{
  st_log("%s %s", ok ? "[ok]  " : "[FAIL]", what);
  if (!ok) {
    g_selftest_fail++;
  }
}
/** A row by its label (generated rows: node inputs and custom properties). */
static LiveRow *st_find_label(SHPanelHost *host, const char *label)
{
  for (LiveRow &live : [host rows]) {
    if (live.binding.valid() && live.desc && live.desc->text == label) {
      return &live;
    }
  }
  return nullptr;
}

static void st_drain(bContext *C);

/** Sets a number row's first field as a touch would, then runs the queued edit. */
static void st_set_field(bContext *C, LiveRow *row, const double value)
{
  SKNumberField *field = (SKNumberField *)row->controls[0];
  field.value = value * row->factor;
  [field sendActionsForControlEvents:UIControlEventValueChanged];
  [field sendActionsForControlEvents:UIControlEventEditingDidEnd];
  st_drain(C);
}

static LiveRow *st_find(SHPanelHost *host, const char *identifier)
{
  for (LiveRow &live : [host rows]) {
    if (live.binding.valid() && live.info.identifier == identifier &&
        live.key.find("/auto/") == std::string::npos)
    {
      return &live;
    }
  }
  return nullptr;
}

static void st_drain(bContext *C)
{
  door::drain(C);
}

static void st_eyedropper_then_finish(bContext *C, SHPanelHost *host);
static void st_finish();

static void selftest_run(bContext *C)
{
  trace("panels self-test: begin");
  const std::string path = documents_dir() + "/run/sharit_panels_selftest.txt";
  g_selftest_out = fopen(path.c_str(), "w");
  g_selftest_fail = 0;
  st_log("[selftest] SHARiT panels (Object tab), decision 15 prototype");

  if (hosts().empty()) {
    st_check(false, "a native panel is showing (Properties editor on the Object tab)");
    st_log("[selftest] FAIL (%d)", g_selftest_fail);
    st_log("[selftest] done");
    fclose(g_selftest_out);
    g_selftest_out = nullptr;
    return;
  }
  SHPanelHost *host = hosts().begin()->second;
  std::optional<door::Scope> in_host;
  in_host.emplace(C, [host sk_where]);
  /* An undo step holding the test's scene, so the undo checks below never step back past it. */
  ED_undo_push(C, "SHARiT panel check start");

  /* 1. Parity: every visible description row resolved has a live native control. */
  {
    int rows = 0, controls = 0, sections = 0;
    for (LiveRow &live : [host rows]) {
      rows++;
      controls += int(live.controls.count);
    }
    sections = int(host.stack.sections.count);
    st_log("[info] sections %d, bound rows %d, controls %d, builds %d, refreshes %d", sections,
           rows, controls, host.buildCount, host.refreshCount);
    st_check(sections >= 9, "the Object tab's sections are built (Transform … Custom Properties)");
    st_check(st_find(host, "location") && st_find(host, "rotation_euler") &&
                 st_find(host, "scale") && st_find(host, "rotation_mode"),
             "Transform rows: Location, Rotation (Euler), Mode, Scale");
    st_check(st_find(host, "location") && st_find(host, "location")->controls.count == 3,
             "Location is one stack of three fields");
  }

  /* 2. Number edit through the field's own path, then undo. */
  LiveRow *loc = st_find(host, "location");
  if (loc) {
    SKNumberField *x = (SKNumberField *)loc->controls[0];
    const double before = get_number(loc->binding, 0);
    x.value = before + 1.25;
    [x sendActionsForControlEvents:UIControlEventValueChanged];
    [x sendActionsForControlEvents:UIControlEventEditingDidEnd];
    st_drain(C);
    const double after = get_number(loc->binding, 0);
    st_check(std::fabs(after - (before + 1.25)) < 1e-5, "Location X set through the native field");
    ED_undo_pop(C);
    st_check(std::fabs(get_number(loc->binding, 0) - before) < 1e-5,
             "undo restores Location X (one step per edit)");
    ED_undo_redo(C);
    st_check(std::fabs(get_number(loc->binding, 0) - (before + 1.25)) < 1e-5, "redo");
  }

  /* 3. Typed text with units and an expression, parsed as Blender does. */
  if (loc) {
    SKNumberField *y = (SKNumberField *)loc->controls[1];
    [y beginTypedEdit]; /* Opens SHARiT's number pad, as a tap does. */
    const BOOL ok = [y commitTypedText:@"2*3 cm"];
    [SKPopover dismissCurrentAnimated:NO];
    st_drain(C);
    const double got = get_number(loc->binding, 1);
    st_check(ok && std::fabs(got - 0.06) < 1e-5,
             "typed \"2*3 cm\" gives 0.06 m (units and expression)");
    if (!(ok && std::fabs(got - 0.06) < 1e-5)) {
      double direct = 0.0;
      const bool parsed = parse_number(C, loc->info, "2*3 cm", &direct);
      Scene *scene = CTX_data_scene(C);
      st_log("[info]   commit %s, Location Y %g; parse_number %s %g; scene units %d, scale %g",
             ok ? "accepted" : "rejected",
             got,
             parsed ? "ok" : "failed",
             direct,
             scene ? int(scene->unit.system) : -1,
             scene ? double(scene->unit.scale_length) : 0.0);
    }
  }

  /* 4. Keyframe states: insert from the decorator, check the field turns keyed. */
  if (loc) {
    [host sk_decoratorTapped:size_t(loc - [host rows].data()) component:0];
    st_drain(C);
    const uint32_t bits = prop_state(C, loc->binding, 0);
    st_check((bits & 2) != 0, "decorator inserts a keyframe on Location X (keyed)");
    [host refreshWithContext:C];
    SKNumberField *x = (SKNumberField *)loc->controls[0];
    st_check((x.propertyState & SKPropertyStateKeyed) != 0, "the field shows the keyed color");
    /* Change the value: Blender marks it changed since the key. */
    set_number(C, loc->binding, 0, get_number(loc->binding, 0) + 0.5);
    st_check((prop_state(C, loc->binding, 0) & 16) != 0, "changed-since-key state (orange)");
    /* Delete through the context-menu path (Blender's operator via the hook). */
    [host sk_queueOperator:"ANIM_OT_keyframe_clear_button"
                       row:size_t(loc - [host rows].data())
                 component:0
                       all:1];
    st_drain(C);
    st_check((prop_state(C, loc->binding, 0) & 3) == 0,
             "Clear Keyframes (Blender's operator through the active-property hook)");
  }

  /* 5. A driver on Scale X, then remove it. */
  if (LiveRow *scale = st_find(host, "scale")) {
    [host sk_queueOperator:"ANIM_OT_driver_button_add"
                       row:size_t(scale - [host rows].data())
                 component:0
                       all:-1];
    st_drain(C);
    st_check((prop_state(C, scale->binding, 0) & 4) != 0, "Add Driver on Scale X (driven)");
    [host sk_queueOperator:"ANIM_OT_driver_button_remove"
                       row:size_t(scale - [host rows].data())
                 component:0
                       all:1];
    st_drain(C);
    st_check((prop_state(C, scale->binding, 0) & 4) == 0, "Delete Driver");

    /* Reset to default through the hook. */
    set_number(C, scale->binding, 1, 3.0);
    [host sk_queueOperator:"UI_OT_reset_default_button"
                       row:size_t(scale - [host rows].data())
                 component:1
                       all:1];
    st_drain(C);
    st_check(std::fabs(get_number(scale->binding, 1) - 1.0) < 1e-6, "Reset to Default (Scale)");
  }

  /* 6. Copy Data Path through the hook. */
  if (loc) {
    [host sk_queueOperator:"UI_OT_copy_data_path_button"
                       row:size_t(loc - [host rows].data())
                 component:0
                       all:0];
    st_drain(C);
    int len = 0;
    char *clip = WM_clipboard_text_get(false, true, &len);
    /* Blender's operator adds the index for one component of an array (`index_dim`). */
    st_check(clip && STREQ(clip, "location[0]"),
             "Copy Data Path on Location X gives \"location[0]\" (as Blender)");
    if (!(clip && STREQ(clip, "location[0]"))) {
      st_log("[info]   clipboard: %s", clip ? clip : "(nothing)");
    }
    if (clip) {
      MEM_delete(clip);
    }
  }

  /* 7. A condition: Rotation Mode to Quaternion swaps the rotation row. */
  if (LiveRow *mode = st_find(host, "rotation_mode")) {
    int quat = 0;
    for (const EnumItemInfo &item : mode->info.items) {
      if (item.identifier == "QUATERNION") {
        quat = item.value;
      }
    }
    const int builds = host.buildCount;
    set_enum(C, mode->binding, quat);
    [host refreshWithContext:C];
    st_check(host.buildCount == builds + 1 && st_find(host, "rotation_quaternion") &&
                 !st_find(host, "rotation_euler"),
             "Mode = Quaternion rebuilds with Rotation W/X/Y/Z");
    LiveRow *q = st_find(host, "rotation_quaternion");
    st_check(q && q->controls.count == 4, "the quaternion stack has four fields");
    ED_undo_push(C, "SHARiT self-test");
    mode = st_find(host, "rotation_mode");
    for (const EnumItemInfo &item : mode->info.items) {
      if (item.identifier == "XYZ") {
        set_enum(C, mode->binding, item.value);
      }
    }
    [host refreshWithContext:C];
  }

  /* 8. Snapping and precision math (Blender's drag math lives in the kit's field). */
  {
    SKModifiers *mods = SKModifiers.shared;
    [mods tapKey:SKModifierCtrl];
    st_check((mods.active & SKModifierCtrl) != 0, "the puck's Ctrl latches for the next touch");
    [mods consumeLatched];
    st_check((mods.active & SKModifierCtrl) == 0, "and lets go when the edit ends");
  }

  /* 8b. Blender's own popups draw under SHARiT's window: the native views step aside while one
   * is open (a temporary region, as Blender's menus and popovers are) and come back after. */
  {
    /* Add Driver (step 5) opens Blender's own driver popover, as it does on the desktop: the
     * native views rightly step aside for it. Close it first, as a tap elsewhere would. */
    if (blender_popup_open()) {
      st_log("[info] a Blender popup is open from an earlier step (Add Driver's popover): the "
             "native views stepped aside; closing it");
      ui::popup_handlers_remove_all(C, &CTX_wm_window(C)->runtime->modalhandlers);
    }
    bScreen *screen = WM_window_get_active_screen(CTX_wm_window(C));
    ARegion *temp = screen ? ui::region_temp_add(screen) : nullptr;
    const bool open = blender_popup_open();
    if (temp) {
      ui::region_temp_remove(C, screen, temp);
    }
    const bool closed = !blender_popup_open();
    st_check(temp && open && closed,
             "native views step aside while a Blender popup is open, and come back");
    if (!(temp && open && closed)) {
      st_log("[info]   temporary region %s, seen open %d, seen closed %d, window %p, screen %p",
             temp ? "made" : "not made",
             int(open),
             int(closed),
             (void *)CTX_wm_window(C),
             (void *)screen);
    }
  }

  /* 9. Pinch scale: rows grow with the scale. */
  {
    const CGFloat row_before = [SKTheme rowHeightForTraits:host.traitCollection];
    [host sk_setScale:1.5];
    [host layoutIfNeeded];
    const CGFloat row_after = [SKTheme rowHeightForTraits:host.traitCollection];
    st_check(row_after > row_before * 1.4, "pinch scale 150% grows rows (and text)");
    [host sk_setScale:1.0];
  }

  /* 10. Add-on description files (the test writes one for a fake add-on). */
  {
    NSUInteger relations = NSNotFound, addon = NSNotFound, i = 0;
    for (SKSection *s in host.stack.sections) {
      if ([s.identifier isEqualToString:@"OBJECT_PT_relations"]) {
        relations = i;
      }
      if ([s.identifier isEqualToString:@"SHARIT_TEST_PT_addon"]) {
        addon = i;
      }
      i++;
    }
    st_check(addon != NSNotFound && addon == relations + 1,
             "an add-on's description file adds its section after Relations");
  }

  /* 13. Automatic layout: custom properties, a Geometry Nodes modifier's inputs and
   * an operator's settings. The test script gave the cube custom properties (`sharit_float`
   * 0..10 as a distance, `sharit_int`, `sharit_bool`, `sharit_vec`, `sharit_str`) and a Nodes
   * modifier whose group has inputs Size (float 0..10, distance), Count, Smooth, Offset, Target. */
  {
    /* Custom properties, in the Object tab's Custom Properties section. */
    LiveRow *cf = st_find_label(host, "sharit_float");
    st_check(cf && st_find_label(host, "sharit_int") && st_find_label(host, "sharit_bool") &&
                 st_find_label(host, "sharit_str"),
             "custom properties get rows (float, int, bool, string)");
    LiveRow *cv = st_find_label(host, "sharit_vec");
    st_check(cv && cv->controls.count == 3, "a custom float[3] is one stack of three fields");
    st_check(cf && cf->info.soft_max == 10.0 &&
                 cf->info.unit_type == RNA_SUBTYPE_UNIT_VALUE(PROP_UNIT_LENGTH),
             "a custom property's limits and unit come from its UI data (0..10, distance)");
    if (cf) {
      const double before = get_number(cf->binding, -1);
      st_set_field(C, cf, 2.5);
      const double after = get_number(cf->binding, -1);
      ED_undo_pop(C);
      [host refreshWithContext:C];
      LiveRow *again = st_find_label(host, "sharit_float");
      st_check(std::fabs(after - 2.5) < 1e-6 && again &&
                   std::fabs(get_number(again->binding, -1) - before) < 1e-6,
               "editing a custom property works, and undo restores it");
    }

    /* The Modifiers tab, built off screen from its description. */
    SHPanelHost *mods = [[SHPanelHost alloc] initWithFrame:host.bounds];
    mods.panelSetName = @"properties_modifiers";
    [mods sk_setWin:host.wmWin area:host.area region:host.region];
    [mods refreshWithContext:C];
    LiveRow *size = st_find_label(mods, "Size");
    LiveRow *offset = st_find_label(mods, "Offset");
    LiveRow *target = st_find_label(mods, "Target");
    st_check(size && st_find_label(mods, "Count") && st_find_label(mods, "Smooth") && offset &&
                 target,
             "a Geometry Nodes modifier shows its group's inputs by name (Size, Count, Smooth, "
             "Offset, Target)");
    const bool inputs_ok = size && size->info.soft_max == 10.0 &&
                           size->info.unit_type == RNA_SUBTYPE_UNIT_VALUE(PROP_UNIT_LENGTH) &&
                           offset && offset->controls.count == 3 && target &&
                           target->info.kind == ValueKind::Pointer;
    st_check(inputs_ok,
             "node inputs carry the interface's limits, unit and kind (0..10 distance, vector, "
             "object)");
    if (!inputs_ok) {
      st_log("[info]   Size %g..%g (soft %g..%g) unit %d; Offset %d fields; Target kind %d",
             size ? size->info.hard_min : -1.0,
             size ? size->info.hard_max : -1.0,
             size ? size->info.soft_min : -1.0,
             size ? size->info.soft_max : -1.0,
             size ? size->info.unit_type : -1,
             offset ? int(offset->controls.count) : -1,
             target ? int(target->info.kind) : -1);
    }
    if (size) {
      const double before = get_number(size->binding, -1);
      st_set_field(C, size, 4.0);
      const double after = get_number(size->binding, -1);
      ED_undo_pop(C);
      [mods refreshWithContext:C];
      LiveRow *again = st_find_label(mods, "Size");
      st_check(std::fabs(after - 4.0) < 1e-6 && again &&
                   std::fabs(get_number(again->binding, -1) - before) < 1e-6,
               "editing a node input works, and undo restores it");
    }
    st_log("[info] Modifiers tab: %d sections, %d rows", int(mods.stack.sections.count),
           int([mods rows].size()));

    /* Adjust Last Operation: add a cube, then change its Size there. */
    Object *test_ob = CTX_data_active_object(C);
    const std::string test_name = test_ob ? std::string(test_ob->id.name + 2) : std::string();
    WM_operator_name_call(
        C, "MESH_OT_primitive_cube_add", wm::OpCallContext::ExecDefault, nullptr, nullptr);
    SHPanelHost *redo = [[SHPanelHost alloc] initWithFrame:host.bounds];
    redo.panelSetName = @"sharit_last_operator";
    [redo sk_setWin:host.wmWin area:host.area region:host.region];
    [redo refreshWithContext:C];
    LiveRow *op_size = st_find_any(redo, "size");
    st_check(op_size && st_find_any(redo, "location") && st_find_any(redo, "align"),
             "Adjust Last Operation lays out the operator's settings (Add Cube: Size, Align, "
             "Location)");
    if (op_size) {
      st_set_field(C, op_size, 3.0);
      Object *cube = CTX_data_active_object(C);
      float extent = 0.0f;
      if (cube && cube->type == OB_MESH) {
        for (const float3 &co : reinterpret_cast<const Mesh *>(cube->data)->vert_positions()) {
          extent = std::max(extent, std::fabs(co.x));
        }
      }
      st_check(std::fabs(extent - 1.5f) < 1e-4f,
               "changing Size there repeats the operator (the new cube is 3 m wide)");
      st_log("[info]   new cube half-width %.3f m", extent);
    }
    ED_undo_pop(C);
    Object *back = CTX_data_active_object(C);
    st_check(back && test_name == back->id.name + 2,
             "undo takes the added cube away again (the test cube is active)");

    /* Its enum choices are the operator's item function's for the context: Add Modifier's Type
     * on the mesh lists the mesh's modifier types (without a context: every type, Grease
     * Pencil's and the internal ones too). */
    if (wmOperatorType *add = WM_operatortype_find("OBJECT_OT_modifier_add", false)) {
      PointerRNA props = WM_operator_properties_create_ptr(add);
      RNA_enum_set_identifier(C, &props, "type", "SUBSURF");
      WM_operator_name_call(
          C, "OBJECT_OT_modifier_add", wm::OpCallContext::ExecDefault, &props, nullptr);
      WM_operator_properties_free(&props);
      [redo refreshWithContext:C];
      LiveRow *type = st_find_any(redo, "type");
      int all = 0;
      for (const EnumPropertyItem *it = rna_enum_object_modifier_type_items; it->identifier; it++) {
        all += it->identifier[0] ? 1 : 0;
      }
      int listed = 0;
      bool foreign = false;
      if (type) {
        for (const EnumItemInfo &item : type->info.items) {
          if (!item.separator) {
            listed++;
            foreign = foreign || StringRef(item.identifier).startswith("GREASE_PENCIL");
          }
        }
      }
      st_check(type && listed > 0 && listed < all && !foreign,
               "its choices are the operator's own for the context (Add Modifier's Type on a "
               "mesh: the mesh's modifier types)");
      st_log("[info]   Add Modifier's Type lists %d of the %d types", listed, all);
      ED_undo_pop(C);
    }
    [host refreshWithContext:C];
  }

  /* 14. Behaviours: precision drag, snapping, multi-edit down a column, redraw from
   * Blender's message bus, and the override colour. Drags go through the field's own drag path
   * (the one a finger's scrub calls), with Shift and Ctrl from the puck. */
  [host refreshWithContext:C];
  if (LiveRow *L = st_find(host, "location")) {
    SKNumberField *x = (SKNumberField *)L->controls[0];
    SKModifiers *mods = SKModifiers.shared;
    auto drag = [&](CGFloat dx, SKModifierFlags flags) {
      const double before = get_number(L->binding, 0);
      [x sk_dragBeginAtX:0.0];
      [x sk_dragMoveToX:dx modifiers:flags | mods.active];
      [x sk_dragEndCancelled:NO];
      st_drain(C);
      return get_number(L->binding, 0) - before;
    };
    const double per_point = 0.01 * x.step / L->factor;
    const double normal = drag(100.0, 0);
    st_check(std::fabs(normal - 100.0 * per_point) < 1e-5,
             "a 100 pt drag on Location X moves it by Blender's step (0.01 × step per point)");
    [mods tapKey:SKModifierShift];
    const double precise = drag(100.0, 0);
    st_check(std::fabs(precise - normal * 0.1) < 1e-5 && (mods.active & SKModifierShift) == 0,
             "with the puck's Shift latched the same drag is 10× finer, and Shift lets go after");
    drag(123.0, SKModifierCtrl);
    const double snapped = get_number(L->binding, 0);
    st_check(std::fabs(snapped - std::round(snapped)) < 1e-5,
             "Ctrl snaps Location to whole metres (Blender's softrange-20 rule)");
    drag(37.0, SKModifierCtrl | SKModifierShift);
    const double fine = get_number(L->binding, 0) * 10.0;
    st_check(std::fabs(fine - std::round(fine)) < 1e-4, "Shift+Ctrl snaps to 0.1 m");
    st_log("[info]   drag 100 pt: %.4f m; with Shift %.4f m; snapped %.3f m", normal, precise,
           snapped);

    /* Multi-edit: X, Y and Z selected by a hold dragged down the stack, then dragged sideways. */
    SKFieldStack *stack = nil;
    for (UIView *v = x.superview; v != nil; v = v.superview) {
      if ([v isKindOfClass:SKFieldStack.class]) {
        stack = (SKFieldStack *)v;
        break;
      }
    }
    if (stack) {
      const double y0 = get_number(L->binding, 1), z0 = get_number(L->binding, 2);
      const double x0 = get_number(L->binding, 0);
      [stack sk_selectRange:NSMakeRange(0, 3) primary:0];
      [stack sk_multiDragBeginAtX:0.0];
      [stack sk_multiDragMoveToX:50.0 modifiers:0];
      [stack sk_multiDragEnd];
      st_drain(C);
      const double dx = get_number(L->binding, 0) - x0;
      const double dy = get_number(L->binding, 1) - y0;
      const double dz = get_number(L->binding, 2) - z0;
      st_check(dx > 1e-6 && std::fabs(dy - dx) < 1e-5 && std::fabs(dz - dx) < 1e-5,
               "multi-edit: dragging X with Y and Z selected moves all three by the same amount");
    }
    else {
      st_check(false, "multi-edit: Location's fields are one stack");
    }

    /* The message bus: a change published by another editor reaches the native field without
     * the region being redrawn (decision 15). */
    PointerRNA ptr = L->binding.ptr;
    const float moved = float(get_number(L->binding, 2)) + 0.5f;
    RNA_property_float_set_index(&ptr, L->binding.prop, 2, moved);
    host.messagePending = NO;
    WM_msg_publish_rna(CTX_wm_message_bus(C), &ptr, L->binding.prop);
    WM_msgbus_handle(CTX_wm_message_bus(C), C);
    const BOOL notified = host.messagePending;
    [host sk_applyPendingMessagesWithContext:C];
    LiveRow *L2 = st_find(host, "location");
    SKNumberField *z = L2 ? (SKNumberField *)L2->controls[2] : nil;
    st_check(notified && z && std::fabs(z.value / L2->factor - moved) < 1e-5,
             "a change published on Blender's message bus updates the native field");
  }

  /* Library overrides: the test script made an override of a linked object and changed its
   * location; Blender marks that property overridden (the override colour). */
  {
    Main *bmain = CTX_data_main(C);
    Object *ov = reinterpret_cast<Object *>(
        BKE_libblock_find_name(bmain, ID_OB, "SHARiT Override Check"));
    if (ov && ID_IS_OVERRIDE_LIBRARY(&ov->id)) {
      PointerRNA optr = RNA_id_pointer_create(&ov->id);
      Binding ob_loc;
      ob_loc.ptr = optr;
      ob_loc.prop = RNA_struct_find_property(&optr, "location");
      ob_loc.index = 0;
      Binding ob_scale = ob_loc;
      ob_scale.prop = RNA_struct_find_property(&optr, "scale");
      const uint32_t moved = prop_state(C, ob_loc, 0);
      const uint32_t kept = prop_state(C, ob_scale, 0);
      st_check((moved & 8) != 0 && (kept & 8) == 0,
               "an overridden property gets the override state (changed Location yes, Scale no)");
      st_check([SKTheme tintForState:SKPropertyStateOverridden selected:NO] != nil,
               "the override state has its colour in the kit (Blender's override theme colour)");
    }
    else {
      st_check(false, "the test's library override exists");
    }
  }
  [host refreshWithContext:C];

  /* 11. The rows SHARiT built, for the parity check against Blender's own panels (the device
   * script draws those off screen with a recording layout and compares). Written last, so they
   * are of the same state Blender's panels are drawn in afterwards. */
  [host refreshWithContext:C];
  {
    const std::string rows_path = documents_dir() + "/run/sharit_panels_rows.txt";
    if (FILE *f = fopen(rows_path.c_str(), "w")) {
      for (LiveRow &live : [host rows]) {
        const std::string panel = [host panelIdFor:live.key.substr(0, live.key.find('/'))];
        /* Generated rows count too (custom properties), except SHARiT's own sections. */
        if (live.binding.valid() && panel.rfind("SHARIT_", 0) != 0) {
          fprintf(f, "prop\t%s\t%s\n", panel.c_str(), live.info.identifier.c_str());
          for (size_t t = 0; t < live.trailing.size(); t++) {
            fprintf(f, "prop\t%s\t%s\n", panel.c_str(),
                    RNA_property_identifier(live.trailing[t].prop));
          }
        }
      }
      for (const auto &op : [host operatorRows]) {
        fprintf(f, "op\t%s\t%s\n", [host panelIdFor:op.first].c_str(), op.second.c_str());
      }
      fclose(f);
    }
    st_log("[info] rows written for the parity check: %s", rows_path.c_str());
  }

  /* 12. Timings. */
  {
    double worst = 0.0, sum = 0.0;
    const int n = 20;
    for (int i = 0; i < n; i++) {
      [host refreshWithContext:C];
      worst = std::max(worst, host.lastRefreshMs);
      sum += host.lastRefreshMs;
    }
    st_log("[info] in-place refresh: %.2f ms average, %.2f ms worst (%d rows)", sum / n, worst,
           int([host rows].size()));
    host.signature = nil;
    [host refreshWithContext:C];
    st_log("[info] full rebuild: %.2f ms", host.lastBuildMs);
    st_log("[measure] in-place refresh %s the 4 ms target", (sum / n < 4.0) ? "meets" : "misses");
  }

  in_host.reset();
  /* 15. The eyedropper (needs Blender's loop to handle the tap, so it ends the test later). */
  st_eyedropper_then_finish(C, host);
}

static void st_finish()
{
  if (g_selftest_fail == 0) {
    st_log("[selftest] PASS");
  }
  else {
    st_log("[selftest] FAIL (%d)", g_selftest_fail);
  }
  st_log("[selftest] done");
  fclose(g_selftest_out);
  g_selftest_out = nullptr;
}

/** A synthetic touch event at `xy` (window pixels), as GHOST makes from a finger. */
static void st_event(wmWindow *win, const int type, const int val, const int xy[2])
{
  wmEvent event = *win->runtime->eventstate;
  event.type = wmEventType(type);
  event.val = val;
  event.flag = eWM_EventFlag(0);
  event.xy[0] = event.prev_xy[0] = xy[0];
  event.xy[1] = event.prev_xy[1] = xy[1];
  WM_event_add(win, &event);
  win->runtime->eventstate->xy[0] = xy[0];
  win->runtime->eventstate->xy[1] = xy[1];
}

static Object *st_object(bContext *C, const char *name)
{
  return reinterpret_cast<Object *>(BKE_libblock_find_name(CTX_data_main(C), ID_OB, name));
}

/** The eyedropper on Parent: start it from the native field, tap the target in
 * the 3D view, check Parent; then start it again and Cancel from the native bar. */
static void st_eyedropper_then_finish(bContext *C, SHPanelHost *host)
{
  wmWindow *win = host.wmWin;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  ARegion *view_region = nullptr;
  if (screen) {
    for (ScrArea &area : screen->areabase) {
      if (area.spacetype == SPACE_VIEW3D) {
        view_region = BKE_area_find_region_type(&area, RGN_TYPE_WINDOW);
        break;
      }
    }
  }
  Object *target = st_object(C, "SHARiT Eyedropper Target");
  size_t parent_row = SIZE_MAX;
  for (size_t i = 0; i < [host rows].size(); i++) {
    if ([host rows][i].info.identifier == "parent") {
      parent_row = i;
    }
  }
  float co[2];
  if (!view_region || !target || parent_row == SIZE_MAX ||
      ED_view3d_project_float_global(view_region, target->loc, co, V3D_PROJ_TEST_NOP) !=
          V3D_PROJ_RET_OK)
  {
    st_check(false, "eyedropper test setup (3D view, target, Parent row)");
    st_finish();
    return;
  }
  const int xy[2] = {view_region->winrct.xmin + int(co[0]), view_region->winrct.ymin + int(co[1])};
  g_eyedropper_bar_seen = false;
  with_region_context(C, host.wmWin, host.area, host.region, [&]() {
    [host sk_queueOperator:"UI_OT_eyedropper_id" row:parent_row component:-1 all:-1];
    st_drain(C);
  });
  st_check(blender_eyedropper_window() != nullptr,
           "the eyedropper beside Parent starts Blender's own (UI_OT_eyedropper_id)");
  st_event(win, MOUSEMOVE, KM_NOTHING, xy);
  st_event(win, LEFTMOUSE, KM_PRESS, xy);
  st_event(win, LEFTMOUSE, KM_RELEASE, xy);
  __weak SHPanelHost *weak_host = host;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    bContext *C2 = door::context();
    SHPanelHost *h = weak_host;
    Object *cube = st_object(C2, "SHARiT Test Cube");
    Object *picked_target = st_object(C2, "SHARiT Eyedropper Target");
    st_check(g_eyedropper_bar_seen, "while it runs, the native bar shows with its Cancel");
    st_check(cube && picked_target && cube->parent == picked_target &&
                 blender_eyedropper_window() == nullptr,
             "a tap on the target in the 3D view picks it (Parent = the target), and it ends");
    if (cube) {
      PointerRNA ptr = RNA_id_pointer_create(&cube->id);
      PropertyRNA *prop = RNA_struct_find_property(&ptr, "parent");
      RNA_property_pointer_set(&ptr, prop, PointerRNA(), nullptr);
      RNA_property_update(C2, &ptr, prop);
    }
    /* Again, then Cancel from the bar (as its button does). */
    if (h == nil) {
      st_finish();
      return;
    }
    with_region_context(C2, h.wmWin, h.area, h.region, [&]() {
      [h sk_queueOperator:"UI_OT_eyedropper_id" row:parent_row component:-1 all:-1];
      st_drain(C2);
    });
    const bool started = blender_eyedropper_window() != nullptr;
    if (wmWindow *ew = blender_eyedropper_window()) {
      /* (What Blender's event state holds when the Esc is sent: 11-23, the Esc once did nothing
       * after a search had been cancelled through GHOST's key-down-only end of a text entry.) */
      const wmEvent *es = ew->runtime->eventstate;
      int handlers = 0;
      for (wmEventHandler &handler : ew->runtime->modalhandlers) {
        (void)handler;
        handlers++;
      }
      trace("selftest eyedropper cancel: sending Esc; state type %d val %d keymodifier %d "
            "modifier %d prev_press %d, %d modal handlers",
            int(es->type), int(es->val), int(es->keymodifier), int(es->modifier),
            int(es->prev_press_type), handlers);
    }
    blender_eyedropper_cancel();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
      bContext *C3 = door::context();
      Object *cube3 = st_object(C3, "SHARiT Test Cube");
      trace("selftest eyedropper cancel: half a second later the eyedropper is %s",
            blender_eyedropper_window() ? "STILL RUNNING" : "gone");
      st_check(started && blender_eyedropper_window() == nullptr && cube3 &&
                   cube3->parent == nullptr,
               "Cancel ends the eyedropper and leaves Parent as it was");
      if (blender_eyedropper_window() != nullptr) {
        /* (Never left running after the check: once more, and the next tick handles it.) */
        blender_eyedropper_cancel();
      }
      st_finish();
    });
  });
}

/** \} */
