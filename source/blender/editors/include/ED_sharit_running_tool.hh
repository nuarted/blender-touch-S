/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * Touch: the tool that runs (a modal operator with a key list in the status bar), read from
 * Blender for the input table's running-tool rows and for the native bar that stands in for
 * its keys (T3). See `sharit/sharit_running_tool.cc`.
 */

#pragma once

#include <string>

#include "BLI_vector.hh"

namespace blender {
struct wmWindow;
struct bContext;
}  // namespace blender

namespace blender::ed::sharit::running_tool {

/** How a touch in the view serves the running tool. */
enum class Kind {
  /** No tool runs that the bar serves (or the bar is not there: not Touch's frame); also a
   * tool whose clicks are its own (Knife: each click adds a cut). */
  None = 0,
  /** A press would confirm it and it reads the pointer's travel: a drag moves its value. */
  Value,
  /** As #Value, and it lists the pointer's position as a choice of its own (Loop Cut's ring):
   * a tap or a drag points. */
  Point,
};

enum class EntryKind {
  /** A key: a tap presses it (a toggle shows `on`; a choice shows its value in its name). */
  Key,
  /** A key that acts while held (Ctrl, Shift, Alt): the button holds it. */
  Hold,
  /** Two keys or the wheel: one step down, one step up. */
  Stepper,
};

struct Entry {
  EntryKind kind = EntryKind::Key;
  /** Blender's name for the key, as its status bar shows it. */
  std::string label;
  /** The status bar shows it lit (a toggle that is on). */
  bool on = false;
  /** The event to send (#Stepper: the step up), a `wmEvent` type, and the step down. */
  short type = 0;
  short type_down = 0;
  /** `KM_SHIFT` and the like held with it. */
  uint8_t modifier = 0;
};

struct Tool {
  Kind kind = Kind::None;
  /** The operator's `idname`, for the bar's accessibility. */
  std::string idname;
  /** One of Blender's own operators (not one written in Python). */
  bool blender_own = false;
  /** It takes typed numbers (asked of Blender's number input itself, `numinput.cc`): the bar
   * has a Value field. With more than one value (Move's X, Y, Z): which one a typed number is
   * for, and how many there are. */
  bool numbers = false;
  int number_index = 0;
  int number_count = 1;
  /** The unit of that value (`B_UNIT_LENGTH`, `B_UNIT_ROTATION`, ...), for the pad's unit keys. */
  int number_unit = 0;
  /** Blender's own text for that value (what its number input holds); empty when nothing is
   * typed for it. */
  std::string number_text;
  Vector<Entry> entries;
};

/** The tool that runs in \a win, none while Touch's frame is not up. */
Tool read(const bContext *C, const wmWindow *win);

/** Only its #Kind (cheap enough to ask at every touch). */
Kind kind(const wmWindow *win);

/**
 * For the door, before a native control starts an operator in the view the context names (its
 * window, area and region set): puts Blender's cursor where a tool that reads the pointer's
 * distance from the selection's middle (Bevel, Inset, Scale: `edbm_inset_invoke`) should start
 * from, so that "more" is always the same way: a fixed distance to the right of that middle as
 * the view shows it, at its height, inside the region. A drag to the right is then away from
 * the middle (Bevel wider), to the left nearer (Inset thicker). Without a middle on screen:
 * three quarters across the region, half way up. The middle is the one the tools themselves
 * use (`ed::transform::calculateTransformCenter`, median). Does nothing outside Touch's frame.
 */
void start_cursor_place(bContext *C);

/** Once every turn of Blender's loop: shows Touch's bar for the tool that runs, keeps it as
 * the tool's list says, takes it away when the tool ends. */
void bar_tick(bContext *C);

/** The bar is on screen. */
bool bar_shown();

}  // namespace blender::ed::sharit::running_tool

namespace blender {
/** #running_tool::kind as a number, for the window manager's input table. */
int ED_sharit_running_tool_kind(const wmWindow *win);
/** What two fingers are while an operator runs modally (#running_tool::two_fingers): 1 a
 * transform in a 3D view that navigates with Alt, 2 Fly or Walk, else 0. For the input table. */
int ED_sharit_running_tool_two_fingers(const wmWindow *win);
}  // namespace blender
