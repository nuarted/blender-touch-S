/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas: development checks of the native rows (the live node bodies, the
 * node inspector), for device runs that scripts drive (a script can't touch a UIKit control).
 * Objective-C++ only.
 */

#pragma once

#import <UIKit/UIKit.h>

namespace blender::ed::sharit::node {

/** The texts of the labels under `view` and its controls, hidden ones left out. */
void dev_walk(UIView *view, NSMutableArray<NSString *> *texts, NSMutableArray<UIControl *> *controls);
/** A control's size on screen in points, how high its touch area is there, and whether a touch at
 * its middle reaches it. */
NSString *dev_touch(UIControl *control);
/** What `view` shows: "texts [a | b]" and a line per control (its class, accessibility label,
 * #dev_touch), each line starting with `indent`. */
NSString *dev_view_lines(UIView *view, NSString *indent);
/** Flips the first switch under `view` through the control's own value-changed action, as a tap
 * does; says what it did, or nil when there is no switch. */
NSString *dev_toggle_first_switch(UIView *view);
/** Opens or closes the section titled `title` under `view` through its header's own action, as a
 * tap does; says what it did, or nil when no section has that title. */
NSString *dev_toggle_section(UIView *view, NSString *title);
/** Types `text` into the text field labelled `label` under `view` and ends the edit, as Return
 * does (the field's own editing-ended action); says what it did, or nil without such a field. */
NSString *dev_type_text(UIView *view, NSString *label, NSString *text);

}  // namespace blender::ed::sharit::node
