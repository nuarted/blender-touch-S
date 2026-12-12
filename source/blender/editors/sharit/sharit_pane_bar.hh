/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * The native bar along the top of a pane in Touch (`sharit_pane_bar.mm`): the drawer's editor,
 * and an editor the user put full screen.
 */

#pragma once

#ifdef __OBJC__
#  import <UIKit/UIKit.h>

@class SKEnumItem;

/** A pane's frame (the user's decision 26, R-e): the editor's name leading, the editor's native
 * header groups between (where it has them: they scroll when the pane is too narrow for all of
 * them), and the pane's one button trailing, always in reach: Fill Screen (the drawer's editor
 * fills the screen: Blender's Ctrl Space), or Exit Full Screen on an editor that does.
 *
 * Found by a check through its identifiers: the bar is `<identifier>`, the name
 * `<identifier>.name`, the button `<identifier>.fill` or `<identifier>.exit`. */
@interface SHPaneBar : UIView

/** `leading` and `trailing`: the editor's header groups (an #SHEditorHeader's two stacks), or
 * nil for a bar with the name and the button alone. `exits`: the button leaves full screen
 * (the collapsing symbol, "Exit Full Screen": the state is not told by colour alone). */
- (instancetype)initWithIdentifier:(NSString *)identifier
                           leading:(nullable UIView *)leading
                          trailing:(nullable UIView *)trailing
                             exits:(BOOL)exits
                            action:(void (^)(void))action;

/** The pane's editor: its name and its Blender icon ("TIME"; nil: none). */
- (void)setName:(NSString *)name icon:(nullable NSString *)icon;

/** The pane's editors to switch between (R-d): with more than one, they stand in the name's
 * place as tabs (`<identifier>.tabs`: a segmented control, each by its icon and name, by icon
 * alone in a narrow pane), `identifier` selected; with one or none, the name as set. A tap on
 * another calls #tabPicked with its item's identifier. Cheap to call on every refresh. */
- (void)setTabs:(NSArray<SKEnumItem *> *)items selected:(nullable NSString *)identifier;
@property(nonatomic, nullable, copy) void (^tabPicked)(NSString *identifier);

/** (editors, 12-07: decision 40) A line of state after the name (`<identifier>.detail`): the
 * Text Editor's file and whether it is saved, in place of Blender's footer. nil hides it. */
- (void)setDetail:(nullable NSString *)detail;

/** (editors, 12-07: decision 40) The editor's sidebar (and tool region) as native panels: a
 * button before the pane's own (`<identifier>.sidebar`, "Sidebar") that calls #sidebarAction,
 * shown while the editor has them described (Blender's own regions are hidden in the pane then). */
@property(nonatomic) BOOL sidebarShown;
@property(nonatomic, nullable, copy) void (^sidebarAction)(UIView *from);

/** The editor's header groups show (NO: an editor without a native header; the name and the
 * button alone). */
@property(nonatomic) BOOL groupsShown;

@end

/** The bar's height in points. */
extern const CGFloat SHPaneBarHeight;

#endif
