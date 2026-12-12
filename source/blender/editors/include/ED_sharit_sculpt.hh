/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's sculpting actions (plan decision 33, step 6a): what a sculpting control does, once,
 * for every interface that has such a control. The SHARiT style's controls and pie
 * (`wm_ios_native_ui.cc`) and Touch's controls call the same functions, so the two styles can
 * not drift apart.
 *
 * Each one acts on the context's window, 3D view and active object as Blender's own operators
 * do: the caller sets the context (the area and region of the 3D view) first.
 */

#pragma once

#include <string>

#include "BLI_function_ref.hh"
#include "BLI_span.hh"

namespace blender {

struct bContext;
struct Object;

namespace ed::sharit_sculpt {

/* Multires.
 *
 * Each is whole, as one of Blender's operators is: it pushes one undo step of its own when it
 * did something (the name is given with each), so no caller pushes another. Each returns
 * whether it acted; when it could not, nothing was changed and no step was pushed (a reason
 * Blender's own operator gives is in Blender's reports). #multires_set_level pushes no step:
 * it is a property being set, see there. */

/** One more subdivision level (Catmull-Clark). An object without a Multires modifier gets one
 * first, in the same step. Undo step: "Multires Subdivide" (Blender's). */
bool multires_divide(bContext *C, Object *ob);
/** The level being sculpted and shown: the modifier's `sculpt_levels` and `levels`, both,
 * clamped to the levels there are, each through RNA with its update. Nothing else is done.
 * No undo step, and the caller pushes none either: a property edited in Sculpt Mode is not an
 * undo step in Blender (#ED_undo_is_legacy_compatible_for_property), and a step forced there
 * after a stroke is one Undo that does nothing. \return false without a Multires modifier, and
 * when both are on that level already (nothing is written then). */
bool multires_set_level(bContext *C, Object *ob, int level);
/** Rebuilds the levels under a dense mesh, one level at a time, staying on the level shown. An
 * object without a Multires modifier gets one first; if nothing can be rebuilt it is taken off
 * again. Undo step: "Rebuild Lower Subdivisions" (Blender's name for its operator). */
bool multires_reconstruct(bContext *C, Object *ob);
/** Deletes the levels above the one being sculpted. Does nothing on the highest level or
 * without a Multires modifier. Undo step: "Delete Higher Levels" (Blender's). */
bool multires_delete_higher(bContext *C, Object *ob);
/** The level being sculpted becomes the base: the levels under it are deleted. SHARiT's own
 * (Blender has no such operator). Does nothing on level 0 or without a Multires modifier.
 * Undo step: "Delete Lower Levels". */
bool multires_delete_lower(bContext *C, Object *ob);

/* The active brush. */

enum class BrushValue {
  /** Blender's `Brush.size`: pixels across the brush (the unified one where Blender uses it).
   * Set on a Grease Pencil draw brush whose size is locked to the scene (#brush_size_is_scene),
   * the size it draws at (`Brush.unprojected_size`) follows by the same ratio. */
  Size,
  /** Blender's `Brush.strength`. */
  Strength,
  /** How soft the brush's edge is: 1 fully soft, 0 a hard edge (one minus `Brush.hardness`). */
  Falloff,
};

/** A brush value's limits, read from Blender's own property: `hard` is what the brush may hold
 * (a typed or set value), `soft` what a dial, a slider or a stick sweeps. */
struct BrushValueRange {
  double hard_min = 0.0;
  double hard_max = 0.0;
  double soft_min = 0.0;
  double soft_max = 0.0;
};

/** \return false when there is no brush. */
bool brush_value_range(bContext *C, BrushValue which, BrushValueRange *r_range);
/** (-=S=- sculpt, 12-09) The active brush draws at a size kept in the scene, not in pixels: a
 * Grease Pencil draw brush in Draw Mode with its size locked to the scene. */
bool brush_size_is_scene(bContext *C);
/** Sets a value of the active paint mode's brush (the unified one where Blender uses it), within
 * the property's hard range. \return false when there is no brush. */
bool brush_value_set(bContext *C, BrushValue which, double value);
/** \return false when there is no brush. */
bool brush_value_get(bContext *C, BrushValue which, double *r_value);

/* Symmetry. */

/** Toggles the active mesh's mirror axis, 'X', 'Y' or 'Z'. */
void symmetry_toggle(bContext *C, Object *ob, char axis);
/**
 * -=S=- (12-09, the user: "if I just tap it, I want it to automatically just go to X symmetry,
 * because that's what I'm doing 99% of the time with symmetry"): a tap on a Symmetry button, in
 * either interface style. `on`: the mesh's mirror comes on, in X, or in the axes it had when a
 * tap last switched it off (kept by mesh for this session, so Y or Z chosen in the button's
 * options come back); else all three go off and are remembered. A mesh that already is as asked
 * is left alone.
 */
void symmetry_tap(bContext *C, Object *ob, bool on);

/* Tools and brushes. */

/** Makes a tool the active one, remembering the one before it for #tool_previous. */
void tool_set(bContext *C, Object *ob, const char *idname);
/** Back to the tool used before the current one in the object's mode.
 * \return false when there is none. */
bool tool_previous(bContext *C, Object *ob);
/** The tool #tool_previous would go to in the object's mode (empty: none). */
std::string tool_previous_idname(const Object *ob);
/** Makes a brush asset the active brush, and the brush tool the active tool.
 * `library_type`: the asset library type's identifier (empty: "ESSENTIALS"). */
void brush_asset_activate(bContext *C,
                          const char *library_type,
                          const char *library_identifier,
                          const char *relative_identifier);

/* The objects of a sculpture (the SHARiT style's Objects panel).
 *
 * The caller sets the context to the 3D view (window, area, region), as for the multires
 * actions. Each of the five whole actions is one undo step of its own, named as Blender names
 * the operator that does the work, and keeps the state before it as the multires actions do, so
 * one Undo goes back whatever the step before was (a stroke, for one). */

/** The object in Sculpt Mode now (the active object, when it is in Sculpt Mode); else null. */
Object *object_sculpted(const bContext *C);
/** Sculpt Mode leaves the object it is on and takes `ob`: Object Mode, `ob` selected alone and
 * active, shown (see #object_eye_set), Sculpt Mode. Undo step: "Sculpt Mode". \return false,
 * nothing changed, when `ob` is not an editable mesh object of the view layer; true and nothing
 * done when it is the one being sculpted already. */
bool object_sculpt(bContext *C, Object *ob);
/** Blender's Duplicate Objects (a full copy, not linked) of `ob` alone; the copy is then the one
 * sculpted. Undo step: "Duplicate Objects". \return the copy, null when it could not be made. */
Object *object_duplicate_and_sculpt(bContext *C, Object *ob);
/** Blender's Join: `source` goes into `target`, which keeps its name, origin and modifiers and
 * is then the one sculpted. Undo step: "Join". \return false, nothing changed, when either is
 * not an editable mesh object of the view layer, or they are the same object. */
bool object_combine(bContext *C, Object *source, Object *target);
/** Blender's Delete of `ob` (Object Mode's, this object alone). `next` is then the one
 * sculpted (the caller's choice: in the Objects panel the row below, else the row above); with
 * none (null, `ob` itself, or not an editable mesh of the view layer), Object Mode. No
 * confirmation: one Undo brings `ob` back, sculpted. Undo step: "Delete". \return false, nothing
 * changed, when `ob` is not an editable mesh object of the view layer. */
bool object_delete(bContext *C, Object *ob, Object *next);
/** Blender's Separate, By Loose Parts, on the whole mesh of `ob` (each part a new object with
 * its modifiers, Multires levels and sculpted detail kept); `ob` keeps its name and one part,
 * and is sculpted again. `place`, when given, gets the new parts (in Blender's order, eyes open)
 * and runs inside the same undo step: where the caller puts them lands in it. Undo step:
 * "Separate". \return false, nothing changed and no step, when `ob` is in one piece or is not an
 * editable mesh object of the view layer. */
bool object_separate(bContext *C, Object *ob, FunctionRef<void(Span<Object *> parts)> place);
/** What the row's eye shows: false when its eye is shut (the custom property
 * "sharit_objects_eye_off", present and true; SHARiT's own, saved with the file), or when the
 * object is not in the view layer. */
bool object_eye_shown(const bContext *C, Object *ob);
/** The eye: writes "sharit_objects_eye_off" and applies the eyes' rule (#objects_eyes_apply).
 * No undo step. \return false when `ob` is not in the view layer. */
bool object_eye_set(bContext *C, Object *ob, bool shown);
/** The eyes' rule: every mesh of the view layer hidden (Blender's hide in the view layer) as
 * its eye says; the object being sculpted always shows. #object_sculpt and the other two
 * actions apply it themselves. */
void objects_eyes_apply(bContext *C);

/**
 * One undo step named `name` for a discrete change made by ONE TAP to data outside the sculpted
 * mesh's own (a folder made, an eye set, an object moved into a folder, renamed): `change` is
 * run inside it and says whether it changed something; the step is pushed only then.
 *
 * In Sculpt Mode a step pushed after a stroke is one Undo that does nothing (the file step it is
 * loads the file step before it, and before it is the stroke's own): so the state before the
 * change is kept first as a skipped file step, as the multires and object actions do. That
 * costs one file write (about 80 ms on 1.5 M faces, measured 12-03).
 *
 * NOT for a drag or a field's value (a property set in Sculpt Mode is no undo step in Blender,
 * and the cost would be under the finger): those push nothing. The master's rule, 12-03.
 */
void undo_push_scene_change(bContext *C, const char *name, FunctionRef<bool()> change);

}  // namespace ed::sharit_sculpt

}  // namespace blender
