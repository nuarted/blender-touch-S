/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup wm
 *
 * SHARiT's input table (F4): what each gesture of a finger and the Apple Pencil becomes in
 * Blender, per kind of region. See `intern/wm_ios_input_table.cc`.
 */

#pragma once

/* The -=S=- input model: the iPad, and Android (`GHOST_TouchSAndroid.cc`). */
#if (WITH_APPLE_CROSSPLATFORM) || defined(WITH_GHOST_ANDROID)

#include <cstdint>

namespace blender {

struct bContext;
struct wmWindow;

/** The kind of region a touch is on, as far as the table tells them apart. */
enum eWM_IOSRegionKind {
  /** Anything not named below: the touch is the mouse. Also every region while a popup is up,
   * and an editor's edge. */
  WM_IOS_REGION_OTHER = 0,
  /** A scrollable region's empty space, or a control there a finger only taps (Blender-drawn
   * lists and panels). */
  WM_IOS_REGION_LIST,
  /** A 3D view's main region in Object, Edit or Pose Mode: a tap selects, there is a context
   * menu. */
  WM_IOS_REGION_VIEW3D_OBJECT,
  /** A 3D view's main region in another mode where a click selects (no context menu). */
  WM_IOS_REGION_VIEW3D_SELECT,
  /** A 3D view's main region where a click paints or sculpts. */
  WM_IOS_REGION_VIEW3D_PAINT,
  /** An Image/UV editor's main region while editing UVs. */
  WM_IOS_REGION_IMAGE_UV,
  /** An Image editor's main region otherwise. */
  WM_IOS_REGION_IMAGE_VIEW,
  /** A native canvas (`sharit_editor_canvas.mm`), where its client says a list is under the
   * touch (a channel list): one finger scrolls it. */
  WM_IOS_REGION_CANVAS_LIST,
  /** A native canvas where its client says nothing is under the touch that a left drag there
   * would take hold of: one finger moves the view. */
  WM_IOS_REGION_CANVAS_EMPTY,
  /** A native canvas where its client says an item is under the touch that Blender's left drag
   * takes hold of (asked of Blender's own pick): a UV, a mask point, a gizmo's handle. */
  WM_IOS_REGION_CANVAS_ITEM,
  /** A native canvas where a click paints (an Image editor in Paint mode). */
  WM_IOS_REGION_CANVAS_PAINT,

  WM_IOS_REGION_ANY = -1,
};

/** What Blender is doing in the window when the touch arrives. */
enum eWM_IOSInputState {
  WM_IOS_INPUT_IDLE = 0,
  /** A menu, popover or dialog of Blender's is open (it runs a window modal UI handler). */
  WM_IOS_INPUT_POPUP,
  /** A tool runs that Touch's bar serves (`ED_sharit_running_tool.hh`), which a press would
   * confirm and which reads the pointer's travel: Bevel's width, Inset's thickness, a move. */
  WM_IOS_INPUT_TOOL_VALUE,
  /** Such a tool that takes the pointer's place as a choice of its own (Loop Cut's ring). */
  WM_IOS_INPUT_TOOL_POINT,

  WM_IOS_INPUT_STATE_ANY = -1,
};

/** What runs modally, for the rows of two fingers (`ED_sharit_running_tool_two_fingers`). */
enum eWM_IOSRunning {
  WM_IOS_RUNNING_NONE = 0,
  /** A transform in a 3D view that navigates with Alt held. */
  WM_IOS_RUNNING_TRANSFORM_ALT = 1,
  /** Fly or Walk. */
  WM_IOS_RUNNING_FLY_WALK = 2,
};

/**
 * The table: the #GHOST_TIOSInputAction for a #GHOST_TIOSPointer's #GHOST_TIOSGesture on a kind
 * of region. \a native_style: the SHARiT style (interface style 2), else Desktop and Touch.
 * The table names Blender events only, never an operator: what an event does is the keymap's.
 * (The Pencil's barrel is the one exception: with the pie system on its rows name the pie's
 * two actions, which are SHARiT's own.)
 * \a pie_on: the pie system is on (the SHARiT style and Touch). \a setting_ignore: iPadOS's own
 * setting for this gesture of the Pencil's barrel says Ignore. Both are read by the barrel's
 * rows only. \a running: what runs modally (#eWM_IOSRunning), read by two fingers' rows only.
 */
int WM_ios_input_action(int pointer,
                        int gesture,
                        eWM_IOSRegionKind kind,
                        eWM_IOSInputState state,
                        bool native_style,
                        bool pie_on = false,
                        bool setting_ignore = false,
                        int running = WM_IOS_RUNNING_NONE);

/** True when some row of \a gesture depends on the kind of region or the state (so the caller
 * has to find them out); false when every row of it holds everywhere. */
bool WM_ios_input_gesture_asks_region(int gesture);

/**
 * A key of a running tool pressed from Touch's bar (T3): the event a keyboard's key would make,
 * added to \a win's queue. \a type: a `wmEvent` key type, or a wheel type (then \a press only).
 * \a modifier: `KM_SHIFT` and the like held with it. A modifier key itself (Ctrl, Shift, Alt)
 * stays down in the window's event state between its press and its release.
 * Call it inside Blender's event handling (a queued action), not from a touch handler.
 */
void WM_ios_input_send_key(wmWindow *win, short type, bool press, uint8_t modifier);

/**
 * The gizmo a pointer at \a mval (pixels of the context's region) would take hold of, by
 * Blender's own pick (`wm_gizmomap_highlight_find`: what a mouse's move asks before it lights a
 * handle): the idname of its group's type, or null when no handle is there. Read only: nothing
 * is lit or started. For a native canvas to say that an item is under a touch.
 */
const char *WM_ios_gizmo_group_at(bContext *C, const int mval[2]);

}  // namespace blender

#endif /* WITH_APPLE_CROSSPLATFORM || WITH_GHOST_ANDROID */
