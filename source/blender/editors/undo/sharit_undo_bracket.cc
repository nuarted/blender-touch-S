/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edundo
 *
 * Development: keeps a device test's own undo steps out of the user's undo history.
 *
 * The GPU-vs-CPU checker (`sharit_parallel/tools/check_body.py`) sculpts on objects it makes and
 * removes again. Its strokes push undo steps (sculpt steps, and a memfile step before them that
 * holds the check's objects), so Undo after a check brought those objects back. Blender has no
 * script call that removes undo steps, hence this internal operator:
 *
 * - `ed.sharit_undo_bracket(action='BEGIN')` remembers the active undo step and holds the step
 *   and memory limits for ten minutes at a time (BEGIN and each TRIM renew it; a test that
 *   stops without END can't leave them off) (so the test's steps can't push the user's oldest steps out).
 * - `action='TRIM'` frees every step pushed since (a long test calls it between its cases, which
 *   also bounds its memory).
 * - `action='END'` trims, lets the limits go and reports the history's size, which must be what
 *   it was at BEGIN.
 *
 * The test must have put the scene back before END: the remembered step becomes the active one
 * again, as if the test never ran. Redo steps that were ahead of the active step at BEGIN are
 * lost with the test's first push, as with any new action after an undo.
 *
 * `action='CLEAR_SCULPT_BRUSH'` is for the same tests' cleanup: the scene's sculpt brush and its
 * asset reference back to none (no script call does it), for a scene that had no sculpt brush.
 *
 * Each call reports one line (a script reads it from the operator's printed report); a call that
 * can't keep its promise fails with an error and leaves the history alone.
 */

#ifdef WITH_APPLE_CROSSPLATFORM

#  include "BLI_listbase.hh"
#  include "BLI_time.hh"

#  include "DNA_scene_types.h"

#  include "BKE_context.hh"
#  include "BKE_global.hh"
#  include "BKE_main.hh"
#  include "BKE_paint.hh"
#  include "BKE_report.hh"
#  include "BKE_undo_system.hh"

#  include "ED_undo.hh"

#  include "RNA_access.hh"
#  include "RNA_define.hh"

#  include "WM_api.hh"
#  include "WM_types.hh"

namespace blender {

namespace {

enum class BracketAction { Begin = 0, Trim = 1, End = 2, ClearSculptBrush = 3 };

struct Bracket {
  bool open = false;
  /** The stack the bracket was opened on, and its active step then (null: an empty stack). */
  const UndoStack *stack = nullptr;
  UndoStep *mark = nullptr;
  /** The stack's memfile state then (Main matches it again once the test has cleaned up). */
  UndoStep *active_memfile = nullptr;
  /** Steps up to and including the mark. */
  int steps_before = 0;
  /** Steps freed so far. */
  int dropped = 0;
};

Bracket g_bracket;

/** How long the step limits stay held after BEGIN or a TRIM (a device test must give up within
 * 5 minutes of no progress, and trims before each of its cases). */
constexpr double LIMITS_HOLD_SECONDS = 600.0;

bool step_in_stack(const UndoStack &ustack, const UndoStep *step)
{
  for (const UndoStep *us = ustack.steps.first(); us; us = us->next) {
    if (us == step) {
      return true;
    }
  }
  return false;
}

int steps_up_to(const UndoStack &ustack, const UndoStep *step)
{
  int count = 0;
  for (const UndoStep *us = ustack.steps.first(); us; us = us->next) {
    count++;
    if (us == step) {
      break;
    }
  }
  return count;
}

int steps_total(const UndoStack &ustack)
{
  int count = 0;
  for (const UndoStep *us = ustack.steps.first(); us; us = us->next) {
    count++;
  }
  return count;
}

/** False when the bracket can't be closed on this stack as promised (with the reason). */
bool bracket_valid(const UndoStack &ustack, const char **r_why)
{
  if (!g_bracket.open) {
    *r_why = "no bracket is open (BEGIN wasn't called)";
    return false;
  }
  if (g_bracket.stack != &ustack) {
    *r_why = "the undo stack was replaced since BEGIN";
    return false;
  }
  if (ustack.step_init != nullptr) {
    *r_why = "an undo step is being recorded";
    return false;
  }
  if (ustack.group_level != 0) {
    *r_why = "an undo group is open";
    return false;
  }
  if (g_bracket.mark == nullptr) {
    return true;
  }
  if (!step_in_stack(ustack, g_bracket.mark)) {
    *r_why = "the step that was active at BEGIN is gone (a file was loaded, or history cleared)";
    return false;
  }
  /* The active step must be the mark or come after it: an undo past the mark during the test
   * left Main in an older state, which trimming wouldn't bring back. */
  bool active_after = false;
  for (const UndoStep *us = g_bracket.mark; us; us = us->next) {
    if (us == ustack.step_active) {
      active_after = true;
      break;
    }
  }
  if (!active_after) {
    *r_why = "the active step is before the one that was active at BEGIN (something was undone)";
    return false;
  }
  return true;
}

/** Frees every step after the mark and makes the mark active again. */
void bracket_trim(UndoStack &ustack)
{
  UndoStep *mark = g_bracket.mark;
  const int total = steps_total(ustack);
  if (mark == nullptr) {
    if (total > 0) {
      BKE_undosys_stack_clear(&ustack);
      g_bracket.dropped += total;
    }
  }
  else if (mark->next != nullptr) {
    /* #BKE_undosys_stack_clear_active frees the active step and all after it, then makes the
     * step before it active, stepping back over "skip" steps: the mark must not count as one
     * for the call, or it would be freed too. */
    const bool mark_skip = mark->skip;
    mark->skip = false;
    ustack.step_active = mark->next;
    BKE_undosys_stack_clear_active(&ustack);
    mark->skip = mark_skip;
    ustack.step_active = mark;
    g_bracket.dropped += total - steps_total(ustack);
  }
  ustack.step_active_memfile = (g_bracket.active_memfile &&
                                step_in_stack(ustack, g_bracket.active_memfile)) ?
                                   g_bracket.active_memfile :
                                   nullptr;
  /* The memfile steps written during the test are gone: the next push that needs the current
   * state in a memfile step writes a new one. */
  if (G_MAIN) {
    G_MAIN->is_memfile_undo_written = false;
  }
}

wmOperatorStatus sharit_undo_bracket_exec(bContext *C, wmOperator *op)
{
  if (BracketAction(RNA_enum_get(op->ptr, "action")) == BracketAction::ClearSculptBrush) {
    /* A test that entered Sculpt Mode in a scene that had no sculpt brush leaves the scene's
     * brush reference behind (a script can't clear it), and the next memfile undo links that
     * brush again: the scene's sculpt settings back to no brush. */
    Scene *scene = CTX_data_scene(C);
    if (scene && scene->toolsettings && scene->toolsettings->sculpt) {
      Paint &paint = scene->toolsettings->sculpt->paint;
      BKE_paint_brush_set(&paint, nullptr);
      /* The tool system's own memory of the brushes (it activates them again after an undo). */
      MEM_delete(paint.tool_brush_bindings.main_brush_asset_reference);
      paint.tool_brush_bindings.main_brush_asset_reference = nullptr;
      for (NamedBrushAssetReference &brush_ref :
           paint.tool_brush_bindings.active_brush_per_brush_type.items_mutable())
      {
        MEM_delete(brush_ref.name);
        MEM_delete(brush_ref.brush_asset_reference);
        MEM_delete(&brush_ref);
      }
      paint.tool_brush_bindings.active_brush_per_brush_type.clear_no_delete();
    }
    BKE_report(op->reports, RPT_INFO, "undo bracket CLEAR_SCULPT_BRUSH: done");
    return OPERATOR_FINISHED;
  }
  UndoStack *ustack = ED_undo_stack_get();
  if (ustack == nullptr) {
    BKE_report(op->reports, RPT_ERROR, "undo bracket: no undo stack");
    return OPERATOR_CANCELLED;
  }
  const BracketAction action = BracketAction(RNA_enum_get(op->ptr, "action"));

  if (action == BracketAction::Begin) {
    if (ustack->group_level != 0) {
      BKE_report(op->reports, RPT_ERROR, "undo bracket BEGIN: an undo group is open");
      return OPERATOR_CANCELLED;
    }
    bool closed_open_step = false;
    if (ustack->step_init != nullptr) {
      /* A step was begun and never pushed: a script called a sculpt or paint operator without
       * the undo flag (the step is then only pushed by the next undo push). No operator runs
       * while a script does, so nothing is still recording into it: it is pushed now, as
       * Blender's next push would, and belongs to the history from before the test. Left open,
       * the test's first stroke would take it over, with another object's data in it. */
      BKE_undosys_step_push(ustack, C, nullptr, UndoEncodeHints::None);
      closed_open_step = true;
      if (ustack->step_init != nullptr) {
        BKE_report(op->reports, RPT_ERROR, "undo bracket BEGIN: an open undo step can't be closed");
        return OPERATOR_CANCELLED;
      }
    }
    const char *why = "";
    const bool reopened = g_bracket.open && bracket_valid(*ustack, &why);
    if (!reopened) {
      /* (A bracket left open by a test that stopped mid-way and is still valid keeps its mark:
       * closing this one then drops that test's steps too.) */
      g_bracket = Bracket();
      g_bracket.open = true;
      g_bracket.stack = ustack;
      g_bracket.mark = ustack->step_active;
      g_bracket.active_memfile = ustack->step_active_memfile;
      g_bracket.steps_before = steps_up_to(*ustack, ustack->step_active);
    }
    ustack->sharit_limits_held_until = BLI_time_now_seconds() + LIMITS_HOLD_SECONDS;
    BKE_reportf(op->reports,
                RPT_INFO,
                "undo bracket BEGIN: steps=%d active='%s' redo_ahead=%d%s",
                g_bracket.steps_before,
                g_bracket.mark ? g_bracket.mark->name : "",
                steps_total(*ustack) - steps_up_to(*ustack, ustack->step_active),
                reopened ? " (an open bracket was kept)" :
                closed_open_step ? " (a step left open before was closed)" : "");
    return OPERATOR_FINISHED;
  }

  const char *name = (action == BracketAction::End) ? "END" : "TRIM";
  const char *why = "";
  if (!bracket_valid(*ustack, &why)) {
    if (action == BracketAction::End) {
      if (g_bracket.stack == ustack) {
        ustack->sharit_limits_held_until = 0.0;
      }
      g_bracket = Bracket();
    }
    BKE_reportf(op->reports, RPT_ERROR, "undo bracket %s: %s; the history is left as it is", name, why);
    return OPERATOR_CANCELLED;
  }

  bracket_trim(*ustack);
  if (action == BracketAction::Trim) {
    ustack->sharit_limits_held_until = BLI_time_now_seconds() + LIMITS_HOLD_SECONDS;
  }

  const int steps_now = steps_total(*ustack);
  const int steps_before = g_bracket.steps_before;
  const int dropped = g_bracket.dropped;
  const bool same = (steps_now == steps_before) && (ustack->step_active == g_bracket.mark);
  if (action == BracketAction::End) {
    ustack->sharit_limits_held_until = 0.0;
    g_bracket = Bracket();
  }
  if (!same) {
    BKE_reportf(op->reports,
                RPT_ERROR,
                "undo bracket %s: the history has %d steps, it had %d at BEGIN",
                name,
                steps_now,
                steps_before);
    return OPERATOR_CANCELLED;
  }
  BKE_reportf(op->reports,
              RPT_INFO,
              "undo bracket %s: steps=%d active='%s' dropped=%d",
              name,
              steps_now,
              ustack->step_active ? ustack->step_active->name : "",
              dropped);
  return OPERATOR_FINISHED;
}

}  // namespace

void ED_OT_sharit_undo_bracket(wmOperatorType *ot)
{
  static const EnumPropertyItem actions[] = {
      {int(BracketAction::Begin), "BEGIN", 0, "Begin", "Remember the active undo step"},
      {int(BracketAction::Trim), "TRIM", 0, "Trim", "Free the undo steps pushed since Begin"},
      {int(BracketAction::End), "END", 0, "End", "Trim, and let the step limits go"},
      {int(BracketAction::ClearSculptBrush),
       "CLEAR_SCULPT_BRUSH",
       0,
       "Clear Sculpt Brush",
       "The scene's sculpt settings back to no brush (a test in a scene that had none)"},
      {0, nullptr, 0, nullptr, nullptr},
  };

  ot->name = "-=S=- Undo Bracket";
  ot->description =
      "Keep a device test's undo steps out of the undo history (development, internal use only)";
  ot->idname = "ED_OT_sharit_undo_bracket";

  ot->exec = sharit_undo_bracket_exec;

  ot->flag = OPTYPE_INTERNAL;

  RNA_def_enum(ot->srna, "action", actions, int(BracketAction::Begin), "Action", "");
}

}  // namespace blender

#endif /* WITH_APPLE_CROSSPLATFORM */
