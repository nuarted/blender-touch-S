/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * The native Outliner prototype, behind `Documents/sharit_outliner_<n>` "on".
 *
 * Blender keeps everything that is logic: it builds the tree (`outliner_build_tree`), keeps the
 * open/closed and selection state in its tree store, and syncs selection with the view layer.
 * SHARiT only replaces the drawing and the touch handling: a native list that reuses a screen's
 * worth of row views however long the tree is, with native gestures:
 * - tap selects (Ctrl from the puck or a keyboard extends, Shift selects a range), as a click
 *   does, through Blender's own `outliner_item_select`;
 * - the chevron opens and closes, a double tap on the name renames;
 * - the eye hides or shows, through the same RNA property Blender's column uses;
 * - hold, then drag a row onto a collection to move it there, onto an object to parent it, as
 *   Blender's drop operators do;
 * - long press opens Blender's own menu for the item (the right click's, `OUTLINER_MT_*` and the
 *   operation popups), which SHARiT's popups show natively; pinch scales text, icons and rows.
 *
 * Display modes (A10): a mode is native only once every column and action it has is; the others
 * stay Blender's (`outliner_mode_native`). View Layer: every column its filter shows (A10b: the
 * restriction columns, the users column, the mode column), each Blender's own button read and
 * run (`outliner_columns_build`). Blender File: the users and fake user column and the warnings,
 * the type filter.
 *
 * Compiled with ARC.
 */

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

#include <algorithm>
#include <chrono>
#include <functional>
#include <cmath>
#include <map>
#include <string>
#include <sys/stat.h>
#include <vector>

#include "MEM_guardedalloc.h"

#include "BLI_rect.hh"
#include "BLI_listbase.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_sharit_dev_switch.hh"
#include "BLI_utildefines.hh"

#include "DNA_collection_types.h"
#include "DNA_layer_types.h"
#include "DNA_object_types.h"
#include "DNA_outliner_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_windowmanager_types.h"

#include "BKE_collection.hh"
#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_layer.hh"
#include "BKE_lib_id.hh"
#include "BKE_main.hh"
#include "BKE_report.hh"
#include "BKE_screen.hh"
#include "BKE_wm_runtime.hh"

#include "DEG_depsgraph.hh"
#include "DEG_depsgraph_build.hh"

#include "ED_object.hh"
#include "ED_outliner.hh"
#include "ED_screen.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_panels.hh"
#include "ED_undo.hh"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "UI_view2d.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "../space_outliner/outliner_intern.hh"
#include "../space_outliner/tree/tree_element.hh"
#include "../interface/interface_intern.hh" /* (Development: the labels of Blender's popup.) */

#import "SKButton.h"
#import "SKHaptics.h"
#import "SKItems.h"
#import "SKMisc.h"
#import "SKModifiers.h"
#import "SKTheme.h"

#include "sharit_internal.hh"
#include "sharit_door.hh"
#include "sharit_keys.hh"
#include "sharit_panel_bind.hh"
#include "sharit_outliner_private.hh"
#include "sharit_outliner_row.hh"

#if !__has_feature(objc_arc)
#  error "sharit_outliner.mm must be compiled with -fobjc-arc"
#endif

using namespace blender;
using namespace blender::ed::outliner;
using namespace blender::ed::sharit;
using namespace blender::ed::sharit::outliner_private;

/* -------------------------------------------------------------------- */
/** \name Rows
 * \{ */

/* (`ElemKey` and `OutRow`: `sharit_outliner_private.hh`, the self-test reads rows too.) */

/** The modes drawn natively: every column and action they have is. The others are Blender's.
 */
static bool mode_native(const SpaceOutliner &so)
{
  /* (A10b: View Layer's columns are all native, whichever its filter shows.) */
  return ELEM(so.outlinevis, SO_VIEW_LAYER, SO_LIBRARIES);
}

/** The switch's modes: those drawn natively (View Layer, whatever its filter shows). */
static bool mode_offered(const short outlinevis)
{
  return ELEM(outlinevis, SO_VIEW_LAYER, SO_LIBRARIES);
}

/** The columns' buttons as Blender makes them for the whole tree (the view's height made to cover
 * it all, as only rows in view get buttons), in a block no region holds; `fn` reads them before it
 * goes. */
static void with_column_buttons(const bContext *C,
                                ARegion *region,
                                SpaceOutliner *so,
                                const std::function<void(ui::Block &)> &fn)
{
  ui::Block *block = ui::block_begin(
      C, CTX_data_scene(C), CTX_wm_window(C), nullptr, "sharit_outliner_columns", ui::EmbossType::NoneOrStatus);
  BLI_SCOPED_DEFER([&]() { ui::block_free(C, block); });
  /* (A block made without a region is tagged as a menu; cleared, its buttons are made as in
   * Blender's region blocks.) */
  block->flag &= ~ui::BLOCK_LOOP;
  block->auto_open = false;
  outliner_set_coordinates(region, so); /* (The rows' places, as above.) */
  const rctf cur = region->v2d.cur;
  region->v2d.cur.ymin = -1.0e7f;
  region->v2d.cur.ymax = 1.0e7f;
  outliner_columns_build(C, block, region, so);
  region->v2d.cur = cur;
  for (int64_t b = 0; b < block->buttons_ptrs.size(); b++) {
    ui::button_update(block->buttons_ptrs[b].get());
  }
  fn(*block);
}

/** A button's column: its slot from the region's right edge as Blender places them
 * (`outliner_draw_restrictbuts`: UI_UNIT_X apart, after the scroll bar), or 0 for the mode column. */
static int column_slot(const ARegion &region, const ui::Button &but)
{
  if (but.rect.xmin < UI_UNIT_X) {
    return 0; /* (The mode column, at the region's left: `outliner_draw_mode_column_toggle`.) */
  }
  return int(std::lround((region.v2d.cur.xmax - but.rect.xmin - V2D_SCROLL_WIDTH) / UI_UNIT_X));
}

/** View Layer's columns read into the rows: each row's buttons, by Blender's tree position. */
static void read_columns(const bContext *C, ARegion *region, SpaceOutliner *so, std::vector<OutRow> &rows)
{
  std::map<int, size_t> by_ys;
  for (size_t i = 0; i < rows.size(); i++) {
    by_ys[int(rows[i].ys)] = i;
  }
  with_column_buttons(C, region, so, [&](ui::Block &block) {
    for (int64_t b = 0; b < block.buttons_ptrs.size(); b++) {
      const ui::Button &but = *block.buttons_ptrs[b];
      auto it = by_ys.find(int(but.rect.ymin));
      if (it == by_ys.end()) {
        continue;
      }
      OutRow::Column col;
      col.slot = column_slot(*region, but);
      const int icon = (but.flag & ui::UI_HAS_ICON) ? but.icon : ICON_NONE;
      /* A button with no value of its own (the mode column's) is a push button: its icon as drawn. */
      const bool has_value = but.rnaprop != nullptr || but.poin != nullptr;
      if (icon != ICON_NONE && has_value) {
        /* Consecutive icons, as `button_icon` steps between them (reversed for some). */
        const bool rev = (but.drawflag & ui::BUT_ICON_REVERSE) != 0;
        const bool consecutive = but.rnaprop == nullptr ||
                                 (RNA_property_flag(but.rnaprop) & PROP_ICONS_CONSECUTIVE);
        col.icon_off = icon_name(icon);
        col.icon_on = consecutive ? icon_name(rev ? icon - 1 : icon + 1) : col.icon_off;
      }
      else if (icon != ICON_NONE) {
        col.icon_off = col.icon_on = icon_name(ui::button_icon(&but));
      }
      col.text = icon == ICON_NONE ? but.str : std::string();
      col.inactive = (but.flag & ui::BUT_INACTIVE) != 0;
      col.disabled = (but.flag & ui::BUT_DISABLED) != 0;
      col.is_toggle = has_value && ELEM(but.type, ui::ButtonType::IconToggle, ui::ButtonType::IconToggleN,
                                        ui::ButtonType::Toggle, ui::ButtonType::ToggleN);
      col.on = (but.flag & ui::UI_SELECT) != 0;
      col.tip = std::string(but.tip);
      rows[it->second].columns.push_back(std::move(col));
    }
  });
}

/** The column count Blender's filter shows (View Layer's right columns). */
static int right_columns(const SpaceOutliner *so)
{
  const float w = outliner_right_columns_width(so);
  return w > 0.0f ? int(std::lround((w - V2D_SCROLL_WIDTH) / UI_UNIT_X)) : 0;
}

static std::string subtree_warning(const TreeElement &parent)
{
  for (const TreeElement &sub : parent.subtree) {
    const AbstractTreeElement *a = tree_element_cast<AbstractTreeElement>(&sub);
    std::string w = a ? std::string(a->get_warning()) : std::string();
    if (w.empty()) {
      w = subtree_warning(sub);
    }
    if (!w.empty()) {
      return w;
    }
  }
  return "";
}

static void flatten(SpaceOutliner *space_outliner,
                    ViewLayer *view_layer,
                    Scene *scene,
                    ListBaseT<TreeElement> &lb,
                    int depth,
                    const bool warnings,
                    std::vector<OutRow> &rows,
                    const std::vector<ElemKey> &parent_path = {})
{
  for (TreeElement &te : lb) {
    TreeStoreElem *tselem = TREESTORE(&te);
    OutRow row;
    const bool real_id = TSE_IS_REAL_ID(tselem) && tselem->id != nullptr;
    ElemKey key;
    key.type = tselem->type;
    key.nr = tselem->nr;
    if (real_id) {
      key.id = keys::Data::of_id(tselem->id);
    }
    else {
      key.name = te.name ? te.name : "";
    }
    row.path = parent_path;
    row.path.push_back(key);
    row.name = te.name ? te.name : "";
    row.depth = depth;
    row.ys = te.ys;
    row.has_children = !BLI_listbase_is_empty(&te.subtree);
    row.open = row.has_children && TSELEM_OPEN(tselem, space_outliner);
    row.selected = (tselem->flag & TSE_SELECTED) != 0;
    row.active = (tselem->flag & TSE_ACTIVE) != 0;
    row.id = key.id;
    row.id_linked = real_id && ID_IS_LINKED(tselem->id);
    row.idcode = te.idcode;
    row.type = tselem->type;
    const TreeElementIcon icon = tree_element_get_icon(tselem, &te);
    row.icon = icon_name(icon.icon);
    if (space_outliner->outlinevis == SO_LIBRARIES &&
        ELEM(tselem->type, TSE_SOME_ID, TSE_LAYER_COLLECTION) && tselem->id &&
        !(tselem->id->tag & ID_TAG_EXTRAUSER))
    {
      ID *id = tselem->id;
      row.has_users = true;
      row.users = id->us;
      row.users_count_only = GS(id->name) == ID_OB;
      row.fake_user = (id->flag & ID_FLAG_FAKEUSER) != 0;
      row.linked = ID_IS_LINKED(id);
      row.no_users = (id->us - ID_FAKE_USERS(id)) == 0 && !row.fake_user;
    }
    if (warnings) {
      const AbstractTreeElement *a = tree_element_cast<AbstractTreeElement>(&te);
      row.warning = a ? std::string(a->get_warning()) : std::string();
      if (row.warning.empty() && !TSELEM_OPEN(tselem, space_outliner)) {
        row.warning = subtree_warning(te);
      }
    }
    /* (View Layer's eye is Blender's own hide column, with its other columns: `read_columns`.) */
    UNUSED_VARS(scene);
    rows.push_back(std::move(row));
    if (row.has_children && rows.back().open) {
      const std::vector<ElemKey> path = rows.back().path;
      flatten(space_outliner, view_layer, scene, te.subtree, depth + 1, warnings, rows, path);
    }
  }
}

/** The tree's element a row was read from, found again by the row's path. Null: it is no longer
 * in the tree (its data-block deleted, the tree another one since). */
TreeElement *blender::ed::sharit::outliner_private::row_element(
    bContext *C, SpaceOutliner *so, const std::vector<ElemKey> &path)
{
  Main *bmain = CTX_data_main(C);
  ListBaseT<TreeElement> *level = &so->runtime->tree;
  TreeElement *found = nullptr;
  for (const ElemKey &key : path) {
    const ID *id = key.id.is_set() ? key.id.id(bmain) : nullptr;
    if (key.id.is_set() && id == nullptr) {
      return nullptr;
    }
    found = nullptr;
    for (TreeElement &te : *level) {
      const TreeStoreElem *tselem = TREESTORE(&te);
      if (tselem->type != key.type || tselem->nr != key.nr) {
        continue;
      }
      /* (The store's pointer is compared, never read through: Blender clears or remaps it when
       * its data-block goes, but only a pointer found by name now is known to be alive.) */
      if (key.id.is_set() ? tselem->id == id : key.name == (te.name ? te.name : "")) {
        found = &te;
        break;
      }
    }
    if (found == nullptr) {
      return nullptr;
    }
    level = &found->subtree;
  }
  return found;
}

static NSString *ns(const std::string &s)
{
  return [NSString stringWithUTF8String:s.c_str()] ?: @"";
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Row View
 * \{ */

/* (`SHOutlinerRowView`'s interface: `sharit_outliner_row.hh`; the sculpt rail's Objects panel
 * lists its rows with it too.) */

@implementation SHOutlinerRowView

+ (CGFloat)rowHeightForTraits:(UITraitCollection *)traits
{
  return [SKTheme rowHeightForTraits:traits];
}

+ (CGFloat)iconSizeForTraits:(UITraitCollection *)traits
{
  return [SKTheme iconSizeForTraits:traits];
}

+ (UIFont *)fontForTraits:(UITraitCollection *)traits
{
  return [SKTheme bodyFontForTraits:traits];
}

+ (CGFloat)indentForTraits:(UITraitCollection *)traits
{
  return [SKTheme iconSizeForTraits:traits] + 4.0;
}

+ (UIColor *)fillActive:(BOOL)active selected:(BOOL)selected dropTarget:(BOOL)drop
{
  return drop     ? [SKTheme.highlight colorWithAlphaComponent:0.45] :
         active   ? [SKTheme.highlight colorWithAlphaComponent:0.55] :
         selected ? [SKTheme.highlight colorWithAlphaComponent:0.25] :
                    UIColor.clearColor;
}

+ (UIColor *)nameColorActive:(BOOL)active
{
  return active ? UIColor.whiteColor : SKTheme.labelPrimary;
}

+ (UIColor *)iconTintObject:(BOOL)object collection:(BOOL)collection
{
  return object ? UIColor.systemOrangeColor :
         collection ? SKTheme.labelSecondary :
                      UIColor.systemGreenColor;
}

- (void)setLargeIconSize:(CGFloat)size
{
  if (_largeIconSize == size) {
    return;
  }
  _largeIconSize = size;
  const bool large = size > 0.0;
  _icon.contentMode = large ? UIViewContentModeScaleAspectFit : UIViewContentModeCenter;
  _icon.layer.cornerRadius = large ? size * 0.2 : 0.0;
  _icon.layer.cornerCurve = kCACornerCurveContinuous;
  _icon.clipsToBounds = large;
  [self setNeedsLayout];
}

- (void)setDisclosure:(BOOL)has_children open:(BOOL)open iconSize:(CGFloat)icon_size
{
  _chevron.image = has_children ?
                       [SKIcons symbol:open ? @"chevron.down" : @"chevron.right"
                                  size:icon_size * 0.8] :
                       nil;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _chevron = [[UIImageView alloc] init];
  _chevron.contentMode = UIViewContentModeCenter;
  _chevron.tintColor = SKTheme.labelSecondary;
  [self addSubview:_chevron];
  _icon = [[UIImageView alloc] init];
  _icon.contentMode = UIViewContentModeCenter;
  [self addSubview:_icon];
  _name = [[UILabel alloc] init];
  _name.textColor = SKTheme.labelPrimary;
  _name.lineBreakMode = NSLineBreakByTruncatingTail;
  [self addSubview:_name];
  _eye = [SKToggleButton buttonWithTitle:nil icon:@"HIDE_OFF" style:SKButtonStyleBareIcon];
  _eye.onIcon = @"HIDE_ON";
  _eye.tintsWhenOn = NO;
  _eye.dragToggleEnabled = YES;
  [self addSubview:_eye];
  _fake = [SKToggleButton buttonWithTitle:nil icon:@"FAKE_USER_OFF" style:SKButtonStyleBareIcon];
  _fake.onIcon = @"FAKE_USER_ON";
  _fake.dragToggleEnabled = YES; /* (Blender's BUT_DRAG_LOCK: a drag across the column.) */
  _fake.accessibilityLabel = @"Fake User";
  [self addSubview:_fake];
  _users = [[UILabel alloc] init];
  _users.textAlignment = NSTextAlignmentCenter;
  _users.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightMedium];
  _users.textColor = SKTheme.labelSecondary;
  [self addSubview:_users];
  UIButtonConfiguration *warn = [UIButtonConfiguration plainButtonConfiguration];
  warn.image = [SKIcons icon:@"STATUS_WARNING" size:18.0];
  warn.baseForegroundColor = UIColor.systemYellowColor;
  warn.contentInsets = NSDirectionalEdgeInsetsZero;
  _warn = [UIButton buttonWithConfiguration:warn primaryAction:nil];
  _warn.showsMenuAsPrimaryAction = YES;
  _warn.hidden = YES;
  [self addSubview:_warn];
  _columns = [NSMutableArray array];
  _modeButton = [SKToggleButton buttonWithTitle:nil icon:@"BLANK1" style:SKButtonStyleBareIcon];
  _modeButton.tintsWhenOn = NO;
  _modeButton.hidden = YES;
  [self addSubview:_modeButton];
  self.isAccessibilityElement = YES;
  self.layer.cornerRadius = SKTheme.fieldCornerRadius;
  self.layer.cornerCurve = kCACornerCurveContinuous;
  return self;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  UITraitCollection *traits = self.traitCollection;
  const CGFloat h = self.bounds.size.height;
  const CGFloat icon = [SHOutlinerRowView iconSizeForTraits:traits];
  const CGFloat indent = [SHOutlinerRowView indentForTraits:traits];
  CGFloat x = 6.0 + _depth * indent;
  /* The mode column (Blender's, at the left) before the tree. */
  _modeButton.frame = CGRectMake(2.0, 0.0, _hasModeColumn ? icon + 8.0 : 0.0, h);
  if (_hasModeColumn) {
    x += icon + 8.0;
  }
  _chevron.frame = CGRectMake(x, 0.0, icon, h);
  x += icon + 2.0;
  if (_largeIconSize > 0.0) {
    /* A picture: square, in the middle of the row's height. */
    _icon.frame = CGRectMake(x, (h - _largeIconSize) * 0.5, _largeIconSize, _largeIconSize);
    x += _largeIconSize + 10.0;
  }
  else {
    _icon.frame = CGRectMake(x, 0.0, icon + 4.0, h);
    x += icon + 10.0;
  }
  /* View Layer's right columns, each in its slot (1: the rightmost), as Blender lays them out. */
  const CGFloat slot_w = MAX(h, 32.0);
  for (SKToggleButton *c in _columns) {
    c.frame = CGRectMake(self.bounds.size.width - 4.0 - c.tag * slot_w, 0.0, slot_w, h);
  }
  /* (editors, 12-06) A large eye (#eyeScale): its glyph scaled, its column wide enough for it. */
  const CGFloat eye_col = _eyeScale > 0.0 ? MAX(MAX(h, 44.0), icon * _eyeScale + 20.0) :
                                            MAX(h, 32.0);
  if (_eye.iconScale != (_eyeScale > 0.0 ? _eyeScale : 0.0)) {
    _eye.iconScale = _eyeScale > 0.0 ? _eyeScale : 0.0;
  }
  const CGFloat eye_w = (_hasEye ? eye_col : 0.0) + _rightColumns * slot_w;
  _eye.hidden = !_hasEye;
  _eye.frame = CGRectMake(self.bounds.size.width - eye_w - 4.0, 0.0, eye_w, h);
  /* The users column: the toggle, then its count (Blender's indicator on the toggle). */
  const CGFloat col = MAX(h, 32.0);
  const CGFloat users_w = _hasUsers ? (_usersCountOnly ? col : col + 28.0) : 0.0;
  const CGFloat right = self.bounds.size.width - eye_w - users_w - 4.0;
  _fake.hidden = !_hasUsers || _usersCountOnly;
  _users.hidden = !_hasUsers;
  _fake.frame = CGRectMake(right, 0.0, col, h);
  _users.frame = _usersCountOnly ? CGRectMake(right, 0.0, col, h) :
                                   CGRectMake(right + col, 0.0, 28.0, h);
  const CGFloat warn_w = _warn.hidden ? 0.0 : col;
  _warn.frame = CGRectMake(right - warn_w, 0.0, warn_w, h);
  _name.frame = CGRectMake(x, 0.0, MAX(0.0, right - warn_w - x - 4.0), h);
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name List View
 * \{ */

/* (`SHOutlinerHost`'s interface: `sharit_outliner_private.hh`, the self-test uses it too.) */

static NSString *const k_outliner_scale_key = @"sharit.outliner.scale";

@implementation SHOutlinerHost {
  std::vector<OutRow> _rows;
  NSMutableArray<SHOutlinerRowView *> *_pool;
  NSMutableDictionary<NSNumber *, SHOutlinerRowView *> *_visible;
  CGFloat _row_height;
  CGFloat _pinch_start;
  NSInteger _range_anchor;
  NSInteger _drop_target;
  UITextField *_rename;
  NSInteger _rename_row;
  /** The data-block whose name is being typed, by name: the entry is its own, not the row
   * number's (another row takes that number when a row above goes). */
  keys::Data _rename_id;
  /** Search: a header with the editor's name and a magnifier; tapped, a search
   * field across it filters through Blender's own `filter_text`. */
  UIView *_header;
  UIImageView *_title; /* Blender's Outliner icon. */
  UIButton *_search_button;
  /** The display mode switch (Blender's `display_mode`, the native modes) and the filter (View
   * Layer: Blender's OUTLINER_PT_filter popover; Blender File: the data-block type filter). */
  UIButton *_mode_button;
  UIButton *_filter_button;
  short _shown_mode;
  BOOL _shown_filter;
  int _shown_filter_type;
  UISearchTextField *_search_field;
  UIButton *_search_cancel;
  BOOL _searching;
  /** After the search closes: scroll to the row picked while searching. */
  BOOL _scroll_to_active;
}

static constexpr CGFloat k_outliner_header = 44.0;
/** The Outliner icon's box: Blender draws the glyph inside about 70% of it, so 26 pt makes it as
 * wide as the search magnifier (a 15 pt symbol, about 19 pt across) on the device. */
static constexpr CGFloat k_header_glyph = 26.0;

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  sharit_host_background(self);
  self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  _pool = [NSMutableArray array];
  _visible = [NSMutableDictionary dictionary];
  _range_anchor = -1;
  _drop_target = -1;
  _rename_row = -1;

  _scroll = [[SKScrollView alloc] initWithFrame:self.bounds];
  _scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  _scroll.delegate = self;
  _scroll.alwaysBounceVertical = YES;
  _scroll.showsVerticalScrollIndicator = YES;
  _scroll.accessibilityLabel = @"Outliner";
  [self addSubview:_scroll];
  sharit_host_clip(self, _scroll);

  UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                        action:@selector(sk_tap:)];
  UITapGestureRecognizer *double_tap = [[UITapGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(sk_doubleTap:)];
  double_tap.numberOfTapsRequired = 2;
  [tap requireGestureRecognizerToFail:double_tap];
  /* (The row's taps are for the row: not for touches on its switches, see the delegate.) */
  tap.delegate = self;
  double_tap.delegate = self;
  [_scroll addGestureRecognizer:double_tap];
  [_scroll addGestureRecognizer:tap];

  [_scroll addInteraction:[[UIContextMenuInteraction alloc] initWithDelegate:self]];
  UIDragInteraction *drag = [[UIDragInteraction alloc] initWithDelegate:self];
  drag.enabled = YES;
  [_scroll addInteraction:drag];
  [_scroll addInteraction:[[UIDropInteraction alloc] initWithDelegate:self]];

  UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(sk_pinch:)];
  [self addGestureRecognizer:pinch];
  NSNumber *scale = [NSUserDefaults.standardUserDefaults objectForKey:k_outliner_scale_key];
  [self sk_setScale:scale ? scale.doubleValue : 1.0];
  [self sk_registerForKitTraitChanges:@selector(sk_traitsChanged)];
  [self sk_buildSearch];
  return self;
}

- (void)sk_buildSearch
{
  _header = [[UIView alloc] init];
  [self addSubview:_header];
  /* Blender's Outliner icon, no title text (the user's ask): decorative, so no tap and no
   * accessibility element; drawn like the search glyph across from it (label color, centered in
   * a 44 pt box mirroring the search button's). */
  _title = [[UIImageView alloc] initWithImage:[SKIcons icon:@"OUTLINER" size:k_header_glyph]];
  _title.tintColor = UIColor.labelColor;
  _title.contentMode = UIViewContentModeCenter;
  _title.userInteractionEnabled = NO;
  _title.isAccessibilityElement = NO;
  _title.accessibilityIdentifier = @"SHARiTOutlinerIcon";
  [_header addSubview:_title];

  UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
  config.image = [UIImage systemImageNamed:@"magnifyingglass"
                         withConfiguration:[UIImageSymbolConfiguration
                                               configurationWithPointSize:15.0
                                                                   weight:UIImageSymbolWeightMedium]];
  config.baseForegroundColor = UIColor.labelColor;
  __weak SHOutlinerHost *weak_self = self;
  _search_button = [UIButton buttonWithConfiguration:config
                                       primaryAction:[UIAction actionWithHandler:^(UIAction *) {
                                         [weak_self sk_openSearch];
                                       }]];
  _search_button.accessibilityLabel = @"Search Outliner";
  _search_button.accessibilityIdentifier = @"SHARiTOutlinerSearch";
  [_header addSubview:_search_button];

  UIButtonConfiguration *mode = [UIButtonConfiguration plainButtonConfiguration];
  mode.baseForegroundColor = UIColor.labelColor;
  _mode_button = [UIButton buttonWithConfiguration:mode primaryAction:nil];
  _mode_button.showsMenuAsPrimaryAction = YES;
  _mode_button.accessibilityLabel = @"Display Mode";
  _mode_button.accessibilityIdentifier = @"SHARiTOutlinerMode";
  [_header addSubview:_mode_button];
  UIButtonConfiguration *filter = [UIButtonConfiguration plainButtonConfiguration];
  filter.baseForegroundColor = UIColor.labelColor;
  _filter_button = [UIButton buttonWithConfiguration:filter primaryAction:nil];
  _filter_button.accessibilityLabel = @"Filter";
  _filter_button.accessibilityIdentifier = @"SHARiTOutlinerFilter";
  [_filter_button addAction:[UIAction actionWithHandler:^(UIAction *) {
                    [weak_self sk_filterPressed];
                  }]
           forControlEvents:UIControlEventPrimaryActionTriggered];
  [_header addSubview:_filter_button];
  _shown_mode = -1;

  _search_field = [[UISearchTextField alloc] init];
  _search_field.placeholder = @"Search";
  _search_field.returnKeyType = UIReturnKeySearch;
  _search_field.autocorrectionType = UITextAutocorrectionTypeNo;
  _search_field.autocapitalizationType = UITextAutocapitalizationTypeNone;
  _search_field.delegate = self;
  _search_field.accessibilityIdentifier = @"SHARiTOutlinerSearchField";
  _search_field.hidden = YES;
  [_search_field addAction:[UIAction actionWithHandler:^(UIAction *) {
                   [weak_self sk_searchChanged];
                 }]
          forControlEvents:UIControlEventEditingChanged];
  [_header addSubview:_search_field];

  UIButtonConfiguration *cancel = [UIButtonConfiguration plainButtonConfiguration];
  cancel.title = @"Cancel";
  _search_cancel = [UIButton buttonWithConfiguration:cancel
                                       primaryAction:[UIAction actionWithHandler:^(UIAction *) {
                                         [weak_self sk_closeSearch];
                                       }]];
  _search_cancel.hidden = YES;
  [_header addSubview:_search_cancel];
}

- (void)sk_layoutHeader
{
  const CGSize size = self.bounds.size;
  _header.frame = CGRectMake(0.0, 0.0, size.width, k_outliner_header);
  _title.frame = CGRectMake(4.0, 0.0, 44.0, k_outliner_header);
  _search_button.frame = CGRectMake(size.width - 48.0, 0.0, 44.0, k_outliner_header);
  _mode_button.frame = CGRectMake(48.0, 0.0, 52.0, k_outliner_header);
  _filter_button.frame = CGRectMake(size.width - 92.0, 0.0, 44.0, k_outliner_header);
  _mode_button.hidden = _searching;
  _filter_button.hidden = _searching;
  const CGSize cancel = [_search_cancel sizeThatFits:CGSizeMake(120.0, k_outliner_header)];
  _search_cancel.frame = CGRectMake(size.width - cancel.width - 4.0, 0.0, cancel.width,
                                    k_outliner_header);
  _search_field.frame = CGRectMake(8.0, 4.0,
                                   MAX(CGRectGetMinX(_search_cancel.frame) - 12.0, 40.0),
                                   k_outliner_header - 8.0);
  _title.hidden = _searching;
  _search_button.hidden = _searching;
  _search_field.hidden = !_searching;
  _search_cancel.hidden = !_searching;
  _scroll.frame = CGRectMake(0.0, k_outliner_header, size.width,
                             MAX(size.height - k_outliner_header, 0.0));
}

/** Blender's own filter (`filter_text`): the tree it builds then holds the matches and their
 * parents, opened (as desktop Blender's Outliner search shows them). */
- (void)sk_setFilter:(const std::string &)text
{
  __weak SHOutlinerHost *weak_self = self;
  enqueue_edit(nullptr, [weak_self, text](bContext *C) {
    SHOutlinerHost *host = weak_self;
    if (host == nil) {
      return;
    }
    [host sk_inRegion:C
                  run:[&](SpaceOutliner *so) {
                    bScreen *screen = CTX_wm_screen(C);
                    PointerRNA ptr = RNA_pointer_create_discrete(
                        screen ? &screen->id : nullptr, RNA_SpaceOutliner, so);
                    PropertyRNA *prop = RNA_struct_find_property(&ptr, "filter_text");
                    if (prop) {
                      set_string(C, Binding{ptr, prop}, text);
                    }
                    ED_region_tag_redraw(CTX_wm_region(C));
                  }];
  });
}

- (void)sk_openSearch
{
  _searching = YES;
  [self sk_layoutHeader];
  [_search_field becomeFirstResponder];
}

- (void)sk_searchChanged
{
  [self sk_setFilter:_search_field.text.length ? std::string(_search_field.text.UTF8String) :
                                                 std::string()];
}

/** Cancel (or Esc, or an empty field put away): the filter clears and the icon comes back. */
- (void)sk_closeSearch
{
  if (!_searching) {
    return;
  }
  _searching = NO;
  _search_field.text = @"";
  [_search_field resignFirstResponder];
  [self sk_setFilter:std::string()];
  _scroll_to_active = YES;
  [self sk_layoutHeader];
}

- (BOOL)isSearching
{
  return _searching;
}

- (NSArray<UIKeyCommand *> *)keyCommands
{
  if (!_searching) {
    return @[];
  }
  UIKeyCommand *esc = [UIKeyCommand keyCommandWithInput:UIKeyInputEscape
                                          modifierFlags:0
                                                 action:@selector(sk_closeSearch)];
  esc.wantsPriorityOverSystemBehavior = YES;
  return @[ esc ];
}

/** Development (overlap check): the search's controls, as shown now. */
- (NSArray<UIView *> *)searchViews
{
  return _searching ? @[ _search_field, _search_cancel ] : @[ _search_button ];
}

- (std::vector<OutRow> &)rows
{
  return _rows;
}

/** The enum's items, as Blender's RNA gives them (name, identifier, icon), for the given space. */
static std::vector<EnumPropertyItem> space_enum_items(SpaceOutliner *so, const char *prop_name)
{
  std::vector<EnumPropertyItem> r;
  PointerRNA ptr = RNA_pointer_create_discrete(nullptr, RNA_SpaceOutliner, so);
  PropertyRNA *prop = RNA_struct_find_property(&ptr, prop_name);
  if (prop == nullptr) {
    return r;
  }
  const EnumPropertyItem *items = nullptr;
  int tot = 0;
  bool free = false;
  RNA_property_enum_items(nullptr, &ptr, prop, &items, &tot, &free);
  for (int i = 0; items && i < tot; i++) {
    if (items[i].identifier && items[i].identifier[0]) {
      r.push_back(items[i]);
    }
  }
  /* (The strings are static in Blender's RNA definitions; only the array is freed.) */
  if (free) {
    MEM_delete(const_cast<EnumPropertyItem *>(items));
  }
  return r;
}

/** The header, when the mode or the filter changed: the mode's icon and menu (the native modes
 * only: a mode stays Blender's until all of it is native), and the filter's look. */
- (void)sk_updateHeader:(SpaceOutliner *)so
{
  if (so->outlinevis == _shown_mode && bool(so->filter & SO_FILTER_ID_TYPE) == bool(_shown_filter) &&
      so->filter_id_type == _shown_filter_type)
  {
    return;
  }
  _shown_mode = so->outlinevis;
  _shown_filter = (so->filter & SO_FILTER_ID_TYPE) != 0;
  _shown_filter_type = so->filter_id_type;
  __weak SHOutlinerHost *weak_self = self;
  NSMutableArray<UIMenuElement *> *modes = [NSMutableArray array];
  NSString *current_icon = @"OUTLINER";
  for (const EnumPropertyItem &item : space_enum_items(so, "display_mode")) {
    if (!mode_offered(short(item.value))) {
      continue;
    }
    NSString *icon = ns(icon_name(item.icon));
    const int value = item.value;
    UIAction *a = [UIAction actionWithTitle:ns(item.name)
                                      image:[SKIcons icon:icon size:20.0]
                                 identifier:nil
                                    handler:^(UIAction *) {
                                      [weak_self sk_setSpaceEnum:"display_mode" value:value also:nullptr on:NO];
                                    }];
    a.state = item.value == so->outlinevis ? UIMenuElementStateOn : UIMenuElementStateOff;
    if (item.value == so->outlinevis) {
      current_icon = icon;
    }
    [modes addObject:a];
  }
  _mode_button.menu = [UIMenu menuWithTitle:@"Display Mode" children:modes];
  UIButtonConfiguration *mc = _mode_button.configuration;
  mc.image = [SKIcons icon:current_icon size:22.0];
  mc.indicator = UIButtonConfigurationIndicatorPopup;
  _mode_button.configuration = mc;

  /* Blender File: the type filter as Blender's header has it (on or off, and which type). */
  const bool by_type = so->outlinevis == SO_LIBRARIES;
  UIButtonConfiguration *fc = _filter_button.configuration;
  fc.image = [SKIcons icon:(by_type && _shown_filter) ? @"FILTER_FILLED" : @"FILTER" size:20.0];
  _filter_button.configuration = fc;
  _filter_button.showsMenuAsPrimaryAction = by_type;
  if (by_type) {
    NSMutableArray<UIMenuElement *> *types = [NSMutableArray array];
    UIAction *all = [UIAction actionWithTitle:@"All Types"
                                        image:nil
                                   identifier:nil
                                      handler:^(UIAction *) {
                                        [weak_self sk_setSpaceEnum:nullptr value:0 also:"use_filter_id_type" on:NO];
                                      }];
    all.state = _shown_filter ? UIMenuElementStateOff : UIMenuElementStateOn;
    [types addObject:all];
    for (const EnumPropertyItem &item : space_enum_items(so, "filter_id_type")) {
      const int value = item.value;
      UIAction *a = [UIAction actionWithTitle:ns(item.name)
                                        image:[SKIcons icon:ns(icon_name(item.icon)) size:20.0]
                                   identifier:nil
                                      handler:^(UIAction *) {
                                        [weak_self sk_setSpaceEnum:"filter_id_type" value:value also:"use_filter_id_type" on:YES];
                                      }];
      a.state = (_shown_filter && item.value == so->filter_id_type) ? UIMenuElementStateOn :
                                                                      UIMenuElementStateOff;
      [types addObject:a];
    }
    _filter_button.menu = [UIMenu menuWithTitle:@"Filter by Type" children:types];
  }
  else {
    _filter_button.menu = nil;
  }
}

/** An enum of the space (and a boolean beside it) set through RNA, as Blender's header does. */
- (void)sk_setSpaceEnum:(const char *)prop_name value:(int)value also:(const char *)bool_prop on:(BOOL)on
{
  __weak SHOutlinerHost *weak_self = self;
  const std::string name = prop_name ? prop_name : "";
  const std::string bool_name = bool_prop ? bool_prop : "";
  enqueue_edit(nullptr, [weak_self, name, value, bool_name, on](bContext *C) {
    SHOutlinerHost *host = weak_self;
    if (host == nil) {
      return;
    }
    [host sk_inRegion:C
                  run:[&](SpaceOutliner *so) {
                    bScreen *screen = CTX_wm_screen(C);
                    PointerRNA ptr = RNA_pointer_create_discrete(
                        screen ? &screen->id : nullptr, RNA_SpaceOutliner, so);
                    if (!bool_name.empty()) {
                      if (PropertyRNA *prop = RNA_struct_find_property(&ptr, bool_name.c_str())) {
                        set_bool(C, Binding{ptr, prop}, -1, on);
                      }
                    }
                    if (!name.empty()) {
                      if (PropertyRNA *prop = RNA_struct_find_property(&ptr, name.c_str())) {
                        set_enum(C, Binding{ptr, prop}, value);
                      }
                    }
                    ED_region_tag_redraw(CTX_wm_region(C));
                  }];
  });
}

/** Development: the titles the mode switch (or the filter) offers now, "*" before the picked one. */
- (NSArray<NSString *> *)sk_devMenuTitles:(BOOL)filter
{
  NSMutableArray<NSString *> *r = [NSMutableArray array];
  for (UIMenuElement *e in (filter ? _filter_button : _mode_button).menu.children) {
    UIAction *a = (UIAction *)e;
    [r addObject:[NSString stringWithFormat:@"%@%@", ([e isKindOfClass:UIAction.class] && a.state == UIMenuElementStateOn) ? @"*" : @"", e.title]];
  }
  return r;
}

/** Development: a drag down a column, as SKDragToggle does it: each row's column toggle (in view)
 * set to one state (`sk_setDragToggleState`, its ValueChanged). Returns how many were set. */
- (int)sk_devDragColumn:(int)slot state:(BOOL)state rows:(const std::vector<NSInteger> &)indices
{
  int n = 0;
  for (const NSInteger i : indices) {
    SHOutlinerRowView *v = _visible[@(i)];
    for (SKToggleButton *b in v.columns) {
      if (!b.hidden && b.tag == slot) {
        [b sk_setDragToggleState:state];
        n++;
      }
    }
  }
  return n;
}

/** Development: a row's middle in the list (rows are laid out at fixed heights). */
- (CGPoint)sk_devRowPoint:(NSInteger)index
{
  return CGPointMake(_scroll.bounds.size.width * 0.5, 6.0 + (index + 0.5) * MAX(_row_height, 1.0));
}

- (void)sk_modeChanged
{
  _range_anchor = -1;
  [_scroll setContentOffset:CGPointZero animated:NO];
}

/** View Layer's filter: Blender's own OUTLINER_PT_filter popover (shown natively by SHARiT's
 * popups), opened under the button as Blender's header opens it. */
- (void)sk_filterPressed
{
  if (_shown_mode == SO_LIBRARIES) {
    return; /* (Its menu.) */
  }
  const CGRect f = [_filter_button convertRect:_filter_button.bounds toView:nil];
  const CGPoint at = CGPointMake(CGRectGetMidX(f), CGRectGetMaxY(f));
  __weak SHOutlinerHost *weak_self = self;
  enqueue_edit(nullptr, [weak_self, at](bContext *C) {
    SHOutlinerHost *host = weak_self;
    if (host == nil) {
      return;
    }
    [host sk_inRegion:C
                  run:[&](SpaceOutliner *) {
                    [host sk_pointerAt:at in:C];
                    ui::popover_panel_invoke(C, "OUTLINER_PT_filter", true, false, nullptr);
                  }];
  });
}

/** Blender's pointer at a point of the screen (UIKit's), so its popup opens there. */
- (void)sk_pointerAt:(CGPoint)point in:(bContext *)C
{
  wmWindow *win = CTX_wm_window(C);
  UIWindow *key = blender_window();
  if (win == nullptr || win->runtime == nullptr || win->runtime->eventstate == nullptr || key == nil) {
    return;
  }
  const CGFloat s = CGFloat(WM_window_native_pixel_x(win)) / MAX(key.bounds.size.width, 1.0);
  win->runtime->eventstate->xy[0] = int(point.x * s);
  win->runtime->eventstate->xy[1] = WM_window_native_pixel_y(win) - int(point.y * s);
}

- (void)sk_traitsChanged
{
  [self sk_reload];
}

- (void)sk_pinch:(UIPinchGestureRecognizer *)pinch
{
  switch (pinch.state) {
    case UIGestureRecognizerStateBegan:
      _pinch_start = [SKTheme scaleForTraits:self.traitCollection];
      break;
    case UIGestureRecognizerStateChanged: {
      /* Keep the row under the fingers in place while rows grow. */
      const CGFloat y = [pinch locationInView:_scroll].y;
      const CGFloat row = y / MAX(1.0, _row_height);
      const CGFloat screen_y = y - _scroll.contentOffset.y;
      [self sk_setScale:_pinch_start * pinch.scale];
      [self sk_reload];
      _scroll.contentOffset = CGPointMake(
          0.0,
          MAX(0.0,
              MIN(row * _row_height - screen_y,
                  _scroll.contentSize.height - _scroll.bounds.size.height)));
      break;
    }
    case UIGestureRecognizerStateEnded:
      [NSUserDefaults.standardUserDefaults
          setDouble:[SKTheme scaleForTraits:self.traitCollection]
             forKey:k_outliner_scale_key];
      break;
    default:
      break;
  }
}

- (void)setRowsFromTree:(SpaceOutliner *)space_outliner
              viewLayer:(ViewLayer *)view_layer
                  scene:(Scene *)scene
{
  const auto t0 = std::chrono::steady_clock::now();
  std::vector<OutRow> rows;
  rows.reserve(_rows.size() + 16);
  flatten(space_outliner, view_layer, scene, space_outliner->runtime->tree, 0, outliner_has_element_warnings(*space_outliner), rows);
  _rows = std::move(rows);
  _rowsGeneration = blender::ed::sharit::data_generation();
  _lastFlattenMs =
      std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  [self sk_reload];
}

- (void)setRows:(std::vector<OutRow> &&)rows flattenMs:(double)ms
{
  [self setRows:std::move(rows) flattenMs:ms generation:blender::ed::sharit::data_generation()];
}

- (void)setRows:(std::vector<OutRow> &&)rows flattenMs:(double)ms generation:(uint64_t)generation
{
  const bool rename_row_gone = _rename != nil &&
                               (_rename_row < 0 || size_t(_rename_row) >= rows.size() ||
                                rows[size_t(_rename_row)].id != _rename_id);
  if ((generation != _rowsGeneration || rename_row_gone) && _rename != nil) {
    /* A name being typed belongs to the rows it was opened on: it ends with them, unapplied.
     * So it does when its own row is gone or is another's now (its object deleted). */
    _rename_row = -1;
    [_rename resignFirstResponder];
    [_rename removeFromSuperview];
    _rename = nil;
  }
  _rowsGeneration = generation;
  _rows = std::move(rows);
  _lastFlattenMs = ms;
  [self sk_reload];
  if (_scroll_to_active && !_searching) {
    /* The row picked while searching, in the whole tree again. */
    _scroll_to_active = NO;
    for (size_t i = 0; i < _rows.size(); i++) {
      if (_rows[i].active || _rows[i].selected) {
        [_scroll scrollRectToVisible:CGRectMake(0.0, _row_height * CGFloat(i), 1.0, _row_height)
                            animated:YES];
        break;
      }
    }
  }
}

- (void)sk_reload
{
  _row_height = [SKTheme rowHeightForTraits:self.traitCollection];
  _scroll.contentSize = CGSizeMake(_scroll.bounds.size.width, _row_height * _rows.size() + 12.0);
  for (SHOutlinerRowView *v in _visible.allValues) {
    v.hidden = YES;
    [_pool addObject:v];
  }
  [_visible removeAllObjects];
  [self sk_layoutVisibleRows];
}

- (void)scrollViewDidScroll:(UIScrollView *)scroll_view
{
  [self sk_layoutVisibleRows];
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  [self sk_layoutHeader];
  _scroll.contentSize = CGSizeMake(_scroll.bounds.size.width, _row_height * _rows.size() + 12.0);
  [self sk_layoutVisibleRows];
}

/** Shows the rows in view, reusing row views that scrolled out. */
- (void)sk_layoutVisibleRows
{
  const auto t0 = std::chrono::steady_clock::now();
  if (_row_height <= 0.0) {
    _row_height = [SHOutlinerRowView rowHeightForTraits:self.traitCollection];
  }
  const CGFloat top = _scroll.contentOffset.y;
  const CGFloat bottom = top + _scroll.bounds.size.height;
  const NSInteger first = MAX(0, NSInteger(floor(top / _row_height)) - 2);
  const NSInteger last = MIN(NSInteger(_rows.size()) - 1, NSInteger(ceil(bottom / _row_height)) + 2);

  /* Recycle rows that left the visible range. */
  for (NSNumber *key in _visible.allKeys) {
    const NSInteger i = key.integerValue;
    if (i < first || i > last) {
      SHOutlinerRowView *v = _visible[key];
      v.hidden = YES;
      [_pool addObject:v];
      [_visible removeObjectForKey:key];
    }
  }
  UITraitCollection *traits = self.traitCollection;
  UIFont *font = [SHOutlinerRowView fontForTraits:traits];
  const CGFloat icon_size = [SHOutlinerRowView iconSizeForTraits:traits];
  for (NSInteger i = first; i <= last; i++) {
    if (_visible[@(i)]) {
      continue;
    }
    SHOutlinerRowView *v = _pool.lastObject;
    if (v) {
      [_pool removeLastObject];
    }
    else {
      v = [[SHOutlinerRowView alloc] init];
      __weak SHOutlinerHost *weak_self = self;
      __weak SHOutlinerRowView *weak_v = v;
      [v.eye addAction:[UIAction actionWithHandler:^(UIAction *action) {
               [weak_self sk_eyeChanged:weak_v.rowIndex hidden:weak_v.eye.value];
             }]
          forControlEvents:UIControlEventValueChanged];
      [v.modeButton addAction:[UIAction actionWithHandler:^(UIAction *action) {
                      [weak_self sk_column:weak_v.rowIndex slot:0 pushed:weak_v.modeButton.value];
                    }]
             forControlEvents:UIControlEventValueChanged];
      [v.fake addAction:[UIAction actionWithHandler:^(UIAction *action) {
                [weak_self sk_fakeUserChanged:weak_v.rowIndex on:weak_v.fake.value];
              }]
           forControlEvents:UIControlEventValueChanged];
      [_scroll addSubview:v];
    }
    [self sk_configure:v row:i font:font iconSize:icon_size];
    _visible[@(i)] = v;
  }
  const double ms =
      std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  _lastLayoutMs = ms;
  _worstLayoutMs = MAX(_worstLayoutMs, ms);
}

- (void)sk_configure:(SHOutlinerRowView *)v
                 row:(NSInteger)i
                font:(UIFont *)font
            iconSize:(CGFloat)icon_size
{
  const OutRow &row = _rows[size_t(i)];
  v.rowIndex = i;
  v.hidden = NO;
  v.frame = CGRectMake(4.0, 6.0 + i * _row_height, _scroll.bounds.size.width - 8.0, _row_height);
  v.depth = row.depth;
  v.hasEye = row.has_eye;
  v.name.font = font;
  v.name.text = ns(row.name);
  v.name.textColor = [SHOutlinerRowView nameColorActive:row.active];
  v.icon.image = [SKIcons icon:ns(row.icon) size:icon_size];
  v.icon.tintColor = [SHOutlinerRowView iconTintObject:row.idcode == ID_OB
                                          collection:row.type == TSE_LAYER_COLLECTION];
  [v setDisclosure:row.has_children open:row.open iconSize:icon_size];
  v.eye.value = row.eye_hidden;
  v.hasUsers = row.has_users;
  v.usersCountOnly = row.users_count_only;
  if (row.has_users) {
    v.fake.value = row.fake_user;
    v.fake.enabled = !row.linked;
    v.fake.accessibilityValue = [NSString stringWithFormat:@"%d users", row.users];
    v.users.text = row.users > 999 ? @"999+" : [NSString stringWithFormat:@"%d", row.users];
    /* (Blender: red with no users and no fake user, the data-block goes when the file is saved.) */
    v.users.textColor = row.no_users ? UIColor.systemRedColor : SKTheme.labelSecondary;
  }
  /* View Layer's columns: Blender's buttons for this row, each in its slot. */
  v.rightColumns = _rightColumns;
  v.hasModeColumn = NO;
  NSUInteger used = 0;
  for (const OutRow::Column &col : row.columns) {
    SKToggleButton *b = nil;
    if (col.slot == 0) {
      b = v.modeButton;
      v.hasModeColumn = YES;
    }
    else {
      if (used < v.columns.count) {
        b = v.columns[used];
      }
      else {
        b = [SKToggleButton buttonWithTitle:nil icon:@"BLANK1" style:SKButtonStyleBareIcon];
        b.tintsWhenOn = NO;
        __weak SHOutlinerHost *weak_self = self;
        __weak SHOutlinerRowView *weak_v = v;
        __weak SKToggleButton *weak_b = b;
        [b addAction:[UIAction actionWithHandler:^(UIAction *) {
             [weak_self sk_column:weak_v.rowIndex slot:int(weak_b.tag) pushed:weak_b.value];
           }]
            forControlEvents:UIControlEventValueChanged];
        [v addSubview:b];
        [v.columns addObject:b];
      }
      used++;
    }
    b.hidden = NO;
    b.tag = col.slot;
    b.title = col.text.empty() ? nil : ns(col.text);
    b.icon = col.icon_off.empty() ? nil : ns(col.icon_off);
    b.onIcon = col.icon_on.empty() ? nil : ns(col.icon_on);
    b.value = col.on;
    b.dragToggleEnabled = col.is_toggle;
    b.enabled = !col.disabled;
    /* Blender's inactive look: a parent's setting overrides this one. */
    b.alpha = col.inactive ? 0.4 : 1.0;
    b.accessibilityLabel = ns(col.tip.substr(0, col.tip.find('\n')));
  }
  for (NSUInteger k = used; k < v.columns.count; k++) {
    v.columns[k].hidden = YES;
  }
  v.modeButton.hidden = !v.hasModeColumn;
  v.warn.hidden = row.warning.empty();
  if (!row.warning.empty()) {
    UIAction *text = [UIAction actionWithTitle:ns(row.warning) image:nil identifier:nil handler:^(UIAction *) {}];
    text.attributes = UIMenuElementAttributesDisabled;
    v.warn.menu = [UIMenu menuWithTitle:@"" children:@[ text ]];
    v.warn.accessibilityLabel = ns("Warning: " + row.warning);
  }
  v.backgroundColor = [SHOutlinerRowView fillActive:row.active
                                            selected:row.selected
                                          dropTarget:_drop_target == i];
  v.accessibilityLabel = ns(row.name);
  v.accessibilityValue = row.has_children ? (row.open ? @"Expanded" : @"Collapsed") : nil;
  v.accessibilityTraits = UIAccessibilityTraitButton |
                          (row.selected ? UIAccessibilityTraitSelected : 0);
  [v setNeedsLayout];
}

- (NSInteger)sk_rowAt:(CGPoint)point_in_scroll
{
  const NSInteger i = NSInteger(floor((point_in_scroll.y - 6.0) / MAX(1.0, _row_height)));
  return (i >= 0 && i < NSInteger(_rows.size())) ? i : -1;
}

/* -------------------------------------------------------------------- */
/* Gestures → Blender (queued, run with a context in the main loop). */

/** The rows are Blender's data as it is now (see #rowsGeneration). */
- (BOOL)sk_rowsCurrent
{
  return _rowsGeneration == blender::ed::sharit::data_generation();
}

/** The row's tap and double tap take no touch that lands on one of the row's controls (the eye,
 * the camera, the check, the fake user, the name being edited): that touch is the control's
 * alone. They took it too (11-29): a tap on a switch also selected the row's object about a
 * second later (a second undo step), and two taps on a switch were a double tap on the row,
 * which lost the second and opened the row's name for typing. */
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch
{
  if (![gesture isKindOfClass:UITapGestureRecognizer.class]) {
    return YES;
  }
  for (UIView *v = touch.view; v != nil && v != _scroll; v = v.superview) {
    if ([v isKindOfClass:UIControl.class]) {
      return NO;
    }
  }
  return YES;
}

- (void)sk_tap:(UITapGestureRecognizer *)tap
{
  const CGPoint p = [tap locationInView:_scroll];
  const NSInteger i = [self sk_rowAt:p];
  if (i < 0 || ![self sk_rowsCurrent]) {
    return;
  }
  const CGFloat icon = [SKTheme iconSizeForTraits:self.traitCollection];
  const CGFloat chevron_x = 10.0 + _rows[size_t(i)].depth * (icon + 4.0);
  if (_rows[size_t(i)].has_children && p.x < chevron_x + icon + 8.0) {
    [self toggleOpenRow:i];
    return;
  }
  const SKModifierFlags mods = [SKModifiers.shared flagsForEvent:nil];
  [self selectRow:i extend:(mods & SKModifierCtrl) != 0 range:(mods & SKModifierShift) != 0];
  [SKModifiers.shared consumeLatched];
  [SKHaptics play:SKHapticEventSelection inView:_scroll at:p];
}

- (void)sk_doubleTap:(UITapGestureRecognizer *)tap
{
  const NSInteger i = [self sk_rowAt:[tap locationInView:_scroll]];
  if (i < 0 || ![self sk_rowsCurrent] || !_rows[size_t(i)].id.is_set() ||
      _rows[size_t(i)].id_linked)
  {
    return;
  }
  /* Rename in place. */
  [_rename removeFromSuperview];
  SHOutlinerRowView *v = _visible[@(i)];
  if (v == nil) {
    return;
  }
  _rename_row = i;
  _rename_id = _rows[size_t(i)].id;
  _rename = [[UITextField alloc] initWithFrame:[_scroll convertRect:v.name.frame fromView:v]];
  _rename.text = ns(_rows[size_t(i)].name);
  _rename.font = v.name.font;
  _rename.textColor = UIColor.whiteColor;
  _rename.backgroundColor = SKTheme.fieldFillActive;
  _rename.layer.cornerRadius = 6.0;
  _rename.returnKeyType = UIReturnKeyDone;
  _rename.autocorrectionType = UITextAutocorrectionTypeNo;
  _rename.delegate = self;
  [_scroll addSubview:_rename];
  [_rename becomeFirstResponder];
  [_rename selectAll:nil];
}

- (BOOL)textFieldShouldReturn:(UITextField *)field
{
  [field resignFirstResponder];
  return YES;
}

- (void)textFieldDidEndEditing:(UITextField *)field
{
  if (field == _search_field) {
    /* Put away empty: nothing to keep, back to the icon. A query stays (its results show). */
    if (_search_field.text.length == 0) {
      [self sk_closeSearch];
    }
    return;
  }
  const NSInteger i = _rename_row;
  NSString *text = field.text;
  [field removeFromSuperview];
  _rename = nil;
  _rename_row = -1;
  if (i < 0 || size_t(i) >= _rows.size() || text.length == 0) {
    return;
  }
  if (![self sk_rowsCurrent]) {
    /* The entry outlived the data its row was read from (another file was loaded, an undo):
     * the row's data-block may be gone. Nothing is renamed. (It was, through the old pointer:
     * a crash in the rename, two times in three, 11-29.) */
    return;
  }
  const keys::Data key = _rename_id;
  if (_rows[size_t(i)].id != key) {
    return;
  }
  const std::string name = text.UTF8String;
  enqueue_edit(nullptr, [key, name](bContext *C) {
    ID *id = key.id(CTX_data_main(C));
    if (id == nullptr) {
      /* (Deleted since the row was read.) */
      return;
    }
    PointerRNA ptr = RNA_id_pointer_create(id);
    PropertyRNA *prop = RNA_struct_find_property(&ptr, "name");
    if (prop) {
      set_string(C, Binding{ptr, prop}, name);
      door::undo_push(C, "Rename");
      WM_event_add_notifier(C, NC_ID | NA_RENAME, nullptr);
    }
  });
}

/** Runs `fn` with the context pointing at this Outliner's region. */
- (void)sk_inRegion:(bContext *)C run:(const std::function<void(SpaceOutliner *)> &)fn
{
  const door::Scope scope(C, door::Where::at(_place));
  if (!scope.ok()) {
    return;
  }
  if (SpaceOutliner *so = CTX_wm_space_outliner(C)) {
    fn(so);
  }
}

- (void)selectRow:(NSInteger)index extend:(BOOL)extend range:(BOOL)range
{
  if (index < 0 || size_t(index) >= _rows.size() || ![self sk_rowsCurrent]) {
    return;
  }
  const std::vector<ElemKey> path = _rows[size_t(index)].path;
  /* Range: everything between the anchor and here (Blender's Shift-click). */
  std::vector<std::vector<ElemKey>> range_elems;
  if (range && _range_anchor >= 0 && size_t(_range_anchor) < _rows.size()) {
    const NSInteger a = MIN(_range_anchor, index), b = MAX(_range_anchor, index);
    for (NSInteger i = a; i <= b; i++) {
      range_elems.push_back(_rows[size_t(i)].path);
    }
  }
  else {
    _range_anchor = index;
  }
  const bool already = _rows[size_t(index)].active && _rows[size_t(index)].selected;
  __weak SHOutlinerHost *weak_self = self;
  enqueue_edit(nullptr, [weak_self, path, extend, range_elems, already](bContext *C) {
    SHOutlinerHost *host = weak_self;
    if (host == nil) {
      return;
    }
    [host sk_inRegion:C
                  run:[&](SpaceOutliner *so) {
                    if (!range_elems.empty()) {
                      outliner_flag_set(*so, TSE_SELECTED, false);
                      for (const std::vector<ElemKey> &e : range_elems) {
                        if (TreeElement *te = row_element(C, so, e)) {
                          outliner_item_select(C, so, te, OL_ITEM_SELECT | OL_ITEM_EXTEND);
                        }
                      }
                    }
                    TreeElement *te = row_element(C, so, path);
                    if (te == nullptr) {
                      return;
                    }
                    /* As a click: always select unless extending an active, selected item. */
                    const bool select = !extend || !already;
                    const short flag = OL_ITEM_ACTIVATE |
                                       (select ? OL_ITEM_SELECT : OL_ITEM_DESELECT) |
                                       OL_ITEM_SELECT_DATA | (extend ? OL_ITEM_EXTEND : 0);
                    outliner_item_select(C, so, te, flag);
                    ED_region_tag_redraw_no_rebuild(CTX_wm_region(C));
                    ED_outliner_select_sync_from_outliner(C, so);
                    door::undo_push(C, "Outliner Selection Change");
                  }];
  });
}

- (void)toggleOpenRow:(NSInteger)index
{
  if (index < 0 || size_t(index) >= _rows.size() || ![self sk_rowsCurrent]) {
    return;
  }
  /* Blender's tree store keeps the state; the redraw shows it. */
  const std::vector<ElemKey> path = _rows[size_t(index)].path;
  __weak SHOutlinerHost *weak_self = self;
  enqueue_edit(nullptr, [weak_self, path](bContext *C) {
    SHOutlinerHost *host = weak_self;
    if (host == nil) {
      return;
    }
    [host sk_inRegion:C
                  run:[&](SpaceOutliner *so) {
                    if (TreeElement *te = row_element(C, so, path)) {
                      TREESTORE(te)->flag ^= TSE_CLOSED;
                      ED_region_tag_redraw(CTX_wm_region(C));
                    }
                  }];
  });
  [SKHaptics play:SKHapticEventSelection inView:_scroll at:CGPointZero];
}

- (void)sk_eyeChanged:(NSInteger)index hidden:(BOOL)hidden
{
  if (index < 0 || size_t(index) >= _rows.size() || ![self sk_rowsCurrent]) {
    return;
  }
  const OutRow row = _rows[size_t(index)];
  __weak SHOutlinerHost *weak_self = self;
  enqueue_edit(nullptr, [weak_self, row, hidden](bContext *C) {
    SHOutlinerHost *host = weak_self;
    if (host == nil) {
      return;
    }
    [host sk_inRegion:C
                  run:[&](SpaceOutliner *so) {
                    TreeElement *te = row_element(C, so, row.path);
                    if (te == nullptr) {
                      return;
                    }
                    Scene *scene = CTX_data_scene(C);
                    ViewLayer *view_layer = CTX_data_view_layer(C);
                    PointerRNA ptr = {};
                    PropertyRNA *prop = nullptr;
                    /* The same properties Blender's eye column edits. */
                    if (row.idcode == ID_OB && row.type == TSE_SOME_ID) {
                      Base *base = BKE_view_layer_base_find(
                          view_layer,
                          reinterpret_cast<Object *>(row.id.id(CTX_data_main(C))));
                      if (base) {
                        ptr = RNA_pointer_create_discrete(&scene->id, RNA_ObjectBase, base);
                        prop = RNA_struct_find_property(&ptr, "hide_viewport");
                      }
                    }
                    else if (row.type == TSE_LAYER_COLLECTION && te->directdata) {
                      ptr = RNA_pointer_create_discrete(
                          &scene->id, RNA_LayerCollection, te->directdata);
                      prop = RNA_struct_find_property(&ptr, "hide_viewport");
                    }
                    if (prop) {
                      set_bool(C, Binding{ptr, prop}, -1, hidden);
                      door::undo_push(C, hidden ? "Hide" : "Show");
                      ED_region_tag_redraw(CTX_wm_region(C));
                    }
                  }];
  });
}

/** Blender File's fake user: the data-block's `use_fake_user`, the property Blender's column edits. */
- (void)sk_fakeUserChanged:(NSInteger)index on:(BOOL)on
{
  if (index < 0 || size_t(index) >= _rows.size() || ![self sk_rowsCurrent] ||
      !_rows[size_t(index)].id.is_set())
  {
    return;
  }
  const keys::Data key = _rows[size_t(index)].id;
  __weak SHOutlinerHost *weak_self = self;
  enqueue_edit(nullptr, [weak_self, key, on](bContext *C) {
    SHOutlinerHost *host = weak_self;
    /* (The data-block may have gone since the row was read.) */
    ID *id = key.id(CTX_data_main(C));
    if (host == nil || id == nullptr || ID_IS_LINKED(id)) {
      return;
    }
    PointerRNA ptr = RNA_id_pointer_create(id);
    PropertyRNA *prop = RNA_struct_find_property(&ptr, "use_fake_user");
    if (prop) {
      set_bool(C, Binding{ptr, prop}, -1, on);
      door::undo_push(C, on ? "Add Fake User" : "Clear Fake User");
      ED_region_tag_redraw(CTX_wm_region(C));
    }
  });
}

/** A column's toggle changed (a tap, or a drag across the column setting each to one state, as
 * Blender's drag-lock does): Blender's own button for that row and column, run as a click runs it
 * (`ui::button_execute`, then its postponed functions: its value flipped, its callback with the
 * puck's Shift and Ctrl for children and isolation, its RNA update and undo push), when its state
 * isn't the one asked already. */
- (void)sk_column:(NSInteger)index slot:(int)slot pushed:(BOOL)pushed
{
  const SKModifierFlags mods = [SKModifiers.shared flagsForEvent:nil];
  [SKModifiers.shared consumeLatched];
  [self sk_column:index slot:slot pushed:pushed mods:mods];
}

- (void)sk_column:(NSInteger)index slot:(int)slot pushed:(BOOL)pushed mods:(SKModifierFlags)mods
{
  if (index < 0 || size_t(index) >= _rows.size() || ![self sk_rowsCurrent]) {
    return;
  }
  const std::vector<ElemKey> path = _rows[size_t(index)].path;
  __weak SHOutlinerHost *weak_self = self;
  enqueue_edit(nullptr, [weak_self, path, slot, pushed, mods](bContext *C) {
    SHOutlinerHost *host = weak_self;
    if (host == nil) {
      return;
    }
    [host sk_inRegion:C
                  run:[&](SpaceOutliner *so) {
                    ARegion *region = CTX_wm_region(C);
                    TreeElement *te = row_element(C, so, path);
                    if (te == nullptr) {
                      return;
                    }
                    const int ys = int(te->ys);
                    with_column_buttons(C, region, so, [&](ui::Block &block) {
                      ui::Button *but = nullptr;
                      for (int64_t b = 0; b < block.buttons_ptrs.size(); b++) {
                        ui::Button *bt = block.buttons_ptrs[b].get();
                        if (int(bt->rect.ymin) == ys && column_slot(*region, *bt) == slot) {
                          but = bt;
                          break;
                        }
                      }
                      const bool has_value = but && (but->rnaprop || but->poin);
                      if (but == nullptr || (but->flag & ui::BUT_DISABLED) ||
                          (has_value && bool(but->flag & ui::UI_SELECT) == bool(pushed)))
                      {
                        return;
                      }
                      wmWindow *win = CTX_wm_window(C);
                      wmEvent *state = (win && win->runtime) ? win->runtime->eventstate : nullptr;
                      const wmEventModifierFlag mod0 = state ? state->modifier : wmEventModifierFlag(0);
                      if (state) {
                        state->modifier = wmEventModifierFlag(((mods & SKModifierShift) ? KM_SHIFT : 0) |
                                                              ((mods & SKModifierCtrl) ? KM_CTRL : 0));
                      }
                      /* (Blender's execute wants the block in the region's list, for its time.) */
                      BLI_addtail(&region->runtime->uiblocks, &block);
                      ui::button_execute(C, region, but);
                      /* Its undo step queued, as Blender's handler queues it after a button: the
                       * execute leaves that to its caller (the viewport's wrapper of Blender's
                       * apply_but_undo). */
                      ui::button_undo_queue(but);
                      BLI_remlink(&region->runtime->uiblocks, &block);
                      /* Its postponed functions now, as after an event: the callback (reading
                       * Shift and Ctrl), the RNA update and the undo push queued above. */
                      ui::button_funcs_after_apply(C);
                      if (state) {
                        state->modifier = mod0;
                      }
                    });
                    ED_region_tag_redraw(region);
                  }];
  });
}

/** Blender's drop: an object onto a collection moves it there; onto an object parents it. */
- (void)dropRow:(NSInteger)from onto:(NSInteger)to
{
  if (from < 0 || to < 0 || from == to || size_t(from) >= _rows.size() ||
      size_t(to) >= _rows.size() || ![self sk_rowsCurrent])
  {
    return;
  }
  const OutRow src = _rows[size_t(from)];
  const OutRow dst = _rows[size_t(to)];
  if (src.idcode != ID_OB || !src.id.is_set()) {
    return;
  }
  __weak SHOutlinerHost *weak_self = self;
  enqueue_edit(nullptr, [weak_self, src, dst](bContext *C) {
    SHOutlinerHost *host = weak_self;
    if (host == nil) {
      return;
    }
    Main *bmain = CTX_data_main(C);
    Scene *scene = CTX_data_scene(C);
    Object *ob = reinterpret_cast<Object *>(src.id.id(bmain));
    if (ob == nullptr || !BKE_id_is_editable(bmain, &ob->id)) {
      return;
    }
    [host sk_inRegion:C
                  run:[&](SpaceOutliner *so) {
                    TreeElement *src_te = row_element(C, so, src.path);
                    TreeElement *dst_te = row_element(C, so, dst.path);
                    if (src_te == nullptr || dst_te == nullptr) {
                      return;
                    }
                    bool changed = false;
                    if (dst.idcode == ID_OB && dst.type == TSE_SOME_ID) {
                      changed = ed::object::parent_set(CTX_wm_reports(C),
                                                       C,
                                                       scene,
                                                       ob,
                                                       reinterpret_cast<Object *>(
                                                           dst.id.id(bmain)),
                                                       ed::object::PAR_OBJECT,
                                                       false,
                                                       false,
                                                       nullptr);
                      if (changed) {
                        DEG_relations_tag_update(bmain);
                        WM_event_add_notifier(C, NC_OBJECT | ND_TRANSFORM, nullptr);
                        WM_event_add_notifier(C, NC_OBJECT | ND_PARENT, nullptr);
                      }
                    }
                    else if (dst.type == TSE_LAYER_COLLECTION && dst_te->directdata) {
                      Collection *to =
                          static_cast<LayerCollection *>(dst_te->directdata)->collection;
                      Collection *from = nullptr;
                      /* The collection the object is listed under. */
                      for (TreeElement *p = src_te->parent; p; p = p->parent) {
                        if (TREESTORE(p)->type == TSE_LAYER_COLLECTION && p->directdata) {
                          from = static_cast<LayerCollection *>(p->directdata)->collection;
                          break;
                        }
                      }
                      if (to && from && to != from) {
                        BKE_collection_object_move(bmain, scene, to, from, ob);
                        changed = true;
                        DEG_relations_tag_update(bmain);
                        WM_main_add_notifier(NC_SCENE | ND_LAYER, nullptr);
                      }
                    }
                    if (changed) {
                      door::undo_push(C, "Drag and Drop");
                      ED_region_tag_redraw(CTX_wm_region(C));
                    }
                  }];
  });
}

/* -------------------------------------------------------------------- */
/* Context menu (long press). */

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction
                        configurationForMenuAtLocation:(CGPoint)location
{
  /* Blender's own menu for the item, as its right click opens it (it selects the item first);
   * SHARiT's popups show it natively. No system menu: the hold's lift stays the drag's. */
  [self sk_menuForRow:[self sk_rowAt:location] at:location];
  return nil;
}

/** The right click's menu: on a row, Blender's own dispatch for the element
 * (`outliner_operation_menu_for_element`: OUTLINER_MT_object, OUTLINER_MT_collection, the ID,
 * library, scene and data operations with OUTLINER_MT_context_menu); elsewhere,
 * OUTLINER_MT_context_menu, as Blender's falls through to it. At the finger. */
- (void)sk_menuForRow:(NSInteger)index at:(CGPoint)point_in_scroll
{
  const std::vector<ElemKey> path = (index >= 0 && size_t(index) < _rows.size() &&
                                     [self sk_rowsCurrent]) ?
                                        _rows[size_t(index)].path :
                                        std::vector<ElemKey>();
  const CGPoint at = [_scroll convertPoint:point_in_scroll toView:nil];
  __weak SHOutlinerHost *weak_self = self;
  enqueue_edit(nullptr, [weak_self, path, at](bContext *C) {
    SHOutlinerHost *host = weak_self;
    if (host == nil) {
      return;
    }
    [host sk_inRegion:C
                  run:[&](SpaceOutliner *so) {
                    [host sk_pointerAt:at in:C];
                    TreeElement *te = path.empty() ? nullptr : row_element(C, so, path);
                    if (te == nullptr ||
                        outliner_operation_menu_for_element(C, CTX_wm_region(C), so, te) ==
                            OPERATOR_CANCELLED)
                    {
                      WM_menu_name_call(C, "OUTLINER_MT_context_menu", wm::OpCallContext::InvokeRegionWin);
                    }
                  }];
  });
  [SKHaptics play:SKHapticEventSelection inView:_scroll at:point_in_scroll];
}

/* -------------------------------------------------------------------- */
/* Drag and drop (native: lift, move, drop on a row). */

- (NSArray<UIDragItem *> *)dragInteraction:(UIDragInteraction *)interaction
                  itemsForBeginningSession:(id<UIDragSession>)session
{
  const NSInteger i = [self sk_rowAt:[session locationInView:_scroll]];
  /* (Moving and parenting are View Layer's drops, as in Blender.) */
  if (i < 0 || _rows[size_t(i)].idcode != ID_OB || _shown_mode != SO_VIEW_LAYER) {
    return @[];
  }
  NSItemProvider *provider = [[NSItemProvider alloc] initWithObject:ns(_rows[size_t(i)].name)];
  UIDragItem *item = [[UIDragItem alloc] initWithItemProvider:provider];
  item.localObject = @(i);
  [SKHaptics play:SKHapticEventPickUp inView:_scroll at:[session locationInView:_scroll]];
  return @[ item ];
}

- (UITargetedDragPreview *)dragInteraction:(UIDragInteraction *)interaction
                     previewForLiftingItem:(UIDragItem *)item
                                   session:(id<UIDragSession>)session
{
  SHOutlinerRowView *v = _visible[item.localObject];
  if (v == nil) {
    return nil;
  }
  UIPreviewParameters *params = [[UIPreviewParameters alloc] init];
  params.visiblePath = [UIBezierPath bezierPathWithRoundedRect:v.bounds
                                                  cornerRadius:SKTheme.fieldCornerRadius];
  return [[UITargetedDragPreview alloc] initWithView:v parameters:params];
}

- (BOOL)dropInteraction:(UIDropInteraction *)interaction canHandleSession:(id<UIDropSession>)session
{
  return session.localDragSession != nil;
}

- (UIDropProposal *)dropInteraction:(UIDropInteraction *)interaction
                   sessionDidUpdate:(id<UIDropSession>)session
{
  const NSInteger target = [self sk_rowAt:[session locationInView:_scroll]];
  const NSNumber *from = session.localDragSession.items.firstObject.localObject;
  bool ok = false;
  if (target >= 0 && from && target != from.integerValue) {
    const OutRow &dst = _rows[size_t(target)];
    ok = (dst.idcode == ID_OB && dst.type == TSE_SOME_ID) || dst.type == TSE_LAYER_COLLECTION;
  }
  if (_drop_target != (ok ? target : -1)) {
    _drop_target = ok ? target : -1;
    [self sk_reload];
  }
  return [[UIDropProposal alloc] initWithDropOperation:ok ? UIDropOperationMove :
                                                            UIDropOperationForbidden];
}

- (void)dropInteraction:(UIDropInteraction *)interaction performDrop:(id<UIDropSession>)session
{
  const NSNumber *from = session.localDragSession.items.firstObject.localObject;
  const NSInteger to = _drop_target;
  _drop_target = -1;
  if (from && to >= 0) {
    [self dropRow:from.integerValue onto:to];
    [SKHaptics play:SKHapticEventDrop inView:_scroll at:[session locationInView:_scroll]];
  }
  [self sk_reload];
}

- (void)dropInteraction:(UIDropInteraction *)interaction sessionDidEnd:(id<UIDropSession>)session
{
  if (_drop_target >= 0) {
    _drop_target = -1;
    [self sk_reload];
  }
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Region Tracking
 * \{ */

/** The native lists, each found by its region's name (`host.place`), never by its address:
 * Blender gives a freed region's address to the next one. */
static std::vector<SHOutlinerHost *> &outliner_hosts()
{
  static std::vector<SHOutlinerHost *> hosts;
  return hosts;
}

static SHOutlinerHost *outliner_host_at(const keys::Place &place)
{
  for (SHOutlinerHost *host : outliner_hosts()) {
    if (host.place == place) {
      return host;
    }
  }
  return nil;
}

static void outliner_host_forget(SHOutlinerHost *host)
{
  std::vector<SHOutlinerHost *> &hosts = outliner_hosts();
  hosts.erase(std::remove(hosts.begin(), hosts.end(), host), hosts.end());
}

static UIWindow *outliner_key_window()
{
  return blender_window();
}

static CGRect outliner_region_frame(wmWindow *win, ARegion *region, UIWindow *window)
{
  const int win_w = WM_window_native_pixel_x(win);
  const int win_h = WM_window_native_pixel_y(win);
  const CGFloat s = (window.bounds.size.width > 0.0) ? CGFloat(win_w) / window.bounds.size.width :
                                                       2.0;
  const rcti &r = region->winrct;
  return CGRectMake(r.xmin / s,
                    (win_h - r.ymax - 1) / s,
                    (r.xmax - r.xmin + 1) / s,
                    (r.ymax - r.ymin + 1) / s);
}

bool blender::ed::sharit::outliner_switch_on()
{
  if (@available(iOS 26.0, *)) {
    /* Native by default in Classic Touch's frame; elsewhere only by the development switch. */
    return frame_active() || SHARIT_DEV_SWITCH("sharit_outliner_");
  }
  return false;
}

/** The host's region now, when it is an Outliner's. */
static std::optional<keys::PlaceFound> outliner_place_shown(const keys::Place &place)
{
  bContext *C = main_context();
  std::optional<keys::PlaceFound> found = C ? place.resolve(C) : std::nullopt;
  if (!found || found->area == nullptr || found->region == nullptr ||
      found->area->spacetype != SPACE_OUTLINER)
  {
    return std::nullopt;
  }
  return found;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Development requests (the A10 check: `sharit_outliner_log_` on)
 *
 * Documents/sharit_outliner_request "tag|step", answered in run/sharit_outliner_answer.txt as
 * "tag step: answer". Steps, on the first native Outliner:
 * - "state": the mode, the filter, the row count, and what the switch and the filter offer;
 * - "rows": each row "name|users|fake|nousers|linked|warning", ";" between them;
 * - "mode:<display_mode>", "filter:<filter_id_type>" or "filter:ALL": picked as the menus pick
 *   (only what they offer);
 * - "fake:<name>": the row's fake user toggled, as a tap on it;
 * - "hold:<name>" or "hold:": a hold on the row (or below the rows): Blender's menu;
 * - "popup": Blender's popups up now, the top one's labels, and how many are shown natively;
 * - "cols:<name>": the row's columns (View Layer: Blender's buttons), "slot:off/on icon:pushed:
 *   inactive:text"; "col:<name>:<slot>:<0|1>[:shift|:ctrl]": one set as a finger sets it;
 * - "drag:<slot>:<0|1>:<name>,<name>": a drag down a column over those rows (the toggles' own path);
 * - "filterpress": the filter button tapped (View Layer: Blender's filter popover);
 * - "pick:<label>": an item of the native menu picked; "close": Blender's popups closed.
 * \{ */

static std::string outliner_dev_popup(bContext *C)
{
  /* Every window's screen (the request's context may have no window: A10a's second try, 11-27,
   * read none while SHARiT's popups showed one), as `popups_close_blender` looks. */
  wmWindowManager *wm = CTX_wm_manager(C);
  int n = 0;
  std::string labels;
  for (wmWindow &win : wm ? wm->windows : ListBaseT<wmWindow>{}) {
    bScreen *screen = WM_window_get_active_screen(&win);
    for (ARegion &region : screen ? screen->regionbase : ListBaseT<ARegion>{}) {
      if (region.regiontype != RGN_TYPE_TEMPORARY) {
        continue;
      }
      n++;
      labels.clear();
      if (const ui::Block *block = region.runtime->uiblocks.first()) {
        for (int64_t i = 0; i < block->buttons_ptrs.size(); i++) {
          const std::string &str = block->buttons_ptrs[i]->str;
          if (!str.empty()) {
            labels += (labels.empty() ? "" : ",") + str;
          }
        }
      }
    }
  }
  /* Report only (the master's word, 11-27): whether the request's context had a window. */
  return "popups " + std::to_string(n) + " native " + std::to_string(popups_native_count()) +
         " top [" + labels + "]" + (CTX_wm_window(C) == nullptr ? " (context window null)" :
                                                                   " (context window set)");
}

static void outliner_dev_requests(bContext *C, SHOutlinerHost *host)
{
  if (!SHARIT_DEV_SWITCH("sharit_outliner_log_")) {
    return;
  }
  const std::string path = documents_dir() + "/sharit_outliner_request";
  NSString *req = [NSString stringWithContentsOfFile:@(path.c_str()) encoding:NSUTF8StringEncoding error:nil];
  if (req == nil) {
    return;
  }
  [[NSFileManager defaultManager] removeItemAtPath:@(path.c_str()) error:nil];
  req = [req stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
  const NSRange bar = [req rangeOfString:@"|"];
  NSString *tag = bar.location == NSNotFound ? @"" : [req substringToIndex:bar.location];
  NSString *step = bar.location == NSNotFound ? req : [req substringFromIndex:bar.location + 1];
  const NSRange colon = [step rangeOfString:@":"];
  NSString *verb = colon.location == NSNotFound ? step : [step substringToIndex:colon.location];
  NSString *arg = colon.location == NSNotFound ? @"" : [step substringFromIndex:colon.location + 1];
  std::vector<OutRow> &rows = [host rows];
  auto find = [&](NSString *name) -> NSInteger {
    for (size_t i = 0; i < rows.size(); i++) {
      if ([ns(rows[i].name) isEqualToString:name]) {
        return NSInteger(i);
      }
    }
    return -1;
  };
  const std::optional<keys::PlaceFound> host_place = outliner_place_shown(host.place);
  SpaceOutliner *so = host_place ? reinterpret_cast<SpaceOutliner *>(
                                       host_place->area->spacedata.first()) :
                                   nullptr;
  std::string answer = "no Outliner";
  if (so == nullptr || host.hidden || host.window == nil) {
  }
  else if ([verb isEqualToString:@"state"]) {
    answer = "mode " + std::to_string(so->outlinevis) + " filter " +
             std::to_string((so->filter & SO_FILTER_ID_TYPE) != 0) + ":" +
             std::to_string(so->filter_id_type) + " rows " + std::to_string(rows.size()) +
             " modes [" + std::string([[host sk_devMenuTitles:NO] componentsJoinedByString:@","].UTF8String) +
             "] types " + std::to_string([host sk_devMenuTitles:YES].count);
  }
  else if ([verb isEqualToString:@"rows"]) {
    answer.clear();
    for (const OutRow &r : rows) {
      answer += (answer.empty() ? "" : ";") + r.name + "|" +
                (r.has_users ? std::to_string(r.users) : std::string("-")) + "|" +
                (r.fake_user ? "1" : "0") + "|" + (r.no_users ? "1" : "0") + "|" +
                (r.linked ? "1" : "0") + "|" + r.warning;
    }
  }
  else if ([verb isEqualToString:@"mode"] || [verb isEqualToString:@"filter"]) {
    const bool filter = [verb isEqualToString:@"filter"];
    const char *prop = filter ? "filter_id_type" : "display_mode";
    answer = "not offered";
    if (filter && [arg isEqualToString:@"ALL"]) {
      if ([[host sk_devMenuTitles:YES] count] > 0) {
        [host sk_setSpaceEnum:nullptr value:0 also:"use_filter_id_type" on:NO];
        answer = "picked";
      }
    }
    else {
      NSArray<NSString *> *offered = [host sk_devMenuTitles:filter];
      for (const EnumPropertyItem &item : space_enum_items(so, prop)) {
        if ([arg isEqualToString:@(item.identifier)] &&
            ([offered containsObject:ns(item.name)] ||
             [offered containsObject:[@"*" stringByAppendingString:ns(item.name)]]))
        {
          [host sk_setSpaceEnum:prop value:item.value also:filter ? "use_filter_id_type" : nullptr on:YES];
          answer = "picked";
        }
      }
    }
  }
  else if ([verb isEqualToString:@"fake"]) {
    const NSInteger i = find(arg);
    if (i >= 0 && rows[size_t(i)].has_users && !rows[size_t(i)].users_count_only) {
      [host sk_fakeUserChanged:i on:!rows[size_t(i)].fake_user];
      answer = "toggled";
    }
    else {
      answer = "no toggle";
    }
  }
  else if ([verb isEqualToString:@"hold"]) {
    const NSInteger i = arg.length ? find(arg) : -1;
    if (arg.length && i < 0) {
      answer = "no row";
    }
    else {
      const CGPoint at = i >= 0 ? [host sk_devRowPoint:i] : [host sk_devRowPoint:NSInteger(rows.size()) + 1];
      [host sk_menuForRow:i at:at];
      answer = "held";
    }
  }
  else if ([verb isEqualToString:@"cols"]) {
    /* A row's columns: "slot:icon_off/icon_on:pushed:inactive" each, "," between them. */
    const NSInteger i = find(arg);
    answer = i < 0 ? "no row" : "";
    if (i >= 0) {
      answer = "right " + std::to_string(host.rightColumns) + " [";
      bool first = true;
      for (const OutRow::Column &c : rows[size_t(i)].columns) {
        answer += (first ? "" : ",") + std::to_string(c.slot) + ":" + c.icon_off + "/" + c.icon_on + ":" +
                  (c.on ? "1" : "0") + ":" + (c.inactive ? "1" : "0") + ":" + c.text;
        first = false;
      }
      answer += "]";
    }
  }
  else if ([verb isEqualToString:@"col"]) {
    /* "col:<name>:<slot>:<0|1>[:shift|:ctrl]": the column's toggle set, as a finger sets it. */
    NSArray<NSString *> *f = [arg componentsSeparatedByString:@":"];
    const NSInteger i = f.count >= 3 ? find(f[0]) : -1;
    if (i < 0) {
      answer = "no row";
    }
    else {
      SKModifierFlags mods = 0;
      if (f.count >= 4) {
        mods = [f[3] isEqualToString:@"shift"] ? SKModifierShift :
               [f[3] isEqualToString:@"ctrl"]  ? SKModifierCtrl :
                                                 SKModifierFlags(0);
      }
      [host sk_column:i slot:f[1].intValue pushed:f[2].boolValue mods:mods];
      answer = "set";
    }
  }
  else if ([verb isEqualToString:@"drag"]) {
    /* "drag:<slot>:<0|1>:<name>,<name>,...": a drag down the column over those rows. */
    NSArray<NSString *> *f = [arg componentsSeparatedByString:@":"];
    std::vector<NSInteger> indices;
    if (f.count == 3) {
      for (NSString *name in [f[2] componentsSeparatedByString:@","]) {
        if (find(name) >= 0) {
          indices.push_back(find(name));
        }
      }
    }
    answer = f.count == 3 ? "set " + std::to_string([host sk_devDragColumn:f[0].intValue state:f[1].boolValue rows:indices]) :
                            "bad step";
  }
  else if ([verb isEqualToString:@"filterpress"]) {
    [host sk_filterPressed];
    answer = so->outlinevis == SO_LIBRARIES ? "a menu (Blender File)" : "pressed";
  }
  else if ([verb isEqualToString:@"popup"]) {
    answer = outliner_dev_popup(C);
  }
  else if ([verb isEqualToString:@"pick"]) {
    answer = popups_dev_pick(arg.UTF8String) ? "picked" : "no item";
  }
  else if ([verb isEqualToString:@"close"]) {
    popups_close_blender(C);
    answer = "closed";
  }
  else {
    answer = "unknown step";
  }
  NSString *line = [NSString stringWithFormat:@"%@ %@: %s\n", tag, step, answer.c_str()];
  [line writeToFile:@((documents_dir() + "/run/sharit_outliner_answer.txt").c_str())
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Public API
 * \{ */

namespace blender::ed::sharit {

bool outliner_region_draw(const bContext *C_const, ARegion *region)
{
  if (!outliner_switch_on()) {
    return false;
  }
  bContext *C = const_cast<bContext *>(C_const);
  SpaceOutliner *space_outliner = CTX_wm_space_outliner(C);
  /* Development trace: why Blender's own Outliner is drawn instead (logged when it changes). */
  static int last_skip = -1;
  auto skip = [&](int reason, const char *what) {
    if (reason != last_skip) {
      last_skip = reason;
      trace("outliner draw: Blender's own (%s)", what);
    }
    return false;
  };
  if (space_outliner == nullptr) {
    return skip(1, "no Outliner space in the context");
  }
  if (!mode_native(*space_outliner)) {
    /* A mode not native yet (A10: one mode at a time; View Layer with a column the native list
     * lacks): Blender's own, and this region's native
     * list put away (a file saved in that mode, or a mode picked in Blender's header). */
    if (SHOutlinerHost *host = outliner_host_at(
            keys::Place::of(CTX_wm_window(C), CTX_wm_area(C), region)))
    {
      outliner_host_forget(host);
      dispatch_async(dispatch_get_main_queue(), ^{
        [host removeFromSuperview];
      });
      frame_region_native_set(region, false);
      /* Blender's header comes back for this mode (`frame_region_hidden`): the area's layout again. */
      if (bScreen *screen = CTX_wm_screen(C)) {
        screen->do_refresh = true;
      }
    }
    return skip(2, "display mode not native yet");
  }
  UIWindow *window = outliner_key_window();
  if (window == nil) {
    return skip(3, "no Blender UIWindow");
  }
  last_skip = 0;

  trace("outliner draw: region %p", (void *)region);
  /* Blender's own tree build and selection sync (the part of `draw_outliner` that is logic). */
  Main *bmain = CTX_data_main(C);
  TreeViewContext tvc;
  outliner_viewcontext_init(C, &tvc);
  const auto t0 = std::chrono::steady_clock::now();
  outliner_build_tree(bmain, tvc.workspace, tvc.scene, tvc.view_layer, space_outliner, region);
  /* Each open element's place (`te->ys`), as Blender's tree draw sets it: the column
   * buttons are matched to their rows by it (A10b's second try, 11-27: all at one place). */
  outliner_set_coordinates(region, space_outliner);
  const double build_ms =
      std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  if (ED_outliner_select_sync_is_dirty(C)) {
    ED_outliner_select_sync_flag_outliners(C);
  }
  /* (As Blender's: no selection sync in Blender File, Library Overrides, Data API, Unused Data.) */
  if ((space_outliner->flag & SO_SYNC_SELECT) &&
      !ELEM(space_outliner->outlinevis, SO_LIBRARIES, SO_OVERRIDES_LIBRARY, SO_DATA_API, SO_ID_ORPHANS))
  {
    short idcode = 0;
    outliner_sync_selection(C, tvc, space_outliner, idcode);
  }

  /* Read the rows now (the tree is current); build the views on the next run-loop turn, outside
   * the display update Blender draws in (see `sharit_panels.mm`, "Deferred UIKit Work"). */
  const auto t1 = std::chrono::steady_clock::now();
  std::vector<OutRow> rows;
  /* (Blender's warning column shows only when some element has one: looked for once.) */
  const bool warnings = outliner_has_element_warnings(*space_outliner);
  flatten(space_outliner, tvc.view_layer, tvc.scene, space_outliner->runtime->tree, 0, warnings, rows);
  if (space_outliner->outlinevis == SO_VIEW_LAYER) {
    /* Blender's own column buttons (`outliner_columns_build`), read into the rows. */
    read_columns(C, region, space_outliner, rows);
  }
  const double flatten_ms =
      std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t1).count();
  trace("outliner draw: %d rows read, tree %.1f ms, flatten %.2f ms",
        int(rows.size()), build_ms, flatten_ms);
  /* (The region by name: the block below runs after this draw, when it may be gone.) */
  const keys::Place place = keys::Place::of(CTX_wm_window(C), CTX_wm_area(C), region);
  __block std::vector<OutRow> pending = std::move(rows);
  const uint64_t generation = data_generation();
  dispatch_async(dispatch_get_main_queue(), ^{
    UIWindow *key = outliner_key_window();
    const std::optional<keys::PlaceFound> found = outliner_place_shown(place);
    if (key == nil || !outliner_switch_on() || !found) {
      return;
    }
    wmWindow *win = found->win;
    ScrArea *area = found->area;
    ARegion *region = found->region;
    kit_setup((__bridge void *)key);
    SHOutlinerHost *host = outliner_host_at(place);
    if (host == nil) {
      UIView *container = native_container();
      if (container == nil) {
        return;
      }
      host = [[SHOutlinerHost alloc] initWithFrame:CGRectZero];
      host.place = place;
      outliner_hosts().push_back(host);
      [container addSubview:host];
      touch_layout_raise();
      /* Blender's header goes again if a non-native mode had shown it (`frame_region_hidden`). */
      if (bScreen *screen = WM_window_get_active_screen(win)) {
        screen->do_refresh = true;
      }
    }
    host.frame = outliner_region_frame(win, region, key);
    host.hidden = NO;
    frame_region_native_set(region, true);
    host.frameEntry = region;
    host.lastBuildTreeMs = build_ms;
    {
      if (SpaceOutliner *so = reinterpret_cast<SpaceOutliner *>(area->spacedata.first())) {
        if (so->spacetype == SPACE_OUTLINER) {
          if (host.mode != so->outlinevis) {
            host.mode = so->outlinevis;
            [host sk_modeChanged];
          }
          [host sk_updateHeader:so];
          host.rightColumns = so->outlinevis == SO_VIEW_LAYER ? right_columns(so) : 0;
        }
      }
    }
    [host setRows:std::move(pending) flattenMs:flatten_ms generation:generation];
  });
  return true;
}

bool outliner_area_mode_native(const ScrArea *area)
{
  if (area == nullptr || area->spacetype != SPACE_OUTLINER || !outliner_switch_on()) {
    return false;
  }
  const SpaceOutliner *so = reinterpret_cast<const SpaceOutliner *>(area->spacedata.first());
  return so && mode_native(*so);
}

void outliner_search_rects(wmWindow *win, std::vector<std::pair<std::string, rcti>> &r_rects)
{
  UIWindow *uiwin = outliner_key_window();
  if (uiwin == nil || win == nullptr) {
    return;
  }
  const CGFloat s = CGFloat(WM_window_native_pixel_x(win)) / MAX(uiwin.bounds.size.width, 1.0);
  const int win_h = WM_window_native_pixel_y(win);
  for (SHOutlinerHost *host : outliner_hosts()) {
    if (host.hidden || host.window == nil) {
      continue;
    }
    for (UIView *v in [host searchViews]) {
      if (v.hidden) {
        continue;
      }
      const CGRect f = [v convertRect:v.bounds toView:nil];
      rcti r;
      BLI_rcti_init(&r, int(CGRectGetMinX(f) * s), int(CGRectGetMaxX(f) * s) - 1,
                    win_h - int(CGRectGetMaxY(f) * s), win_h - int(CGRectGetMinY(f) * s) - 1);
      r_rects.emplace_back(std::string("outliner search ") +
                               (v.accessibilityIdentifier ? v.accessibilityIdentifier.UTF8String :
                                                            "cancel"),
                           r);
    }
  }
}

void outliner_search_set_open(const bool open)
{
  for (SHOutlinerHost *host : outliner_hosts()) {
    if (open) {
      [host sk_openSearch];
    }
    else {
      [host sk_closeSearch];
    }
  }
}

void outliner_tick(bContext *C)
{
  if (outliner_hosts().empty()) {
    return;
  }
  static bool scheduled = false;
  if (scheduled) {
    return;
  }
  scheduled = true;
  /* Outside Blender's loop (see "Deferred UIKit Work" in `sharit_panels.mm`). */
  dispatch_async(dispatch_get_main_queue(), ^{
    scheduled = false;
    bContext *ctx = main_context();
    UIWindow *window = outliner_key_window();
    const bool on = outliner_switch_on();
    const std::vector<SHOutlinerHost *> hosts = outliner_hosts();
    for (SHOutlinerHost *host : hosts) {
      const std::optional<keys::PlaceFound> found = outliner_place_shown(host.place);
      if (!on || !found || !found->region->runtime->visible) {
        [host removeFromSuperview];
        frame_region_native_set(static_cast<const ARegion *>(host.frameEntry), false);
        outliner_host_forget(host);
        continue;
      }
      if (window) {
        const CGRect frame = outliner_region_frame(found->win, found->region, window);
        if (!CGRectEqualToRect(frame, host.frame)) {
          host.frame = frame;
        }
      }
    }
    native_container_tidy();
    if (ctx && !outliner_hosts().empty()) {
      outliner_dev_requests(ctx, outliner_hosts().front());
    }
    /* Self-test request. */
    static double last = 0.0;
    const double now = CACurrentMediaTime();
    if (ctx && now - last > 1.0 && !ol_selftest_scrolling() && !outliner_hosts().empty()) {
      last = now;
      const std::string request = documents_dir() + "/sharit_outliner_selftest_request";
      struct stat st;
      if (stat(request.c_str(), &st) == 0) {
        unlink(request.c_str());
        ol_selftest(ctx, outliner_hosts().front());
      }
    }
  });
  UNUSED_VARS(C);
}

}  // namespace blender::ed::sharit

/** \} */
