/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * The SHARiT style's sculpting rail (`sharit_sculpt_rail.mm`): three glass toggle buttons at
 * the right edge of the 3D view, top to bottom Objects, Divide, Brush. Each opens its panel to
 * the left of the rail; any number may be open, stacked top-down in the rail's order.
 *
 * A panel is one UIView subclass in its own file. The rail finds it BY ITS CLASS NAME at run
 * time, so a panel's file includes this header and nothing of the rail's, the rail's file
 * includes nothing of a panel's, and each builds and lands without the others (a panel whose
 * class is not in the build shows as an empty glass with its name).
 *
 * THE KEEP FUNCTION: an object file holding only a class found by name is left out of the app by
 * the linker (the libraries are static and the app is not linked with -ObjC; the patch builds
 * clean and the class is simply missing, so the button opens the empty card). So each panel file
 * defines a no-op function and a file of its own worker that is always linked calls it once
 * (sculpt: `sculpt_divide_panel_keep()` from `sharit_sculpt_matcap.cc`). The rail's test
 * `test_the_three_panels_are_in_the_app_and_open_as_themselves` checks all three are there.
 *
 *   Objects   class `SHSculptObjectsPanel`   `sharit_sculpt_objects.mm`   (editors)
 *   Divide    class `SHSculptDividePanel`    `sharit_sculpt_divide.mm`    (sculpt)
 *   Brush     class `SHSculptBrushPanel`     `sharit_sculpt_brush.mm`     (interface)
 *
 * What the rail does for a panel: makes it with `-init` the first time its button is tapped
 * (and keeps it while the rail lives: closed, it is only taken out of the view tree), puts it
 * in a card that is a part of Touch's dock (its glass, `sharit_host_glass`; the content clipped
 * to the glass's rounded shape), where Touch's dock goes and as wide, gives it its frame, and
 * calls #refreshWithContext: while it is open. The rail is Touch's right column; open panels
 * stack top-down with the dock's gap, each as tall as it asks, sharing only when short
 * (`notes/sharit_sculpt_rail_glass.md`).
 *
 * What a panel does: draws NO background of its own (the card is the glass), lays its controls
 * out inside its bounds with what Touch's Outliner and Properties use for the same thing, scrolls
 * inside itself when its content is taller, and reads from Blender in its refresh. Lay out by
 * the bounds: #k_panel_width wide, narrower on a window without the room.
 */

#pragma once

#ifdef __OBJC__

#  import <UIKit/UIKit.h>

namespace blender {
struct bContext;
}

/** A panel of the rail. All of it on the main thread. */
@protocol SHSculptRailPanel <NSObject>

/**
 * Reads from Blender and sets the controls. Called with the main context right after the panel
 * opens, then about five times a second while it is open, and at once after
 * #blender::ed::sharit::sculpt_rail::refresh_soon. Never while it is closed.
 *
 * Reading only: the context names no editor here. Read through `door::read` /
 * `door::Scope(C, door::Where::main_view(SPACE_VIEW3D))` when a read needs the 3D view. Every
 * change goes through the door (`door::run(door::Where::main_view(SPACE_VIEW3D), ...)`), never
 * from here and never straight from a control's action. Keep nothing of Blender's between two
 * calls but names (`sharit_keys.hh`): pointers are freed between frames.
 *
 * Cheap when nothing changed: compare what was read with what is shown before touching views.
 */
- (void)refreshWithContext:(blender::bContext *)C;

/**
 * The height the panel wants at `width` (its content's own height, with its margins). The rail
 * asks after each refresh and whenever the room changes, and makes the card that tall. The panel
 * may be given LESS (a short window, other panels open above or below it, never past the dock's
 * bottom): it must then scroll inside itself, never draw outside its bounds. Never more.
 */
- (CGFloat)heightForWidth:(CGFloat)width;

@optional

/**
 * Not used any more (every card is the dock's width, #k_panel_width): kept so a panel built
 * against the earlier header still builds.
 */
- (CGFloat)panelWidth;

@end

namespace blender::ed::sharit::sculpt_rail {

/** A panel's width in points, margins included: the card is a part of Touch's dock and as wide
 * as the dock (`sharit_screen_frame.cc`, the dock's `width`; the user, 12-03: the rail's panels
 * are Touch's dock parts in look and size). Narrower only on a window without the room. */
constexpr CGFloat k_panel_width = 340.0;
/** The margin a panel keeps inside its bounds on every side, so the three line up. */
constexpr CGFloat k_panel_margin = 10.0;
/** A row's height and the gap between rows, as Touch's modifier card has them. */
constexpr CGFloat k_row_height = 44.0;
constexpr CGFloat k_row_gap = 6.0;

/** The order of the rail, and of the open panels beside it. */
enum class Panel { Objects = 0, Divide = 1, Brush = 2 };

/** Asks for every open panel's refresh on the next run-loop turn (after the door has run what
 * waits): call it at the end of a control's action so the panel shows the result at once instead
 * of at the next fifth of a second. Any thread. */
void refresh_soon();

/** Opens or closes a panel as its button does (for a panel that closes itself, and for tests'
 * set-up). Main thread. */
void panel_set_open(Panel panel, bool open);
bool panel_is_open(Panel panel);

}  // namespace blender::ed::sharit::sculpt_rail

#endif /* __OBJC__ */

namespace blender::ed::sharit {

/** The rail is what the SHARiT style shows at the right of the 3D view now (the style is on and
 * the development switch `sculpt_rail_off_` is not set). While true, the SHARiT style's older
 * right-side controls (the subdivision panel of `wm_ios_native_ui.cc`) stay hidden. Also
 * declared in `ED_sharit_sculpt_rail.hh` for code outside this folder. */
bool sculpt_rail_shown();

/** The rail's part of the main loop (`main_loop_tick`). */
void sculpt_rail_tick(blender::bContext *C);

}  // namespace blender::ed::sharit
