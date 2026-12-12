/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsculpt
 *
 * SHARiT's sculpting actions, shared by the interface styles: see `ED_sharit_sculpt.hh`.
 * They came from the SHARiT style's command handling (`wm_ios_native_ui.cc`) unchanged in what
 * they do.
 */

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstring>
#include <initializer_list>

#include "BLI_array.hh"
#include "BLI_disjoint_set.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_map.hh"
#include "BLI_math_vector_types.hh"
#include "BLI_set.hh"
#include "BLI_vector.hh"
#include "BLI_string.hh"
#include "BLI_string_ref.hh"

#include "DNA_ID.h"
#include "DNA_brush_types.h"
#include "DNA_layer_types.h"
#include "DNA_mesh_types.h"
#include "DNA_modifier_types.h"
#include "DNA_object_types.h"
#include "DNA_scene_types.h"
#include "DNA_windowmanager_types.h"
#include "DNA_workspace_types.h"

#include "BKE_brush.hh"
#include "BKE_context.hh"
#include "BKE_idprop.hh"
#include "BKE_layer.hh"
#include "BKE_lib_id.hh"
#include "BKE_mesh.hh"

#include "bmesh.hh"
#include "BKE_library.hh"
#include "BKE_modifier.hh"
#include "BKE_multires.hh"
#include "BKE_paint.hh"
#include "BKE_undo_system.hh"

#include "DEG_depsgraph.hh"
#include "DEG_depsgraph_build.hh"

#include "RNA_access.hh"
#include "RNA_enum_types.hh"
#include "RNA_prototypes.hh"

#include "WM_api.hh"
#include "WM_toolsystem.hh"
#include "WM_types.hh"

#include "ED_screen.hh"
#include "ED_sharit_sculpt.hh"
#include "ED_undo.hh"

namespace blender::ed::sharit_sculpt {

/** \return true when the operator ran and finished. */
template<typename SetProps>
static bool call_operator(bContext *C,
                          const char *bl_idname,
                          const wm::OpCallContext context,
                          SetProps set_props)
{
  wmOperatorType *ot = WM_operatortype_find(bl_idname, true);
  if (ot == nullptr) {
    return false;
  }
  PointerRNA props = WM_operator_properties_create_ptr(ot);
  set_props(props);
  const wmOperatorStatus status = WM_operator_name_call_ptr(C, ot, context, &props, nullptr);
  WM_operator_properties_free(&props);
  return (status & OPERATOR_FINISHED) != 0;
}

/**
 * An action is whole, as one of Blender's operators is: the operators it calls push no undo
 * steps of their own while this lives (they see a nested call), and one step with the action's
 * name is pushed at the end when it did something. No caller pushes a second one.
 */
class OneUndoStep {
  bContext *C_;
  wmWindowManager *wm_;
  const char *name_;

 public:
  bool done = false;

  OneUndoStep(bContext *C, const char *name) : C_(C), wm_(CTX_wm_manager(C)), name_(name)
  {
    if (wm_) {
      if (wm_->op_undo_depth == 0) {
        state_before_push();
      }
      wm_->op_undo_depth++;
    }
  }

 private:
  /**
   * The action's step is a file step (Blender's kind for a modifier or a level changed, in
   * Sculpt Mode too), and undoing a file step loads the file step before it. When the step
   * before is one of the mode's own (Sculpt Mode just entered, or a stroke), Blender loads
   * nothing: the Undo took the step off and left the modifier (the master, 12-03, by the
   * interface's own route). So the state before the action is kept as a file step of its own
   * first, stepped over by Undo and Redo: what Blender does before an Edit Mode step with
   * #UndoEncodeHints::PreMemFileChanges ("MemFile Internal (pre)", `undo_system.cc`), which
   * Sculpt Mode's undo type does not take.
   */
  void state_before_push()
  {
    UndoStack *ustack = wm_->runtime ? wm_->runtime->undo_stack : nullptr;
    if (ustack == nullptr || ustack->step_active == nullptr ||
        ustack->step_active->type == BKE_UNDOSYS_TYPE_MEMFILE)
    {
      return;
    }
    BKE_undosys_step_push_with_type(
        ustack, C_, "MemFile Internal (pre)", UndoEncodeHints::None, BKE_UNDOSYS_TYPE_MEMFILE);
    UndoStep *us = ustack->step_active;
    if (us && us->type == BKE_UNDOSYS_TYPE_MEMFILE) {
      us->skip = true;
    }
  }

 public:
  ~OneUndoStep()
  {
    if (wm_) {
      wm_->op_undo_depth--;
      if (done && wm_->op_undo_depth == 0) {
        ED_undo_push(C_, name_);
      }
    }
  }
};

static MultiresModifierData *multires_modifier(Object *ob)
{
  if (ob == nullptr || ob->type != OB_MESH) {
    return nullptr;
  }
  return reinterpret_cast<MultiresModifierData *>(
      BKE_modifiers_findby_type(ob, eModifierType_Multires));
}

static void set_modifier_name(PointerRNA &p, const MultiresModifierData *mmd)
{
  RNA_string_set(&p, "modifier", mmd->modifier.name);
}

/** Sculpt the subdivided surface, never the base mesh under it. */
static void sculpt_subdivided_surface(MultiresModifierData *mmd)
{
  mmd->flags &= ~eMultiresModifierFlag_UseSculptBaseMesh;
}

static MultiresModifierData *ensure_multires(bContext *C, Object *ob)
{
  MultiresModifierData *mmd = multires_modifier(ob);
  if (mmd == nullptr) {
    call_operator(C, "OBJECT_OT_modifier_add", wm::OpCallContext::ExecDefault, [&](PointerRNA &p) {
      RNA_enum_set_identifier(C, &p, "type", "MULTIRES");
    });
    mmd = multires_modifier(ob);
  }
  if (mmd) {
    sculpt_subdivided_surface(mmd);
  }
  return mmd;
}

static void set_mode(bContext *C, const char *mode)
{
  call_operator(C, "OBJECT_OT_mode_set", wm::OpCallContext::ExecRegionWin, [&](PointerRNA &p) {
    RNA_enum_set_identifier(C, &p, "mode", mode);
  });
}

bool multires_set_level(bContext *C, Object *ob, const int level)
{
  MultiresModifierData *mmd = multires_modifier(ob);
  if (mmd == nullptr) {
    return false;
  }
  const int value = std::clamp(level, 0, int(mmd->totlvl));
  /* Already there: nothing is written, so a control may send the level it shows as often as it
   * likes (Blender's level is the only one kept). */
  if (mmd->sculptlvl == value && mmd->lvl == value) {
    return false;
  }
  PointerRNA ptr = RNA_pointer_create_discrete(&ob->id, RNA_MultiresModifier, mmd);
  for (const char *name : {"sculpt_levels", "levels"}) {
    PropertyRNA *prop = RNA_struct_find_property(&ptr, name);
    RNA_property_int_set(&ptr, prop, value);
    RNA_property_update(C, &ptr, prop);
  }
  return true;
}

bool multires_divide(bContext *C, Object *ob)
{
  if (ob == nullptr || ob->type != OB_MESH) {
    return false;
  }
  OneUndoStep step(C, "Multires Subdivide");
  const bool had_modifier = multires_modifier(ob) != nullptr;
  MultiresModifierData *mmd = ensure_multires(C, ob);
  if (mmd == nullptr) {
    return false;
  }
  const bool divided = call_operator(
      C, "OBJECT_OT_multires_subdivide", wm::OpCallContext::ExecDefault, [&](PointerRNA &p) {
        set_modifier_name(p, mmd);
        RNA_enum_set_identifier(C, &p, "mode", "CATMULL_CLARK");
      });
  /* A modifier added is a change too, even if the subdivision then failed. */
  step.done = divided || !had_modifier;
  return divided;
}

bool multires_delete_higher(bContext *C, Object *ob)
{
  MultiresModifierData *mmd = multires_modifier(ob);
  if (mmd == nullptr || mmd->sculptlvl >= mmd->totlvl) {
    return false;
  }
  OneUndoStep step(C, "Delete Higher Levels");
  step.done = call_operator(C,
                            "OBJECT_OT_multires_higher_levels_delete",
                            wm::OpCallContext::ExecDefault,
                            [&](PointerRNA &p) { set_modifier_name(p, mmd); });
  return step.done;
}

bool multires_delete_lower(bContext *C, Object *ob)
{
  MultiresModifierData *mmd = multires_modifier(ob);
  if (mmd == nullptr || mmd->sculptlvl <= 0) {
    return false;
  }
  /* SHARiT's own (Blender has no such operator): its own name. */
  OneUndoStep step(C, "Delete Lower Levels");
  const int top = mmd->totlvl;
  const int keep = mmd->totlvl - mmd->sculptlvl;
  const char *mode_identifier = nullptr;
  RNA_enum_identifier(rna_enum_object_mode_items, ob->mode, &mode_identifier);
  const std::string mode = mode_identifier ? mode_identifier : "";
  const bool was_object_mode = ob->mode == OB_MODE_OBJECT;
  if (!was_object_mode) {
    set_mode(C, "OBJECT");
  }
  mmd->lvl = char(top);
  /* The mesh becomes the top level. */
  step.done = call_operator(
      C, "OBJECT_OT_modifier_apply", wm::OpCallContext::ExecDefault, [&](PointerRNA &p) {
        set_modifier_name(p, mmd);
      });
  if (!step.done) {
    /* Nothing was changed (Blender's own report says why): only the mode goes back. */
    if (!was_object_mode && !mode.empty()) {
      set_mode(C, mode.c_str());
    }
    return false;
  }
  /* A new multires, first in the stack, with levels rebuilt under the new base. */
  MultiresModifierData *fresh = ensure_multires(C, ob);
  if (fresh) {
    const std::string name = fresh->modifier.name;
    call_operator(
        C, "OBJECT_OT_modifier_move_to_index", wm::OpCallContext::ExecDefault, [&](PointerRNA &p) {
          RNA_string_set(&p, "modifier", name.c_str());
          RNA_int_set(&p, "index", 0);
        });
    for (int i = 0; i < keep; i++) {
      call_operator(
          C, "OBJECT_OT_multires_unsubdivide", wm::OpCallContext::ExecDefault, [&](PointerRNA &p) {
            RNA_string_set(&p, "modifier", name.c_str());
          });
    }
  }
  if (!was_object_mode && !mode.empty()) {
    set_mode(C, mode.c_str());
  }
  return true;
}

/**
 * One level at a time, as Unsubdivide does: Blender's Rebuild Subdivisions (all levels at once)
 * damages the shape when the multires already has levels, e.g. after Delete Lower (reproduced
 * on 5.3: vertices off by up to ~4% of the model's size), while unsubdividing level by level
 * stays exact.
 */
bool multires_reconstruct(bContext *C, Object *ob)
{
  if (ob == nullptr || ob->type != OB_MESH) {
    return false;
  }
  /* Blender's name for its own operator that does this (all levels at once). */
  OneUndoStep step(C, "Rebuild Lower Subdivisions");
  const bool had_modifier = multires_modifier(ob) != nullptr;
  MultiresModifierData *mmd = ensure_multires(C, ob);
  if (mmd == nullptr) {
    return false;
  }
  const int above = mmd->totlvl - mmd->sculptlvl; /* Levels over the one being shown. */
  int rebuilt = 0;
  for (int i = 0; i < 16; i++) {
    Depsgraph *depsgraph = CTX_data_ensure_evaluated_depsgraph(C);
    MultiresUnsubdivideInfo info = {};
    if (multiresModifier_rebuild_subdiv(depsgraph, ob, mmd, 1, true, info) == 0) {
      break;
    }
    rebuilt++;
    DEG_id_tag_update(&ob->id, ID_RECALC_GEOMETRY);
  }
  if (rebuilt == 0) {
    if (!had_modifier) {
      /* Nothing to rebuild from: the modifier added for it is taken off again, so a mesh that
       * can not be rebuilt is left as it was (no undo step). */
      const std::string name = mmd->modifier.name;
      call_operator(
          C, "OBJECT_OT_modifier_remove", wm::OpCallContext::ExecDefault, [&](PointerRNA &p) {
            RNA_string_set(&p, "modifier", name.c_str());
          });
    }
    return false;
  }
  sculpt_subdivided_surface(mmd);
  multires_set_level(C, ob, std::max(0, int(mmd->totlvl) - above));
  WM_main_add_notifier(NC_OBJECT | ND_MODIFIER, ob);
  step.done = true;
  return true;
}

bool brush_size_is_scene(bContext *C)
{
  /* Blender's own rule for which size a Grease Pencil draw brush draws with
   * (`grease_pencil_utils.cc` #brush_radius_at_location: the unprojected size when the brush's
   * size is locked to the scene; its Size field then shows that one too,
   * `brush_basic_grease_pencil_paint_settings`). The erasers work in pixels (`erase.cc`). */
  const Object *ob = CTX_data_active_object(C);
  Paint *paint = BKE_paint_get_active_from_context(C);
  const Brush *brush = paint ? BKE_paint_brush(paint) : nullptr;
  return ob && ob->type == OB_GREASE_PENCIL && ob->mode == OB_MODE_PAINT_GREASE_PENCIL && brush &&
         (brush->flag & BRUSH_LOCK_SIZE) != 0 &&
         brush->gpencil_brush_type == GPAINT_BRUSH_TYPE_DRAW;
}

bool brush_value_get(bContext *C, const BrushValue which, double *r_value)
{
  Paint *paint = BKE_paint_get_active_from_context(C);
  Brush *brush = paint ? BKE_paint_brush(paint) : nullptr;
  if (brush == nullptr) {
    return false;
  }
  switch (which) {
    case BrushValue::Size:
      *r_value = BKE_brush_size_get(paint, brush);
      break;
    case BrushValue::Strength:
      *r_value = BKE_brush_alpha_get(paint, brush);
      break;
    case BrushValue::Falloff:
      *r_value = 1.0 - brush->hardness;
      break;
  }
  return true;
}

bool brush_value_range(bContext *C, const BrushValue which, BrushValueRange *r_range)
{
  Paint *paint = BKE_paint_get_active_from_context(C);
  Brush *brush = paint ? BKE_paint_brush(paint) : nullptr;
  if (brush == nullptr) {
    return false;
  }
  /* Blender's own limits, from the brush's properties: nothing is restated here. */
  PointerRNA ptr = RNA_id_pointer_create(&brush->id);
  const char *name = which == BrushValue::Size ? "size" :
                     (which == BrushValue::Strength ? "strength" : "hardness");
  PropertyRNA *prop = RNA_struct_find_property(&ptr, name);
  if (prop == nullptr) {
    return false;
  }
  BrushValueRange range;
  if (RNA_property_type(prop) == PROP_INT) {
    int hard_min, hard_max, soft_min, soft_max, step;
    RNA_property_int_range(&ptr, prop, &hard_min, &hard_max);
    RNA_property_int_ui_range(&ptr, prop, &soft_min, &soft_max, &step);
    range = {double(hard_min), double(hard_max), double(soft_min), double(soft_max)};
  }
  else {
    float hard_min, hard_max, soft_min, soft_max, step, precision;
    RNA_property_float_range(&ptr, prop, &hard_min, &hard_max);
    RNA_property_float_ui_range(&ptr, prop, &soft_min, &soft_max, &step, &precision);
    range = {double(hard_min), double(hard_max), double(soft_min), double(soft_max)};
  }
  if (which == BrushValue::Falloff) {
    /* One minus the hardness: the range turns around. */
    range = {1.0 - range.hard_max, 1.0 - range.hard_min, 1.0 - range.soft_max, 1.0 - range.soft_min};
  }
  *r_range = range;
  return true;
}

bool brush_value_set(bContext *C, const BrushValue which, double value)
{
  Paint *paint = BKE_paint_get_active_from_context(C);
  Brush *brush = paint ? BKE_paint_brush(paint) : nullptr;
  BrushValueRange range;
  if (brush == nullptr || !brush_value_range(C, which, &range)) {
    return false;
  }
  /* What the property itself would hold: its hard range. */
  value = std::clamp(value, range.hard_min, range.hard_max);
  switch (which) {
    case BrushValue::Size:
      if (brush_size_is_scene(C)) {
        /* The size the stroke is drawn at follows by the same ratio, as when Blender's own
         * `Brush.size` is set (`rna_brush.cc` #rna_Brush_set_size: "scale unprojected size so
         * it stays consistent with brush size"), which is what its radial control does here. */
        const int size = std::clamp(int(std::lround(value)), 1, MAX_BRUSH_PIXEL_DIAMETER);
        float unprojected = BKE_brush_unprojected_size_get(paint, brush);
        BKE_brush_scale_unprojected_size(&unprojected, size, BKE_brush_size_get(paint, brush));
        BKE_brush_unprojected_size_set(paint, brush, unprojected);
      }
      BKE_brush_size_set(paint, brush, int(std::lround(value)));
      break;
    case BrushValue::Strength:
      BKE_brush_alpha_set(paint, brush, float(value));
      break;
    case BrushValue::Falloff:
      brush->hardness = float(1.0 - value);
      break;
  }
  BKE_brush_tag_unsaved_changes(brush);
  WM_main_add_notifier(NC_BRUSH | NA_EDITED, brush);
  /* The brush cursor shows the new size / strength / falloff while it changes. */
  wmWindow *win = CTX_wm_window(C);
  ARegion *region = CTX_wm_region(C);
  if (win && region) {
    ED_region_tag_redraw(region);
    WM_paint_cursor_tag_redraw(win, region);
  }
  return true;
}

void symmetry_toggle(bContext *C, Object *ob, const char axis)
{
  if (ob == nullptr || ob->type != OB_MESH || ob->data == nullptr || !ELEM(axis, 'X', 'Y', 'Z')) {
    return;
  }
  PointerRNA ptr = RNA_id_pointer_create(static_cast<ID *>(ob->data));
  const std::string name = "use_mirror_" + std::string(1, char(std::tolower(axis)));
  PropertyRNA *prop = RNA_struct_find_property(&ptr, name.c_str());
  if (prop) {
    RNA_property_boolean_set(&ptr, prop, !RNA_property_boolean_get(&ptr, prop));
    RNA_property_update(C, &ptr, prop);
  }
  WM_main_add_notifier(NC_GEOM | ND_DATA, ob->data);
}

void symmetry_tap(bContext *C, Object *ob, const bool on)
{
  if (ob == nullptr || ob->type != OB_MESH || ob->data == nullptr) {
    return;
  }
  ID *mesh = static_cast<ID *>(ob->data);
  PointerRNA ptr = RNA_id_pointer_create(mesh);
  PropertyRNA *props[3] = {RNA_struct_find_property(&ptr, "use_mirror_x"),
                           RNA_struct_find_property(&ptr, "use_mirror_y"),
                           RNA_struct_find_property(&ptr, "use_mirror_z")};
  int now = 0;
  for (int i = 0; i < 3; i++) {
    if (props[i] == nullptr) {
      return;
    }
    if (RNA_property_boolean_get(&ptr, props[i])) {
      now |= 1 << i;
    }
  }
  /* The axes a tap last switched off, by mesh (its session's number: undo keeps it, another file
   * has others). */
  static Map<uint, int> remembered;
  int want = 0;
  if (on) {
    if (now != 0) {
      return;
    }
    want = remembered.lookup_default(mesh->session_uid, 1);
    if (want == 0) {
      want = 1;
    }
  }
  else {
    if (now == 0) {
      return;
    }
    remembered.add_overwrite(mesh->session_uid, now);
  }
  for (int i = 0; i < 3; i++) {
    if (((now ^ want) >> i) & 1) {
      RNA_property_boolean_set(&ptr, props[i], ((want >> i) & 1) != 0);
      RNA_property_update(C, &ptr, props[i]);
    }
  }
  WM_main_add_notifier(NC_GEOM | ND_DATA, ob->data);
}

/** Mode -> the tool used before the current one (the Pencil's double tap). */
static Map<int, std::string> &previous_tools()
{
  static Map<int, std::string> map;
  return map;
}

void tool_set(bContext *C, Object *ob, const char *idname)
{
  const bToolRef *tref = WM_toolsystem_ref_from_context(C);
  if (tref && !STREQ(tref->idname, idname)) {
    previous_tools().add_overwrite(ob ? ob->mode : OB_MODE_OBJECT, tref->idname);
  }
  WM_toolsystem_ref_set_by_id(C, idname);
}

std::string tool_previous_idname(const Object *ob)
{
  const std::string *previous = previous_tools().lookup_ptr(ob ? ob->mode : OB_MODE_OBJECT);
  return previous ? *previous : std::string();
}

bool tool_previous(bContext *C, Object *ob)
{
  const std::string idname = tool_previous_idname(ob);
  if (idname.empty()) {
    return false;
  }
  tool_set(C, ob, idname.c_str());
  return true;
}

void brush_asset_activate(bContext *C,
                          const char *library_type,
                          const char *library_identifier,
                          const char *relative_identifier)
{
  if (relative_identifier == nullptr || relative_identifier[0] == '\0') {
    return;
  }
  call_operator(C, "BRUSH_OT_asset_activate", wm::OpCallContext::ExecDefault, [&](PointerRNA &p) {
    RNA_enum_set_identifier(C,
                            &p,
                            "asset_library_type",
                            (library_type && library_type[0]) ? library_type : "ESSENTIALS");
    RNA_string_set(&p, "asset_library_identifier", library_identifier ? library_identifier : "");
    RNA_string_set(&p, "relative_asset_identifier", relative_identifier);
  });
  /* A brush needs the brush tool. */
  const bToolRef *tref = WM_toolsystem_ref_from_context(C);
  const StringRefNull tool_id = tref ? StringRefNull(tref->idname) : StringRefNull("");
  if (!(tool_id == "builtin.brush" || tool_id.startswith("builtin_brush."))) {
    WM_toolsystem_ref_set_by_id(C, "builtin.brush");
  }
}

/* -------------------------------------------------------------------- */
/** \name The objects of a sculpture
 * \{ */

/* The eye of an object's row in the Objects panel (`sharit_sculpt_objects.mm`, editors' name):
 * present and true when it is shut. SHARiT's own, saved with the file; Blender's hide follows
 * it (#objects_eyes_apply). */
static const char *EYE_SHUT = "sharit_objects_eye_off";

static Base *object_base(const bContext *C, Object *ob)
{
  if (ob == nullptr) {
    return nullptr;
  }
  Scene *scene = CTX_data_scene(C);
  ViewLayer *view_layer = CTX_data_view_layer(C);
  if (scene == nullptr || view_layer == nullptr) {
    return nullptr;
  }
  BKE_view_layer_synced_ensure(*CTX_data_main(C), scene, view_layer);
  return BKE_view_layer_base_find(view_layer, ob);
}

static bool sculptable(const bContext *C, Object *ob)
{
  return ob != nullptr && ob->type == OB_MESH && ID_IS_EDITABLE(&ob->id) && ob->data &&
         ID_IS_EDITABLE(static_cast<ID *>(ob->data)) && object_base(C, ob) != nullptr;
}

static bool eye_shut_property(Object *ob)
{
  IDProperty *props = IDP_GetProperties(&ob->id);
  const IDProperty *prop = props ? IDP_GetPropertyFromGroup(props, EYE_SHUT) : nullptr;
  if (prop == nullptr) {
    return false;
  }
  if (prop->type == IDP_INT) {
    return IDP_int_get(prop) != 0;
  }
  if (prop->type == IDP_BOOLEAN) {
    return IDP_bool_get(prop);
  }
  return false;
}

static void eye_shut_property_set(Object *ob, const bool shut)
{
  IDProperty *props = IDP_GetProperties(&ob->id);
  IDProperty *prop = props ? IDP_GetPropertyFromGroup(props, EYE_SHUT) : nullptr;
  if (prop) {
    IDP_FreeFromGroup(props, prop);
  }
  if (shut) {
    IDP_AddToGroup(IDP_EnsureProperties(&ob->id), bke::idprop::create_bool(EYE_SHUT, true).release());
  }
}

/** As `Object.hide_set` (`rna_Object_hide_set`). */
static void base_hide(bContext *C, Base *base, const bool hide)
{
  if (((base->flag & BASE_HIDDEN) != 0) == hide) {
    return;
  }
  Scene *scene = CTX_data_scene(C);
  SET_FLAG_FROM_TEST(base->flag, hide, BASE_HIDDEN);
  BKE_view_layer_need_resync_tag(CTX_data_view_layer(C));
  DEG_id_tag_update(&scene->id, ID_RECALC_BASE_FLAGS);
  WM_event_add_notifier(C, NC_SCENE | ND_OB_SELECT, scene);
}

/** `objects` selected alone, the last one active (as Blender's Transfer Mode makes its target
 * the active object, `object_transfer_mode_to_base`). Object Mode is expected. */
static void select_alone(bContext *C, const std::initializer_list<Object *> objects)
{
  Scene *scene = CTX_data_scene(C);
  ViewLayer *view_layer = CTX_data_view_layer(C);
  BKE_view_layer_synced_ensure(*CTX_data_main(C), scene, view_layer);
  BKE_view_layer_base_deselect_all(*CTX_data_main(C), scene, view_layer);
  for (Object *ob : objects) {
    if (Base *base = BKE_view_layer_base_find(view_layer, ob)) {
      BKE_view_layer_base_select_and_set_active(view_layer, base);
    }
  }
  DEG_id_tag_update(&scene->id, ID_RECALC_SELECT);
  WM_event_add_notifier(C, NC_SCENE | ND_OB_SELECT, scene);
  WM_event_add_notifier(C, NC_SCENE | ND_OB_ACTIVE, scene);
}

/** Every mesh of the view layer hidden as its eye says; `sculpted` always shows. */
static void eyes_apply(bContext *C, Object *sculpted)
{
  Scene *scene = CTX_data_scene(C);
  ViewLayer *view_layer = CTX_data_view_layer(C);
  if (scene == nullptr || view_layer == nullptr) {
    return;
  }
  BKE_view_layer_synced_ensure(*CTX_data_main(C), scene, view_layer);
  for (Base &base : *BKE_view_layer_object_bases_get(view_layer)) {
    if (base.object && base.object->type == OB_MESH) {
      base_hide(C, &base, base.object != sculpted && eye_shut_property(base.object));
    }
  }
}

/** Sculpt Mode leaves the object it is on. */
static void leave_sculpted(bContext *C)
{
  Object *last = CTX_data_active_object(C);
  if (last != nullptr && last->mode != OB_MODE_OBJECT) {
    set_mode(C, "OBJECT");
  }
}

/** `ob` shown, selected alone, in Sculpt Mode; the other meshes as their eyes say. */
static void take_sculpted(bContext *C, Object *ob)
{
  eyes_apply(C, ob);
  select_alone(C, {ob});
  set_mode(C, "SCULPT");
}

Object *object_sculpted(const bContext *C)
{
  Object *ob = CTX_data_active_object(C);
  return (ob && ob->type == OB_MESH && (ob->mode & OB_MODE_SCULPT)) ? ob : nullptr;
}

bool object_sculpt(bContext *C, Object *ob)
{
  if (!sculptable(C, ob)) {
    return false;
  }
  if (ob == object_sculpted(C)) {
    return true;
  }
  /* Blender names this step by the mode's own operator too (`object_transfer_mode_to_base`). */
  OneUndoStep step(C, "Sculpt Mode");
  leave_sculpted(C);
  take_sculpted(C, ob);
  step.done = true;
  return true;
}

Object *object_duplicate_and_sculpt(bContext *C, Object *ob)
{
  if (!sculptable(C, ob)) {
    return nullptr;
  }
  OneUndoStep step(C, "Duplicate Objects");
  leave_sculpted(C);
  /* The operator works on what is selected and shown. */
  if (Base *base = object_base(C, ob)) {
    base_hide(C, base, false);
  }
  select_alone(C, {ob});
  const bool duplicated = call_operator(
      C, "OBJECT_OT_duplicate", wm::OpCallContext::ExecDefault, [](PointerRNA &p) {
        RNA_boolean_set(&p, "linked", false);
      });
  Object *copy = duplicated ? CTX_data_active_object(C) : nullptr;
  if (copy == ob) {
    copy = nullptr;
  }
  /* The copy's eye is open, whatever the original's says. */
  if (copy) {
    eye_shut_property_set(copy, false);
  }
  step.done = true;
  take_sculpted(C, copy ? copy : ob);
  return copy;
}

bool object_combine(bContext *C, Object *source, Object *target)
{
  if (source == target || !sculptable(C, source) || !sculptable(C, target)) {
    return false;
  }
  OneUndoStep step(C, "Join");
  leave_sculpted(C);
  /* Join works on what is selected and shown; the target is the active object. */
  for (Object *ob : {source, target}) {
    if (Base *base = object_base(C, ob)) {
      base_hide(C, base, false);
    }
  }
  select_alone(C, {source, target});
  const bool joined = call_operator(
      C, "OBJECT_OT_join", wm::OpCallContext::ExecDefault, [](PointerRNA & /*p*/) {});
  step.done = true;
  take_sculpted(C, target);
  return joined;
}

bool object_delete(bContext *C, Object *ob, Object *next)
{
  if (!sculptable(C, ob)) {
    return false;
  }
  if (next == ob || !sculptable(C, next)) {
    next = nullptr;
  }
  OneUndoStep step(C, "Delete");
  leave_sculpted(C);
  /* Delete works on what is selected and shown. */
  if (Base *base = object_base(C, ob)) {
    base_hide(C, base, false);
  }
  select_alone(C, {ob});
  /* (Exec: Blender's confirmation is the invoke's.) */
  const bool deleted = call_operator(
      C, "OBJECT_OT_delete", wm::OpCallContext::ExecDefault, [](PointerRNA &p) {
        RNA_boolean_set(&p, "use_global", false);
      });
  step.done = true;
  if (!deleted) {
    take_sculpted(C, ob);
    return false;
  }
  if (next) {
    take_sculpted(C, next);
  }
  else {
    eyes_apply(C, nullptr);
  }
  return true;
}

/** The loose parts of a mesh, as Separate, By Loose Parts, finds them (parts joined by no edge;
 * a vertex alone is a part too): each vertex's part, numbered from 0 in the order of the
 * parts' first vertices. \return how many parts. */
static int mesh_parts(const Mesh &mesh, Array<int> &r_part_of_vert)
{
  r_part_of_vert.reinitialize(mesh.verts_num);
  DisjointSet<int> parts(mesh.verts_num);
  for (const int2 &edge : mesh.edges()) {
    parts.join(edge[0], edge[1]);
  }
  Map<int, int> number_of_root;
  for (int v = 0; v < mesh.verts_num; v++) {
    r_part_of_vert[v] = number_of_root.lookup_or_add(parts.find_root(v), number_of_root.size());
  }
  return int(number_of_root.size());
}

/** The mesh of `ob` keeps the vertices of part `keep` alone (with their edges and faces),
 * through a BMesh as Separate goes, which carries the Multires displacement of the faces kept
 * (#CD_MDISPS) over; the levels stay in the modifier. Object Mode is expected. */
static void mesh_keep_part(Main *bmain, Object *ob, const Span<int> part_of_vert, const int keep)
{
  Mesh *mesh = id_cast<Mesh *>(ob->data);
  BMeshCreateParams create_params{};
  create_params.use_toolflags = true;
  BMesh *bm = BM_mesh_create(&bm_mesh_allocsize_default, &create_params);
  BMeshFromMeshParams from_mesh_params{};
  from_mesh_params.calc_face_normal = true;
  from_mesh_params.calc_vert_normal = true;
  BM_mesh_bm_from_me(bm, mesh, &from_mesh_params);
  BM_mesh_elem_table_ensure(bm, BM_VERT);
  Vector<BMVert *> gone;
  for (const int v : part_of_vert.index_range()) {
    if (part_of_vert[v] != keep) {
      gone.append(BM_vert_at_index(bm, v));
    }
  }
  for (BMVert *v : gone) {
    BM_vert_kill(bm, v);
  }
  BMeshToMeshParams to_mesh_params{};
  to_mesh_params.calc_object_remap = true;
  BM_mesh_bm_to_me(bmain, bm, mesh, &to_mesh_params);
  BM_mesh_free(bm);
  DEG_id_tag_update(&mesh->id, ID_RECALC_GEOMETRY_ALL_MODES);
}

bool object_separate(bContext *C, Object *ob, FunctionRef<void(Span<Object *> parts)> place)
{
  if (!sculptable(C, ob)) {
    return false;
  }
  Array<int> part_of_vert;
  const int parts_num = mesh_parts(*id_cast<const Mesh *>(ob->data), part_of_vert);
  if (parts_num < 2) {
    return false;
  }
  Main *bmain = CTX_data_main(C);
  OneUndoStep step(C, "Separate");
  /* Object Mode first: Sculpt Mode's levels are written to the mesh's data as it leaves. */
  leave_sculpted(C);
  if (Base *base = object_base(C, ob)) {
    base_hide(C, base, false);
  }
  /* Not Blender's Separate operator: it clears the mesh before it copies the object, and the
   * copies' Multires then falls to the empty mesh's level 0 (`multiresModifier_sync_levels_ex`
   * in the copy), their sculpted detail lost (probed 12-03). So as a person would do it with
   * Blender's own tools: Duplicate Objects for each part but the first (the copy keeps the
   * Multires and its displacement), then each object keeps its own part. */
  Vector<Object *> parts;
  for (int part = 1; part < parts_num; part++) {
    select_alone(C, {ob});
    const bool duplicated = call_operator(
        C, "OBJECT_OT_duplicate", wm::OpCallContext::ExecDefault, [](PointerRNA &p) {
          RNA_boolean_set(&p, "linked", false);
        });
    Object *copy = duplicated ? CTX_data_active_object(C) : nullptr;
    if (copy == nullptr || copy == ob || copy->data == ob->data) {
      break;
    }
    mesh_keep_part(bmain, copy, part_of_vert, part);
    /* A part's eye is open, whatever the original's says (as a duplicate's). */
    eye_shut_property_set(copy, false);
    parts.append(copy);
  }
  const bool separated = !parts.is_empty();
  if (separated) {
    mesh_keep_part(bmain, ob, part_of_vert, 0);
    DEG_relations_tag_update(bmain);
    if (place) {
      place(parts);
    }
  }
  step.done = separated;
  take_sculpted(C, ob);
  return separated;
}

bool object_eye_shown(const bContext *C, Object *ob)
{
  Base *base = object_base(C, ob);
  if (base == nullptr) {
    return false;
  }
  return !eye_shut_property(ob);
}

bool object_eye_set(bContext *C, Object *ob, const bool shown)
{
  if (object_base(C, ob) == nullptr) {
    return false;
  }
  eye_shut_property_set(ob, !shown);
  eyes_apply(C, object_sculpted(C));
  WM_event_add_notifier(C, NC_SCENE | ND_OB_SELECT, CTX_data_scene(C));
  return true;
}

void objects_eyes_apply(bContext *C)
{
  eyes_apply(C, object_sculpted(C));
}

/** \} */

void undo_push_scene_change(bContext *C, const char *name, FunctionRef<bool()> change)
{
  OneUndoStep step(C, name);
  step.done = change();
}

}  // namespace blender::ed::sharit_sculpt
