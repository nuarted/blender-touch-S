/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * What Classic Touch's layout (`sharit_touch_layout.mm`) shares with its development checks
 * (`sharit_touch_layout_check.mm`, bench-only): the main view, the layout's interface, the
 * helpers the checks call and the entry points the layout's tick calls, in the namespace
 * `blender::ed::sharit::touch_layout_private` (the Objective-C classes are at global scope: they
 * cannot be in one). Private to those two files; nothing else includes it.
 */

#pragma once

#import <UIKit/UIKit.h>

#include <functional>
#include <string>
#include <vector>

#include "BKE_context.hh"

#include "DNA_screen_types.h"
#include "DNA_view3d_types.h"
#include "DNA_windowmanager_types.h"

#include "RNA_access.hh"

#import "SKButton.h"
#import "SKItems.h"
#import "SKLabel.h"

#include "sharit_asset_shelf.hh"
#include "sharit_door.hh"
#include "sharit_header.hh"
#include "sharit_internal.hh"

using namespace blender;
using namespace blender::ed::sharit;

/* -------------------------------------------------------------------- */
/** \name Blender's side: the main 3D view, its data, operators and menus
 * \{ */

namespace blender::ed::sharit::touch_layout_private {

/** The main editor's window, screen, area and region, and the 3D view and scene with them.
 *
 * The rule: it is found now by `main_view(C)`, returned by value and used inside one pass. It
 * must never be a member, an instance variable, a static, or captured by a block or lambda that
 * outlives the pass (Blender frees and reuses what it points to between frames). */
struct MainView {
  wmWindow *win = nullptr;
  bScreen *screen = nullptr;
  ScrArea *area = nullptr;
  ARegion *region = nullptr;
  View3D *v3d = nullptr;
  Scene *scene = nullptr;
};

MainView main_view(bContext *C);
/** Runs `fn` with Blender's context in the main 3D view (as its header's buttons have). */
void in_main_view(bContext *C, const std::function<void(const MainView &)> &fn);

/** A property of the 3D view's data, by RNA path from one of its roots. `ObjectData`: the
 * active object's data (a mesh's `use_mirror_x`). */
enum class Root { Scene, ToolSettings, View3D, ObjectData };

/** Sets an enum or boolean of the 3D view's data, as its header button does. */
void queue_set(const Root root, const std::string &path, const int value, const bool is_bool);
/** Whether the Editors list offers "Blender's Toolbar" (see its definition). */
bool toolbar_entry_wanted(const MainView &mv);
/** A string in quotes, as an operator's settings take it (`door::OpSettings`). */
std::string quoted(const std::string &text);
/** Queues an operator in the main 3D view, with its settings (`door::OpSettings`: a string or
 * an enum's identifier in quotes, see #quoted). `invoke`: as a button starts it, else run at
 * once. */
void queue_operator(const char *idname, door::OpSettings props = {}, const bool invoke = true);
/** The main window's active object (its own view layer). */
Object *main_active_object(bContext *C);
/** The icon of an object mode (`object.mode_set`'s, as Blender's mode menu shows it). */
std::string mode_icon(const int mode);
/** The active object's modes, each once, in Blender's order. */
NSArray<SKEnumItem *> *mode_items(bContext *C);
/** Switches mode with Blender's own operator in the main 3D view's context. */
void switch_mode(const std::string &mode);
NSString *ns(const std::string &s);
void set_tool(const std::string &idname);
/** The Properties editor in the dock, as an RNA pointer to its space. */
PointerRNA dock_properties_ptr(ScrArea **r_area);
bool is_scene_tab(const std::string &id);
bool is_scene_tab_first(const std::string &id);
/** The paint settings of a mode in the tool settings ("sculpt", "vertex_paint"...), or null. */
const char *mode_paint_path(const std::string &mode);

}  // namespace blender::ed::sharit::touch_layout_private

/** Development (modes check): the mode list's identifiers for the active object, comma-joined.
 * (Not static before the checks moved: it stays at global scope.) */
std::string mode_list_for_check(bContext *C);

/** \} */

/* -------------------------------------------------------------------- */
/** \name The native views
 * \{ */

@interface SHTouchLayoutView : UIView
/** Kept in front of every other control the layout adds (the user: "have the puck always draw on
 * top of everything"). */
@property(nonatomic, weak) UIView *front;
@end

@interface SHTouchLayout : NSObject
@property(nonatomic, strong) SHTouchLayoutView *view;
/** The drawer's divider (development: the checks leave the hairline out). */
@property(nonatomic, readonly) UIView *drawerDivider;
/** The asset shelf in the drawer's slot while it shows, else nil. */
- (nullable SHAssetShelfView *)shelfView;
/** The main editor's described header while it shows (another editor than a 3D view), else nil. */
- (nullable SHEditorHeader *)editorHeader;
/** The drawer's described header (the Timeline's) and its bar, for checks. */
- (nullable SHEditorHeader *)drawerHeader;
- (nullable UIView *)drawerHeaderBar;
/** The modal header text shown (nil: none). */
- (nullable NSString *)statusText;
/** Development (the header request's read): the shown controls that text's capsule lies over
 * ("" when none, as it must be). */
- (NSString *)statusOverlaps;
- (void)sk_setStatusText:(nullable NSString *)text;
/** The redo capsule ("Adjust Last Operation"), for the checks. */
- (SKButton *)redoButton;
/** What Blender's status bar said, shown only while there is something to say (Touch has no
 * status bar, #frame_status_bar_hidden): the last report (`kind` 0 information, 1 warning, 2
 * error; nil: none) and the running job (nil: none). */
- (void)sk_setReport:(nullable NSString *)text kind:(int)kind;
- (void)sk_setJob:(nullable NSString *)name
         progress:(float)progress
           active:(BOOL)active
        canCancel:(BOOL)can_cancel;
/** With a hardware keyboard attached: the keys and what they do now (Blender's status bar's
 * hints: a tool's or a running operator's), nil: none. */
- (void)sk_setKeyHints:(nullable NSString *)hints;
/** The recent reports as a list, from the report capsule (its tap) or the Menus button. */
- (void)sk_showReports:(NSArray<NSArray *> *)reports;
/** The scene's statistics (the status bar's own lines), from the Menus button. */
- (void)sk_showStatistics:(NSArray<NSString *> *)lines;
/** The top row's Menus button (the reports and statistics hang from it). */
@property(nonatomic, weak) SKButton *menusButton;
- (NSString *)sk_statusState;
- (BOOL)sk_statusTapReport;
- (BOOL)sk_statusTapCancel;
@property(nonatomic, strong) SKButton *workspaceButton;
@property(nonatomic, strong) SKLabel *fileLabel;
@property(nonatomic, strong) SKButton *modeButton;
- (void)refreshWithContext:(bContext *)C;
/** Opens the object's modes (the mode button's tap or hold). */
- (void)sk_modeMenu;
/* Development: what the checks call (each described at its definition in
 * `sharit_touch_layout.mm`). */
- (void)sk_sceneTabPicked:(NSInteger)i;
- (NSString *)sk_sceneTabProblem;
- (NSUInteger)sk_sceneTabCount;
- (NSString *)sk_toolsSummary:(BOOL *)r_ok;
- (NSString *)sk_topRowSummary:(BOOL *)r_ok;
- (NSString *)sk_scrollNote;
- (BOOL)sk_scrollOk;
- (std::string)sk_toolTapForCheck:(const std::string &)active_tool;
- (UIControl *)sk_controlNamed:(NSString *)name;
- (NSString *)sk_puckRequest:(NSString *)request;
/** (editors, 12-06) The Quick Menu as the puck's key opens it. */
- (void)sk_openQuickMenu;
/** (editors, 12-07) The mode's pie as the puck's key held opens it; returns where (window
 * points). */
- (CGPoint)sk_openQuickPie;
- (NSString *)sk_drawerDragProbe:(CGFloat)dy ok:(BOOL *)r_ok;
- (void)sk_drawerDragSteps:(CGFloat)total done:(void (^)(NSString *summary, BOOL ok))done;
- (NSString *)sk_modeGroupSummary:(BOOL *)r_ok;
- (void)sk_selectModeTapForCheck:(NSUInteger)i;
@end

namespace blender::ed::sharit::touch_layout_private {

/** The layout while the frame shows it, else nil. */
extern SHTouchLayout *g_layout;

/** \} */

/* -------------------------------------------------------------------- */
/** \name Helpers of `sharit_touch_layout.mm` the checks call
 * \{ */

/** The Menus list's Reports and Statistics. */
void status_reports_show();
void status_statistics_show();
/** An error has been reported and its capsule not tapped yet (it stays until it is); and
 * whether that error's text starts with `prefix` (a check's own). */
extern bool g_error_unread;
bool g_error_text_starts(const std::string &prefix);
/** Development: key hints shown though no hardware keyboard is attached (their check). */
extern bool g_hints_forced;

/** Closes Blender's popups (the splash) through its own path, each in its window's context. */
void close_blender_popups(bContext *C);
void write_screenshot(NSString *path);

using NamedRect = NativeRect; /* (Its rectangle in window pixels.) */
/** SHARiT's native controls over the main window, in window pixels. `rest`: for the other
 * native views (#touch_layout_native_rects): plain names, and the puck where it rests; else
 * for the checks: each name with the view's frame in points, the puck where it is. */
std::vector<NamedRect> native_rects(wmWindow *win, const bool rest = false);
/** Blender's UI in the main window, in window pixels. */
std::vector<NamedRect> blender_rects(wmWindow *win);

/** An event in the main window at `xy` (window pixels), as GHOST adds one. */
void overlap_event(wmWindow *win, const int type, const int val, const int xy[2], const int touch);
/** A finger's tap at `xy`. */
void anchor_tap(wmWindow *win, const int xy[2]);

/** \} */

/* -------------------------------------------------------------------- */
/** \name The checks (`sharit_touch_layout_check.mm`; asked for by the layout's tick)
 *
 * Each looks for its request file in `Documents/` and answers it.
 * \{ */

void overlap_check_if_asked();
void touch_nav_check_if_asked();
void touch_region_check_if_asked();
void touch_mode_check_if_asked();
void mode_measure_if_asked();
void modelist_request_if_asked(bContext *C);
void sidebar_request_if_asked(bContext *C);
void header_request_if_asked(bContext *C);
void shelf_request_if_asked(bContext *C);
void puck_request_if_asked();
void anchor_check_if_asked();

/** \} */

}  // namespace blender::ed::sharit::touch_layout_private
