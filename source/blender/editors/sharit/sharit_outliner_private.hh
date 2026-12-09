/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * What the native Outliner (`sharit_outliner.mm`) shares with its development self-test
 * (`sharit_outliner_check.mm`, bench-only): the rows, the list view's interface and the entry
 * points between the two files, in the namespace `blender::ed::sharit::outliner_private` (the
 * Objective-C classes are at global scope: they cannot be in one). Private to those two files;
 * nothing else includes it.
 */

#pragma once

#import <UIKit/UIKit.h>

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

#include "DNA_outliner_types.h"
#include "DNA_space_types.h"

#include "BKE_context.hh"

#include "../space_outliner/outliner_intern.hh"

#import "SKModifiers.h"

#include "sharit_keys.hh"

using namespace blender;
using namespace blender::ed::outliner;
using namespace blender::ed::sharit;

/* -------------------------------------------------------------------- */
/** \name Rows
 * \{ */

namespace blender::ed::sharit::outliner_private {

/** One item of Blender's tree store by name: its type, its number and its data-block (an item
 * that stands for no data-block, a label or a group: its text). */
struct ElemKey {
  short type = 0;
  short nr = 0;
  keys::Data id;
  std::string name;
};

/** One visible row, flattened from Blender's tree. */
struct OutRow {
  /** The row's item by name: the items from the tree's top down to it (an item may be in the
   * tree twice, an object in two collections: the path tells them apart). */
  std::vector<ElemKey> path;
  std::string name;
  std::string icon;
  int depth = 0;
  bool has_children = false;
  bool open = false;
  bool selected = false;
  bool active = false;
  /* The eye column (View Layer mode): an object's base, or a layer collection. */
  bool has_eye = false;
  bool eye_hidden = false;
  /** The row's data-block by name (not set: the row stands for none), and whether it is
   * linked from a library. */
  keys::Data id;
  bool id_linked = false;
  short idcode = 0;
  short type = 0;
  /* The users column (Blender File, `outliner_draw_userbuts`): an object's count, or any other
   * data-block's fake user toggle with its count, red with no users at all. */
  bool has_users = false;
  bool users_count_only = false;
  bool fake_user = false;
  bool linked = false;
  bool no_users = false;
  int users = 0;
  /* The warning column (`outliner_draw_warning_column`): the element's, or a closed one's first
   * in its sub-tree. */
  std::string warning;
  /* Blender's tree position (`te->ys`): its column buttons are matched to the row by it. */
  float ys = 0.0f;
  /* View Layer's columns: Blender's own buttons for the row (`outliner_columns_build`). */
  struct Column {
    int slot = 0; /* From the right, 1 = the rightmost; 0: the mode column at the left. */
    std::string icon_off, icon_on; /* Blender's icon not pushed and pushed (`button_icon`). */
    std::string text; /* (A users count.) */
    bool inactive = false; /* Blender's BUT_INACTIVE: a parent's setting overrides it. */
    bool disabled = false;
    bool is_toggle = false;
    bool on = false; /* Blender's ui::UI_SELECT: pushed. */
    std::string tip;
  };
  std::vector<Column> columns;
};

/** The tree's element a row was read from, found again by the row's path. Null: it is no longer
 * in the tree (its data-block deleted, the tree another one since). (`sharit_outliner.mm`.) */
TreeElement *row_element(bContext *C, SpaceOutliner *so, const std::vector<ElemKey> &path);

}  // namespace blender::ed::sharit::outliner_private

/** \} */

/* -------------------------------------------------------------------- */
/** \name List View
 * \{ */

@interface SHOutlinerHost : UIView <UIScrollViewDelegate,
                                    UIContextMenuInteractionDelegate,
                                    UIDragInteractionDelegate,
                                    UIDropInteractionDelegate,
                                    UITextFieldDelegate,
                                    UIGestureRecognizerDelegate>
/** #data_generation when the rows were read from Blender's tree. While it differs (an undo, a
 * redo or a file load came since and the Outliner has not been drawn again) the rows' pointers
 * may be freed: no touch acts on them. */
@property(nonatomic) uint64_t rowsGeneration;
/** The Outliner's region by name (`sharit_keys.hh`): Blender's window, editor and region are
 * found from it each time they are used, never kept. */
@property(nonatomic) keys::Place place;
/** What the frame's list of native regions knows this list's region by (`frame_region_native_set`
 * takes the region's address as its name there): kept only to take that entry out again when
 * the region is gone, never read through. Goes when the frame's list takes a place key. */
@property(nonatomic) const void *frameEntry;
@property(nonatomic, strong) UIScrollView *scroll;
@property(nonatomic) double lastFlattenMs;
@property(nonatomic) double lastBuildTreeMs;
@property(nonatomic) double lastLayoutMs;
@property(nonatomic) double worstLayoutMs;
/** The space's display mode and Blender File's type filter, as read with the rows. */
@property(nonatomic) short mode;
@property(nonatomic) BOOL filterByType;
@property(nonatomic) int filterIdType;
- (void)sk_modeChanged;
- (void)sk_updateHeader:(SpaceOutliner *)so;
- (void)sk_pointerAt:(CGPoint)point;
- (void)sk_setSpaceEnum:(const char *)prop value:(int)value also:(const char *)bool_prop on:(BOOL)on;
- (void)sk_filterPressed;
- (void)sk_menuForRow:(NSInteger)index at:(CGPoint)point_in_scroll;
- (NSArray<NSString *> *)sk_devMenuTitles:(BOOL)filter;
- (CGPoint)sk_devRowPoint:(NSInteger)index;
- (int)sk_devDragColumn:(int)slot state:(BOOL)state rows:(const std::vector<NSInteger> &)indices;
- (std::vector<outliner_private::OutRow> &)rows;
- (void)setRowsFromTree:(SpaceOutliner *)space_outliner
              viewLayer:(ViewLayer *)view_layer
                  scene:(Scene *)scene;
- (void)setRows:(std::vector<outliner_private::OutRow> &&)rows flattenMs:(double)ms;
/** `generation`: #data_generation when the rows were read (they are given to the host a moment
 * later). */
- (void)setRows:(std::vector<outliner_private::OutRow> &&)rows flattenMs:(double)ms generation:(uint64_t)generation;
- (void)selectRow:(NSInteger)index extend:(BOOL)extend range:(BOOL)range;
- (void)toggleOpenRow:(NSInteger)index;
- (void)dropRow:(NSInteger)from onto:(NSInteger)to;
- (void)sk_inRegion:(bContext *)C run:(const std::function<void(SpaceOutliner *)> &)fn;
- (void)sk_eyeChanged:(NSInteger)index hidden:(BOOL)hidden;
- (void)sk_fakeUserChanged:(NSInteger)index on:(BOOL)on;
- (void)sk_column:(NSInteger)index slot:(int)slot pushed:(BOOL)pushed;
- (void)sk_column:(NSInteger)index slot:(int)slot pushed:(BOOL)pushed mods:(SKModifierFlags)mods;
@property(nonatomic) int rightColumns;
@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Self-test (`sharit_outliner_check.mm`; asked for by the Outliner's tick)
 * \{ */

namespace blender::ed::sharit::outliner_private {

/** Runs the self-test on `host` (`Documents/sharit_outliner_selftest_request`). */
void ol_selftest(bContext *C, SHOutlinerHost *host);
/** Whether the self-test's scroll measurement is running (no new self-test starts meanwhile). */
bool ol_selftest_scrolling();

}  // namespace blender::ed::sharit::outliner_private

/** \} */
