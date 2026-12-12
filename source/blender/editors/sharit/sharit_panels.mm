/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * SHARiT's own panels (decision 15), the native side: for each Properties region showing a
 * supported tab with the switch on, a view over the region holds kit sections built from the
 * panel description and bound to RNA (`sharit_panel_bind`).
 *
 * - Blender redraws the region when its data changes (notifiers); each redraw calls
 *   #properties_region_layout, which refreshes the native panel: values and states in place
 *   when the visible structure is the same, a rebuild when a condition changed what shows.
 * - Controls never touch Blender directly. Their edits go into a queue that #main_loop_tick runs
 *   with a real context, once per main-loop iteration (a drag's value changes coalesce).
 * - The long-press menu runs Blender's own property operators with the row's property standing
 *   in for the active button (#active_property_override).
 * - Pinch scales text and icons; the scale is remembered per editor type.
 *
 * Compiled with ARC. Runs only on iPadOS 26 and later.
 */

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#include <atomic>
#include <dlfcn.h>
#include <mach/mach.h>
#include <pthread.h>

#include <chrono>
#include <cmath>
#include <functional>
#include <map>
#include <set>
#include <string>
#include <sys/stat.h>
#include <vector>

#include "BLT_translation.hh"

#include "DNA_ID.h"
#include "DNA_brush_types.h"
#include "DNA_collection_types.h"
#include "DNA_colorband_types.h"
#include "DNA_constraint_types.h"
#include "DNA_light_types.h"
#include "DNA_material_types.h"
#include "DNA_world_types.h"
#include "DNA_mesh_types.h"
#include "DNA_modifier_types.h"
#include "DNA_shader_fx_types.h"
#include "DNA_node_tree_interface_types.h"
#include "DNA_node_types.h"
#include "DNA_object_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_sequence_types.h"
#include "SEQ_select.hh"
#include "DNA_space_types.h"
#include "DNA_texture_types.h"
#include "DNA_workspace_types.h"
#include "DNA_windowmanager_types.h"

#include "BLI_compiler_attrs.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_sharit_dev_switch.hh"
#include "BLI_utildefines.hh"

#include "MEM_guardedalloc.h"

#include "BPY_extern_run.hh"

#include "BKE_callbacks.hh"
#include "BKE_collection.hh"
#include "BKE_compute_contexts.hh"
#include "BKE_context.hh"
#include "BKE_volume.hh"

#include "BLI_rect.hh"
#include "BKE_appdir.hh"
#include "BKE_brush.hh"
#include "BKE_colorband.hh"
#include "BKE_layer.hh"
#include "BKE_paint.hh"
#include "BKE_lib_id.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_mesh.hh"
#include "BKE_modifier.hh"
#include "BKE_node.hh"
#include "BKE_node_runtime.hh"
#include "BKE_icons.hh"
#include "BKE_idprop.hh"
#include "BKE_screen.hh"
#include "BKE_studiolight.h"
#include "BKE_undo_system.hh"
#include "BKE_wm_runtime.hh"
#include "BKE_workspace.hh"
#include "BLI_listbase.hh"
#include "BLI_string_utf8.hh"

#include "ED_buttons.hh"
#include "ED_screen.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_panels.hh"
#include "sharit_layout_reader.hh"
#include "ED_undo.hh"
#include "ED_view3d.hh"

#include "IMB_imbuf.hh"
#include "IMB_imbuf_types.hh"

#include "MOD_nodes.hh"
#include "NOD_eval_log.hh"
#include "NOD_node_declaration.hh"
#include "NOD_shader.h"
#include "NOD_geometry_nodes_execute.hh"
#include "NOD_geometry_nodes_srna.hh"
#include "NOD_socket_usage_inference.hh"
#include "NOD_socket_usage_inference_fwd.hh"
#include "SEQ_effects.hh"

#include "IMB_colormanagement.hh"

#include "RNA_access.hh"
#include "RNA_enum_types.hh"
#include "RNA_path.hh"
#include "RNA_prototypes.hh"

#include "UI_interface.hh"
#include "UI_interface_c.hh"
#include "UI_interface_layout.hh"
#include "UI_interface_icons.hh"

#include "regions/interface_regions_intern.hh"

#include "WM_api.hh"
#include "WM_toolsystem.hh"
#include "WM_message.hh"
#include "WM_sharit.hh"
#include "WM_types.hh"

#import "SKGlass.h"
#import "SKButton.h"
#import "SKColorPicker.h"
#import "SKColorRamp.h"
#import "SKColorViews.h"
#import "SKHaptics.h"
#import "SKImageViews.h"
#import "SKItems.h"
#import "SKLabel.h"
#import "SKListView.h"
#import "SKMenus.h"
#import "SKMisc.h"
#import "SKNormalSphere.h"
#import "SKModifiers.h"
#import "SKNumberField.h"
#import "SKNumberPad.h"
#import "SKPanel.h"
#import "SKPopover.h"
#import "SKPullDown.h"
#import "SKSearchList.h"
#import "SKCurveView.h"
#import "SKSegmented.h"
#import "SKSwitch.h"
#import "SKTextField.h"
#import "SKTheme.h"

/* (Blender's texture users of a Properties editor: read for the native user menu.) */
#include "../space_buttons/buttons_intern.hh"

#include "sharit_curve_bind.hh"
#include "sharit_door.hh"

#include "BLI_serialize.hh"

#include <sstream>
#include "sharit_field_trace.hh"
#include "sharit_panel_bind.hh"
#include "sharit_panel_desc.hh"
#include "sharit_internal.hh"
#include "sharit_keys.hh"
#include "sharit_panels_private.hh"

#if !__has_feature(objc_arc)
#  error "sharit_panels.mm must be compiled with -fobjc-arc"
#endif

extern "C" void GHOST_iosHaptic(int kind);
extern "C" void GHOST_iosHapticSetPoint(void *view, double x, double y);
extern "C" void GHOST_iosPerfWake();

using namespace blender;
using namespace blender::ed::sharit;
using namespace blender::ed::sharit::panels_private;

/** A string property that names something the object has (a vertex group, a UV map, an
 * attribute, a bone): shown as a picker of those names, never typed (Blender's `prop_search`). */
@interface SHNameSearchField : SKSearchField
@end
@implementation SHNameSearchField
@end

/** An enum's choices as segments while every label fits whole (HIG, Segmented controls: labels
 * short and whole), else a pop-up button with the full names: both are built, the width the row
 * gives decides which shows (it changes with the dock's width and the text size). */
@interface SHEnumAdaptive : UIView
@property(nonatomic, readonly) SKSegmentedControl *segmented;
@property(nonatomic, readonly) SKPullDownButton *popup;
- (instancetype)initWithSegmented:(SKSegmentedControl *)segmented popup:(SKPullDownButton *)popup;
- (void)setSelectedIdentifier:(NSString *)identifier;
/** Development: the segments show (every label whole at this width). */
@property(nonatomic, readonly) BOOL showsSegments;
@end

@implementation SHEnumAdaptive

- (instancetype)initWithSegmented:(SKSegmentedControl *)segmented popup:(SKPullDownButton *)popup
{
  self = [super initWithFrame:CGRectZero];
  if (self) {
    _segmented = segmented;
    _popup = popup;
    for (UIView *v in @[ segmented, popup ]) {
      v.translatesAutoresizingMaskIntoConstraints = YES;
      v.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
      [self addSubview:v];
    }
    popup.hidden = YES;
    self.accessibilityElementsHidden = NO;
  }
  return self;
}

- (BOOL)showsSegments
{
  return !_segmented.hidden;
}

- (void)setSelectedIdentifier:(NSString *)identifier
{
  _segmented.selectedIdentifier = identifier;
  _popup.selectedIdentifier = identifier;
}

- (CGSize)intrinsicContentSize
{
  return CGSizeMake(UIViewNoIntrinsicMetric, MAX(_segmented.intrinsicContentSize.height,
                                                 _popup.intrinsicContentSize.height));
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  _segmented.frame = b;
  _popup.frame = b;
  /* The segments' own width with every label whole. */
  const bool fits = _segmented.intrinsicContentSize.width <= b.size.width + 0.5;
  if (_segmented.hidden == fits) {
    _segmented.hidden = !fits;
    _popup.hidden = fits;
  }
}

@end

/** Holds a direction's ball in a property row. The row takes its height from its control's
 * intrinsic size and a bare view has none: the ball's row was one row tall whatever the ball's
 * size, and the ball hung over the rows below it (found in a node's body, 11-23). In a plain set
 * (a node's body) the row is three rows tall, as Blender's ball in a node (`UI_UNIT_Y * 3`); in
 * a card the ball keeps the kit's own size. */
@interface SHBallHolder : UIView
@property(nonatomic) BOOL plain;
@property(nonatomic, weak) UIView *ball;
@end

@implementation SHBallHolder
- (CGSize)intrinsicContentSize
{
  if (_plain) {
    /* (The row adds its own padding around its control, a row's height less a control's: two
     * rows and a control make three rows with it.) */
    UITraitCollection *traits = self.traitCollection;
    return CGSizeMake(UIViewNoIntrinsicMetric,
                      2.0 * [SKTheme rowHeightForTraits:traits] +
                          [SKTheme controlHeightForTraits:traits]);
  }
  return CGSizeMake(UIViewNoIntrinsicMetric, _ball.intrinsicContentSize.height);
}
@end

/** A one-value row's field with SEVERAL trailing toggles (Size's Unified, Pressure and Size
 * Curve): the field on the row's first line, the toggles on a line of their own under it,
 * leading edge first, in Blender's order, each a full touch target (`SKTheme.minimumHitSize`).
 * Stacked in the decorator column beside a one-line field they were 30 x 14 pt each and their
 * widened hit areas overlapped, so a finger got the wrong one (Apple: 44 x 44 pt per control).
 * A vector's locks stay beside their component lines: one each, a line each. */
@interface SHFieldWithToggles : UIView
- (instancetype)initWithField:(UIView *)field toggles:(NSArray<UIView *> *)toggles;
@end

@implementation SHFieldWithToggles {
  UIView *_field;
  NSArray<UIView *> *_toggles;
}

- (instancetype)initWithField:(UIView *)field toggles:(NSArray<UIView *> *)toggles
{
  if ((self = [super initWithFrame:CGRectZero])) {
    _field = field;
    _toggles = [toggles copy];
    [self addSubview:field];
    for (UIView *t in _toggles) {
      [self addSubview:t];
    }
  }
  return self;
}

- (CGFloat)sk_fieldHeight
{
  const CGFloat standard = [SKTheme controlHeightForTraits:self.traitCollection];
  const CGSize intrinsic = _field.intrinsicContentSize;
  return (intrinsic.height > 0.0 && intrinsic.height != UIViewNoIntrinsicMetric) ?
             MAX(standard, intrinsic.height) :
             standard;
}

- (CGSize)intrinsicContentSize
{
  return CGSizeMake(UIViewNoIntrinsicMetric, [self sk_fieldHeight] + SKTheme.minimumHitSize);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGSize size = self.bounds.size;
  const CGFloat field_h = [self sk_fieldHeight];
  _field.frame = CGRectMake(0.0, 0.0, size.width, field_h);
  const CGFloat side = SKTheme.minimumHitSize;
  CGFloat x = 0.0;
  for (UIView *t in _toggles) {
    t.frame = CGRectMake(x, field_h, side, side);
    x += side;
  }
}
@end

/** A multi-select enum (Blender's `PROP_ENUM_FLAG` drawn expanded: Snapping's Snap Target
 * elements) as Blender's column of buttons, each with its icon and name. A tap adds or removes
 * that item, as Shift-click does in Blender (the touch layout has no Shift; a plain click there
 * keeps only that item). Each toggle's tag is its item's bit.
 *
 * Its height is its toggles' and the gaps between them: the row takes its height from its
 * control's intrinsic size, and a stack view has none (as #SHBallHolder's ball): the row was one
 * line tall and every toggle was squeezed into it, over the next row (Snapping's Snap Target,
 * the user's iPad, 12-05). The gap between two toggles makes each a whole touch target
 * (`SKTheme.minimumHitSize`, Apple's 44 pt): a toggle is a control's height and widens its hit
 * area to 44 pt; nearer together, two toggles' hit areas overlapped and a finger near an edge got
 * the next one (as #SHFieldWithToggles found). */
@interface SHEnumFlagList : UIStackView
@property(nonatomic, copy) NSArray<SKToggleButton *> *toggles;
@end

@implementation SHEnumFlagList
- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    /* (The toggles' height follows the kit's scale and the text size.) */
    [self sk_registerForKitTraitChanges:@selector(invalidateIntrinsicContentSize)];
  }
  return self;
}

/** The gap that makes each toggle a whole touch target. */
- (CGFloat)sk_gap
{
  CGFloat tallest = 0.0;
  for (UIView *t in self.arrangedSubviews) {
    tallest = MAX(tallest, t.intrinsicContentSize.height);
  }
  return MAX(4.0, SKTheme.minimumHitSize - tallest);
}

- (CGSize)intrinsicContentSize
{
  CGFloat h = 0.0;
  NSInteger shown = 0;
  for (UIView *t in self.arrangedSubviews) {
    if (!t.hidden) {
      h += t.intrinsicContentSize.height;
      shown++;
    }
  }
  if (shown > 1) {
    h += [self sk_gap] * CGFloat(shown - 1);
  }
  return CGSizeMake(UIViewNoIntrinsicMetric, h);
}

- (void)layoutSubviews
{
  const CGFloat gap = [self sk_gap];
  if (self.spacing != gap) {
    self.spacing = gap;
  }
  [super layoutSubviews];
}

- (void)setToggles:(NSArray<SKToggleButton *> *)toggles
{
  _toggles = [toggles copy];
  [self invalidateIntrinsicContentSize];
}
@end

/* -------------------------------------------------------------------- */
/** \name Studio-light previews
 *
 * The thumbnails of Viewport Shading's MatCaps, studio lights and HDRIs: each item's icon is a
 * studio light's preview icon, made with Blender's own `BKE_studiolight_preview` (what its icon
 * job runs), a few each main-loop tick within a small time budget, and kept by icon id.
 * \{ */

static NSMutableDictionary<NSNumber *, UIImage *> *icon_previews()
{
  static NSMutableDictionary<NSNumber *, UIImage *> *images = [NSMutableDictionary dictionary];
  return images;
}

static NSMutableDictionary<NSNumber *, NSMutableArray *> *icon_preview_waiting()
{
  static NSMutableDictionary<NSNumber *, NSMutableArray *> *waiting =
      [NSMutableDictionary dictionary];
  return waiting;
}

/** A studio light's preview (`STUDIOLIGHT_ICON_SIZE` square) as an image, or nil for an icon
 * that isn't one. Blender's rows run bottom up, straight alpha: flipped into a premultiplied
 * bitmap. */
static UIImage *studiolight_preview_image(const int icon_id)
{
  Icon *icon = BKE_icon_get(icon_id);
  if (icon == nullptr || icon->obj_type != ICON_DATA_STUDIOLIGHT || icon->obj == nullptr) {
    return nil;
  }
  const int size = STUDIOLIGHT_ICON_SIZE;
  std::vector<uint> buffer(size_t(size) * size, 0);
  BKE_studiolight_preview(buffer.data(), static_cast<StudioLight *>(icon->obj), icon->id_type);
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(nullptr,
                                           size,
                                           size,
                                           8,
                                           size * 4,
                                           space,
                                           kCGImageAlphaPremultipliedLast |
                                               kCGBitmapByteOrder32Big);
  CGColorSpaceRelease(space);
  if (ctx == nullptr) {
    return nil;
  }
  uint8_t *dst = static_cast<uint8_t *>(CGBitmapContextGetData(ctx));
  const uint8_t *src = reinterpret_cast<const uint8_t *>(buffer.data());
  for (int y = 0; y < size; y++) {
    const uint8_t *row = src + size_t(size - 1 - y) * size * 4;
    uint8_t *out = dst + size_t(y) * size * 4;
    for (int x = 0; x < size; x++) {
      const uint a = row[x * 4 + 3];
      out[x * 4 + 0] = uint8_t(row[x * 4 + 0] * a / 255);
      out[x * 4 + 1] = uint8_t(row[x * 4 + 1] * a / 255);
      out[x * 4 + 2] = uint8_t(row[x * 4 + 2] * a / 255);
      out[x * 4 + 3] = uint8_t(a);
    }
  }
  CGImageRef image = CGBitmapContextCreateImage(ctx);
  CGContextRelease(ctx);
  UIImage *ui = image ? [UIImage imageWithCGImage:image] : nil;
  CGImageRelease(image);
  return ui;
}

/** The preview for `icon_id` when made (an image without pixels when the icon has none), else
 * nil, and then `deliver` gets it on the main thread from #icon_previews_tick. */
static UIImage *icon_preview_request(const int icon_id, void (^deliver)(UIImage *image))
{
  NSNumber *key = @(icon_id);
  if (UIImage *image = icon_previews()[key]) {
    return image;
  }
  if (deliver) {
    NSMutableArray *list = icon_preview_waiting()[key];
    if (list == nil) {
      list = [NSMutableArray array];
      icon_preview_waiting()[key] = list;
    }
    [list addObject:[deliver copy]];
  }
  return nil;
}

/** Makes waiting previews: at least one, then more while this tick has spent under 12 ms. */
static void icon_previews_tick()
{
  NSMutableDictionary<NSNumber *, NSMutableArray *> *waiting = icon_preview_waiting();
  if (waiting.count == 0) {
    return;
  }
  const double start = CACurrentMediaTime();
  for (NSNumber *key in waiting.allKeys) {
    UIImage *image = studiolight_preview_image(key.intValue);
    /* None (not a studio light): kept as an image without pixels, so it isn't asked again. */
    icon_previews()[key] = image ?: [[UIImage alloc] init];
    NSArray *delivers = waiting[key];
    [waiting removeObjectForKey:key];
    for (void (^deliver)(UIImage *) in delivers) {
      deliver(image);
    }
    if (CACurrentMediaTime() - start > 0.012) {
      break;
    }
  }
}

/** An enum's items for #SHIconViewStrip: identifier, name, icon id (separators left out). */
static NSArray<NSArray *> *icon_view_items(const PropInfo &info)
{
  NSMutableArray<NSArray *> *items = [NSMutableArray array];
  for (const EnumItemInfo &item : info.items) {
    if (!item.separator) {
      [items addObject:@[
        [NSString stringWithUTF8String:item.identifier.c_str()],
        [NSString stringWithUTF8String:item.name.c_str()],
        @(item.icon_id),
      ]];
    }
  }
  return items;
}

/** An enum's items as a strip of thumbnails with their names (Blender's `template_icon_view`,
 * whose grid opens from one big preview; here the strip scrolls sideways inside the panel, the
 * chosen one selected and scrolled into view): a tap picks that item. Thumbnails come from
 * #icon_preview_request, a placeholder while they're made.
 *
 * Its height is a whole tile's (a square thumbnail and its name): the row takes its height from
 * its control's intrinsic size, and this view had none (its own height constraint lost to the
 * row's), so the row was one line tall and each sphere showed as a thin slice (Viewport
 * Shading's HDRIs, MatCaps and studio lights, the user's iPad, 12-06; as #SHEnumFlagList). */
@interface SHIconViewStrip : UIView <UICollectionViewDataSource, UICollectionViewDelegate>
/** Each item: identifier, name, icon id. */
@property(nonatomic, copy) NSArray<NSArray *> *items;
@property(nonatomic, copy, nullable) NSString *selectedIdentifier;
@property(nonatomic, copy, nullable) void (^onPick)(NSString *identifier);
@property(nonatomic, readonly) UICollectionView *grid;
/** Development (the probe): taps item `index` as a finger does. */
- (BOOL)checkTapItem:(NSInteger)index;
@end

@implementation SHIconViewStrip

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    const CGSize tile = [SKPreviewTile tileSizeForTraits:self.traitCollection];
    UICollectionViewFlowLayout *layout = [[UICollectionViewFlowLayout alloc] init];
    layout.scrollDirection = UICollectionViewScrollDirectionHorizontal;
    layout.itemSize = tile;
    layout.minimumLineSpacing = 6.0;
    layout.sectionInset = UIEdgeInsetsMake(0, 2, 0, 2);
    _grid = [[UICollectionView alloc] initWithFrame:self.bounds collectionViewLayout:layout];
    _grid.translatesAutoresizingMaskIntoConstraints = NO;
    _grid.backgroundColor = UIColor.clearColor;
    _grid.showsHorizontalScrollIndicator = NO;
    _grid.alwaysBounceHorizontal = YES;
    _grid.dataSource = self;
    _grid.delegate = self;
    [_grid registerClass:SKPreviewTileCell.class
        forCellWithReuseIdentifier:SKPreviewTileCell.reuseIdentifier];
    [self addSubview:_grid];
    [NSLayoutConstraint activateConstraints:@[
      [_grid.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
      [_grid.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
      [_grid.topAnchor constraintEqualToAnchor:self.topAnchor],
      [_grid.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];
    /* (The tile follows the kit's scale and the text size.) */
    [self sk_registerForKitTraitChanges:@selector(sk_tileChanged)];
  }
  return self;
}

- (CGSize)intrinsicContentSize
{
  const CGSize tile = [SKPreviewTile tileSizeForTraits:self.traitCollection];
  return CGSizeMake(UIViewNoIntrinsicMetric, tile.height + 4.0);
}

- (void)sk_tileChanged
{
  ((UICollectionViewFlowLayout *)_grid.collectionViewLayout).itemSize =
      [SKPreviewTile tileSizeForTraits:self.traitCollection];
  [self invalidateIntrinsicContentSize];
}

- (void)setItems:(NSArray<NSArray *> *)items
{
  if ([items isEqualToArray:_items]) {
    return;
  }
  _items = [items copy];
  [_grid reloadData];
  [self sk_showSelection:NO];
}

- (void)setSelectedIdentifier:(NSString *)identifier
{
  if (identifier == _selectedIdentifier || [identifier isEqualToString:_selectedIdentifier]) {
    return;
  }
  _selectedIdentifier = [identifier copy];
  [self sk_showSelection:YES];
}

/** The chosen item selected and centred (none selected when it isn't in the strip). */
- (void)sk_showSelection:(BOOL)animated
{
  if (_grid.bounds.size.width == 0) {
    return; /* Again on the first layout. */
  }
  for (NSUInteger i = 0; i < _items.count; i++) {
    if ([_items[i][0] isEqualToString:_selectedIdentifier ?: @""]) {
      NSIndexPath *path = [NSIndexPath indexPathForItem:NSInteger(i) inSection:0];
      [_grid selectItemAtIndexPath:path
                          animated:animated
                    scrollPosition:UICollectionViewScrollPositionCenteredHorizontally];
      return;
    }
  }
  for (NSIndexPath *path in _grid.indexPathsForSelectedItems) {
    [_grid deselectItemAtIndexPath:path animated:NO];
  }
}

- (void)layoutSubviews
{
  const BOOL first = _grid.bounds.size.width == 0;
  [super layoutSubviews];
  if (first && self.bounds.size.width > 0) {
    [_grid layoutIfNeeded];
    [self sk_showSelection:NO];
  }
}

- (NSInteger)collectionView:(UICollectionView *)collectionView
     numberOfItemsInSection:(NSInteger)section
{
  return NSInteger(_items.count);
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath
{
  SKPreviewTileCell *cell = [collectionView
      dequeueReusableCellWithReuseIdentifier:SKPreviewTileCell.reuseIdentifier
                                forIndexPath:indexPath];
  NSArray *item = _items[NSUInteger(indexPath.item)];
  const int icon = [item[2] intValue];
  UIImage *image = icon_preview_request(icon, nil);
  void (^loader)(void (^)(UIImage *)) = nil;
  if (image == nil) {
    loader = ^(void (^deliver)(UIImage *)) {
      UIImage *now = icon_preview_request(icon, ^(UIImage *made) {
        deliver(made);
      });
      if (now) {
        /* Made since the cell asked (the waiting list won't deliver it). */
        deliver(now.CGImage ? now : nil);
      }
    };
  }
  cell.tile.placeholderIcon = @"SHADING_SOLID";
  [cell configureWithTitle:item[1] image:(image.CGImage ? image : nil) loader:loader];
  cell.accessibilityLabel = item[1];
  return cell;
}

- (void)collectionView:(UICollectionView *)collectionView
    didSelectItemAtIndexPath:(NSIndexPath *)indexPath
{
  NSString *identifier = _items[NSUInteger(indexPath.item)][0];
  _selectedIdentifier = [identifier copy];
  if (_onPick) {
    _onPick(identifier);
  }
}

- (BOOL)checkTapItem:(NSInteger)index
{
  if (index < 0 || NSUInteger(index) >= _items.count) {
    return NO;
  }
  NSIndexPath *path = [NSIndexPath indexPathForItem:index inSection:0];
  [_grid selectItemAtIndexPath:path animated:NO scrollPosition:UICollectionViewScrollPositionNone];
  [self collectionView:_grid didSelectItemAtIndexPath:path];
  return YES;
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Queue and Context
 * \{ */

/** Counts undo, redo and file loads (Blender's callbacks, as Python's `undo_post` uses). */
static std::atomic<uint64_t> g_data_generation{1};

/** \} */

/* -------------------------------------------------------------------- */
/** \name Add-ons' Properties Panels (-=S=-, 12-08)
 *
 * The user (12-08): "Blender-drawn today, native after". An add-on's panels in a Properties tab
 * (Fast64's on the Object, Material, World... tabs) have no native version yet, and a native
 * tab shows only its described sections. So a native tab that has add-ons' panels ends with a
 * row naming them ("Fast64: 14 panels") and a button that shows the tab as Blender lays it out,
 * those panels included; at the top of Blender's layout a row brings Touch's back. Which tabs
 * show Blender's layout is kept for the session, per tab. One switch turns the door off
 * (`Documents/touch_addon_tabs_off_`): the native reader will replace it.
 * \{ */

static bool addon_tabs_door_on()
{
  return !SHARIT_DEV_SWITCH("touch_addon_tabs_off_");
}

/** An add-on's sidebar category the dock shows natively ("" none), and the set its Properties
 * host shows then (see "An Add-on's Sidebar Category in the Dock"). */
static std::string g_sidebar_native;
static constexpr const char *k_sidebar_set = "sharit_sidebar";
/** -=S=- (interface, 12-09) The 3D view's own sidebar in Touch (#view3d_sidebar_view): its chosen
 * category's panels, read in the main 3D view's sidebar region. */
static constexpr const char *k_view3d_sidebar_set = "sharit_view3d_sidebar";
static ARegion *main_sidebar(wmWindow *win, ScrArea **r_area);
static bool region_exists(wmWindow *win_ptr, ScrArea *area_ptr, ARegion *region_ptr);
static bool sidebar_category_read(bContext *C,
                                  wmWindow *win,
                                  const std::string &category,
                                  std::string &r_sections,
                                  bool partial,
                                  bool *r_addon_not_whole = nullptr);
/** -=S=- (interface, 12-09) The 3D view's sidebar category shown last holds an add-on's panel the
 * reader doesn't read whole: Blender's own sidebar draws it (#view3d_sidebar_blender_draws). */
static bool g_view3d_sidebar_blender_draws = false;

/** The layout reader for add-ons' panels (`Documents/touch_layout_reader_off_`: every add-on
 * panel left to the "Show in Blender's Layout" row). */
static bool layout_reader_on()
{
  return !SHARIT_DEV_SWITCH("touch_layout_reader_off_");
}

/** The Properties tabs (`SpaceProperties.mainb`) the user asked to see in Blender's layout. */
static std::set<int> &blender_layout_tabs()
{
  static std::set<int> tabs;
  return tabs;
}

/** A tab's panel context, as Blender's `buttons_main_region_context_string` names it. */
static const char *tab_context_name(const int mainb)
{
  switch (mainb) {
    case BCONTEXT_SCENE:
      return "scene";
    case BCONTEXT_RENDER:
      return "render";
    case BCONTEXT_OUTPUT:
      return "output";
    case BCONTEXT_VIEW_LAYER:
      return "view_layer";
    case BCONTEXT_WORLD:
      return "world";
    case BCONTEXT_COLLECTION:
      return "collection";
    case BCONTEXT_OBJECT:
      return "object";
    case BCONTEXT_DATA:
      return "data";
    case BCONTEXT_MATERIAL:
      return "material";
    case BCONTEXT_TEXTURE:
      return "texture";
    case BCONTEXT_PARTICLE:
      return "particle";
    case BCONTEXT_PHYSICS:
      return "physics";
    case BCONTEXT_BONE:
      return "bone";
    case BCONTEXT_MODIFIER:
      return "modifier";
    case BCONTEXT_SHADERFX:
      return "shaderfx";
    case BCONTEXT_CONSTRAINT:
      return "constraint";
    case BCONTEXT_BONE_CONSTRAINT:
      return "bone_constraint";
    case BCONTEXT_TOOL:
      return "tool";
    case BCONTEXT_STRIP:
      return "strip";
    case BCONTEXT_STRIP_MODIFIER:
      return "strip_modifier";
    case BCONTEXT_COMPOSITOR:
      return "compositor";
  }
  return "";
}

/** One add-on's top-level panels in a tab: its module (`PanelType.owner_id`) and how many. */
struct AddonPanels {
  std::string module;
  int count = 0;
  /** Its panel types, in registration order. */
  std::vector<PanelType *> types;
};

/** The add-ons' panels Blender would draw in this Properties region's tab now, by add-on in
 * registration order: Blender's own check (`panel_add_check`, `area.cc`: top level, the tab's
 * context, the workspace's add-on filter, the panel's poll) for panels an add-on registered (an
 * owner; Blender's own Python panels have none). Run in the region's context (the polls read
 * it). */
static std::vector<AddonPanels> addon_panels_now(const bContext *C, const ARegion *region, const int mainb)
{
  std::vector<AddonPanels> out;
  const char *context = tab_context_name(mainb);
  if (region == nullptr || region->runtime->type == nullptr || context[0] == '\0') {
    return out;
  }
  const WorkSpace *workspace = CTX_wm_workspace(C);
  for (PanelType &pt : region->runtime->type->paneltypes) {
    if (pt.parent != nullptr || pt.owner_id[0] == '\0' || !STREQ(pt.context, context)) {
      continue;
    }
    if (workspace && !BKE_workspace_owner_id_check(workspace, pt.owner_id)) {
      continue;
    }
    if (pt.draw && pt.poll && !pt.poll(C, &pt)) {
      continue;
    }
    auto it = std::find_if(out.begin(), out.end(), [&](const AddonPanels &a) {
      return a.module == pt.owner_id;
    });
    if (it == out.end()) {
      out.push_back({pt.owner_id, 1, {&pt}});
    }
    else {
      it->count++;
      it->types.push_back(&pt);
    }
  }
  return out;
}

/** The tab shows Blender's layout now: asked for, and it has add-ons' panels to show. */
static bool tab_in_blender_layout(const bContext *C, const ARegion *region, const int mainb)
{
  return addon_tabs_door_on() && blender_layout_tabs().count(mainb) &&
         !addon_panels_now(C, region, mainb).empty();
}

/** At the top of a tab shown in Blender's layout: back to Touch's (Blender-drawn, as the tab is;
 * a button with a function of its own, so no operator to register). */
static bool back_to_touch_poll(const bContext *C, PanelType * /*pt*/)
{
  const SpaceProperties *sbuts = CTX_wm_space_properties(C);
  return sbuts && frame_active() && tab_in_blender_layout(C, CTX_wm_region(C), sbuts->mainb);
}

static void back_to_touch_draw(const bContext *C, Panel *panel)
{
  const SpaceProperties *sbuts = CTX_wm_space_properties(C);
  if (sbuts == nullptr) {
    return;
  }
  const int mainb = sbuts->mainb;
  ui::Layout &row = panel->layout->row(false);
  row.scale_y_set(1.5f);
  ui::Block *block = row.block();
  ui::block_layout_set_current(block, &row);
  ui::Button *but = uiDefIconTextBut(block,
                                     ui::ButtonType::But,
                                     ICON_BACK,
                                     "Back to Touch's Layout",
                                     0,
                                     0,
                                     short(UI_UNIT_X * 10),
                                     short(UI_UNIT_Y),
                                     nullptr,
                                     "Show this tab's settings as Touch lays them out again");
  ui::button_func_set(but, [mainb](bContext &C) {
    blender_layout_tabs().erase(mainb);
    if (ARegion *region = CTX_wm_region(&C)) {
      ED_region_tag_redraw(region);
    }
    trace("panels: tab %d back to Touch's layout", mainb);
  });
}

/** The row above, registered once at the head of the Properties' main region's panels (so it is
 * drawn first, in every tab: no context). */
static void back_to_touch_register()
{
  static bool done = false;
  if (done) {
    return;
  }
  SpaceType *st = BKE_spacetype_from_id(SPACE_PROPERTIES);
  ARegionType *art = st ? BKE_regiontype_from_id(st, RGN_TYPE_WINDOW) : nullptr;
  if (art == nullptr) {
    return;
  }
  done = true;
  PanelType *pt = MEM_new_zeroed<PanelType>("SHARiT back to Touch's layout");
  STRNCPY_UTF8(pt->idname, "SHARIT_PT_back_to_touch");
  STRNCPY_UTF8(pt->label, "Back to Touch's Layout");
  pt->poll = back_to_touch_poll;
  pt->draw = back_to_touch_draw;
  pt->flag = PANEL_TYPE_NO_HEADER | PANEL_TYPE_NO_SEARCH;
  BLI_addhead(&art->paneltypes, pt);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Queue and Context (continued)
 * \{ */

/** A native control's action, through the door (`sharit_door.hh`): run in the next main-loop tick
 * with the main window in the context unless the action sets its own place. */
static void enqueue(const void *coalesce_key, std::function<void(bContext *)> run)
{
  door::run(door::Where::window(), std::move(run), coalesce_key);
}

/** The property an operator runs on (#active_property_override). */
static struct {
  bool active = false;
  PointerRNA ptr = {};
  PropertyRNA *prop = nullptr;
  int index = 0;
  int state = 0;
} g_override;

/** \} */

/* -------------------------------------------------------------------- */
/** \name Kit Setup (icons, haptics, number pad)
 * \{ */

static void kit_setup_once(UIWindow *window);
namespace blender::ed::sharit {
void enqueue_edit(const void *coalesce_key, std::function<void(bContext *)> run)
{
  enqueue(coalesce_key, std::move(run));
}
bContext *main_context()
{
  return door::context();
}
void kit_setup(void *uiwindow)
{
  kit_setup_once((__bridge UIWindow *)uiwindow);
}
}  // namespace blender::ed::sharit

static void kit_setup_once(UIWindow *window)
{
  /* Blender's icons, the shared haptics helper, the number pad and G2's finger counter: one
   * setup shared with the gallery (`wm_sharit_gallery.mm`). */
  WM_sharit_kit_setup((__bridge void *)window);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Live Rows
 * \{ */

/** Where a string property's names come from: the row's own "search" path (Blender's
 * `prop_search`), the property's own RNA search, or, on an object's modifier or constraint, the
 * object's vertex groups (any property named "...vertex_group...") or its mesh's UV maps
 * ("...uv_layer...", "particle_uv"), as every `MOD_*.cc` searches them. None: typed text. */
enum class NameSource {
  None,
  Path,
  RNASearch,
  VertexGroups,
  UVMaps,
  Attributes,
  TargetBones,
  Provider
};

/** Names from another native editor's code (#register_search_provider), by the name a row's
 * `search_provider` gives. */
static std::map<std::string, SearchProvider> &search_providers()
{
  static std::map<std::string, SearchProvider> providers;
  return providers;
}

static NameSource name_source(const RowDesc *desc, const Binding &b)
{
  if (desc && !desc->search_provider.empty() && search_providers().count(desc->search_provider)) {
    return NameSource::Provider;
  }
  if (desc && !desc->search.empty()) {
    return NameSource::Path;
  }
  if (b.prop == nullptr || RNA_property_type(b.prop) != PROP_STRING) {
    return NameSource::None;
  }
  if (RNA_property_string_search_flag(b.prop) != 0) {
    return NameSource::RNASearch;
  }
  const ID *owner = b.ptr.owner_id;
  if (owner == nullptr || GS(owner->name) != ID_OB || b.ptr.data == owner) {
    return NameSource::None;
  }
  const std::string id = RNA_property_identifier(b.prop);
  if (id.find("vertex_group") != std::string::npos) {
    return NameSource::VertexGroups;
  }
  if (id.find("uv_layer") != std::string::npos || id == "particle_uv") {
    return NameSource::UVMaps;
  }
  /* A Geometry Nodes input taken from an attribute (and the Geometry Attribute constraint):
   * the attributes of the object's geometry. */
  if (id == "attribute_name") {
    return NameSource::Attributes;
  }
  /* A bone of the armature another property of the same struct names: a constraint's or a
   * Hook's subtarget (its target or object), Warp's bone_from and bone_to (object_from,
   * object_to), a texture's coordinates bone (its coordinates object), a constraint's custom
   * space subtarget (its space object). */
  if (id == "subtarget" || id == "space_subtarget" ||
      (id.size() > 5 && id.compare(id.size() - 5, 5, "_bone") == 0) || id.rfind("bone_", 0) == 0)
  {
    return NameSource::TargetBones;
  }
  return NameSource::None;
}

/** A Geometry Nodes input's attribute names as Blender's own search offers them
 * (`geometry_nodes_caller_ui.cc`, `attribute_search_update_fn`): the attributes the geometry had
 * where the node group took it in, from the modifier's last evaluation log, each once; with
 * them the ones the modifiers before it made, not only the mesh's own. Empty without a log yet
 * (the caller then offers the mesh's). */
static std::vector<std::string> logged_attributes(const Binding &b)
{
  std::vector<std::string> out;
  const ID *owner = b.ptr.owner_id;
  if (owner == nullptr || GS(owner->name) != ID_OB) {
    return out;
  }
  PointerRNA ptr = b.ptr;
  const std::optional<std::string> path = RNA_path_from_ID_to_struct(&ptr);
  if (!path || path->rfind("modifiers[", 0) != 0 || path->find(']') == std::string::npos) {
    return out;
  }
  PointerRNA ob_ptr = RNA_id_pointer_create(const_cast<ID *>(owner));
  PointerRNA md_ptr;
  if (!RNA_path_resolve(&ob_ptr, path->substr(0, path->find(']') + 1).c_str(), &md_ptr, nullptr) ||
      !RNA_struct_is_a(md_ptr.type, RNA_NodesModifier))
  {
    return out;
  }
  const NodesModifierData &nmd = *static_cast<const NodesModifierData *>(md_ptr.data);
  if (nmd.runtime == nullptr || !nmd.runtime->eval_log || nmd.node_group == nullptr) {
    return out;
  }
  const Object &object = *reinterpret_cast<const Object *>(owner);
  bke::DataBlockComputeContext data_block_context{nullptr, object.id};
  bke::GeometryNodesModifierComputeContext modifier_context{&data_block_context, nmd};
  nodes::eval_log::NodeTreeLog &tree_log = nmd.runtime->eval_log->get_tree_log(
      modifier_context.hash());
  tree_log.ensure_existing_attributes();
  const bNodeTree &tree = *nmd.node_group;
  tree.ensure_topology_cache();
  std::set<std::string> seen;
  for (const bNode *node : tree.group_input_nodes()) {
    for (const bNodeSocket *socket : node->output_sockets()) {
      if (socket->type != SOCK_GEOMETRY) {
        continue;
      }
      if (const auto *geometry = dynamic_cast<const nodes::eval_log::GeometryInfoLog *>(
              tree_log.find_socket_value_log(*socket)))
      {
        for (const nodes::eval_log::GeometryAttributeInfo &attribute : geometry->attributes) {
          if (seen.insert(attribute.name).second) {
            out.push_back(attribute.name);
          }
        }
      }
    }
  }
  return out;
}

/** The names a name picker offers, now (asked when it opens). */
static std::vector<std::string> name_candidates(bContext *C, const RowDesc *desc, const Binding &b)
{
  std::vector<std::string> out;
  const NameSource source = name_source(desc, b);
  PointerRNA ptr = b.ptr;
  if (source == NameSource::Provider) {
    return search_providers()[desc->search_provider](C, b.ptr, b.prop);
  }
  if (source == NameSource::RNASearch) {
    RNA_property_string_search(C, &ptr, b.prop, "", [&](StringPropertySearchVisitParams params) {
      out.push_back(params.text);
    });
    return out;
  }
  std::string path;
  PointerRNA base = ptr;
  switch (source) {
    case NameSource::Path:
      path = desc->search; /* Relative to the row's data ("parent.data.bones"). */
      if (StringRef(path).startswith("object.")) {
        /* From the object: the one the row's data is part of (a modifier's vertex group: its
         * own object's groups, as Blender's `modifier_vgroup_ui` takes them), else the
         * context's (a shape key's vertex group: the key is the mesh's, not the object's). */
        if (b.ptr.owner_id != nullptr && GS(b.ptr.owner_id->name) == ID_OB) {
          base = RNA_id_pointer_create(b.ptr.owner_id);
        }
        else {
          base = roots_from_context(C).object;
        }
        path = path.substr(7);
      }
      break;
    case NameSource::VertexGroups:
      path = "vertex_groups";
      base = RNA_id_pointer_create(b.ptr.owner_id);
      break;
    case NameSource::UVMaps:
      path = "data.uv_layers";
      base = RNA_id_pointer_create(b.ptr.owner_id);
      break;
    case NameSource::Attributes: {
      std::vector<std::string> logged = logged_attributes(b);
      if (!logged.empty()) {
        return logged;
      }
      path = "data.attributes";
      base = RNA_id_pointer_create(b.ptr.owner_id);
      break;
    }
    case NameSource::TargetBones: {
      /* The object the struct names beside the bone property: an armature's bones, or a mesh's
       * or lattice's vertex groups (as Blender's constraint panels offer them). */
      const std::string id = RNA_property_identifier(b.prop);
      std::vector<std::string> siblings;
      if (id == "subtarget") {
        siblings = {"target", "object"};
      }
      else if (id == "space_subtarget") {
        siblings = {"space_object"};
      }
      else if (id.rfind("bone_", 0) == 0) {
        siblings = {"object_" + id.substr(5)};
      }
      else {
        siblings = {id.substr(0, id.size() - 5) + "_object"};
      }
      PointerRNA target = {};
      for (const std::string &sibling : siblings) {
        PropertyRNA *sp = RNA_struct_find_property(&ptr, sibling.c_str());
        if (sp && RNA_property_type(sp) == PROP_POINTER) {
          target = RNA_property_pointer_get(&ptr, sp);
          if (target.data) {
            break;
          }
        }
      }
      if (target.data == nullptr || !RNA_struct_is_a(target.type, RNA_Object)) {
        return out;
      }
      const Object *ob = static_cast<const Object *>(target.data);
      base = target;
      path = ob->type == OB_ARMATURE ? "data.bones" : "vertex_groups";
      break;
    }
    default:
      return out;
  }
  PointerRNA coll_ptr;
  PropertyRNA *coll_prop = nullptr;
  if (!RNA_path_resolve(&base, path.c_str(), &coll_ptr, &coll_prop) || coll_prop == nullptr ||
      RNA_property_type(coll_prop) != PROP_COLLECTION)
  {
    return out;
  }
  RNA_PROP_BEGIN (&coll_ptr, item, coll_prop) {
    const std::string name = pointer_name(item);
    if (!name.empty()) {
      out.push_back(name);
    }
  }
  RNA_PROP_END;
  return out;
}

/** A curve widget row (`template_curveprofile`): the kit's canvas over its own model, the source
 * that reads and writes Blender's curve, and the active point's fields under it. */
struct CurveRow {
  /* (No source is kept: one is made from #binding, found again by its key, for each read or
   * write, F2.) */
  Binding binding; /* The pointer property (`custom_profile`): its update and undo step. */
  std::string stamp;
  /* Blender's points as last read (the model's tags index them). */
  std::vector<CurveOrigin> origins;
  bool editing = false;
  SKCurveView *view = nil;
  SKNumberField *x = nil, *y = nil;
  SKPullDownButton *handle = nil, *preset = nil;
  SKToggleButton *clip = nil;
  /** The active point's rows (X and Y, Handle): in a plain set they show only while a point is
   * active (#sk_curveFieldsFor). */
  NSArray<UIView *> *point_rows = nil;
};

/** A list row (`template_list`): its view, what it is built from (the bindings are found again
 * from the row's data at every refresh: a collection can appear, as Shape Keys' with the first
 * key), and what it showed last (a change of the items or of the active one updates it in
 * place). */
/** Who an `each` section's operator acts on (or a list's buttons, a section's rows with a context
 * pointer): the item, kept as its ID (session id) and the RNA path from it, found again when the
 * operator runs. */
struct OpTarget {
  short code = 0;
  uint32_t uid = 0;
  std::string ctx;
  std::string path;
  /** The main editor's region a `main_editor` set's operator runs in (Blender's operator context:
   * `op_context` "INVOKE_REGION_PREVIEW" gives RGN_TYPE_PREVIEW); -1: its window region. */
  int region_type = -1;
};

/** SHARiT (editors, 12-08: decision 40) A `main_editor` set shown in a popover from a drawer
 * editor's bar (the Movie Clip editor's sidebar, #frame_drawer_sidebar_native): the host's own
 * area is the editor the set is about, so its buttons poll and run there, not in the main
 * editor (`sharit_panel_bind.cc` binds `main_space` to it the same way). */
static bool sk_host_is_its_editor(bContext *C)
{
  const ScrArea *own = CTX_wm_area(C);
  return own && frame_drawer_sidebar_native(own->spacetype);
}

/** A row's `op_context` naming Blender's operator context (`INVOKE_REGION_PREVIEW`,
 * `EXEC_REGION_WIN`, `INVOKE_REGION_CHANNELS`...): the region type it runs in; -1 for the area's
 * default (`INVOKE_DEFAULT`, `INVOKE_AREA`); -2 when it isn't one (a context pointer,
 * `edit_image=image`). */
static int op_context_region(const std::string &op_context)
{
  if (op_context.empty() || op_context.find('=') != std::string::npos ||
      !(op_context.rfind("INVOKE_", 0) == 0 || op_context.rfind("EXEC_", 0) == 0))
  {
    return -2;
  }
  const auto ends = [&](const char *tail) {
    const size_t n = strlen(tail);
    return op_context.size() >= n && op_context.compare(op_context.size() - n, n, tail) == 0;
  };
  if (ends("_REGION_WIN")) {
    return RGN_TYPE_WINDOW;
  }
  if (ends("_REGION_PREVIEW")) {
    return RGN_TYPE_PREVIEW;
  }
  if (ends("_REGION_CHANNELS")) {
    return RGN_TYPE_CHANNELS;
  }
  return -1;
}

struct ListRowState {
  const RowDesc *desc = nullptr;
  /** The list's data by name (F2), found again at each refresh (#list_rebind). */
  std::optional<keys::Data> data_key;
  /** Only when Blender makes no path to the data (runtime data of no data-block): the build's
   * pointer, guarded as an unkeyed binding is (the host's signature builds the rows again before
   * a refresh reads them, #binding_rebind). Empty whenever #data_key is set. */
  PointerRNA data_unkeyed = {};
  Binding collection;
  Binding active;
  Binding index_prop;
  SKListView *view = nil;
  /** The listed items' collection indices, in the list's order. */
  std::vector<int> order;
  /** A tree's items (numbered depth first): each one's indices down the `children`
   * collections from the top. */
  std::vector<std::vector<int>> paths;
  /** A tree's active item as pointers (#ListDesc::active_ptr). */
  std::vector<Binding> active_ptrs;
  std::string stamp;
  /** The section's context pointer for the list's operators (a cache list's `ptcache.add`
   * needs `point_cache`), as operator rows get it. */
  OpTarget target;
};

/** A colour ramp row (`template_color_ramp`): the kit's ramp over Blender's `ColorBand`. */
struct RampRow {
  Binding binding; /* The pointer property (a brush's `gradient`): its update and undo step. */
  SKColorRamp *view = nil;
  SKNumberField *position = nil;
  SKColorSwatch *color = nil;
  std::string stamp;
  bool editing = false;
};

/**
 * -=S=- (12-08): a palette's swatches in as many 44 pt columns as its width holds (Blender's
 * `template_palette` flows them the same way). Six to a line, fixed, ran past a narrower panel's
 * edge (the user's picture: the nested Palette in Grease Pencil's Color): the last column cut.
 */
@interface SHPaletteGrid : UIView
- (instancetype)initWithItems:(NSArray<UIView *> *)items;
@end

@implementation SHPaletteGrid {
  NSArray<UIView *> *_items;
  CGFloat _laid_width;
}
static constexpr CGFloat k_palette_cell = 44.0;
static constexpr CGFloat k_palette_gap = 6.0;
- (instancetype)initWithItems:(NSArray<UIView *> *)items
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  _items = [items copy];
  for (UIView *item in _items) {
    item.translatesAutoresizingMaskIntoConstraints = YES;
    item.frame = CGRectMake(0.0, 0.0, k_palette_cell, k_palette_cell);
    [self addSubview:item];
  }
  [self setContentCompressionResistancePriority:UILayoutPriorityRequired
                                        forAxis:UILayoutConstraintAxisVertical];
  return self;
}
- (NSInteger)sk_columnsForWidth:(CGFloat)width
{
  return MAX(1, NSInteger(floor((width + k_palette_gap) / (k_palette_cell + k_palette_gap))));
}
- (CGSize)intrinsicContentSize
{
  const CGFloat width = self.bounds.size.width > 1.0 ? self.bounds.size.width : 294.0;
  const NSInteger columns = [self sk_columnsForWidth:width];
  const NSInteger lines = (NSInteger(_items.count) + columns - 1) / columns;
  return CGSizeMake(UIViewNoIntrinsicMetric,
                    lines > 0 ? lines * k_palette_cell + (lines - 1) * k_palette_gap : 0.0);
}
- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGFloat width = self.bounds.size.width;
  const NSInteger columns = [self sk_columnsForWidth:width];
  for (NSUInteger i = 0; i < _items.count; i++) {
    const NSInteger c = NSInteger(i) % columns, l = NSInteger(i) / columns;
    _items[i].frame = CGRectMake(c * (k_palette_cell + k_palette_gap),
                                 l * (k_palette_cell + k_palette_gap),
                                 k_palette_cell,
                                 k_palette_cell);
  }
  if (fabs(width - _laid_width) > 0.5) {
    _laid_width = width;
    [self invalidateIntrinsicContentSize];
  }
}
@end

/** A palette row (`template_palette`): its swatches, the colours and the active one it showed. */
struct PaletteRow {
  Binding binding; /* The pointer property naming the Palette. */
  int count = -1;
  int active = -1;
  NSMutableArray<SKColorSwatch *> *swatches = nil;
};

/** A pointer picker's candidate by name (F2): "None", or what a key names. */
struct PickerCandidate {
  bool none = false;
  std::optional<keys::Data> key;
};

/** A label row with `{path}` parts in its text, and the data it reads them from. */
struct TemplateLabel {
  SKLabel *label = nil;
  std::string text;
  /** The data it reads, by name (F2), found again at each refresh. */
  keys::Data data;
};

/** A value label's view and what it shows (#RowDesc::value_expr). */
struct ValueLabel {
  UILabel *value = nil;
  SKPropertyRow *row = nil;
  std::string caption, expr, from;
  /** The row's data as Python names it (`D` of the expression), made at the build: no pointer
   * is kept to the next refresh (F2). "None" when Blender makes no path to it. */
  std::string data_path = "None";
};

/**
 * A value label's text: its expression run by Blender's Python in the host region's context,
 * with `C` (bpy.context), `D` (the row's data, by its Python path) and `smpte_from_frame`. Called
 * from the host's refresh (never a draw callback). None hides the row (Blender draws no such
 * label then: FPS without one); a failure shows an empty value and is traced once per label for
 * the session.
 */
static std::optional<std::string> value_label_eval(bContext *C, const ValueLabel &v)
{
  const std::string expr = "(lambda C, D, smpte_from_frame: (" + v.expr +
                           "))(bpy.context, " + v.data_path + ", bpy.utils.smpte_from_frame)";
  const char *imports[] = {"bpy", nullptr};
  char *result = nullptr;
  char *error = nullptr;
  BPy_RunErrInfo err_info = {};
  err_info.use_single_line_error = true;
  err_info.r_string = &error;
  const bool ok = BPY_run_string_as_string(C, imports, expr.c_str(), &err_info, &result);
  std::optional<std::string> text;
  if (!ok) {
    text = std::string();
  }
  else if (result) {
    text = std::string(result);
  }
  if (result) {
    MEM_delete(result);
  }
  if (!ok) {
    static std::set<std::string> traced;
    if (traced.insert(v.from + "|" + v.expr).second) {
      trace("panels: value label '%s' (%s) failed: %s", v.caption.c_str(), v.from.c_str(),
            error ? error : "?");
    }
  }
  if (error) {
    MEM_delete(error);
  }
  return text;
}

/** A label's text with its `{path}` parts read from Blender (a Freestyle line style panel's
 * "{...linesets.active.name} > {name}": the line set's and the line style's names, which Blender
 * draws as labels there): strings as they are, numbers plainly; a part that doesn't resolve is
 * left out. */
static std::string label_text(const std::string &text, const Roots &roots, const PointerRNA &data)
{
  if (text.find('{') == std::string::npos) {
    return text;
  }
  const RnaResolver resolver(roots, data);
  std::string out;
  size_t at = 0;
  while (at < text.size()) {
    const size_t open = text.find('{', at);
    const size_t close = open == std::string::npos ? open : text.find('}', open);
    if (close == std::string::npos) {
      out += text.substr(at);
      break;
    }
    out += text.substr(at, open - at);
    /* (`{path:.2f}`: Python's fixed decimals, as Blender's own label formats a number.) */
    std::string part = text.substr(open + 1, close - open - 1);
    int decimals = -1;
    const size_t colon = part.find(':');
    if (colon != std::string::npos) {
      if (sscanf(part.c_str() + colon, ":.%df", &decimals) != 1 || decimals < 0 || decimals > 9) {
        decimals = -1;
      }
      part = part.substr(0, colon);
    }
    const CondValue value = resolver.resolve(part);
    if (value.kind == CondValue::Kind::String) {
      out += value.s;
    }
    else if (value.kind == CondValue::Kind::Number) {
      char number[32];
      if (decimals >= 0) {
        snprintf(number, sizeof(number), "%.*f", decimals, value.n);
      }
      else {
        snprintf(number, sizeof(number), "%g", value.n);
      }
      out += number;
    }
    at = close + 1;
  }
  return out;
}

/** The ColorRamp a ramp row's pointer property names, or null. */
static ColorBand *ramp_band(const Binding &b)
{
  if (!b.valid()) {
    return nullptr;
  }
  PointerRNA owner = b.ptr;
  PointerRNA r = RNA_property_pointer_get(&owner, b.prop);
  return (r.data && RNA_struct_is_a(r.type, RNA_ColorRamp)) ? static_cast<ColorBand *>(r.data) :
                                                              nullptr;
}

static std::string ramp_stamp(const ColorBand *band)
{
  std::string s = std::to_string(band->tot) + ":" + std::to_string(band->cur) + ":" +
                  std::to_string(int(band->ipotype)) + ":" + std::to_string(int(band->ipotype_hue)) +
                  ":" + std::to_string(int(band->color_mode)) + ";";
  char buf[96];
  for (int i = 0; i < band->tot; i++) {
    const CBData &d = band->data[i];
    snprintf(buf, sizeof(buf), "%.5f,%.4f,%.4f,%.4f,%.4f;", d.pos, d.r, d.g, d.b, d.a);
    s += buf;
  }
  return s;
}

static void ramp_read(const ColorBand *band, SKColorRampModel *model)
{
  NSMutableArray<SKColorRampStop *> *stops = [NSMutableArray array];
  for (int i = 0; i < band->tot; i++) {
    const CBData &d = band->data[i];
    [stops addObject:[SKColorRampStop stopWithPosition:d.pos red:d.r green:d.g blue:d.b alpha:d.a]];
  }
  model.stops = stops;
  model.activeIndex = band->cur;
  model.interpolation = SKColorRampInterpolation(band->ipotype);
  model.colorMode = SKColorRampColorMode(band->color_mode);
  model.hueInterpolation = SKColorRampHueInterpolation(band->ipotype_hue);
}

/** The model's state, copied on the main thread for the deferred write. */
struct RampSnapshot {
  std::vector<CBData> stops;
  int cur = 0, ipotype = 0, ipotype_hue = 0, color_mode = 0;
};

static RampSnapshot ramp_snapshot(SKColorRampModel *model)
{
  RampSnapshot s;
  for (SKColorRampStop *stop in model.stops) {
    CBData d;
    d.pos = float(stop.position);
    d.r = float(stop.red);
    d.g = float(stop.green);
    d.b = float(stop.blue);
    d.a = float(stop.alpha);
    s.stops.push_back(d);
  }
  s.cur = int(model.activeIndex);
  s.ipotype = int(model.interpolation);
  s.ipotype_hue = int(model.hueInterpolation);
  s.color_mode = int(model.colorMode);
  return s;
}

/** Written back as Blender's ramp buttons leave a ColorBand: the stops, the active one, the
 * modes, then sorted by position (`BKE_colorband_update_sort`). */
static void ramp_write(ColorBand *band, const RampSnapshot &s)
{
  const int n = int(std::min<size_t>(s.stops.size(), 32));
  if (n < 1) {
    return;
  }
  for (int i = 0; i < n; i++) {
    band->data[i] = s.stops[i];
  }
  band->tot = short(n);
  band->cur = short(std::clamp(s.cur, 0, n - 1));
  band->ipotype = eColorBand_Interp(s.ipotype);
  band->ipotype_hue = eColorBand_HueInterp(s.ipotype_hue);
  band->color_mode = eColorBand_ColorMode(s.color_mode);
  BKE_colorband_update_sort(band);
}

/** One listed item. */
struct ListEntry {
  int index = 0;
  /** A tree's: depth, open or not, can hold children, indices from the top. */
  int depth = 0;
  bool expanded = false;
  bool group = false;
  std::vector<int> path;
  std::string name;
  std::string detail;
  std::vector<bool> toggles;
  bool marked = false;
  bool inactive = false;
};

/** The list's data now (F2): from its key, or the unkeyed pointer. Empty when it is gone. */
static PointerRNA list_data(const bContext *C, const ListRowState &s)
{
  if (s.data_key) {
    const std::optional<keys::DataFound> now = s.data_key->resolve(C);
    return now ? now->ptr : PointerRNA();
  }
  return s.data_unkeyed;
}

static void list_rebind(const bContext *C, const Roots &roots, ListRowState &s)
{
  const ListDesc &ld = s.desc->list;
  const PointerRNA data = list_data(C, s);
  if (data.data == nullptr) {
    s.collection = s.active = s.index_prop = Binding();
    s.active_ptrs.clear();
    return; /* (Gone: the next refresh builds again.) */
  }
  s.collection = resolve_property(roots, data, s.desc->prop, -1);
  s.active = ld.active.empty() ? Binding() : resolve_property(roots, data, ld.active, -1);
  s.active_ptrs.clear();
  for (const std::string &path : ld.active_ptr) {
    s.active_ptrs.push_back(resolve_property(roots, data, path, -1));
  }
  s.index_prop = ld.index_toggle.prop.empty() ?
                     Binding() :
                     resolve_property(roots, data, ld.index_toggle.prop, -1);
  /* (Their actions find them again by name: F2.) */
  binding_keyed(s.collection);
  binding_keyed(s.active);
  binding_keyed(s.index_prop);
}

/** One item's entry (false: Blender's `filter_items` leaves it out, `item_when`). */
static bool list_entry_fill(bContext *C,
                            const Roots &roots,
                            const ListRowState &s,
                            PointerRNA &item,
                            const int i,
                            const int marked,
                            ListEntry &e)
{
  const ListDesc &ld = s.desc->list;
  RnaResolver resolver(roots, item);
  if (!ld.item_when.evaluate(resolver)) {
    return false;
  }
  e.index = i;
  e.name = pointer_name(item);
  e.inactive = !ld.inactive_when.empty() && ld.inactive_when.evaluate(resolver);
  const bool detail_main = ld.detail_when.evaluate(resolver);
  const std::vector<std::string> &detail = detail_main ?
                                               (i >= ld.detail_from ? ld.detail :
                                                                      std::vector<std::string>()) :
                                               ld.detail_else;
  for (const std::string &path : detail) {
    const Binding b = resolve_property(roots, item, path, -1);
    if (!b.valid()) {
      continue;
    }
    PointerRNA p = b.ptr;
    std::string text;
    switch (RNA_property_type(b.prop)) {
      case PROP_ENUM: {
        const char *name = nullptr;
        if (RNA_property_enum_name_gettexted(
                C, &p, b.prop, RNA_property_enum_get(&p, b.prop), &name) &&
            name)
        {
          text = name;
        }
        break;
      }
      case PROP_INT:
      case PROP_FLOAT:
        text = format_number(C, b, prop_info(C, b), get_number(b, -1));
        break;
      case PROP_STRING:
        text = RNA_property_string_get(&p, b.prop);
        break;
      default:
        break;
    }
    if (!text.empty()) {
      e.detail += (e.detail.empty() ? "" : " - ") + text;
    }
  }
  for (const TrailingDesc &t : ld.toggles) {
    if (!t.op.empty()) {
      e.toggles.push_back(false); /* (A button: never "on".) */
      continue;
    }
    const Binding b = resolve_property(roots, item, t.prop, t.index);
    if (b.valid() && !t.enum_on_id.empty()) {
      PointerRNA p = b.ptr;
      const char *id = nullptr;
      RNA_property_enum_identifier(nullptr, &p, b.prop, RNA_property_enum_get(&p, b.prop), &id);
      e.toggles.push_back(id && t.enum_on_id == id);
    }
    else {
      e.toggles.push_back(b.valid() && get_bool(b, t.index));
    }
  }
  e.marked = (i == marked);
  return true;
}

/** The items a list row shows now (Blender's `filter_items`: `item_when`) and the active index;
 * a tree's depth first, numbered in that order, the active one by its pointers. */
static std::vector<ListEntry> list_entries(bContext *C,
                                           const Roots &roots,
                                           const ListRowState &s,
                                           int *r_active)
{
  std::vector<ListEntry> out;
  *r_active = s.active.valid() ? int(get_number(s.active, -1)) : -1;
  const int marked = s.index_prop.valid() ? int(get_number(s.index_prop, -1)) : -2;
  if (!s.collection.valid() || RNA_property_type(s.collection.prop) != PROP_COLLECTION) {
    return out;
  }
  const ListDesc &ld = s.desc->list;
  if (ld.children.empty()) {
    PointerRNA owner = s.collection.ptr;
    int index = 0;
    RNA_PROP_BEGIN (&owner, item, s.collection.prop) {
      const int i = index++;
      ListEntry e;
      if (list_entry_fill(C, roots, s, item, i, marked, e)) {
        e.path = {i};
        out.push_back(std::move(e));
      }
    }
    RNA_PROP_END;
    return out;
  }
  std::vector<const void *> actives;
  for (const Binding &b : s.active_ptrs) {
    if (b.valid()) {
      const PointerRNA p = get_pointer(b);
      if (p.data) {
        actives.push_back(p.data);
      }
    }
  }
  *r_active = -1;
  std::function<void(PointerRNA, PropertyRNA *, const std::vector<int> &, int)> walk =
      [&](PointerRNA owner, PropertyRNA *prop, const std::vector<int> &path, const int depth) {
        int index = 0;
        RNA_PROP_BEGIN (&owner, item, prop) {
          std::vector<int> here = path;
          here.push_back(index++);
          ListEntry e;
          if (!list_entry_fill(C, roots, s, item, int(out.size()), -2, e)) {
            continue;
          }
          e.index = int(out.size());
          e.depth = depth;
          e.path = here;
          PropertyRNA *kids = RNA_struct_find_property(&item, ld.children.c_str());
          e.group = kids && RNA_property_type(kids) == PROP_COLLECTION;
          if (!ld.expanded.empty()) {
            PropertyRNA *open = RNA_struct_find_property(&item, ld.expanded.c_str());
            e.expanded = open && RNA_property_type(open) == PROP_BOOLEAN &&
                         RNA_property_boolean_get(&item, open);
          }
          if (std::find(actives.begin(), actives.end(), item.data) != actives.end()) {
            *r_active = e.index;
          }
          const bool group = e.group;
          out.push_back(std::move(e));
          if (group) {
            walk(item, kids, here, depth + 1);
          }
        }
        RNA_PROP_END;
      };
  walk(s.collection.ptr, s.collection.prop, {}, 0);
  return out;
}

static std::string list_stamp(const std::vector<ListEntry> &entries, const int active)
{
  std::string stamp = std::to_string(active) + ";";
  for (const ListEntry &e : entries) {
    stamp += std::to_string(e.index) + ":" + e.name + "|" + e.detail + "|";
    for (const bool t : e.toggles) {
      stamp += t ? '1' : '0';
    }
    stamp += e.marked ? "*" : "";
    stamp += std::to_string(e.depth) + (e.expanded ? "o" : "c");
    stamp += e.inactive ? "-;" : ";";
  }
  return stamp;
}

/** A listed item by its indices from the top (a tree's down its `children` collections). */
static bool list_item_by_path(const Binding &collection,
                              const std::string &children,
                              const std::vector<int> &path,
                              PointerRNA *r_item)
{
  if (!collection.valid() || path.empty()) {
    return false;
  }
  PointerRNA owner = collection.ptr;
  PropertyRNA *prop = collection.prop;
  for (size_t k = 0; k < path.size(); k++) {
    if (prop == nullptr || RNA_property_type(prop) != PROP_COLLECTION) {
      return false;
    }
    PointerRNA item;
    if (!RNA_property_collection_lookup_int(&owner, prop, path[k], &item)) {
      return false;
    }
    if (k + 1 == path.size()) {
      *r_item = item;
      return true;
    }
    prop = RNA_struct_find_property(&item, children.c_str());
    owner = item;
  }
  return false;
}

/** A list row's item path for the identifier its view gave (a list's: the collection index; a
 * tree's: the item's number depth first). */
static std::vector<int> list_path(const ListRowState &s, const int index)
{
  if (s.desc->list.children.empty()) {
    return {index};
  }
  return (index >= 0 && size_t(index) < s.paths.size()) ? s.paths[index] : std::vector<int>();
}

/** One built row: its description, binding, metadata and the controls showing it. */
static OpTarget op_target(const PointerRNA &data, const std::string &context_name)
{
  OpTarget t;
  ID *owner = context_name.empty() ? nullptr : data.owner_id;
  if (owner == nullptr) {
    return t;
  }
  t.code = short(GS(owner->name));
  t.uid = owner->session_uid;
  t.ctx = context_name;
  PointerRNA d = data;
  t.path = data.data != owner ? RNA_path_from_ID_to_struct(&d).value_or("") : std::string();
  return t;
}

/* (`LiveRow`: `sharit_panels_private.hh`, the self-test reads rows too.) */

static NSString *ns(const std::string &s)
{
  return [NSString stringWithUTF8String:s.c_str()] ?: @"";
}

/** A host's own editor as the context, for as long as this lives. A control's action runs from a
 * touch, between Blender's events, when the context names no window: anything asked of the
 * context then (its object, its scene's units, a poll) finds nothing. What a native control asks
 * when it is touched is asked in its host's editor, as Blender's own button asks in its panel. */
struct HostContext {
  door::Scope scope;
  HostContext(bContext *C, wmWindow *host_win, ScrArea *host_area, ARegion *host_region)
      : scope(C,
              (host_win != nullptr && host_region != nullptr) ?
                  door::Where::region_of(host_win, host_area, host_region) :
                  door::Where::current())
  {
  }
};

/** The Texture tab's users as its user menu lists them (`template_texture_user_menu`): a heading
 * per category, then "name - texture" entries identified by their index among the users. */
struct TextureUsers {
  NSMutableArray<SKEnumItem *> *items = nil;
  NSInteger selected = -1;
  /** The closed menu's text and icon: the current user's own (Blender shows no texture name
   * there). */
  NSString *title = nil;
  NSString *icon = nil;
  std::string stamp;
};

static TextureUsers texture_users(const ScrArea *area)
{
  TextureUsers out;
  out.items = [NSMutableArray array];
  if (area == nullptr || area->spacetype != SPACE_PROPERTIES) {
    return out;
  }
  const SpaceProperties *sbuts = reinterpret_cast<const SpaceProperties *>(
      area->spacedata.first());
  /* (Blender's own list for the editor, `buttons_intern.hh`: gathered at its every draw.) */
  ButsContextTexture *ct = static_cast<ButsContextTexture *>(sbuts->texuser);
  if (ct == nullptr) {
    return out;
  }
  std::string last_category;
  for (ButsTextureUser &user : ct->users) {
    const std::string category = user.category ? user.category : "";
    if (out.items.count == 0 || category != last_category) {
      [out.items addObject:[SKEnumItem separatorWithName:ns(IFACE_(category.c_str()))]];
      out.stamp += "[" + category + "]";
    }
    last_category = category;
    std::string text = user.name ? user.name : "";
    NSString *icon_ns = user.icon ? ns(icon_name(user.icon)) : nil;
    const bool active = ct->user != nullptr && user.index == ct->index;
    if (active) {
      out.selected = NSInteger(out.items.count);
      out.title = ns(text);
      out.icon = icon_ns;
    }
    const PointerRNA texptr = user.prop ? RNA_property_pointer_get(&user.ptr, user.prop) :
                                          PointerRNA();
    if (texptr.data && RNA_struct_is_a(texptr.type, RNA_Texture)) {
      text += " - ";
      text += static_cast<const Tex *>(texptr.data)->id.name + 2;
    }
    [out.items addObject:[SKEnumItem itemWithIdentifier:[NSString stringWithFormat:@"%d", user.index]
                                                   name:ns(text)
                                                   icon:icon_ns]];
    out.stamp += text + (active ? "*|" : "|");
  }
  return out;
}

static NSArray<SKListItem *> *list_items(const ListRowState &s,
                                         const std::vector<ListEntry> &entries)
{
  const ListDesc &ld = s.desc->list;
  NSMutableArray<SKListItem *> *items = [NSMutableArray array];
  /* A tree's open parents by depth, with their children so far. */
  std::vector<std::pair<SKListItem *, NSMutableArray<SKListItem *> *>> parents;
  for (const ListEntry &e : entries) {
    const std::string icon = (e.group && !ld.icon_group.empty()) ? ld.icon_group : s.desc->icon;
    SKListItem *item = [SKListItem itemWithIdentifier:[NSString stringWithFormat:@"%d", e.index]
                                                 name:ns(e.name)
                                                 icon:icon.empty() ? nil : ns(icon)];
    item.expanded = e.expanded;
    item.detail = e.detail.empty() ? nil : ns(e.detail);
    item.inactive = e.inactive;
    item.renamable = YES;
    NSMutableArray<SKListToggle *> *toggles = [NSMutableArray array];
    for (size_t k = 0; k < ld.toggles.size() && k < e.toggles.size(); k++) {
      const TrailingDesc &t = ld.toggles[k];
      SKListToggle *toggle = [SKListToggle
          toggleWithIdentifier:[NSString stringWithFormat:@"t%zu", k]
                          name:ns(!t.name.empty() ? t.name : !t.op.empty() ? t.op : t.prop)
                        onIcon:ns(t.op.empty() ? t.icon_on : t.icon_off)
                       offIcon:ns(t.icon_off)];
      toggle.on = e.toggles[k];
      [toggles addObject:toggle];
    }
    if (!ld.index_toggle.prop.empty()) {
      SKListToggle *toggle = [SKListToggle toggleWithIdentifier:@"mark"
                                                           name:ns(ld.index_toggle.name)
                                                         onIcon:ns(ld.index_toggle.icon_on)
                                                        offIcon:ns(ld.index_toggle.icon_off)];
      toggle.on = e.marked;
      [toggles addObject:toggle];
    }
    item.toggles = toggles.count ? toggles : nil;
    while (int(parents.size()) > e.depth) {
      parents.back().first.children = parents.back().second;
      parents.pop_back();
    }
    [(parents.empty() ? items : parents.back().second) addObject:item];
    if (e.group) {
      parents.emplace_back(item, [NSMutableArray array]);
    }
  }
  while (!parents.empty()) {
    parents.back().first.children = parents.back().second;
    parents.pop_back();
  }
  return items;
}

static SKPropertyState kit_state(uint32_t bits, bool active)
{
  SKPropertyState s = SKPropertyStateNone;
  if (bits & 1) {
    s |= SKPropertyStateAnimated;
  }
  if (bits & 2) {
    s |= SKPropertyStateKeyed;
  }
  if (bits & 4) {
    s |= SKPropertyStateDriven;
  }
  if (bits & 8) {
    s |= SKPropertyStateOverridden;
  }
  if (bits & 16) {
    s |= SKPropertyStateChanged;
  }
  if (!active) {
    s |= SKPropertyStateInactive;
  }
  return s;
}

static NSArray<NSString *> *axis_labels(const PropInfo &info)
{
  if (info.subtype == PROP_QUATERNION || info.subtype == PROP_AXISANGLE) {
    return @[ @"W", @"X", @"Y", @"Z" ];
  }
  NSArray *xyzw = @[ @"X", @"Y", @"Z", @"W" ];
  return [xyzw subarrayWithRange:NSMakeRange(0, MIN(4, MAX(1, info.array_length)))];
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Host View
 * \{ */

/** The native panels' operator buttons and their operators, for the poll (weak buttons). */
static NSMapTable<SKButton *, NSString *> *g_poll_buttons = nil;

/* (`SHPanelHost`'s interface: `sharit_panels_private.hh`, the self-test uses it too.) */

/** A row's edit, through the door, in the host's own region (as Blender's button runs in its
 * panel's region: what the edit asks of the context, its object, its editor, a poll, it finds
 * there). Dropped when the host's editor is gone by the time it runs. */
static void host_run(SHPanelHost *host, const void *coalesce_key, std::function<void(bContext *)> run)
{
  if (host == nil) {
    return; /* (A control that outlived its host: nothing to edit.) */
  }
  door::run([host sk_where], std::move(run), coalesce_key);
}

/** A row's property as an action takes it to the door (F2, names not pointers): its name
 * (`keys::Data`), found again when the action runs. Between the tap and the run Blender may have
 * freed it: a modifier removed, an object deleted, an undo, each before the host's next
 * refresh, and the row's own `PointerRNA` would then point into freed memory. */
struct HeldBinding {
  std::optional<keys::Data> key;
  /** For a property Blender can make no path to (runtime data of no data-block, as a tool's
   * stored operator settings): the binding itself, used only while no undo, redo or file load
   * came since (#g_data_generation), as the rows themselves are. */
  Binding raw;
  uint64_t generation = 0;
};

static HeldBinding hold(const Binding &b)
{
  HeldBinding h;
  /* The key made while the row's pointer was alive (its build, its list's refresh). Unkeyed
   * (a binding made outside those passes): made now, from a pointer as fresh as the caller's. */
  h.key = b.keyed ? b.key : keys::Data::of(b.ptr, b.prop, b.index);
  h.raw = b;
  h.generation = g_data_generation.load();
  return h;
}

/** The held property now; nothing when it is gone (the action then does nothing). */
static std::optional<Binding> binding_now(const bContext *C, const HeldBinding &h)
{
  if (h.key) {
    const std::optional<keys::DataFound> found = h.key->resolve(C);
    if (!found || found->prop == nullptr) {
      return std::nullopt;
    }
    Binding b;
    b.ptr = found->ptr;
    b.prop = found->prop;
    b.index = h.raw.index;
    return b;
  }
  if (h.generation != g_data_generation.load() || !h.raw.valid()) {
    return std::nullopt;
  }
  return h.raw;
}

/** A struct (a modifier, a constraint: a per-item section's item) held by its name alone: such
 * items always have a path from their data-block. Made while `ptr` is alive (the build). */
struct HeldStruct {
  std::optional<keys::Data> key;
};

static HeldStruct hold_struct(const PointerRNA &ptr)
{
  return HeldStruct{keys::Data::of(ptr)};
}

/** The held struct now; nothing when it is gone (or had no name: then nothing is written). */
static std::optional<PointerRNA> struct_now(const bContext *C, const HeldStruct &h)
{
  if (!h.key) {
    return std::nullopt;
  }
  const std::optional<keys::DataFound> found = h.key->resolve(C);
  if (!found) {
    return std::nullopt;
  }
  return found->ptr;
}

/** Open/closed state of the sections that have no home in Blender (SHARiT's own: an add-on
 * description file's section, the automatic layout's; and, until each has its own route, the
 * kinds named where this is still used). Kept only until the next file load or new file
 * (#data_reloaded_cb): Blender has no such state, so nothing is restated, and a file never
 * shows the last file's. A section that IS one of Blender's panels keeps nothing here: see
 * #blender_panel_open. */
static NSMutableDictionary<NSString *, NSNumber *> *open_states()
{
  static NSMutableDictionary *states = nil;
  if (states == nil) {
    states = [NSMutableDictionary dictionary];
  }
  return states;
}

/* -------------------------------------------------------------------- */
/** \name A section's open state, in Blender's own panel
 *
 * Blender keeps whether a panel is open in the region's own list of panels (`region->panels`, a
 * sub-panel in its parent's `children`; `PNL_CLOSED`; written with the file's interface). A
 * panel that was never laid out has no entry: it is then as its type says
 * (`PANEL_TYPE_DEFAULT_CLOSED`), and Blender makes the entry at its first layout
 * (`ui::panel_begin`). Touch does not let Blender lay Properties out, so: the state is READ
 * from the entry when there is one and from the type when not (nothing is made to read), and a
 * tap on a header WRITES the entry, making it by Blender's own lines when it is not there yet
 * (`ui::panel_ensure`). Nothing is kept natively, so a new file, a file load and "Load UI" off
 * follow Blender by themselves.
 * \{ */

/** The region's panel type called `idname` (null: not one of Blender's panels here). */
static PanelType *blender_panel_type(const ARegion *region, const std::string &idname)
{
  if (region == nullptr || region->runtime == nullptr || region->runtime->type == nullptr) {
    return nullptr;
  }
  for (PanelType &pt : region->runtime->type->paneltypes) {
    if (idname == pt.idname) {
      return &pt;
    }
  }
  return nullptr;
}

/** Blender's entry for a panel type in the region: its parent's first, then it among the
 * parent's children, as the region's layout walks them. Null: never laid out. */
static Panel *blender_panel_find(ARegion *region, PanelType *pt)
{
  if (pt->parent != nullptr) {
    Panel *parent = blender_panel_find(region, pt->parent);
    return parent ? ui::panel_find_by_type(&parent->children, pt) : nullptr;
  }
  return ui::panel_find_by_type(&region->panels, pt);
}

/** Whether Blender has the panel open. Nothing when `idname` is not a panel of Blender's in
 * this region. */
static std::optional<bool> blender_panel_open(ARegion *region, const std::string &idname)
{
  PanelType *pt = blender_panel_type(region, idname);
  if (pt == nullptr) {
    return std::nullopt;
  }
  if (const Panel *panel = blender_panel_find(region, pt)) {
    return !ui::panel_is_closed(panel);
  }
  return (pt->flag & PANEL_TYPE_DEFAULT_CLOSED) == 0;
}

/** Blender's entry for the type, made when it is not there: the parent's first. `earlier`:
 * the panels of the host's sections before this one, nearest last: a new entry stands right
 * after the nearest of them that has one, which is where Blender's own layout would have put
 * it (it places a new panel after the one it laid out just before). */
static Panel *blender_panel_ensure(ARegion *region,
                                   PanelType *pt,
                                   const std::vector<std::string> &earlier)
{
  ListBaseT<Panel> *list = &region->panels;
  if (pt->parent != nullptr) {
    Panel *parent = blender_panel_ensure(region, pt->parent, earlier);
    list = &parent->children;
  }
  if (Panel *panel = ui::panel_find_by_type(list, pt)) {
    return panel;
  }
  Panel *after = nullptr;
  for (auto it = earlier.rbegin(); it != earlier.rend() && after == nullptr; ++it) {
    PanelType *before = blender_panel_type(region, *it);
    /* (Only one of the same list: a sub-panel stands among its parent's other sub-panels.) */
    if (before != nullptr && before != pt && before->parent == pt->parent) {
      after = ui::panel_find_by_type(list, before);
    }
  }
  return ui::panel_ensure(list, pt, after);
}

/** A per-item panel (a modifier's, a constraint's, an effect's) keeps its open state and its
 * sub-panels' in the item's own data, a bit each in depth-first order with the item's panel at
 * bit 0 (`ui_expand_flag`; `interface_panel.cc`, `panel_set_expansion_from_list_data`; the
 * modifier's own getter and setter are `MOD_ui_common.cc`'s). The item's flag, or null when the
 * item is of a kind that has none. */
static short *item_expand_flag(const PointerRNA &item)
{
  if (item.data == nullptr || item.type == nullptr) {
    return nullptr;
  }
  if (RNA_struct_is_a(item.type, RNA_Modifier)) {
    return &static_cast<ModifierData *>(item.data)->ui_expand_flag;
  }
  if (RNA_struct_is_a(item.type, RNA_Constraint)) {
    return &static_cast<bConstraint *>(item.data)->ui_expand_flag;
  }
  if (RNA_struct_is_a(item.type, RNA_ShaderFx)) {
    return &static_cast<ShaderFxData *>(item.data)->ui_expand_flag;
  }
  return nullptr;
}

/** Which bit of the item's flag is the panel type's: its place in depth-first order under the
 * item's own panel type (0). -1: more than the flag holds. */
static int item_panel_bit(PanelType *pt)
{
  PanelType *root = pt;
  while (root->parent != nullptr) {
    root = root->parent;
  }
  int index = 0;
  bool found = false;
  std::function<void(PanelType *)> walk = [&](PanelType *type) {
    if (type == pt) {
      found = true;
      return;
    }
    for (LinkData &link : type->children) {
      if (found) {
        return;
      }
      index++;
      walk(static_cast<PanelType *>(link.data));
      if (found) {
        return;
      }
    }
  };
  walk(root);
  return (found && index < 16) ? index : -1;
}

/** A header's tap: Blender's entry is told, as its own header's handler tells it. */
static void blender_panel_open_set(ARegion *region,
                                   const std::string &idname,
                                   const std::vector<std::string> &earlier,
                                   const bool open)
{
  PanelType *pt = blender_panel_type(region, idname);
  if (pt == nullptr) {
    return;
  }
  Panel *panel = blender_panel_ensure(region, pt, earlier);
  SET_FLAG_FROM_TEST(panel->flag, !open, PNL_CLOSED);
}

/** \} */

static NSString *const k_scale_key = @"sharit.panels.scale.properties";

/** Puts the context's window, area and region back when it goes out of scope. */
struct ContextScope {
  door::Scope scope;
  explicit ContextScope(bContext *C) : scope(C) {}
};

static void data_reloaded_cb(Main * /*bmain*/, PointerRNA ** /*pointers*/, int /*num*/, void *)
{
  g_data_generation.fetch_add(1);
}

/** A file was loaded (or a new one made): SHARiT's own sections are as their descriptions say
 * again (#open_states). Not at an undo or a redo. */
static void file_loaded_cb(Main * /*bmain*/, PointerRNA ** /*pointers*/, int /*num*/, void *)
{
  dispatch_async(dispatch_get_main_queue(), ^{
    [open_states() removeAllObjects];
  });
}

/** Registers the callbacks once (on the first native editor). */
static void data_generation_watch()
{
  static bCallbackFuncStore undo_post = {nullptr, nullptr, data_reloaded_cb, nullptr, 0};
  static bCallbackFuncStore redo_post = {nullptr, nullptr, data_reloaded_cb, nullptr, 0};
  static bCallbackFuncStore load_post = {nullptr, nullptr, data_reloaded_cb, nullptr, 0};
  static bool added = false;
  if (!added) {
    added = true;
    BKE_callback_add(&undo_post, BKE_CB_EVT_UNDO_POST);
    BKE_callback_add(&redo_post, BKE_CB_EVT_REDO_POST);
    BKE_callback_add(&load_post, BKE_CB_EVT_LOAD_POST);
    static bCallbackFuncStore load_post_sections = {nullptr, nullptr, file_loaded_cb, nullptr, 0};
    BKE_callback_add(&load_post_sections, BKE_CB_EVT_LOAD_POST);
  }
}

uint64_t blender::ed::sharit::data_generation()
{
  data_generation_watch(); /* (Whoever asks first starts the count.) */
  return g_data_generation.load();
}

static void host_schedule_message_refresh(SHPanelHost *host);

/** Blender's message bus: a row's property changed (from any editor, a script, a driver...). */
static void host_msg_notify(bContext * /*C*/,
                            wmMsgSubscribeKey * /*msg_key*/,
                            wmMsgSubscribeValue *msg_val)
{
  SHPanelHost *host = (__bridge SHPanelHost *)msg_val->user_data;
  if (host == nil || host.messagePending) {
    return;
  }
  host.messagePending = YES;
  host_schedule_message_refresh(host);
}

/** -=S=- (interface, 12-09) A row for one of Blender's own value buttons (#RowKind::BlenderButton):
 * its control, set from Blender's value at each refresh. */
struct BlenderButtonRow {
  const RowDesc *desc = nullptr;
  __weak UIControl *control = nil;
};

@implementation SHPanelHost {
  std::vector<BlenderButtonRow> _blender_button_rows;
  /** -=S=- (interface, 12-09) The 3D view's sidebar host: the category it shows. */
  std::string _view3d_category;
  std::vector<LiveRow> _rows;
  /** The data-blocks the rows are bound to, as at their build (type, session uid, pointer):
   * a row's data deleted (its object, while a popover of its location is open) builds the rows
   * again before any value is read from freed memory (#sk_boundIdsAlive). */
  std::vector<std::pair<short, uint32_t>> _bound_ids;
  /** Per section of the stack: the modifier it shows (for a drag reorder), else empty. */
  std::vector<OpTarget> _section_modifiers;
  std::vector<int> _section_modifier_index;
  std::vector<CurveRow> _curve_rows;
  std::vector<ListRowState> _list_rows;
  std::vector<RampRow> _ramp_rows;
  std::vector<PaletteRow> _palette_rows;
  /** Output's Frame Rate menus (their title follows the scene's rate). */
  NSMutableArray<SKPullDownButton *> *_framerate_menus;
  /** A rows host's node by name (see #sk_setRowsNode:, F2); none for the editors' own hosts. */
  std::optional<keys::Data> _rows_node;
  /** -=S=-: a node Blender can make no path to (a waiting operator's properties: the Import and
   * Save sheets' options), kept as given and used only while no undo, redo or file load came
   * since (#g_data_generation), as an unkeyed binding is (#HeldBinding). Its owner gives it again
   * at each refresh (#panel_rows_refresh). */
  PointerRNA _rows_node_raw;
  uint64_t _rows_node_generation;
  /** -=S=-: a Properties tab's add-ons' panels not shown natively at the last refresh, and that
   * tab. */
  std::vector<AddonPanels> _addon_panels;
  int _addon_panels_tab;
  /** -=S=-: the reader's sections for the tab's add-ons' panels (its JSON, and the set parsed
   * from it, which the rows built from it point into). */
  std::string _reader_json;
  std::shared_ptr<PanelSetDesc> _reader_desc;
  bool _rows_only;
  /** The set shown is `"plain"` (see #PanelSetDesc.plain). */
  bool _plain;
  /** The Texture tab's user menu and the users it showed (see #sk_textureUserRow). */
  SKPullDownButton *_texture_user_menu;
  std::string _texture_user_stamp;
  /** The Tool tab's active tool headers: their icon follows the tool in use. */
  NSMutableArray<SKLabel *> *_tool_labels;
  /** Labels with `{path}` parts (#label_text) and the data they read, to follow a rename. */
  std::vector<TemplateLabel> _template_labels;
  std::vector<ValueLabel> _value_labels;
  CGFloat _pinch_start;
  /* The open picker's candidates (PointerRNA is not trivially copyable, so items carry an
   * index into this list). */
  std::vector<PickerCandidate> _picker_candidates;
  std::vector<std::pair<std::string, std::string>> _operator_rows;
  /** Section id to the Blender panel it draws rows of (parity check). */
  std::map<std::string, std::string> _panel_of;
  /** Blender's panels of the sections built so far in this build, in the host's order (the
   * place of a new entry in Blender's list: #blender_panel_ensure). */
  std::vector<std::string> _blender_panels_built;
  /** While building an `each` section: its context pointer name. */
  std::string _building_each_context;
  /** The item's index of the `each` section being built (-1: none): `"@each_index"`. */
  int _building_each_index;
  /** Rows the automatic layout generated, owned here so live rows never outlive them. */
  std::vector<std::unique_ptr<RowDesc>> _auto_descs;
  /** #g_data_generation at the last refresh (see #sk_undoReloaded). */
  uint64_t _seen_generation;
  /** Its region, editor and window, by name (F2; #region, #area and #wmWin find them now). */
  keys::Place _place;
}

- (void)sk_setWin:(wmWindow *)win area:(ScrArea *)area region:(ARegion *)region
{
  _place = keys::Place::of(win, area, region);
}

- (const keys::Place &)place
{
  return _place;
}

- (wmWindow *)wmWin
{
  const std::optional<keys::PlaceFound> found = _place.resolve(door::context());
  return found ? found->win : nullptr;
}

- (ScrArea *)area
{
  const std::optional<keys::PlaceFound> found = _place.resolve(door::context());
  return found ? found->area : nullptr;
}

- (ARegion *)region
{
  const std::optional<keys::PlaceFound> found = _place.resolve(door::context());
  return found ? found->region : nullptr;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _panelSetName = @"properties_object";
  data_generation_watch();
  _seen_generation = g_data_generation.load();
  sharit_host_background(self);
  self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  _stack = [[SKSectionStack alloc] initWithFrame:self.bounds];
  _stack.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [self addSubview:_stack];
  sharit_host_clip(self, _stack);
  /* A modifier card dragged by its grip to another modifier's place: Blender's Move to Index. */
  __weak SHPanelHost *weak_reorder = self;
  _stack.onReorder = ^(NSUInteger from, NSUInteger to) {
    [weak_reorder sk_reorderSection:from to:to];
  };

  /* Pinch to scale text and icons, remembered for this editor type. */
  UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc]
      initWithTarget:self
              action:@selector(sk_pinch:)];
  [self addGestureRecognizer:pinch];
  NSNumber *scale = [NSUserDefaults.standardUserDefaults objectForKey:k_scale_key];
  [self sk_setScale:scale ? scale.doubleValue : 1.0];
  return self;
}

- (std::vector<std::pair<std::string, std::string>> &)operatorRows
{
  return _operator_rows;
}

- (void)dealloc
{
  [self sk_unsubscribe];
}

/**
 * Whether undo, redo or a file load reloaded Blender's data since the last refresh. Memory-file
 * undo keeps an unchanged ID at its address, so the signature (data pointers) can stay the same
 * while the ID properties and other data inside were freed and read back: bindings must be
 * resolved again. Blender's own undo/redo/load callbacks count those (#g_data_generation).
 */
/** Whether every data-block a row is bound to is still in Main, at the same address. */
- (BOOL)sk_boundIdsAlive:(bContext *)C
{
  Main *bmain = CTX_data_main(C);
  if (bmain == nullptr) {
    return YES;
  }
  keys::IdCache ids(bmain);
  for (const auto &[code, uid] : _bound_ids) {
    /* (A session id is never given again: found, it is the same data-block. One read back by
     * an undo is caught by #sk_undoReloaded.) */
    if (ids.find(code, uid) == nullptr) {
      return NO;
    }
  }
  return YES;
}

/** Every keyed binding's pointer found again from its key (F2: the values this refresh reads
 * come from this pass, not from the build's pointers). NO: something a row names is gone. */
- (BOOL)sk_rebindWithContext:(bContext *)C
{
  keys::IdCache ids(CTX_data_main(C));
  for (LiveRow &live : _rows) {
    if (!binding_rebind(live.binding, ids) || !binding_rebind(live.leading, ids)) {
      return NO;
    }
    for (Binding &t : live.trailing) {
      if (!binding_rebind(t, ids)) {
        return NO;
      }
    }
  }
  for (RampRow &r : _ramp_rows) {
    if (!binding_rebind(r.binding, ids)) {
      return NO;
    }
  }
  for (PaletteRow &r : _palette_rows) {
    if (!binding_rebind(r.binding, ids)) {
      return NO;
    }
  }
  return YES;
}

/** The data-blocks the rows are bound to now (#_bound_ids), after a build. */
- (void)sk_noteBoundIds
{
  /* The rows' names (F2), made now, while the build's pointers are alive: a control's action
   * finds its property again by them (#hold). */
  keys::IdCache ids(G_MAIN);
  for (LiveRow &live : _rows) {
    binding_keyed(live.binding, &ids);
    binding_keyed(live.leading, &ids);
    for (Binding &t : live.trailing) {
      binding_keyed(t, &ids);
    }
  }
  for (RampRow &r : _ramp_rows) {
    binding_keyed(r.binding, &ids);
  }
  for (PaletteRow &r : _palette_rows) {
    binding_keyed(r.binding, &ids);
  }
  _bound_ids.clear();
  std::set<const ID *> seen;
  for (const LiveRow &live : _rows) {
    const ID *id = live.binding.valid() ? live.binding.ptr.owner_id : nullptr;
    /* An embedded data-block (a scene's master collection, a material's node tree) isn't in
     * Main's lists: its owner stands for it (PX's first try rebuilt such rows on every refresh,
     * and the eyedropper's bar went with them). */
    if (id && (id->flag & ID_FLAG_EMBEDDED_DATA)) {
      id = BKE_id_owner_get(const_cast<ID *>(id));
    }
    /* (Only a data-block Main has now: one outside it, an evaluated copy or runtime data, would
     * never be found again and rebuild the rows on every refresh.) */
    if (id && seen.insert(id).second && G_MAIN &&
        BKE_libblock_find_session_uid(G_MAIN, GS(id->name), id->session_uid) == id)
    {
      _bound_ids.emplace_back(GS(id->name), id->session_uid);
    }
  }
}

- (BOOL)sk_undoReloaded:(bContext *)C
{
  (void)C;
  const uint64_t generation = g_data_generation.load();
  const BOOL reloaded = generation != _seen_generation;
  _seen_generation = generation;
  return reloaded;
}

- (void)sk_unsubscribe
{
  if (door::context() == nullptr) {
    return;
  }
  if (wmMsgBus *mbus = CTX_wm_message_bus(door::context())) {
    WM_msgbus_clear_by_owner(mbus, (__bridge void *)self);
  }
}

/** A button row's buttons: shown and pressable now, part of the signature (a strip moved to
 * another channel shows other Cut To buttons). */
static std::string button_bits(const RowDesc &row, const RnaResolver &resolver)
{
  std::string bits;
  if (row.kind == RowKind::Buttons) {
    for (const RowDesc &b : row.segments) {
      bits += b.when.evaluate(resolver) ? (b.enabled.evaluate(resolver) ? 'B' : 'b') : '-';
    }
  }
  return bits;
}

/** One subscription per bound row (decision 15: the native panel redraws from Blender's message
 * bus, so a change made anywhere shows at once, as Blender's own buttons do on a redraw). */
- (void)sk_subscribeWithContext:(bContext *)C
{
  wmMsgBus *mbus = CTX_wm_message_bus(C);
  if (mbus == nullptr) {
    return;
  }
  WM_msgbus_clear_by_owner(mbus, (__bridge void *)self);
  wmMsgSubscribeValue value = {};
  value.owner = (__bridge void *)self;
  value.user_data = (__bridge void *)self;
  value.notify = host_msg_notify;
  for (LiveRow &live : _rows) {
    if (!live.binding.valid()) {
      continue;
    }
    PointerRNA ptr = live.binding.ptr;
    WM_msg_subscribe_rna(mbus, &ptr, live.binding.prop, &value, "SHARiT panel row");
    /* (editors, 12-09) An icon toggles row: each toggle and gate, not only the first. */
    if (live.desc && live.desc->kind == RowKind::IconToggles) {
      for (const Binding &b : live.trailing) {
        PointerRNA tptr = b.ptr;
        WM_msg_subscribe_rna(mbus, &tptr, b.prop, &value, "SHARiT panel row");
      }
      for (const Binding &b : live.trailing_gate) {
        if (b.valid()) {
          PointerRNA gptr = b.ptr;
          WM_msg_subscribe_rna(mbus, &gptr, b.prop, &value, "SHARiT panel row");
        }
      }
    }
  }
}

- (BOOL)sk_applyPendingMessagesWithContext:(bContext *)C
{
  if (!_messagePending) {
    return NO;
  }
  _messagePending = NO;
  _messageRefreshCount++;
  [self refreshWithContext:C];
  return YES;
}

- (std::string)panelIdFor:(const std::string &)section_id
{
  auto it = _panel_of.find(section_id);
  return it == _panel_of.end() ? section_id : it->second;
}

- (std::vector<LiveRow> &)rows
{
  return _rows;
}

- (void)sk_pinch:(UIPinchGestureRecognizer *)pinch
{
  switch (pinch.state) {
    case UIGestureRecognizerStateBegan:
      _pinch_start = [SKTheme scaleForTraits:self.traitCollection];
      break;
    case UIGestureRecognizerStateChanged:
      [self sk_setScale:_pinch_start * pinch.scale];
      break;
    case UIGestureRecognizerStateEnded:
      [NSUserDefaults.standardUserDefaults
          setDouble:[SKTheme scaleForTraits:self.traitCollection]
             forKey:k_scale_key];
      break;
    default:
      break;
  }
}

/* -------------------------------------------------------------------- */
/* Visible structure. */

struct VisibleSection {
  const SectionDesc *desc;
  PointerRNA data;
  /** An `each` section's item name (its title). */
  std::string item_title;
  /** An `each` section's item's place in its collection (-1: not an item): an operator row's
   * `"@each_index"` value (`preferences.script_directory_remove`'s `index`). */
  int item_index = -1;
  /** The `each` item this section (or its parent) shows, for its own open state. */
  std::string item_key;
  /** Each shown row's "active" state now: part of the signature, so a setting that greys out
   * another row (or Edit Mode, for Multires's operators) builds the rows again. */
  std::string active_bits;
  std::vector<int> rows; /* Indices into desc->rows that show. */
  std::vector<VisibleSection> children;
};

static void collect_visible(const Roots &roots,
                            const SectionDesc &section,
                            const PointerRNA &parent_data,
                            std::vector<VisibleSection> &out)
{
  PointerRNA data = section.data.empty() ? parent_data : resolve_data(roots, section.data);
  if (data.data == nullptr) {
    return;
  }
  if (!section.each.empty()) {
    /* One section per item of the collection, each with the item as its data. */
    std::vector<PointerRNA> items;
    if (section.each == "users_collection" && RNA_struct_is_a(data.type, RNA_Object)) {
      /* Not RNA: Python's `Object.users_collection` (`_bpy_types.py`), done the same way. */
      const Object *ob = static_cast<const Object *>(data.data);
      Main *bmain = G_MAIN;
      for (Collection &collection : bmain->collections) {
        if (BKE_collection_has_object(&collection, ob)) {
          items.push_back(RNA_id_pointer_create(&collection.id));
        }
      }
      for (Scene &scene : bmain->scenes) {
        if (scene.master_collection && BKE_collection_has_object(scene.master_collection, ob)) {
          items.push_back(RNA_id_pointer_create(&scene.master_collection->id));
        }
      }
    }
    else {
      const Binding binding = resolve_property(roots, data, section.each, -1);
      if (!binding.valid() || RNA_property_type(binding.prop) != PROP_COLLECTION) {
        return;
      }
      PointerRNA owner = binding.ptr;
      CollectionPropertyIterator iter{};
      for (RNA_property_collection_begin(&owner, binding.prop, &iter); iter.valid;
           RNA_property_collection_next(&iter))
      {
        items.push_back(iter.ptr);
      }
      RNA_property_collection_end(&iter);
    }
    for (int item_index = 0; item_index < int(items.size()); item_index++) {
      PointerRNA &item = items[item_index];
      RnaResolver resolver(roots, item);
      if (!section.when.evaluate(resolver)) {
        continue;
      }
      VisibleSection vs;
      vs.desc = &section;
      vs.data = item;
      vs.item_index = item_index;
      char name_buf[256];
      int name_len = 0;
      if (char *name = RNA_struct_name_get_alloc(
              &item, name_buf, int(sizeof(name_buf)), &name_len))
      {
        vs.item_title = name;
        if (name != name_buf) {
          MEM_delete(name);
        }
      }
      for (int i = 0; i < int(section.rows.size()); i++) {
        if (section.rows[i].when.evaluate(resolver)) {
          vs.rows.push_back(i);
          vs.active_bits += section.rows[i].active.evaluate(resolver) ? '1' : '0';
          vs.active_bits += section.rows[i].enabled.evaluate(resolver) ? '1' : '0';
          vs.active_bits += button_bits(section.rows[i], resolver);
        }
      }
      vs.active_bits += section.header_active.evaluate(resolver) ? 'H' : 'h';
      vs.active_bits += section.header_enabled.evaluate(resolver) ? 'E' : 'e';
      vs.active_bits += preset_bits(section.header_preset, resolver);
      for (const SectionDesc &child : section.children) {
        collect_visible(roots, child, item, vs.children);
      }
      vs.item_key = vs.item_title;
      std::function<void(std::vector<VisibleSection> &)> key_children =
          [&](std::vector<VisibleSection> &children) {
            for (VisibleSection &c : children) {
              c.item_key = vs.item_key;
              key_children(c.children);
            }
          };
      key_children(vs.children);
      out.push_back(std::move(vs));
    }
    return;
  }
  RnaResolver resolver(roots, data);
  if (!section.when.evaluate(resolver)) {
    return;
  }
  VisibleSection vs;
  vs.desc = &section;
  vs.data = data;
  for (int i = 0; i < int(section.rows.size()); i++) {
    if (section.rows[i].when.evaluate(resolver)) {
      vs.rows.push_back(i);
      vs.active_bits += section.rows[i].active.evaluate(resolver) ? '1' : '0';
      vs.active_bits += section.rows[i].enabled.evaluate(resolver) ? '1' : '0';
      vs.active_bits += button_bits(section.rows[i], resolver);
    }
  }
  vs.active_bits += section.header_active.evaluate(resolver) ? 'H' : 'h';
  vs.active_bits += section.header_enabled.evaluate(resolver) ? 'E' : 'e';
  vs.active_bits += preset_bits(section.header_preset, resolver);
  for (const SectionDesc &child : section.children) {
    collect_visible(roots, child, data, vs.children);
  }
  out.push_back(std::move(vs));
}

/** A header preset menu's state in the visible signature: shown, editable. */
static std::string preset_bits(const PresetDesc &preset, const CondResolver &resolver)
{
  if (preset.subdir.empty()) {
    return "";
  }
  return std::string(preset.when.evaluate(resolver) ? "P" : "p") +
         (preset.enabled.evaluate(resolver) ? "Q" : "q");
}

/** A preset file's name as Blender shows it (`bpy.path.display_name`): no extension, "_colon_",
 * "_plus_" and "_slash_" back to ":", "+" and "/", underscores to spaces (leading ones dropped),
 * title case when all lower case. */
static std::string preset_display_name(const std::string &file)
{
  std::string name = file.substr(0, file.rfind('.'));
  auto replace_all = [&](const std::string &from, const std::string &to) {
    for (size_t at = name.find(from); at != std::string::npos; at = name.find(from, at + to.size())) {
      name.replace(at, from.size(), to);
    }
  };
  replace_all("_colon_", ":");
  replace_all("_plus_", "+");
  replace_all("_slash_", "/");
  replace_all("_", " ");
  name.erase(0, name.find_first_not_of(' ') == std::string::npos ? name.size() :
                                                                   name.find_first_not_of(' '));
  bool has_upper = false, has_lower = false;
  for (const char c : name) {
    has_upper |= (c >= 'A' && c <= 'Z');
    has_lower |= (c >= 'a' && c <= 'z');
  }
  if (has_lower && !has_upper) {
    bool word_start = true;
    for (char &c : name) {
      const bool letter = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
      if (letter && word_start && c >= 'a' && c <= 'z') {
        c = char(c - 'a' + 'A');
      }
      word_start = !letter;
    }
  }
  return name;
}

/** The presets of `presets/<subdir>` in the user's and Blender's script folders (`.py`, `.xml`),
 * in Blender's order (natural, by file name): (path, shown name). */
static std::vector<std::pair<std::string, std::string>> preset_files(const std::string &subdir)
{
  NSMutableArray<NSArray<NSString *> *> *found = [NSMutableArray array];
  for (const int folder : {BLENDER_USER_SCRIPTS, BLENDER_SYSTEM_SCRIPTS}) {
    const std::optional<std::string> dir = BKE_appdir_folder_id(folder,
                                                                ("presets/" + subdir).c_str());
    if (!dir) {
      continue;
    }
    NSString *path = [NSString stringWithUTF8String:dir->c_str()];
    for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:nil])
    {
      NSString *ext = file.pathExtension.lowercaseString;
      if ([file hasPrefix:@"."] || !([ext isEqualToString:@"py"] || [ext isEqualToString:@"xml"]))
      {
        continue;
      }
      [found addObject:@[ file, [path stringByAppendingPathComponent:file] ]];
    }
  }
  [found sortUsingComparator:^NSComparisonResult(NSArray<NSString *> *a, NSArray<NSString *> *b) {
    return [a[0] localizedStandardCompare:b[0]];
  }];
  std::vector<std::pair<std::string, std::string>> out;
  for (NSArray<NSString *> *f in found) {
    out.emplace_back(f[1].UTF8String, preset_display_name(f[0].UTF8String));
  }
  return out;
}

/** A text that changes whenever what is shown changes (sections, rows, the data they point at,
 * property shapes), so the same text means the views can be updated in place. */
/* -=S=- (12-07, decision 40: Preferences > Add-ons). Blender's add-on list and its tags are
 * Python's (the extensions add-on, `bl_pkg`, draws them from `addon_utils` and its manifests),
 * not RNA: `sharit_addons` reads them as Blender's own drawing does, at each refresh that shows
 * them (the "addons" and "addon_tags" auto rows). They are part of the signature, so a search
 * typed, a switch, an install or a tag hidden builds the rows again; the build shows what the
 * refresh read. */
static std::string g_addons_json = "[]";
/** The tags of "addon_tags" and "extension_tags", by that name. */
static std::map<std::string, std::string> g_tags_json;
/** Preferences > Get Extensions (`sharit_addons.extensions_json`). */
static std::string g_extensions_json = "{}";

static std::string addons_python_json(const char *expr)
{
  std::string out = "[]";
  /* (Read now, in the window's context. The tags' collection is made current as Blender's Tags
   * popover's own draw does.) */
  door::read(door::Where::window(), [&](bContext *C) {
    const char *imports[] = {"sharit_addons", nullptr};
    char *result = nullptr;
    char *error = nullptr;
    BPy_RunErrInfo err_info = {};
    err_info.use_single_line_error = true;
    err_info.r_string = &error;
    if (BPY_run_string_as_string(C, imports, expr, &err_info, &result) && result) {
      out = result;
    }
    else {
      static std::set<std::string> traced;
      if (traced.insert(expr).second) {
        trace("panels: %s failed: %s", expr, error ? error : "?");
      }
    }
    if (result) {
      MEM_delete(result);
    }
    if (error) {
      MEM_delete(error);
    }
  });
  return out;
}

/** -=S=-: an add-on's name as its row in Preferences > Add-ons shows it (an extension's manifest
 * name, else its `bl_info` name), for its module; the module's last part when none is found. */
static std::string addon_display_name(const std::string &module)
{
  std::string quoted;
  for (const char c : module) {
    if (std::isalnum((unsigned char)c) || c == '_' || c == '.') {
      quoted += c;
    }
  }
  std::string name = addons_python_json(("sharit_addons.display_name('" + quoted + "')").c_str());
  if (name.empty() || name == "[]") {
    const size_t dot = module.rfind('.');
    name = dot == std::string::npos ? module : module.substr(dot + 1);
  }
  return name;
}

static bool visible_has_auto(const std::vector<VisibleSection> &sections, const StringRef name)
{
  for (const VisibleSection &vs : sections) {
    for (const int i : vs.rows) {
      const RowDesc &row = vs.desc->rows[i];
      if (row.kind == RowKind::Auto && row.prop == name) {
        return true;
      }
    }
    if (visible_has_auto(vs.children, name)) {
      return true;
    }
  }
  return false;
}

static void append_addons(const std::vector<VisibleSection> &visible, std::string &sig)
{
  for (const char *attr : {"addon_tags", "extension_tags"}) {
    if (visible_has_auto(visible, attr)) {
      const std::string expr = std::string("sharit_addons.tags_json('") + attr + "')";
      g_tags_json[attr] = addons_python_json(expr.c_str());
      sig += std::string("|") + attr + ":" + g_tags_json[attr];
    }
  }
  if (visible_has_auto(visible, "addons")) {
    g_addons_json = addons_python_json("sharit_addons.listing_json()");
    sig += "|addons:" + g_addons_json;
  }
  if (visible_has_auto(visible, "extensions")) {
    g_extensions_json = addons_python_json("sharit_addons.extensions_json()");
    /* (A hash: the listing can be a whole repository's, megabytes, every refresh.) */
    sig += "|extensions:" + std::to_string(std::hash<std::string>()(g_extensions_json));
  }
}

/** A Python string literal of `text` (an operator's string property, as the sets store them). */
static std::string py_quoted(const StringRef text)
{
  std::string quoted = "'";
  for (const char c : text) {
    if (c == '\\' || c == '\'') {
      quoted += '\\';
    }
    quoted += c;
  }
  return quoted + "'";
}

static std::unique_ptr<io::serialize::Value> addons_parse(const std::string &json)
{
  std::istringstream stream(json);
  io::serialize::JsonFormatter formatter;
  return formatter.deserialize(stream);
}

static void append_signature(const std::vector<VisibleSection> &sections, std::string &sig)
{
  for (const VisibleSection &vs : sections) {
    char buf[64];
    snprintf(buf, sizeof(buf), "%p|", vs.data.data);
    sig += vs.desc->id + "@" + buf;
    for (int i : vs.rows) {
      sig += std::to_string(i) + ",";
    }
    sig += vs.active_bits;
    sig += "[";
    append_signature(vs.children, sig);
    sig += "]";
  }
}

/** Which inputs of a Compositor modifier's or a Compositor strip's node group are used and visible
 * now, as Blender's caller asks (the modifier: `infer_group_interface_inputs_usage` on its
 * properties; the strip: `compositor_effect_nodes_input_usages` in its own scene). False: the data
 * is neither, or has no node group. */
static bool compositor_usage(const PointerRNA &data, Vector<bool> &r_used, Vector<bool> &r_visible)
{
  r_used.clear();
  r_visible.clear();
  if (data.data == nullptr) {
    return false;
  }
  if (RNA_struct_is_a(data.type, RNA_SequencerCompositorModifierData)) {
    const auto *cmd = static_cast<const SequencerCompositorModifierData *>(data.data);
    const bNodeTree *tree = cmd->node_group;
    if (tree == nullptr || ID_MISSING(tree)) {
      return false;
    }
    const_cast<bNodeTree *>(tree)->ensure_interface_cache();
    PointerRNA owner = data;
    const PointerRNA properties = RNA_pointer_get(&owner, "properties");
    Array<nodes::socket_usage_inference::SocketUsage> usages(tree->interface_inputs().size());
    nodes::socket_usage_inference::infer_group_interface_inputs_usage(*tree, properties, usages);
    for (const nodes::socket_usage_inference::SocketUsage &u : usages) {
      r_used.append(u.is_used);
      r_visible.append(u.is_visible);
    }
    return true;
  }
  if (RNA_struct_is_a(data.type, RNA_SceneCompositorEffect)) {
    /* (A scene effect: as its template, `draw_effect_inputs`.) */
    const auto *effect = static_cast<const SceneCompositorEffect *>(data.data);
    const bNodeTree *tree = effect->node_group;
    if (tree == nullptr || ID_MISSING(tree)) {
      return false;
    }
    const_cast<bNodeTree *>(tree)->ensure_interface_cache();
    PointerRNA owner = data;
    const PointerRNA properties = RNA_pointer_get(&owner, "properties");
    if (properties.data == nullptr) {
      return false;
    }
    Array<nodes::socket_usage_inference::SocketUsage> usages(tree->interface_inputs().size());
    nodes::socket_usage_inference::infer_group_interface_inputs_usage(*tree, properties, usages);
    for (const nodes::socket_usage_inference::SocketUsage &u : usages) {
      r_used.append(u.is_used);
      r_visible.append(u.is_visible);
    }
    return true;
  }
  if (RNA_struct_is_a(data.type, RNA_CompositorStrip) && data.owner_id &&
      GS(data.owner_id->name) == ID_SCE)
  {
    Strip *strip = static_cast<Strip *>(data.data);
    const auto *comp = static_cast<const CompositorEffectVars *>(strip->effectdata);
    const bNodeTree *tree = comp ? comp->node_group : nullptr;
    if (tree == nullptr || ID_MISSING(tree)) {
      return false;
    }
    const_cast<bNodeTree *>(tree)->ensure_interface_cache();
    seq::compositor_effect_nodes_input_usages(
        *reinterpret_cast<const Scene *>(data.owner_id), *strip, r_used, r_visible);
    return true;
  }
  return false;
}

/** Which inputs of the shown Geometry Nodes modifiers are used and visible now: part of the
 * signature, so a change of one input that greys out or hides another builds the rows again.
 * The same for the shown Compositor modifiers and strips (#compositor_usage). */
static void append_nodes_usage(const std::vector<VisibleSection> &sections, std::string &sig)
{
  for (const VisibleSection &vs : sections) {
    if (vs.data.data && vs.data.owner_id && GS(vs.data.owner_id->name) == ID_OB &&
        RNA_struct_is_a(vs.data.type, RNA_NodesModifier))
    {
      const NodesModifierData *nmd = static_cast<const NodesModifierData *>(vs.data.data);
      if (nmd->node_group && nmd->runtime) {
        nmd->runtime->usage_cache.ensure(*reinterpret_cast<const Object *>(vs.data.owner_id), *nmd);
        sig += "{";
        for (const nodes::socket_usage_inference::SocketUsage &usage :
             nmd->runtime->usage_cache.inputs)
        {
          sig += !usage.is_visible ? 'h' : usage.is_used ? 'u' : 'i';
        }
        /* Value or attribute: a toggle builds that input's row again. */
        for (const bNodeTreeInterfaceSocket *socket : nmd->node_group->interface_inputs()) {
          if (socket->identifier == nullptr) {
            continue;
          }
          PointerRNA data = vs.data;
          PointerRNA p;
          PropertyRNA *prop = nullptr;
          const std::string path = std::string("properties.inputs.") + socket->identifier +
                                   ".type";
          if (RNA_path_resolve(&data, path.c_str(), &p, &prop) && prop &&
              RNA_property_type(prop) == PROP_ENUM)
          {
            sig += char('0' + RNA_property_enum_get(&p, prop));
          }
        }
        sig += "}";
      }
    }
    Vector<bool> used, visible;
    if (compositor_usage(vs.data, used, visible)) {
      sig += "<";
      for (const int i : used.index_range()) {
        sig += (i < visible.size() && !visible[i]) ? 'h' : used[i] ? 'u' : 'i';
      }
      sig += ">";
    }
    append_nodes_usage(vs.children, sig);
  }
}

/** The roots of the context, and a rows host's own (its node and that node's tree). */
- (Roots)sk_rootsWithContext:(bContext *)C
{
  Roots roots = roots_from_context(C);
  if (_rows_node) {
    if (const std::optional<keys::DataFound> node = _rows_node->resolve(C)) {
      roots.node = node->ptr;
      roots.tree = node->ptr.owner_id ? RNA_id_pointer_create(node->ptr.owner_id) : PointerRNA();
    }
  }
  else if (_rows_node_raw.data != nullptr && _rows_node_generation == g_data_generation.load()) {
    roots.node = _rows_node_raw;
    roots.tree = _rows_node_raw.owner_id ? RNA_id_pointer_create(_rows_node_raw.owner_id) :
                                           PointerRNA();
  }
  return roots;
}

- (void)sk_setRowsNode:(const PointerRNA &)node
{
  std::optional<keys::Data> key = keys::Data::of(node);
  /* (Unnamed: the same node is the same pointer.) */
  const bool same = key ? (_rows_node && _rows_node->describe() == key->describe()) :
                          (!_rows_node && _rows_node_raw.data == node.data);
  if (!same) {
    _signature = nil; /* (Another node: its rows, not the last one's bindings.) */
  }
  _rows_node_raw = key ? PointerRNA() : node;
  _rows_node_generation = g_data_generation.load();
  _rows_node = std::move(key);
  if (!_rows_only) {
    _rows_only = true;
    /* In the canvas' own picture: no card or glass behind the rows, and the canvas scrolls. */
    self.backgroundColor = UIColor.clearColor;
    for (UIView *sub in self.subviews.copy) {
      if ([sub isKindOfClass:SKGlassView.class]) {
        [sub removeFromSuperview];
      }
    }
    /* (No glass: no rounded clip either, the host's rectangle as before.) */
    _stack.clipsToBounds = NO;
    self.clipsToBounds = YES;
    _stack.scrollView.scrollEnabled = NO;
    _stack.scrollView.alwaysBounceVertical = NO;
    _stack.allowsDragCollapse = NO;
    for (UIGestureRecognizer *g in self.gestureRecognizers.copy) {
      if ([g isKindOfClass:UIPinchGestureRecognizer.class]) {
        [self removeGestureRecognizer:g]; /* (A pinch zooms the canvas.) */
      }
    }
  }
}

/** A plain set's curves, "1" for each with an active point (its point rows show): part of the
 * key a height is remembered by (#rows_height_cache), not of the signature: the rows are not
 * built again when a point is picked, they show in place. */
- (NSString *)sk_curvePointsKey
{
  if (!_plain || _curve_rows.empty()) {
    return @"";
  }
  NSMutableString *key = [NSMutableString stringWithString:@"~"];
  for (const CurveRow &row : _curve_rows) {
    [key appendString:(row.view.model.activeIndex >= 0) ? @"1" : @"0"];
  }
  return key;
}

- (CGFloat)sk_rowsHeight
{
  [self layoutIfNeeded];
  [_stack layoutIfNeeded];
  return _stack.scrollView.contentSize.height;
}

/**
 * A popover of this host fits its content's height (-=S=- 12-06, the user's iPad: Texture
 * Paint's Symmetry popover stood far taller than its one row, Sculpt's clipped Symmetrize behind
 * a small scroll, both at a fixed height): the popover is as tall as the sections and the host's
 * margins around them, up to what the window allows (`SKPopover` clamps to its usable height),
 * and the list scrolls only beyond that. On the first layout (as the popover opens) at once; after
 * a refresh that changed the rows (`popover_hosts_tick`) the popover follows, animated.
 */
- (void)sk_fitPopoverAnimated:(BOOL)animated
{
  if (SKPopover.currentContent != self) {
    return;
  }
  /* (A number pad laid over the rows in the same popover, `SKNumberPad`, sets the popover's
   * size itself and gives the rows' back when it goes: not while it shows.) */
  if (self.accessibilityElementsHidden || self.window == nil) {
    return;
  }
  UIScrollView *scroll = _stack.scrollView;
  [_stack layoutIfNeeded];
  const UIEdgeInsets inset = scroll.adjustedContentInset;
  const CGFloat chrome = self.bounds.size.height -
                         [scroll convertRect:scroll.bounds toView:self].size.height;
  const CGFloat height = ceil(scroll.contentSize.height + inset.top + inset.bottom + chrome);
  const CGSize now = SKPopover.currentPreferredSize;
  if (height > 1.0 && fabs(now.height - height) > 1.0) {
    [SKPopover setCurrentPreferredSize:CGSizeMake(now.width, height) animated:animated];
  }
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  [self sk_fitPopoverAnimated:NO];
}

- (void)refreshWithContext:(bContext *)C
{
  const auto t0 = std::chrono::steady_clock::now();
  trace("panels refresh: begin");
  py_data_new_refresh();
  std::shared_ptr<const PanelSetDesc> desc = panel_set_get(_panelSetName.UTF8String);
  Roots roots = [self sk_rootsWithContext:C];
  PointerRNA root = resolve_data(roots, desc->root);
  if (_plain != desc->plain) {
    _plain = desc->plain;
    _stack.plain = _plain;
  }

  std::vector<VisibleSection> visible;
  if (root.data) {
    for (const SectionDesc &section : desc->sections) {
      collect_visible(roots, section, root, visible);
    }
  }
  /* -=S=-: a Properties tab's add-ons' panels. Each the reader reads whole is a native section
   * after the tab's own (`sharit_layout_reader.cc`); the others are counted in the row that
   * shows the tab in Blender's layout. */
  _addon_panels.clear();
  std::shared_ptr<PanelSetDesc> reader_before;
  std::string reader_sig;
  const bool sidebar_set = [_panelSetName isEqualToString:@(k_sidebar_set)];
  const bool view3d_sidebar = [_panelSetName isEqualToString:@(k_view3d_sidebar_set)];
  if (!_rows_only && !sidebar_set && self.area && self.area->spacetype == SPACE_PROPERTIES &&
      addon_tabs_door_on())
  {
    const SpaceProperties *sbuts = reinterpret_cast<const SpaceProperties *>(self.area->spacedata.first());
    if (sbuts) {
      _addon_panels_tab = sbuts->mainb;
      std::vector<AddonPanels> all = addon_panels_now(C, self.region, sbuts->mainb);
      std::string sections;
      for (AddonPanels &a : all) {
        AddonPanels rest{a.module, 0, {}};
        for (PanelType *pt : a.types) {
          const ReadPanel read = layout_reader_on() ?
                                     layout_reader_read_panel(C, pt, self.region ? self.region->winx : 600) :
                                     ReadPanel{"", false};
          {
            /* (Each panel's reading, traced when it changes: what the reader can't read yet.) */
            static std::map<std::string, std::string> last;
            std::string what = read.whole ? (read.section_json.empty() ? "empty" : "whole") :
                                            "not whole:";
            for (const std::string &u : read.unread) {
              what += " " + u + ";";
            }
            std::string &was = last[pt->idname];
            what += " [" + std::to_string(read.buttons) + "]";
            if (was != what) {
              was = what;
              trace("reader: %s (%s, %d buttons): %s", pt->idname, a.module.c_str(), read.buttons,
                    what.c_str());
              if (SHARIT_DEV_SWITCH("touch_layout_reader_trace_json_")) {
                trace("reader json: %s", read.section_json.c_str());
              }
            }
          }
          if (read.whole && !read.section_json.empty()) {
            sections += std::string(sections.empty() ? "" : ", ") + read.section_json;
          }
          else if (read.whole) {
            /* (A panel that draws nothing now: Blender's shows an empty card; neither shown nor
             * counted.) */
          }
          else {
            rest.count++;
            rest.types.push_back(pt);
          }
        }
        if (rest.count) {
          _addon_panels.push_back(rest);
        }
      }
      if (sections != _reader_json) {
        /* (The rows built from the last one keep pointers into it until this build.) */
        reader_before = _reader_desc;
        _reader_json = sections;
        _reader_desc = sections.empty() ?
                           nullptr :
                           panel_set_parse("sharit_addon_reader",
                                           "{\"root\": \"object\", \"needs\": \"\", \"sections\": [" +
                                               sections + "]}");
      }
      if (_reader_desc) {
        for (const SectionDesc &section : _reader_desc->sections) {
          collect_visible(roots, section, root, visible);
        }
      }
      reader_sig = "|reader:" + std::to_string(std::hash<std::string>()(_reader_json));
      for (const AddonPanels &a : _addon_panels) {
        reader_sig += "|addon-panels:" + a.module + "=" + std::to_string(a.count);
      }
    }
  }
  else if (!_rows_only && view3d_sidebar) {
    /* -=S=- (interface, 12-09) The 3D view's own sidebar: the chosen category's panels read in
     * the main 3D view's sidebar region; a panel not read whole yet is named, not drawn. */
    std::string sections;
    bool addon_not_whole = false;
    if (!_view3d_category.empty()) {
      sidebar_category_read(C, self.wmWin, _view3d_category, sections, true, &addon_not_whole);
    }
    g_view3d_sidebar_blender_draws = addon_not_whole;
    if (sections != _reader_json) {
      reader_before = _reader_desc;
      _reader_json = sections;
      _reader_desc = sections.empty() ?
                         nullptr :
                         panel_set_parse("sharit_view3d_sidebar_reader",
                                         "{\"root\": \"scene\", \"needs\": \"\", \"sections\": [" +
                                             sections + "]}");
    }
    if (_reader_desc) {
      for (const SectionDesc &section : _reader_desc->sections) {
        collect_visible(roots, section, root, visible);
      }
    }
    reader_sig = "|view3d-sidebar:" + _view3d_category + ":" +
                 std::to_string(std::hash<std::string>()(_reader_json));
  }
  else if (!_rows_only && sidebar_set) {
    /* -=S=-: an add-on's sidebar category, read in the main editor's sidebar. No longer whole
     * (a poll, a mode): the dock goes back to Properties' own tab. */
    std::string sections;
    if (!sidebar_category_read(C, self.wmWin, g_sidebar_native, sections, false)) {
      trace("panels: the sidebar's %s no longer read whole: Properties again",
            g_sidebar_native.c_str());
      g_sidebar_native.clear();
      sections.clear();
    }
    if (sections != _reader_json) {
      reader_before = _reader_desc;
      _reader_json = sections;
      _reader_desc = sections.empty() ?
                         nullptr :
                         panel_set_parse("sharit_sidebar_reader",
                                         "{\"root\": \"scene\", \"needs\": \"\", \"sections\": [" +
                                             sections + "]}");
    }
    if (_reader_desc) {
      for (const SectionDesc &section : _reader_desc->sections) {
        collect_visible(roots, section, root, visible);
      }
    }
    reader_sig = "|sidebar:" + std::to_string(std::hash<std::string>()(_reader_json));
  }
  else if (_reader_desc) {
    reader_before = _reader_desc;
    _reader_desc = nullptr;
    _reader_json.clear();
  }
  std::string sig = std::string(_panelSetName.UTF8String) + ":";
  append_signature(visible, sig);
  append_nodes_usage(visible, sig);
  append_addons(visible, sig);
  sig += reader_sig;
  if ([self sk_undoReloaded:C]) {
    _signature = nil; /* Bindings may point at freed data: build again. */
  }
  if (_signature && ![self sk_boundIdsAlive:C]) {
    _signature = nil; /* A row's data-block was deleted (P2's crash, 11-26): build again. */
  }
  if (_signature && ![self sk_rebindWithContext:C]) {
    _signature = nil; /* What a row names is gone (F2): build again. */
  }
  NSString *signature = ns(sig);

  trace("panels refresh: %d visible sections", int(visible.size()));
  if (![signature isEqualToString:_signature]) {
    trace("panels refresh: build begin");
    [self sk_buildWithContext:C roots:roots visible:visible];
    [self sk_noteBoundIds];
    trace("panels refresh: build end, %d rows", int(_rows.size()));
    _signature = signature;
    [self sk_subscribeWithContext:C];
    _buildCount++;
    _lastBuildMs = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() -
                                                             t0)
                       .count();
  }
  [self sk_updateValuesWithContext:C roots:roots];
  [self sk_refreshCurvesWithContext:C];
  [self sk_refreshRamps];
  [self sk_refreshBlenderButtonsWithContext:C];
  trace("panels refresh: values updated");
  _refreshCount++;
  _lastRefreshMs = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() -
                                                             t0)
                       .count();
}

/* -------------------------------------------------------------------- */
/* Building. */

- (void)sk_buildWithContext:(bContext *)C
                      roots:(const Roots &)roots
                    visible:(const std::vector<VisibleSection> &)visible
{
  const CGPoint offset = _stack.scrollView.contentOffset;
  _blender_panels_built.clear();
  [_stack removeAllSections];
  _section_modifiers.clear();
  _section_modifier_index.clear();
  _rows.clear();
  _blender_button_rows.clear();
  _curve_rows.clear();
  _list_rows.clear();
  _ramp_rows.clear();
  _palette_rows.clear();
  [_framerate_menus removeAllObjects];
  _texture_user_menu = nil;
  _texture_user_stamp.clear();
  [_tool_labels removeAllObjects];
  _template_labels.clear();
  _value_labels.clear();
  _operator_rows.clear();
  _auto_descs.clear();
  for (const VisibleSection &vs : visible) {
    trace("panels build: section %s", vs.desc->id.c_str());
    SKSection *section = [self sk_buildSection:vs context:C roots:roots subsection:NO];
    if (section) {
      [_stack addSection:section];
      const bool modifier = vs.desc->header == "modifier" &&
                            RNA_struct_is_a(vs.data.type, RNA_Modifier);
      const bool constraint = vs.desc->header == "constraint" &&
                              RNA_struct_is_a(vs.data.type, RNA_Constraint);
      const bool strip_modifier = vs.desc->header == "strip_modifier" &&
                                  RNA_struct_is_a(vs.data.type, RNA_StripModifier);
      const bool effect = vs.desc->header == "compositor_effect" &&
                          RNA_struct_is_a(vs.data.type, RNA_SceneCompositorEffect);
      OpTarget strip_target;
      if (strip_modifier) {
        /* (A strip modifier's operators take it by name, not by a context pointer.) */
        strip_target.ctx = "strip_modifier";
        strip_target.path = static_cast<const StripModifierData *>(vs.data.data)->name;
      }
      else if (effect) {
        /* (So are a scene effect's.) */
        strip_target.ctx = "compositor_effect";
        strip_target.path = static_cast<const SceneCompositorEffect *>(vs.data.data)->name;
      }
      _section_modifiers.push_back(modifier       ? op_target(vs.data, "modifier") :
                                   constraint     ? op_target(vs.data, "constraint") :
                                   strip_modifier || effect ? strip_target :
                                                    OpTarget());
      int index = -1;
      if (modifier) {
        index = 0;
        for (const ModifierData *md = static_cast<const ModifierData *>(vs.data.data)->prev; md;
             md = md->prev)
        {
          index++;
        }
      }
      else if (constraint) {
        index = 0;
        for (const bConstraint *con = static_cast<const bConstraint *>(vs.data.data)->prev; con;
             con = con->prev)
        {
          index++;
        }
      }
      else if (strip_modifier) {
        index = 0;
        for (const StripModifierData *smd =
                 static_cast<const StripModifierData *>(vs.data.data)->prev;
             smd;
             smd = smd->prev)
        {
          index++;
        }
      }
      else if (effect) {
        index = 0;
        for (const SceneCompositorEffect *e =
                 static_cast<const SceneCompositorEffect *>(vs.data.data)->previous;
             e;
             e = e->previous)
        {
          index++;
        }
      }
      _section_modifier_index.push_back(index);
    }
  }
  if (!_addon_panels.empty()) {
    [_stack addSection:[self sk_addonPanelsSection]];
  }
  /* Each property control says what it edits, as an accessibility identifier: `prop:` and the
   * property's Python path (`bpy.data.objects["Cube"].modifiers["Array"].count`, a component's
   * with its index). UI tests find a control by it and read the value back from Blender. */
  auto name_control = [](UIView *control, const Binding &binding, const int index) {
    if (!binding.valid() || binding.ptr.owner_id == nullptr) {
      return;
    }
    PointerRNA ptr = binding.ptr;
    const int component = RNA_property_array_check(binding.prop) ? index : -1;
    /* (A struct Blender has no path for, a UV Project modifier's projector, gets none.) */
    const std::optional<std::string> inside = RNA_path_from_ID_to_property(&ptr, binding.prop);
    if (!inside || inside->empty()) {
      return;
    }
    if (const std::optional<std::string> path = RNA_path_full_property_py(
            &ptr, binding.prop, component))
    {
      control.accessibilityIdentifier = ns("prop:" + *path);
    }
  };
  for (const LiveRow &row : _rows) {
    const NSUInteger count = row.controls.count;
    for (NSUInteger i = 0; i < count; i++) {
      name_control(row.controls[i], row.binding, count > 1 ? int(i) : row.binding.index);
    }
    for (NSUInteger i = 0; i < row.trailing_views.count && i < row.trailing.size(); i++) {
      name_control(row.trailing_views[i], row.trailing[i], row.trailing_index[i]);
    }
  }
  trace("panels build: layout begin");
  [_stack layoutIfNeeded];
  trace("panels build: layout end");
  /* Where the list was, as far as what it holds now goes (another tab's rows, a card fewer: put
   * back past its end the list showed nothing, 11-29). */
  UIScrollView *list = _stack.scrollView;
  const UIEdgeInsets inset = list.adjustedContentInset;
  const CGFloat end = MAX(-inset.top,
                          list.contentSize.height - list.bounds.size.height + inset.bottom);
  list.contentOffset = CGPointMake(offset.x, MIN(offset.y, end));
}

- (SKSection *)sk_buildSection:(const VisibleSection &)vs
                       context:(bContext *)C
                         roots:(const Roots &)roots
                    subsection:(BOOL)subsection
{
  const SectionDesc &sd = *vs.desc;
  /* Per item (each modifier its own open sub-panels). */
  NSString *identifier = ns(vs.item_key.empty() ? sd.id : sd.id + "@" + vs.item_key);
  /* An add-on's section says whose it is (add-on description files, Gate 2 design). */
  NSString *base_title = vs.item_title.empty() ? ns(sd.title) : ns(vs.item_title);
  NSString *title = sd.addon.empty() ?
                        base_title :
                        [NSString stringWithFormat:@"%@  ·  %@", base_title, ns(sd.addon)];
  _panel_of[sd.id] = sd.panel_id.empty() ? sd.id : sd.panel_id;
  SKSection *section = [[SKSection alloc] initWithTitle:title identifier:identifier];
  section.subsection = subsection;
  section.plain = _plain;
  /* Open or closed: one of Blender's panels as Blender has it (#blender_panel_open), read at
   * every build; a per-item section and SHARiT's own from #open_states. */
  const std::string blender_panel = sd.state_panel.empty() ? _panel_of[sd.id] : sd.state_panel;
  /* A layout panel of Blender's, bound to a boolean of the section's data. */
  const Binding open_binding = sd.open_prop.empty() ?
                                   Binding() :
                                   resolve_property(roots, vs.data, sd.open_prop, -1);
  const std::optional<bool> blender_open = vs.item_key.empty() ?
                                               blender_panel_open(self.region, blender_panel) :
                                               std::nullopt;
  /* A per-item section (a modifier card's sub-panel): its bit of the item's own flag. */
  int item_bit = -1;
  if (!vs.item_key.empty() && item_expand_flag(vs.data) != nullptr) {
    if (PanelType *pt = blender_panel_type(self.region, blender_panel)) {
      item_bit = item_panel_bit(pt);
    }
  }
  NSNumber *open = open_states()[identifier];
  section.expanded = sd.hide_header ? YES :
                     blender_open  ? BOOL(*blender_open) :
                     item_bit >= 0 ? BOOL((*item_expand_flag(vs.data) & (1 << item_bit)) != 0) :
                                     (open ? open.boolValue : !sd.default_closed);
  if (open_binding.valid()) {
    section.expanded = sd.hide_header ? YES : BOOL(get_bool(open_binding, -1));
    __weak SHPanelHost *weak_host = self;
    /* (Kept by the section for as long as it shows: by name, found again at each toggle.) */
    const HeldBinding held = hold(open_binding);
    section.onToggle = ^(SKSection *, BOOL expanded) {
      host_run(weak_host, nullptr, [held, expanded](bContext *C2) {
        if (const std::optional<Binding> b = binding_now(C2, held)) {
          set_bool(C2, *b, -1, expanded);
        }
      });
    };
  }
  else if (item_bit >= 0) {
    /* (The item by name: a modifier removed while its card shows is not written to.) */
    const HeldStruct held = hold_struct(vs.data);
    __weak SHPanelHost *weak_host = self;
    section.onToggle = ^(SKSection *, BOOL expanded) {
      host_run(weak_host, nullptr, [held, item_bit, expanded](bContext *C2) {
        const std::optional<PointerRNA> item = struct_now(C2, held);
        if (short *flag = item ? item_expand_flag(*item) : nullptr) {
          SET_FLAG_FROM_TEST(*flag, expanded, short(1 << item_bit));
        }
      });
    };
  }
  else if (blender_open) {
    /* (The panels of the sections built before this one, for the place of a new entry.) */
    const std::vector<std::string> earlier = _blender_panels_built;
    _blender_panels_built.push_back(blender_panel);
    __weak SHPanelHost *weak_host = self;
    section.onToggle = ^(SKSection *, BOOL expanded) {
      SHPanelHost *host = weak_host;
      host_run(host, nullptr, [weak_host, blender_panel, earlier, expanded](bContext *) {
        SHPanelHost *strong = weak_host;
        if (strong != nil && strong.region != nullptr) {
          blender_panel_open_set(strong.region, blender_panel, earlier, expanded);
        }
      });
    };
  }
  else {
    section.onToggle = ^(SKSection *s, BOOL expanded) {
      open_states()[s.identifier] = @(expanded);
    };
  }
  if (sd.hide_header) {
    /* (Not `headerView.hidden` alone: that left the header's height as empty space above the
     * first row: "a large space above the + Add modifier button".) */
    section.headerHidden = YES;
  }

  if (sd.header == "modifier" && RNA_struct_is_a(vs.data.type, RNA_Modifier)) {
    [self sk_modifierHeader:section data:vs.data context:C roots:roots];
  }
  else if (sd.header == "constraint" && RNA_struct_is_a(vs.data.type, RNA_Constraint)) {
    [self sk_constraintHeader:section data:vs.data context:C roots:roots];
  }
  else if (sd.header == "strip_modifier" && RNA_struct_is_a(vs.data.type, RNA_StripModifier)) {
    [self sk_stripModifierHeader:section data:vs.data context:C roots:roots];
  }
  else if (sd.header == "compositor_effect" &&
           RNA_struct_is_a(vs.data.type, RNA_SceneCompositorEffect))
  {
    [self sk_compositorEffectHeader:section data:vs.data context:C roots:roots];
  }

  /* Header check box (Blender's `draw_header`). */
  if (!sd.header_prop.empty()) {
    LiveRow live;
    live.key = sd.id + "/header";
    live.binding = resolve_property(roots, vs.data, sd.header_prop, -1);
    if (live.binding.valid()) {
      live.info = prop_info(C, live.binding);
      live.active = sd.header_active.evaluate(RnaResolver(roots, vs.data));
      live.enabled = sd.header_enabled.evaluate(RnaResolver(roots, vs.data));
      SKSwitch *sw = [SKSwitch switchWithLabel:nil style:SKCheckStyleSwitch];
      sw.accessibilityLabel = ns(live.info.name);
      if (sd.header_operator.empty()) {
        [self sk_bindSwitch:sw rowIndex:_rows.size() componentIndex:-1];
      }
      else {
        /* The operator Blender's header runs (it may ask first); the switch follows the
         * property as the operator changes it. */
        const std::string op = sd.header_operator;
        __weak SHPanelHost *weak_self = self;
        [sw addAction:[UIAction actionWithHandler:^(UIAction *) {
              [weak_self sk_runOperator:op props:{} target:OpTarget()];
            }]
            forControlEvents:UIControlEventValueChanged];
      }
      live.controls = [NSMutableArray arrayWithObject:sw];
      section.headerLeadingView = sw;
      _rows.push_back(std::move(live));
    }
  }

  /* The header's preset menu (Blender's `draw_header_preset`): the presets, then Add Preset. */
  if (!sd.header_preset.subdir.empty()) {
    const RnaResolver presolver(roots, vs.data);
    if (sd.header_preset.when.evaluate(presolver)) {
      SKPullDownButton *presets = [self sk_presetMenu:sd.header_preset];
      presets.enabled = sd.header_preset.enabled.evaluate(presolver);
      section.headerAccessoryViews = [(section.headerAccessoryViews ?: @[])
          arrayByAddingObject:presets];
    }
  }

  RnaResolver resolver(roots, vs.data);
  std::string heading_shown;
  const std::string prev_each_context = _building_each_context;
  const int prev_each_index = _building_each_index;
  /* A sub-section of an item keeps the item's context name (its operators act on that item, as
   * Blender's sub-panels do). */
  if (!sd.each_context.empty() || !subsection) {
    _building_each_context = sd.each_context;
    _building_each_index = vs.item_index;
  }
  /* An item's own index, with or without a context name (Script Directories have none). */
  if (vs.item_index >= 0) {
    _building_each_index = vs.item_index;
  }
  for (int i : vs.rows) {
    const RowDesc &rd = sd.rows[i];
    if (rd.kind == RowKind::Auto) {
      [self sk_addAutoRowsTo:section desc:rd data:vs.data context:C roots:roots key:sd.id];
      continue;
    }
    UIView *row = [self sk_buildRow:rd
                               data:vs.data
                            context:C
                              roots:roots
                                key:sd.id + "/" + std::to_string(i)];
    if (row == nil) {
      continue;
    }
    /* Blender's column heading ("Show", "Ray Visibility"): a small caption line above its rows,
     * as a Settings group's header (a switch's row is full width: no label column to hold it). */
    if (!rd.heading.empty()) {
      SKLabel *heading = [SKLabel labelWithText:ns(rd.heading) icon:nil];
      heading.style = SKLabelStyleSmall;
      [section addRow:heading];
      heading_shown = rd.heading;
    }
    [section addRow:row];
  }
  for (const VisibleSection &child : vs.children) {
    SKSection *sub = [self sk_buildSection:child context:C roots:roots subsection:YES];
    if (sub) {
      [section addRow:sub];
    }
  }
  _building_each_context = prev_each_context;
  _building_each_index = prev_each_index;
  return section;
}

- (UIView *)sk_buildRow:(const RowDesc &)rd
                   data:(const PointerRNA &)data
                context:(bContext *)C
                  roots:(const Roots &)roots
                    key:(const std::string &)key
{
  switch (rd.kind) {
    case RowKind::Separator:
      return [SKSeparator separatorWithKind:SKSeparatorKindSpace
                                       axis:UILayoutConstraintAxisVertical];
    case RowKind::Label: {
      if (rd.tool_icon) {
        /* The Tool tab's active tool header (Blender's `draw_active_tool_header`): the tool's
         * own toolbar icon and its name, as a heading, not a caption. */
        const int icon = touch_active_tool_icon();
        /* "@tool": the tool's own name (one description for every tool of a mode). */
        const std::string text = rd.text == "@tool" ? touch_active_tool_label() : rd.text;
        SKLabel *label = [SKLabel
            labelWithText:ns(text)
                     icon:icon ? [NSString stringWithFormat:@"tool:%d", icon] : nil];
        label.accessibilityIdentifier = rd.text == "@tool" ? @"@tool" : nil;
        label.style = SKLabelStyleBody;
        if (_tool_labels == nil) {
          _tool_labels = [NSMutableArray array];
        }
        [_tool_labels addObject:label];
        return label;
      }
      if (!rd.value_expr.empty() || !rd.value_from.empty()) {
        /* A value label: Blender's caption and the value its Python computes, read-only (set
         * on each refresh, #value_label_eval). */
        UILabel *value = [[UILabel alloc] init];
        value.textColor = SKTheme.labelSecondary;
        value.font = [SKTheme bodyFontForTraits:self.traitCollection];
        value.numberOfLines = 0;
        value.textAlignment = NSTextAlignmentNatural;
        SKPropertyRow *row = [[SKPropertyRow alloc] initWithLabel:ns(rd.text)
                                                          control:value
                                                        decorator:nil];
        row.isAccessibilityElement = YES;
        row.accessibilityLabel = ns(rd.text);
        row.accessibilityTraits = UIAccessibilityTraitStaticText;
        std::string data_path = "None";
        if (data.data) {
          if (std::optional<std::string> path = RNA_path_full_struct_py(&data)) {
            data_path = *path;
          }
        }
        _value_labels.push_back({value, row, rd.text, rd.value_expr, rd.value_from, data_path});
        return row;
      }
      const bool templated = rd.text.find('{') != std::string::npos;
      SKLabel *label = [SKLabel labelWithText:ns(templated ? label_text(rd.text, roots, data) : rd.text)
                                         icon:rd.icon.empty() ? nil : ns(rd.icon)];
      label.style = SKLabelStyleSecondary;
      label.numberOfLines = 0;
      /* (Followed only when Blender can name its data: else its text stays as built.) */
      if (templated) {
        if (std::optional<keys::Data> key = keys::Data::of(data)) {
          _template_labels.push_back({label, rd.text, *key});
        }
      }
      return label;
    }
    case RowKind::Categories: {
      NSMutableArray<SKEnumItem *> *items = [NSMutableArray array];
      const std::string picked = panel_category_get(rd.category);
      NSString *selected = nil;
      for (const RowDesc &choice : rd.segments) {
        [items addObject:[SKEnumItem itemWithIdentifier:ns(choice.category)
                                                   name:ns(choice.text)
                                                   icon:nil]];
        if (choice.category == picked) {
          selected = ns(picked);
        }
      }
      if (items.count == 0) {
        return nil;
      }
      selected = selected ?: items.firstObject.identifier;
      const std::string group = rd.category;
      __weak SHPanelHost *weak_self = self;
      SKSegmentedControl *seg = [[SKSegmentedControl alloc] initWithItems:items];
      seg.accessibilityLabel = @"Category";
      seg.accessibilityIdentifier = ns("category." + group);
      seg.selectedIdentifier = selected;
      __weak SKSegmentedControl *weak_seg = seg;
      [seg addAction:[UIAction actionWithHandler:^(UIAction *) {
             [weak_self sk_categoryPicked:group identifier:weak_seg.selectedIdentifier];
           }]
          forControlEvents:UIControlEventValueChanged];
      /* The same choices as a pop-up, shown instead while a name wouldn't fit whole. */
      SKPullDownButton *pull = [SKPullDownButton menuButtonWithItems:items];
      pull.menuTitle = @"Category";
      pull.accessibilityLabel = @"Category";
      pull.accessibilityIdentifier = ns("category." + group);
      pull.selectedIdentifier = selected;
      __weak SKPullDownButton *weak_pull = pull;
      [pull addAction:[UIAction actionWithHandler:^(UIAction *) {
              [weak_self sk_categoryPicked:group identifier:weak_pull.selectedIdentifier];
            }]
          forControlEvents:UIControlEventValueChanged];
      return [[SHEnumAdaptive alloc] initWithSegmented:seg popup:pull];
    }
    case RowKind::Buttons: {
      /* Operator buttons side by side, as Blender's `row.operator(...)` calls in one row; the
       * row keeps Blender's column count when fewer show, so the buttons line up. */
      RnaResolver buttons_resolver(roots, data);
      UIStackView *row = [[UIStackView alloc] init];
      row.axis = UILayoutConstraintAxisHorizontal;
      row.distribution = UIStackViewDistributionFillEqually;
      row.spacing = 8.0;
      int shown = 0;
      for (const RowDesc &b : rd.segments) {
        if (!b.when.evaluate(buttons_resolver)) {
          continue;
        }
        _operator_rows.emplace_back(key.substr(0, key.find('/')), b.op);
        UIView *button = [self sk_buildOperatorRow:b data:data contextName:_building_each_context];
        if (button == nil) {
          continue;
        }
        if ([button isKindOfClass:UIControl.class] && !b.enabled.evaluate(buttons_resolver)) {
          ((UIControl *)button).enabled = NO;
        }
        else if (!b.active.evaluate(buttons_resolver)) {
          button.alpha = 0.5;
        }
        /* -=S=- (12-08): an icon-only button keeps its 44 pt; the others share the rest (a
         * preset's menu with its + and -, as Blender lays them out). */
        if (b.text == "-" && !b.icon.empty()) {
          [button.widthAnchor constraintEqualToConstant:44.0].active = YES;
          [button setContentHuggingPriority:UILayoutPriorityRequired
                                    forAxis:UILayoutConstraintAxisHorizontal];
          row.distribution = UIStackViewDistributionFill;
        }
        else {
          [button setContentHuggingPriority:UILayoutPriorityDefaultLow
                                    forAxis:UILayoutConstraintAxisHorizontal];
        }
        [row addArrangedSubview:button];
        shown++;
      }
      if (shown == 0) {
        return nil;
      }
      for (int i = shown; i < rd.columns; i++) {
        [row addArrangedSubview:[[UIView alloc] init]];
      }
      return row;
    }
    case RowKind::Operator: {
      _operator_rows.emplace_back(key.substr(0, key.find('/')), rd.op);
      UIView *button = [self sk_buildOperatorRow:rd data:data contextName:_building_each_context];
      /* Blender's two states: `enabled` false, the button can't be pressed (Multires's
       * Subdivision and Shape in Edit Mode); `active` false, it is dimmed and still works. */
      RnaResolver op_resolver(roots, data);
      if ([button isKindOfClass:UIControl.class] && !rd.enabled.evaluate(op_resolver)) {
        ((UIControl *)button).enabled = NO;
      }
      else if (!rd.active.evaluate(op_resolver)) {
        button.alpha = 0.5;
      }
      return button;
    }
    case RowKind::IDPicker:
    case RowKind::Property:
      break;
    case RowKind::Auto:
      return nil;
    case RowKind::Curve:
      return [self sk_buildCurveRow:rd data:data roots:roots];
    case RowKind::List: {
      UIView *list = [self sk_buildListRow:rd data:data context:C roots:roots];
      /* Greyed and still usable (Blender's `active` on the list's layout: Stereoscopy's views
       * while Multiple Views is off). */
      if (list && !rd.active.evaluate(RnaResolver(roots, data))) {
        list.alpha = 0.5;
      }
      return list;
    }
    case RowKind::Ramp:
      return [self sk_buildRampRow:rd data:data context:C roots:roots key:key];
    case RowKind::Palette:
      return [self sk_buildPaletteRow:rd data:data context:C roots:roots key:key];
    case RowKind::IconToggles: /* (editors, 12-09) */
      return [self sk_buildIconTogglesRow:rd data:data context:C roots:roots key:key];
    case RowKind::BlenderButton: /* -=S=- (interface, 12-09) */
      return [self sk_buildBlenderButtonRow:rd];
  }

  LiveRow live;
  live.desc = &rd;
  live.key = key;
  live.binding = resolve_property(roots, data, rd.prop, rd.index);
  if (!live.binding.valid()) {
    return nil;
  }
  live.info = prop_info(C, live.binding);
  live.factor = display_factor(C, live.info);
  RnaResolver resolver(roots, data);
  live.active = rd.active.evaluate(resolver);
  live.enabled = rd.enabled.evaluate(resolver);

  NSString *label = nil;
  if (rd.text == "-") {
    label = nil;
  }
  else if (!rd.text.empty()) {
    label = ns(rd.text);
  }
  else {
    label = ns(live.info.name);
  }

  const size_t row_index = _rows.size();
  live.controls = [NSMutableArray array];
  live.decorators = [NSMutableArray array];
  std::vector<LiveRow> with_rows;
  UIView *control = (!rd.with.empty() && live.info.kind == ValueKind::Bool) ?
                        [self sk_buildToggleRow:rd
                                           live:live
                                       rowIndex:row_index
                                           data:data
                                        context:C
                                          roots:roots
                                            key:key
                                         extras:with_rows] :
                        [self sk_makeControlFor:live rowIndex:row_index label:label];
  if (control == nil) {
    return nil;
  }
  if (!rd.leading.empty()) {
    /* The leading switch: its own live row (pushed after this one, as a toggle row's others),
     * then this row's control beside it. */
    LiveRow lead;
    lead.desc = &rd;
    lead.key = key + "/leading";
    lead.binding = resolve_property(roots, data, rd.leading, -1);
    if (lead.binding.valid()) {
      lead.info = prop_info(C, lead.binding);
      lead.active = live.active;
      lead.enabled = live.enabled;
      SKSwitch *sw = [SKSwitch switchWithLabel:nil style:SKCheckStyleSwitch];
      sw.dragToggleEnabled = YES;
      sw.accessibilityLabel = label ?: ns(lead.info.name);
      sw.tooltip = ns(lead.info.description);
      [sw setContentHuggingPriority:UILayoutPriorityRequired
                            forAxis:UILayoutConstraintAxisHorizontal];
      [sw setContentCompressionResistancePriority:UILayoutPriorityRequired
                                          forAxis:UILayoutConstraintAxisHorizontal];
      [self sk_bindSwitch:sw rowIndex:row_index + 1 + with_rows.size() componentIndex:-1];
      lead.controls = [NSMutableArray arrayWithObject:sw];
      lead.decorators = [NSMutableArray array];
      if (rd.leading_dims) {
        live.leading = lead.binding;
      }
      /* The value's own name for VoiceOver (the switch has the row's). */
      control.accessibilityLabel = ns(live.info.name);
      with_rows.push_back(std::move(lead));
      UIStackView *pair = [[UIStackView alloc] initWithArrangedSubviews:@[ sw, control ]];
      pair.axis = UILayoutConstraintAxisHorizontal;
      pair.alignment = UIStackViewAlignmentCenter;
      pair.spacing = 10.0;
      control = pair;
    }
  }

  /* Trailing toggles (locks), then the keyframe dots, in the decorator column. */
  UIStackView *decoration = [[UIStackView alloc] init];
  decoration.axis = UILayoutConstraintAxisHorizontal;
  decoration.alignment = UIStackViewAlignmentFill;
  decoration.distribution = UIStackViewDistributionFill;
  decoration.spacing = 0.0;
  if (!rd.trailing.empty()) {
    UIStackView *locks = [[UIStackView alloc] init];
    locks.axis = UILayoutConstraintAxisVertical;
    locks.distribution = UIStackViewDistributionFillEqually;
    live.trailing_views = [NSMutableArray array];
    for (const TrailingDesc &td : rd.trailing) {
      Binding tb = resolve_property(roots, data, td.prop, td.index);
      if (!tb.valid()) {
        continue;
      }
      const PropInfo tinfo = prop_info(C, tb);
      const int count = (td.index < 0 && tinfo.array_length > 0) ? tinfo.array_length : 1;
      for (int c = 0; c < count; c++) {
        SKToggleButton *t = [SKToggleButton buttonWithTitle:nil
                                                       icon:ns(td.icon_off)
                                                      style:SKButtonStyleBareIcon];
        t.onIcon = ns(td.icon_on);
        t.tintsWhenOn = NO;
        t.dragToggleEnabled = YES;
        /* Blender's name for it (its tooltip's title), and the axis for a vector's lock. */
        t.accessibilityLabel = count > 1 ?
                                   [NSString stringWithFormat:@"%@ %@",
                                                              ns(tinfo.name),
                                                              axis_labels(live.info)[MIN(c, 3)]] :
                                   ns(tinfo.name);
        const size_t trailing_slot = live.trailing.size();
        live.trailing_enum.emplace_back(td.enum_on, td.enum_off);
        if (td.enum_on >= 0) {
          t.tintsWhenOn = YES; /* One icon: lit while on (as Blender's attribute toggle). */
        }
        live.trailing.push_back(tb);
        live.trailing_index.push_back(count > 1 ? c : td.index);
        [live.trailing_views addObject:t];
        __weak SHPanelHost *weak_self = self;
        [t addAction:[UIAction actionWithHandler:^(UIAction *action) {
             [weak_self sk_trailingChanged:row_index slot:trailing_slot];
           }]
            forControlEvents:UIControlEventValueChanged];
        [locks addArrangedSubview:t];
      }
    }
    /* One value with several toggles: a line of their own under the field
     * (#SHFieldWithToggles); else (a vector's locks, or one toggle) the decorator column. */
    if (live.trailing_views.count > 1 && live.controls.count <= 1) {
      control = [[SHFieldWithToggles alloc] initWithField:control toggles:live.trailing_views];
    }
    else {
      [decoration addArrangedSubview:locks];
    }
  }
  if (live.info.animatable && !_plain) {
    UIStackView *dots = [[UIStackView alloc] init];
    dots.axis = UILayoutConstraintAxisVertical;
    dots.distribution = UIStackViewDistributionFillEqually;
    const int count = (live.binding.index < 0 && live.info.array_length > 0 &&
                       live.info.kind != ValueKind::Enum && !live.info.is_color) ?
                          live.info.array_length :
                          1;
    for (int c = 0; c < count; c++) {
      SKDecorator *dot = [[SKDecorator alloc] init];
      dot.accessibilityLabel = [NSString stringWithFormat:@"Keyframe %@", label ?: ns(live.info.name)];
      const int component = (count > 1) ? c : live.binding.index;
      __weak SHPanelHost *weak_self = self;
      [dot addAction:[UIAction actionWithHandler:^(UIAction *action) {
             [weak_self sk_decoratorTapped:row_index component:component];
           }]
          forControlEvents:UIControlEventPrimaryActionTriggered];
      [live.decorators addObject:dot];
      [dots addArrangedSubview:dot];
    }
    [decoration addArrangedSubview:dots];
  }
  const CGFloat column = [SKTheme iconSizeForTraits:self.traitCollection] + 12.0;
  [decoration.widthAnchor constraintEqualToConstant:column * decoration.arrangedSubviews.count]
      .active = YES;

  const BOOL label_beside = [control isKindOfClass:SKSwitch.class];
  SKPropertyRow *row = [[SKPropertyRow alloc] initWithLabel:label_beside ? nil : label
                                                    control:control
                                                  decorator:decoration];
  if (rd.text == "-" || rd.kind == RowKind::IDPicker || label_beside) {
    /* A switch's row is Apple's Settings form (plan decision 27): its name from the row's
     * leading edge, the switch at the trailing edge. (In the control column, beside an empty
     * label column, the name had 70 pt and broke inside words: "Annotatio/ns".) */
    row.splitFraction = 0.0;
  }
  row.contentAlpha = (live.active && live.enabled) ? 1.0 : 0.5;
  live.row_view = row;

  /* Long press: Blender's property context menu. */
  for (UIView *c in live.controls) {
    if ([c isKindOfClass:SKControl.class]) {
      const int component = (live.controls.count > 1) ?
                                int([live.controls indexOfObject:c]) :
                                live.binding.index;
      __weak SHPanelHost *weak_self = self;
      ((SKControl *)c).tooltip = ns(live.info.description);
      ((SKControl *)c).contextMenuProvider = ^UIMenu *(SKControl *control) {
        return [weak_self sk_contextMenuForRow:row_index component:component];
      };
    }
  }
  _rows.push_back(std::move(live));
  /* A toggle row's other properties: their rows right after (#sk_buildToggleRow bound them so). */
  for (LiveRow &extra : with_rows) {
    extra.row_view = row;
    _rows.push_back(std::move(extra));
  }
  return row;
}

/** One row of toggles for several boolean properties (`with`): this row's property first, then
 * the others, each its own live row (pushed right after this row's, in order), as Blender lays
 * separate properties out side by side in one aligned row (Shrinkwrap's and Smooth's X Y Z;
 * Mirror's axes are one array property and use the array's own toggles). */
- (UIView *)sk_buildToggleRow:(const RowDesc &)rd
                         live:(LiveRow &)live
                     rowIndex:(size_t)row_index
                         data:(const PointerRNA &)data
                      context:(bContext *)C
                        roots:(const Roots &)roots
                          key:(const std::string &)key
                       extras:(std::vector<LiveRow> &)extras
{
  UIStackView *stack = [[UIStackView alloc] init];
  stack.axis = UILayoutConstraintAxisHorizontal;
  stack.distribution = UIStackViewDistributionFillEqually;
  stack.spacing = 4.0;
  /* Each toggle's title (its property's name unless `labels` says; "-": none, its icon only)
   * and its icon from `icons`. */
  auto title = [&](const size_t i, const PropInfo &info) -> NSString * {
    if (i < rd.labels.size() && rd.labels[i] == "-") {
      return nil;
    }
    return ns(i < rd.labels.size() ? rd.labels[i] : info.name);
  };
  auto icon = [&](const size_t i) -> NSString * {
    return (i < rd.icons.size() && !rd.icons[i].empty()) ? ns(rd.icons[i]) : nil;
  };
  SKToggleButton *first = [SKToggleButton buttonWithTitle:title(0, live.info)
                                                     icon:icon(0)
                                                    style:SKButtonStyleField];
  first.dragToggleEnabled = YES;
  first.accessibilityLabel = ns(live.info.name);
  [self sk_bindToggle:first rowIndex:row_index componentIndex:-1];
  [live.controls addObject:first];
  [stack addArrangedSubview:first];
  for (const std::string &path : rd.with) {
    LiveRow extra;
    extra.desc = &rd;
    extra.key = key + "/" + path;
    extra.binding = resolve_property(roots, data, path, -1);
    if (!extra.binding.valid()) {
      continue;
    }
    extra.info = prop_info(C, extra.binding);
    extra.active = live.active;
    extra.enabled = live.enabled;
    SKToggleButton *t = [SKToggleButton buttonWithTitle:title(extras.size() + 1, extra.info)
                                                   icon:icon(extras.size() + 1)
                                                  style:SKButtonStyleField];
    t.dragToggleEnabled = YES;
    t.accessibilityLabel = ns(extra.info.name);
    [self sk_bindToggle:t rowIndex:row_index + 1 + extras.size() componentIndex:-1];
    extra.controls = [NSMutableArray arrayWithObject:t];
    extra.decorators = [NSMutableArray array];
    extras.push_back(std::move(extra));
    [stack addArrangedSubview:t];
  }
  return stack;
}

/**
 * (editors, 12-09: the 3D view's Selectability & Visibility showed every type twice, as two switch
 * rows.) A label with its icon, then Blender's icon toggles at the row's end (#RowKind::IconToggles,
 * the layout reader's row for a label followed by only those): 44 pt toggles with their on and off
 * icons, each named for VoiceOver by its label and what it does ("Mesh, selectable"), a toggle
 * with a gate dimmed while it is closed (and still answering, as Blender's). One live row: its toggles are its
 * trailing ones, refreshed and edited as a row's locks are.
 */
static NSString *icon_toggle_role(const TrailingDesc &td, const PropInfo &info)
{
  const std::string &icon = td.icon_on;
  if (icon.rfind("RESTRICT_SELECT", 0) == 0) {
    return @"selectable";
  }
  if (icon.rfind("HIDE", 0) == 0 || icon.rfind("RESTRICT_VIEW", 0) == 0) {
    return @"visible";
  }
  if (icon.rfind("RESTRICT_RENDER", 0) == 0) {
    return @"renderable";
  }
  return ns(info.name);
}

- (UIView *)sk_buildIconTogglesRow:(const RowDesc &)rd
                              data:(const PointerRNA &)data
                           context:(bContext *)C
                             roots:(const Roots &)roots
                               key:(const std::string &)key
{
  LiveRow live;
  live.desc = &rd;
  live.key = key;
  RnaResolver resolver(roots, data);
  live.active = rd.active.evaluate(resolver);
  live.enabled = rd.enabled.evaluate(resolver);
  live.controls = [NSMutableArray array];
  live.decorators = [NSMutableArray array];
  live.trailing_views = [NSMutableArray array];
  const size_t row_index = _rows.size();
  SKLabel *label = [SKLabel labelWithText:ns(rd.text) icon:rd.icon.empty() ? nil : ns(rd.icon)];
  label.style = SKLabelStyleBody;
  [label setContentHuggingPriority:UILayoutPriorityDefaultLow
                           forAxis:UILayoutConstraintAxisHorizontal];
  [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                         forAxis:UILayoutConstraintAxisHorizontal];
  UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:@[ label ]];
  line.axis = UILayoutConstraintAxisHorizontal;
  line.alignment = UIStackViewAlignmentCenter;
  line.spacing = 0.0;
  for (const TrailingDesc &td : rd.trailing) {
    const Binding tb = resolve_property(roots, data, td.prop, td.index);
    if (!tb.valid()) {
      return nil; /* (What it names is gone: no row, as a property row.) */
    }
    const PropInfo tinfo = prop_info(C, tb);
    if (!live.binding.valid()) {
      live.binding = tb; /* (The row's own: the refresh skips a row without one.) */
      live.info = tinfo;
    }
    /* (The description's icons are the value's: `icon` while it is on. An inverted toggle is
     * shown on while it is off.) */
    SKToggleButton *t = [SKToggleButton buttonWithTitle:nil
                                                   icon:ns(td.invert ? td.icon_on : td.icon_off)
                                                  style:SKButtonStyleBareIcon];
    t.onIcon = ns(td.invert ? td.icon_off : td.icon_on);
    t.inverted = td.invert;
    t.tintsWhenOn = td.icon_on == td.icon_off; /* (One icon: lit while on.) */
    t.dragToggleEnabled = YES;
    t.accessibilityLabel = [NSString
        stringWithFormat:@"%@, %@", ns(rd.text), icon_toggle_role(td, tinfo)];
    t.tooltip = ns(tinfo.description);
    [t.widthAnchor constraintEqualToConstant:44.0].active = YES;
    [t.heightAnchor constraintEqualToConstant:44.0].active = YES;
    Binding gate;
    bool gate_not = false;
    if (!td.active.empty()) {
      std::string path = td.active;
      gate_not = path.rfind("not ", 0) == 0;
      if (gate_not) {
        path = path.substr(4);
      }
      gate = resolve_property(roots, data, path, -1);
    }
    const size_t trailing_slot = live.trailing.size();
    live.trailing.push_back(tb);
    live.trailing_index.push_back(td.index);
    live.trailing_enum.emplace_back(-1, -1);
    live.trailing_gate.push_back(gate);
    live.trailing_gate_not.push_back(gate_not);
    [live.trailing_views addObject:t];
    __weak SHPanelHost *weak_self = self;
    [t addAction:[UIAction actionWithHandler:^(UIAction *action) {
         [weak_self sk_trailingChanged:row_index slot:trailing_slot];
       }]
        forControlEvents:UIControlEventValueChanged];
    [line addArrangedSubview:t];
  }
  if (!live.binding.valid()) {
    return nil;
  }
  line.accessibilityIdentifier = ns("icon_toggles:" + rd.text);
  _rows.push_back(std::move(live));
  return line;
}

- (UIView *)sk_makeControlFor:(LiveRow &)live rowIndex:(size_t)row_index label:(NSString *)label
{
  const PropInfo &info = live.info;
  const RowDesc &rd = *live.desc;
  switch (info.kind) {
    case ValueKind::Bool: {
      if (info.array_length > 0 && live.binding.index < 0) {
        /* A boolean array: a row of toggles (e.g. lock axes). */
        UIStackView *stack = [[UIStackView alloc] init];
        stack.axis = UILayoutConstraintAxisHorizontal;
        stack.distribution = UIStackViewDistributionFillEqually;
        stack.spacing = 4.0;
        NSArray *axes = axis_labels(info);
        for (int c = 0; c < info.array_length; c++) {
          SKToggleButton *t = [SKToggleButton buttonWithTitle:axes[MIN(c, 3)]
                                                         icon:nil
                                                        style:SKButtonStyleField];
          t.dragToggleEnabled = YES;
          [self sk_bindToggle:t rowIndex:row_index componentIndex:c];
          [live.controls addObject:t];
          [stack addArrangedSubview:t];
        }
        return stack;
      }
      if (rd.toggle) {
        SKToggleButton *t = [SKToggleButton buttonWithTitle:label
                                                       icon:ns(rd.icon)
                                                      style:SKButtonStyleField];
        t.inverted = rd.invert;
        [self sk_bindToggle:t rowIndex:row_index componentIndex:live.binding.index];
        [live.controls addObject:t];
        return t;
      }
      /* The switch's own name, in its row as in Settings: the name leading, the switch at the
       * row's trailing edge (the row gives it its whole width). */
      SKSwitch *sw = [SKSwitch switchWithLabel:label style:SKCheckStyleSwitch];
      sw.inverted = rd.invert;
      sw.dragToggleEnabled = YES;
      sw.accessibilityLabel = label ?: ns(info.name);
      [self sk_bindSwitch:sw rowIndex:row_index componentIndex:live.binding.index];
      [live.controls addObject:sw];
      return sw;
    }
    case ValueKind::Int:
    case ValueKind::Float: {
      if (info.is_color && live.binding.index < 0) {
        SKColorSwatch *swatch = [[SKColorSwatch alloc] init];
        swatch.showsAlpha = info.array_length == 4;
        swatch.accessibilityLabel = label ?: ns(info.name);
        __weak SHPanelHost *weak_self = self;
        [swatch addAction:[UIAction actionWithHandler:^(UIAction *action) {
                  [SKColorPicker presentFromSwatch:swatch];
                }]
            forControlEvents:UIControlEventPrimaryActionTriggered];
        [swatch addAction:[UIAction actionWithHandler:^(UIAction *action) {
                  [weak_self sk_colorChanged:row_index swatch:swatch finish:NO];
                }]
            forControlEvents:UIControlEventValueChanged];
        [swatch addAction:[UIAction actionWithHandler:^(UIAction *action) {
                  [weak_self sk_colorChanged:row_index swatch:swatch finish:YES];
                }]
            forControlEvents:UIControlEventEditingDidEnd];
        if (rd.wheel && info.array_length >= 3) {
          /* Blender's wheel (`template_color_picker`): hue and saturation, a value strip beside
           * it, the color's row below; an edit writes the property as the swatch's does. */
          SKInlineColorPicker *picker = [[SKInlineColorPicker alloc] initWithSwatch:swatch];
          picker.valueMax = info.soft_max > 1.0 ? info.soft_max : 1.0;
          picker.cubicSaturation = rd.wheel_cubic;
          picker.lockLuminosity = rd.wheel_lock_luminosity;
          picker.accessibilityLabel = label ?: ns(info.name);
          __weak SKInlineColorPicker *weak_picker = picker;
          void (^wrote)(BOOL) = ^(BOOL finish) {
            SKInlineColorPicker *p = weak_picker;
            if (p == nil) {
              return;
            }
            CGFloat r = 0, g = 0, b = 0, a = 1, ignore = 0;
            [p.swatch.color getRed:&ignore green:&ignore blue:&ignore alpha:&a];
            [p getRed:&r green:&g blue:&b];
            p.swatch.color = [UIColor colorWithRed:r green:g blue:b alpha:a];
            [weak_self sk_colorChanged:row_index swatch:p.swatch finish:finish];
          };
          [picker addAction:[UIAction actionWithHandler:^(UIAction *action) {
                    wrote(NO);
                  }]
              forControlEvents:UIControlEventValueChanged];
          [picker addAction:[UIAction actionWithHandler:^(UIAction *action) {
                    wrote(YES);
                  }]
              forControlEvents:UIControlEventEditingDidEnd];
          /* (One control for the row, the picker: it refreshes its swatch.) */
          [live.controls addObject:picker];
          return picker;
        }
        [live.controls addObject:swatch];
        return swatch;
      }
      if (info.subtype == PROP_DIRECTION && info.array_length == 3 && live.binding.index < 0 &&
          !rd.expand)
      {
        /* A direction (Viewport Shading's Light Direction): Blender's ball (`Unitvec`, drawn
         * for every unexpanded direction in `ui_item_array`), at its own size at the start of
         * the value column. */
        SKNormalSphere *ball = [[SKNormalSphere alloc] init];
        ball.accessibilityLabel = label ?: ns(info.name);
        ball.tooltip = ns(info.description);
        ball.translatesAutoresizingMaskIntoConstraints = NO;
        __weak SHPanelHost *weak_self = self;
        __weak SKNormalSphere *weak_ball = ball;
        [ball addAction:[UIAction actionWithHandler:^(UIAction *action) {
                [weak_self sk_directionChanged:row_index ball:weak_ball finish:NO];
              }]
            forControlEvents:UIControlEventValueChanged];
        [ball addAction:[UIAction actionWithHandler:^(UIAction *action) {
                [weak_self sk_directionChanged:row_index ball:weak_ball finish:YES];
              }]
            forControlEvents:UIControlEventEditingDidEnd];
        /* (The holder gives the row its height, #SHBallHolder; the ball is square in it.) */
        SHBallHolder *holder = [[SHBallHolder alloc] init];
        holder.plain = _plain;
        holder.ball = ball;
        [holder addSubview:ball];
        [NSLayoutConstraint activateConstraints:@[
          [ball.leadingAnchor constraintEqualToAnchor:holder.leadingAnchor],
          [ball.topAnchor constraintEqualToAnchor:holder.topAnchor],
          [ball.bottomAnchor constraintEqualToAnchor:holder.bottomAnchor],
          [ball.widthAnchor constraintEqualToAnchor:ball.heightAnchor],
        ]];
        [live.controls addObject:ball];
        return holder;
      }
      if (info.array_length > 0 && live.binding.index < 0) {
        SKFieldStack *stack = [SKFieldStack vectorStackWithLabels:axis_labels(info)];
        stack.multiEditEnabled = YES;
        int c = 0;
        for (SKNumberField *field in stack.fields) {
          [self sk_configureField:field live:live rowIndex:row_index component:c];
          field.accessibilityLabel = [NSString
              stringWithFormat:@"%@ %@", label ?: ns(info.name), axis_labels(info)[MIN(c, 3)]];
          [live.controls addObject:field];
          c++;
        }
        return stack;
      }
      SKNumberField *field = [[SKNumberField alloc] init];
      [self sk_configureField:field live:live rowIndex:row_index component:live.binding.index];
      field.showsSlider = rd.slider || info.subtype == PROP_FACTOR ||
                          info.subtype == PROP_PERCENTAGE;
      field.accessibilityLabel = label ?: ns(info.name);
      [live.controls addObject:field];
      return field;
    }
    case ValueKind::Enum: {
      if (rd.icon_view) {
        SHIconViewStrip *strip = [[SHIconViewStrip alloc] init];
        strip.accessibilityLabel = label ?: ns(info.name);
        strip.items = icon_view_items(info);
        __weak SHPanelHost *weak_self = self;
        strip.onPick = ^(NSString *identifier) {
          [weak_self sk_enumPicked:row_index identifier:identifier];
        };
        [live.controls addObject:strip];
        return strip;
      }
      NSMutableArray<SKEnumItem *> *items = [NSMutableArray array];
      for (const EnumItemInfo &item : info.items) {
        if (item.separator) {
          [items addObject:[SKEnumItem separatorWithName:ns(item.name)]];
          continue;
        }
        SKEnumItem *e = [SKEnumItem itemWithIdentifier:ns(item.identifier)
                                                  name:ns(item.name)
                                                  icon:item.icon.empty() ? nil : ns(item.icon)];
        e.itemDescription = ns(item.description);
        e.value = item.value;
        [items addObject:e];
      }
      __weak SHPanelHost *weak_self = self;
      /* (A plain set, a node's body: a menu unless the row says `expand`, as Blender's node.) */
      if (rd.expand || (!_plain && items.count <= 4 && items.count > 0 &&
                        ![items filteredArrayUsingPredicate:
                                    [NSPredicate predicateWithFormat:@"separator == YES"]]
                             .count))
      {
        if (rd.expand || (!_plain && items.count <= 4)) {
          SKSegmentedControl *seg = [[SKSegmentedControl alloc] initWithItems:items];
          seg.accessibilityLabel = label ?: ns(info.name);
          __weak SKSegmentedControl *weak_seg = seg;
          [seg addAction:[UIAction actionWithHandler:^(UIAction *action) {
                 [weak_self sk_enumPicked:row_index identifier:weak_seg.selectedIdentifier];
               }]
              forControlEvents:UIControlEventValueChanged];
          /* The same choices as a pop-up, shown instead while a label wouldn't fit whole. */
          SKPullDownButton *pull = [SKPullDownButton menuButtonWithItems:items];
          pull.menuTitle = ns(info.name);
          pull.accessibilityLabel = label ?: ns(info.name);
          __weak SKPullDownButton *weak_pull = pull;
          [pull addAction:[UIAction actionWithHandler:^(UIAction *action) {
                  [weak_self sk_enumPicked:row_index identifier:weak_pull.selectedIdentifier];
                }]
              forControlEvents:UIControlEventValueChanged];
          SHEnumAdaptive *adaptive = [[SHEnumAdaptive alloc] initWithSegmented:seg popup:pull];
          [live.controls addObject:adaptive];
          return adaptive;
        }
      }
      /* A pull-down: the value and a chevron; the menu keeps Blender's names and order. */
      SKPullDownButton *pull = [SKPullDownButton menuButtonWithItems:items];
      pull.menuTitle = ns(info.name);
      pull.accessibilityLabel = label ?: ns(info.name);
      __weak SKPullDownButton *weak_pull = pull;
      [pull addAction:[UIAction actionWithHandler:^(UIAction *action) {
              [weak_self sk_enumPicked:row_index identifier:weak_pull.selectedIdentifier];
            }]
          forControlEvents:UIControlEventValueChanged];
      [live.controls addObject:pull];
      return pull;
    }
    case ValueKind::EnumFlag: {
      SHEnumFlagList *list = [[SHEnumFlagList alloc] init];
      list.axis = UILayoutConstraintAxisVertical;
      list.accessibilityLabel = label ?: ns(info.name);
      NSMutableArray<SKToggleButton *> *toggles = [NSMutableArray array];
      __weak SHPanelHost *weak_self = self;
      for (const EnumItemInfo &item : info.items) {
        if (item.separator) {
          continue;
        }
        SKToggleButton *t = [SKToggleButton
            buttonWithTitle:ns(item.name)
                       icon:item.icon.empty() ? nil : ns(item.icon)
                      style:SKButtonStyleField];
        t.accessibilityLabel = ns(item.name);
        t.tooltip = ns(item.description);
        t.tag = item.value;
        t.dragToggleEnabled = NO;
        __weak SKToggleButton *weak_t = t;
        [t addAction:[UIAction actionWithHandler:^(UIAction *action) {
             [weak_self sk_enumFlagToggled:row_index bit:int(weak_t.tag)];
           }]
            forControlEvents:UIControlEventValueChanged];
        [toggles addObject:t];
        [list addArrangedSubview:t];
      }
      list.toggles = toggles;
      [live.controls addObject:list];
      return list;
    }
    case ValueKind::String: {
      if (name_source(live.desc, live.binding) != NameSource::None) {
        SHNameSearchField *names = [[SHNameSearchField alloc] init];
        names.accessibilityLabel = label ?: ns(info.name);
        names.placeholder = ns(info.name);
        names.showsClearButton = YES;
        __weak SHPanelHost *weak_self = self;
        __weak SHNameSearchField *weak_names = names;
        [names addAction:[UIAction actionWithHandler:^(UIAction *action) {
                 [weak_self sk_presentNamePicker:row_index from:weak_names];
               }]
            forControlEvents:UIControlEventPrimaryActionTriggered];
        names.clearAction = ^(SKSearchField *field) {
          [weak_self sk_textCommitted:row_index text:@""];
        };
        [live.controls addObject:names];
        return names;
      }
      SKTextField *text = [[SKTextField alloc] init];
      text.accessibilityLabel = label ?: ns(info.name);
      __weak SHPanelHost *weak_self = self;
      [text addAction:[UIAction actionWithHandler:^(UIAction *action) {
              [weak_self sk_textCommitted:row_index text:text.text ?: @""];
            }]
          forControlEvents:UIControlEventEditingDidEnd];
      [live.controls addObject:text];
      const PropertySubType path_kind = RNA_property_subtype(live.binding.prop);
      if (!ELEM(path_kind, PROP_FILEPATH, PROP_DIRPATH)) {
        return text;
      }
      /* A file's or a folder's path: Blender's browse button beside the field (the folder icon
       * of its file path rows), running its own operator for this row. Its file selector is the
       * system picker in Touch, which is also what keeps the picked file readable later; a
       * typed path alone cannot reach a file outside the app's folders. */
      const bool folder = path_kind == PROP_DIRPATH;
      SKButton *browse = [SKButton buttonWithTitle:nil
                                              icon:@"FILE_FOLDER"
                                             style:SKButtonStyleBareIcon];
      browse.accessibilityLabel = folder ? @"Choose Folder" : @"Choose File";
      browse.accessibilityIdentifier = folder ? @"op:buttons.directory_browse" :
                                                @"op:buttons.file_browse";
      browse.tooltip = folder ? @"Choose a folder" : @"Choose a file";
      [browse addAction:[UIAction actionWithHandler:^(UIAction *action) {
                [weak_self sk_queueOperator:folder ? "BUTTONS_OT_directory_browse" :
                                                     "BUTTONS_OT_file_browse"
                                        row:row_index
                                  component:-1
                                        all:-1];
              }]
          forControlEvents:UIControlEventPrimaryActionTriggered];
      [browse.widthAnchor constraintEqualToConstant:44.0].active = YES;
      UIStackView *path = [[UIStackView alloc] initWithArrangedSubviews:@[ text, browse ]];
      path.axis = UILayoutConstraintAxisHorizontal;
      path.spacing = 4.0;
      return path;
    }
    case ValueKind::Pointer: {
      SKSearchField *search = [[SKSearchField alloc] init];
      search.accessibilityLabel = label ?: ns(info.name);
      search.placeholder = ns(info.pointer_type);
      search.showsClearButton = YES;
      __weak SHPanelHost *weak_self = self;
      [search addAction:[UIAction actionWithHandler:^(UIAction *action) {
                [weak_self sk_presentPicker:row_index from:search];
              }]
          forControlEvents:UIControlEventPrimaryActionTriggered];
      const std::string unlink = rd.id_unlink;
      search.clearAction = ^(SKSearchField *field) {
        if (!unlink.empty()) {
          /* Blender's Unlink (`template_ID`'s `unlink`: `font.unlink` gives the built-in font
           * back), run on this row's property as the template's button. */
          [weak_self sk_queueOperator:unlink.c_str() row:row_index component:-1 all:-1];
          return;
        }
        [weak_self sk_pointerPicked:row_index candidate:nil];
      };
      [live.controls addObject:search];
      PointerRNA owner = live.binding.ptr;
      StructRNA *type = RNA_property_pointer_type(&owner, live.binding.prop);
      if (type == nullptr || !RNA_struct_is_ID(type)) {
        return search;
      }
      /* Blender's eyedropper for data-blocks: pick by tapping an object in the 3D view or a row
       * in the Outliner (`UI_OT_eyedropper_id`, through the active-property hook). */
      SKButton *dropper = [SKButton buttonWithTitle:nil
                                               icon:@"EYEDROPPER"
                                              style:SKButtonStyleBareIcon];
      dropper.accessibilityLabel = @"Eyedropper";
      [dropper addAction:[UIAction actionWithHandler:^(UIAction *action) {
                 [weak_self sk_queueOperator:"UI_OT_eyedropper_id"
                                         row:row_index
                                   component:-1
                                         all:-1];
               }]
        forControlEvents:UIControlEventPrimaryActionTriggered];
      [dropper.widthAnchor constraintEqualToConstant:44.0].active = YES;
      UIStackView *picker = [[UIStackView alloc] initWithArrangedSubviews:@[ search, dropper ]];
      picker.axis = UILayoutConstraintAxisHorizontal;
      picker.spacing = 4.0;
      if (!rd.id_new.empty()) {
        /* Blender's New (`template_ID`'s `new`): a new one, or a copy of the one shown. */
        SKButton *make = [SKButton buttonWithTitle:nil icon:@"ADD" style:SKButtonStyleBareIcon];
        make.accessibilityLabel = @"New";
        make.accessibilityIdentifier = [@"op:" stringByAppendingString:ns(rd.id_new)];
        make.tooltip = @"New (a copy of the current one when there is one)";
        [make addAction:[UIAction actionWithHandler:^(UIAction *action) {
                [weak_self sk_idNew:row_index];
              }]
            forControlEvents:UIControlEventPrimaryActionTriggered];
        [make.widthAnchor constraintEqualToConstant:44.0].active = YES;
        [picker addArrangedSubview:make];
      }
      if (!rd.id_open.empty()) {
        /* Blender's Open (`template_ID`'s `open`: `font.open`, `sound.open`): its file
         * selector (the system picker in Touch), and what it opens assigned to this row's
         * property by Blender's own operator, this row standing in for the template's button. */
        const std::string open = rd.id_open;
        SKButton *open_button = [SKButton buttonWithTitle:nil
                                                     icon:@"FILE_FOLDER"
                                                    style:SKButtonStyleBareIcon];
        open_button.accessibilityLabel = @"Open";
        open_button.accessibilityIdentifier = [@"op:" stringByAppendingString:ns(rd.id_open)];
        open_button.tooltip = @"Open a file";
        [open_button addAction:[UIAction actionWithHandler:^(UIAction *action) {
                       [weak_self sk_queueOperator:open.c_str() row:row_index component:-1 all:-1];
                     }]
            forControlEvents:UIControlEventPrimaryActionTriggered];
        [open_button.widthAnchor constraintEqualToConstant:44.0].active = YES;
        [picker addArrangedSubview:open_button];
      }
      return picker;
    }
    default:
      return nil;
  }
}

- (void)sk_configureField:(SKNumberField *)field
                     live:(const LiveRow &)live
                 rowIndex:(size_t)row_index
                component:(int)component
{
  const PropInfo &info = live.info;
  const double f = live.factor;
  field.integer = (info.kind == ValueKind::Int);
  field.hardMin = info.hard_min * f;
  field.hardMax = info.hard_max * f;
  field.softMin = info.soft_min * f;
  field.softMax = info.soft_max * f;
  field.step = info.step;
  field.precision = info.precision;
  /* The pad's unit keys, in Blender's own spelling (its text reading takes them): a finger
   * types "3 cm" as a keyboard does in Blender. */
  if (door::context() != nullptr) {
    NSMutableArray<SKNumberPadUnit *> *units = [NSMutableArray array];
    for (const std::pair<std::string, double> &unit : pad_units(door::context(), info)) {
      [units addObject:[SKNumberPadUnit unitWithSymbol:ns(unit.first) factor:unit.second]];
    }
    [SKNumberPad setUnits:units forField:field];
  }
  /* Blender's own text for the value (units, degrees); typed text parsed as Blender does. */
  const Binding binding = live.binding;
  if (field_trace::is_brush_setting(binding)) {
    field_trace::watch(field,
                       (std::string("tool tab ") + RNA_struct_identifier(binding.ptr.type) + "." +
                        RNA_property_identifier(binding.prop))
                           .c_str());
    field_trace::line("tool tab: a row was built for %s", field_trace::describe(binding));
  }
  const PropInfo info_copy = info;
  field.formatter = ^NSString *(double value) {
    if (door::context() == nullptr) {
      return [NSString stringWithFormat:@"%.*f", int(info_copy.precision), value];
    }
    return ns(format_number(door::context(), binding, info_copy, value / f));
  };
  field.parser = ^BOOL(NSString *text, double *out_value) {
    if (door::context() == nullptr) {
      return [SKNumberField evaluateExpression:text unitSuffix:nil value:out_value];
    }
    double v = 0.0;
    if (!parse_number(door::context(), info_copy, text.UTF8String, &v)) {
      return NO;
    }
    *out_value = v * f;
    return YES;
  };
  __weak SHPanelHost *weak_self = self;
  __weak SKNumberField *weak_field = field;
  [field addAction:[UIAction actionWithHandler:^(UIAction *action) {
           [weak_self sk_numberChanged:row_index component:component field:weak_field];
         }]
      forControlEvents:UIControlEventValueChanged];
  [field addAction:[UIAction actionWithHandler:^(UIAction *action) {
           [weak_self sk_editFinished:row_index component:component];
         }]
      forControlEvents:UIControlEventEditingDidEnd];
  [field addAction:[UIAction actionWithHandler:^(UIAction *action) {
           [weak_self sk_numberChanged:row_index component:component field:weak_field];
         }]
      forControlEvents:SKControlEventEditingCancelled];
}

- (void)sk_bindSwitch:(SKSwitch *)sw rowIndex:(size_t)row_index componentIndex:(int)component
{
  __weak SHPanelHost *weak_self = self;
  __weak SKSwitch *weak_sw = sw;
  [sw addAction:[UIAction actionWithHandler:^(UIAction *action) {
        [weak_self sk_boolChanged:row_index component:component value:weak_sw.value];
      }]
      forControlEvents:UIControlEventValueChanged];
}

- (void)sk_bindToggle:(SKToggleButton *)t rowIndex:(size_t)row_index componentIndex:(int)component
{
  __weak SHPanelHost *weak_self = self;
  __weak SKToggleButton *weak_t = t;
  [t addAction:[UIAction actionWithHandler:^(UIAction *action) {
       [weak_self sk_boolChanged:row_index component:component value:weak_t.value];
     }]
      forControlEvents:UIControlEventValueChanged];
}

/** A modifier card dragged to another card's place: the modifier moves to that modifier's index
 * (`object.modifier_move_to_index`, as Blender's drag of a panel does). */
- (void)sk_reorderSection:(NSUInteger)from to:(NSUInteger)to
{
  if (from >= _section_modifier_index.size() || to >= _section_modifier_index.size()) {
    return;
  }
  const int target_index = _section_modifier_index[to];
  if (_section_modifier_index[from] < 0 || target_index < 0) {
    return;
  }
  const OpTarget &moved = _section_modifiers[from];
  if (moved.ctx == "compositor_effect") {
    [self sk_runOperator:"SCENE_OT_move_compositor_effect_to_index"
                   props:{{"name", "'" + moved.path + "'"}, {"index", std::to_string(target_index)}}
                  target:OpTarget()];
    return;
  }
  if (moved.ctx == "strip_modifier") {
    [self sk_runOperator:"SEQUENCER_OT_strip_modifier_move_to_index"
                   props:{{"modifier", "'" + moved.path + "'"},
                          {"index", std::to_string(target_index)}}
                  target:OpTarget()];
    return;
  }
  [self sk_runOperator:moved.ctx == "constraint" ? "CONSTRAINT_OT_move_to_index" :
                                                  "OBJECT_OT_modifier_move_to_index"
                 props:{{"index", std::to_string(target_index)}}
                target:moved];
}

/** The leading part of a modifier's or a constraint's card header: the fold (Blender's own
 * `show_expanded`), the type icon (red while Blender draws it red: a constraint it can't
 * evaluate) and the name, editable. */
- (void)sk_itemHeader:(SKSection *)section
                 data:(const PointerRNA &)data
              context:(bContext *)C
                roots:(const Roots &)roots
                 icon:(NSString *)icon_id
                 kind:(const char *)kind
                alert:(BOOL)alert
{
  __weak SHPanelHost *weak_self = self;
  PointerRNA ptr = data;
  PropertyRNA *expanded_prop = RNA_struct_find_property(&ptr, "show_expanded");
  if (expanded_prop) {
    section.expanded = RNA_property_boolean_get(&ptr, expanded_prop);
    /* (Kept by the card for as long as it shows: by name, found again at each toggle.) */
    const HeldBinding held = hold(Binding{data, expanded_prop, -1});
    section.onToggle = ^(SKSection *, BOOL expanded_now) {
      host_run(weak_self, nullptr, [held, expanded_now](bContext *C2) {
        if (const std::optional<Binding> b = binding_now(C2, held)) {
          set_bool(C2, *b, -1, expanded_now);
        }
      });
    };
  }
  SKButton *icon = [SKButton buttonWithTitle:nil icon:icon_id style:SKButtonStyleBareIcon];
  icon.userInteractionEnabled = NO;
  icon.isAccessibilityElement = NO;
  if (alert) {
    icon.tintColor = UIColor.systemRedColor;
  }
  const std::string item_name = RNA_string_get(&ptr, "name");
  LiveRow name_row;
  name_row.key = std::string(kind) + "/" + item_name + "/name";
  name_row.binding = resolve_property(roots, data, "name", -1);
  SKTextField *name = [[SKTextField alloc] init];
  name.accessibilityLabel = STREQ(kind, "constraint")        ? @"Constraint Name" :
                            STREQ(kind, "compositor_effect") ? @"Effect Name" :
                                                               @"Modifier Name";
  if (name_row.binding.valid()) {
    name_row.info = prop_info(C, name_row.binding);
    const size_t name_index = _rows.size();
    name.text = ns(item_name);
    __weak SKTextField *weak_name = name;
    [name addAction:[UIAction actionWithHandler:^(UIAction *) {
            [weak_self sk_textCommitted:name_index text:weak_name.text ?: @""];
          }]
        forControlEvents:UIControlEventEditingDidEnd];
    name_row.controls = [NSMutableArray arrayWithObject:name];
    _rows.push_back(std::move(name_row));
  }
  [name setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                         forAxis:UILayoutConstraintAxisHorizontal];
  [icon setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
  UIStackView *leading = [[UIStackView alloc] initWithArrangedSubviews:@[ icon, name ]];
  leading.axis = UILayoutConstraintAxisHorizontal;
  leading.spacing = 4.0;
  leading.alignment = UIStackViewAlignmentCenter;
  section.headerLeadingView = leading;
  section.title = @"";
}

/** Blender's constraint panel header (`interface_template_constraint.cc`,
 * `draw_constraint_header`), native: the fold, the type icon (red when the constraint can't be
 * evaluated), the name, the Enabled eye, the extra menu (Apply, Duplicate, Copy to Selected, Move
 * to First, Move to Last), and the reorder grip (Delete is the
 * extra menu's last item, red: plan decision 29); every target 44 pt. */
- (void)sk_constraintHeader:(SKSection *)section
                       data:(const PointerRNA &)data
                    context:(bContext *)C
                      roots:(const Roots &)roots
{
  bConstraint *con = static_cast<bConstraint *>(data.data);
  Object *ob = (data.owner_id && GS(data.owner_id->name) == ID_OB) ?
                   reinterpret_cast<Object *>(data.owner_id) :
                   nullptr;
  if (con == nullptr || ob == nullptr) {
    return;
  }
  const OpTarget target = op_target(data, "constraint");
  __weak SHPanelHost *weak_self = self;
  const std::string type_icon = icon_name(RNA_struct_ui_icon(data.type));
  [self sk_itemHeader:section
                 data:data
              context:C
                roots:roots
                 icon:type_icon.empty() ? @"CONSTRAINT" : ns(type_icon)
                 kind:"constraint"
                alert:(con->flag & CONSTRAINT_DISABLE) != 0];

  NSMutableArray<UIView *> *accessories = [NSMutableArray array];
  /* Enabled (Blender's eye). */
  {
    LiveRow live;
    live.key = "constraint/" + std::string(con->name) + "/enabled";
    live.binding = resolve_property(roots, data, "enabled", -1);
    if (live.binding.valid()) {
      live.info = prop_info(C, live.binding);
      SKToggleButton *t = [SKToggleButton buttonWithTitle:nil
                                                     icon:@"HIDE_ON"
                                                    style:SKButtonStyleBareIcon];
      t.onIcon = @"HIDE_OFF";
      t.accessibilityLabel = @"Enabled";
      const size_t index = _rows.size();
      live.controls = [NSMutableArray arrayWithObject:t];
      _rows.push_back(std::move(live));
      [self sk_bindToggle:t rowIndex:index componentIndex:-1];
      [t.widthAnchor constraintEqualToConstant:44.0].active = YES;
      [t.heightAnchor constraintEqualToConstant:44.0].active = YES;
      [accessories addObject:t];
    }
  }

  /* The extra menu. */
  NSMutableArray<SKEnumItem *> *items = [NSMutableArray array];
  [items addObject:[SKEnumItem itemWithIdentifier:@"apply" name:@"Apply" icon:@"CHECKMARK"]];
  [items addObject:[SKEnumItem itemWithIdentifier:@"duplicate" name:@"Duplicate" icon:@"DUPLICATE"]];
  [items addObject:[SKEnumItem itemWithIdentifier:@"copy_selected" name:@"Copy to Selected" icon:nil]];
  if (con->prev) {
    [items addObject:[SKEnumItem itemWithIdentifier:@"first" name:@"Move to First" icon:@"TRIA_UP"]];
  }
  if (con->next) {
    [items addObject:[SKEnumItem itemWithIdentifier:@"last" name:@"Move to Last" icon:@"TRIA_DOWN"]];
  }
  int last_index = 0;
  for (const bConstraint *c = con; c->next; c = c->next) {
    last_index++;
  }
  for (const bConstraint *c = con->prev; c; c = c->prev) {
    last_index++;
  }
  /* Delete, last and red (plan decision 29: the name has the header's room; the X stood 6 pt
   * from the grip a finger drags). */
  [items addObject:[SKEnumItem separatorWithName:nil]];
  {
    SKEnumItem *remove_item = [SKEnumItem itemWithIdentifier:@"delete" name:@"Delete" icon:@"TRASH"];
    remove_item.destructive = YES;
    [items addObject:remove_item];
  }
  SKPullDownButton *menu = [SKPullDownButton menuButtonWithItems:items];
  menu.style = SKPullDownStylePlain;
  menu.iconOnly = YES;
  menu.hidesChevron = YES; /* (One glyph.) */
  menu.icon = @"THREE_DOTS";
  [menu.widthAnchor constraintEqualToConstant:44.0].active = YES;
  [menu.heightAnchor constraintEqualToConstant:44.0].active = YES;
  menu.menuTitle = ns(con->name);
  menu.accessibilityLabel = @"Constraint Options";
  __weak SKPullDownButton *weak_menu = menu;
  [menu addAction:[UIAction actionWithHandler:^(UIAction *) {
          const std::string pick = weak_menu.selectedIdentifier.UTF8String ?: "";
          weak_menu.selectedIndex = -1;
          [weak_self sk_constraintPick:pick target:target last:last_index];
        }]
      forControlEvents:UIControlEventValueChanged];
  [accessories addObject:menu];
  section.headerAccessoryViews = accessories;
  section.showsReorderGrip = YES;
}

/** Blender's strip modifier panel header (`sequencer/intern/modifiers/modifier.cc`,
 * `modifier_panel_header`), native: the fold, the type icon and the name (#sk_itemHeader), the
 * preview toggle (not for a sound modifier) and the enable toggle, the extra menu (Duplicate,
 * Copy to Selected, Move to First, Move to Last), and the reorder grip (Delete is the
 * extra menu's last item, red: plan decision 29). Blender's
 * own `sequencer.strip_modifier_*` operators, which take the modifier by name. */
- (void)sk_stripModifierHeader:(SKSection *)section
                          data:(const PointerRNA &)data
                       context:(bContext *)C
                         roots:(const Roots &)roots
{
  const StripModifierData *smd = static_cast<const StripModifierData *>(data.data);
  if (smd == nullptr) {
    return;
  }
  const std::string name = smd->name;
  const std::string quoted = "'" + name + "'";
  __weak SHPanelHost *weak_self = self;
  const std::string type_icon = icon_name(RNA_struct_ui_icon(data.type));
  [self sk_itemHeader:section
                 data:data
              context:C
                roots:roots
                 icon:type_icon.empty() ? @"MODIFIER" : ns(type_icon)
                 kind:"strip_modifier"
                alert:false];

  NSMutableArray<UIView *> *accessories = [NSMutableArray array];
  /* The preview toggle (not a sound modifier's) and the enable toggle, as Blender's header. */
  const std::pair<const char *, std::pair<NSString *, NSString *>> toggles[] = {
      {"show_preview", {@"RESTRICT_VIEW_ON", @"RESTRICT_VIEW_OFF"}},
      {"enable", {@"CHECKBOX_DEHLT", @"CHECKBOX_HLT"}},
  };
  for (const auto &toggle : toggles) {
    if (STREQ(toggle.first, "show_preview") && smd->is_type_sound()) {
      continue;
    }
    LiveRow live;
    live.key = "strip_modifier/" + name + "/" + toggle.first;
    live.binding = resolve_property(roots, data, toggle.first, -1);
    if (!live.binding.valid()) {
      continue;
    }
    live.info = prop_info(C, live.binding);
    SKToggleButton *t = [SKToggleButton buttonWithTitle:nil
                                                   icon:toggle.second.first
                                                  style:SKButtonStyleBareIcon];
    t.onIcon = toggle.second.second;
    t.accessibilityLabel = ns(live.info.name);
    const size_t index = _rows.size();
    live.controls = [NSMutableArray arrayWithObject:t];
    _rows.push_back(std::move(live));
    [self sk_bindToggle:t rowIndex:index componentIndex:-1];
    [t.widthAnchor constraintEqualToConstant:44.0].active = YES;
    [t.heightAnchor constraintEqualToConstant:44.0].active = YES;
    [accessories addObject:t];
  }

  /* The extra menu. */
  int last_index = 0;
  for (const StripModifierData *m = smd; m->next; m = m->next) {
    last_index++;
  }
  for (const StripModifierData *m = smd->prev; m; m = m->prev) {
    last_index++;
  }
  NSMutableArray<SKEnumItem *> *items = [NSMutableArray array];
  [items addObject:[SKEnumItem itemWithIdentifier:@"duplicate" name:@"Duplicate" icon:@"DUPLICATE"]];
  [items addObject:[SKEnumItem itemWithIdentifier:@"copy_selected" name:@"Copy to Selected" icon:nil]];
  if (smd->prev) {
    [items addObject:[SKEnumItem itemWithIdentifier:@"first" name:@"Move to First" icon:@"TRIA_UP"]];
  }
  if (smd->next) {
    [items addObject:[SKEnumItem itemWithIdentifier:@"last" name:@"Move to Last" icon:@"TRIA_DOWN"]];
  }
  /* Delete, last and red (plan decision 29: the name has the header's room; the X stood 6 pt
   * from the grip a finger drags). */
  [items addObject:[SKEnumItem separatorWithName:nil]];
  {
    SKEnumItem *remove_item = [SKEnumItem itemWithIdentifier:@"delete" name:@"Delete" icon:@"TRASH"];
    remove_item.destructive = YES;
    [items addObject:remove_item];
  }
  SKPullDownButton *menu = [SKPullDownButton menuButtonWithItems:items];
  menu.style = SKPullDownStylePlain;
  menu.iconOnly = YES;
  menu.hidesChevron = YES; /* (One glyph.) */
  menu.icon = @"THREE_DOTS";
  [menu.widthAnchor constraintEqualToConstant:44.0].active = YES;
  [menu.heightAnchor constraintEqualToConstant:44.0].active = YES;
  menu.menuTitle = ns(name);
  menu.accessibilityLabel = @"Modifier Options";
  __weak SKPullDownButton *weak_menu = menu;
  [menu addAction:[UIAction actionWithHandler:^(UIAction *) {
          const std::string pick = weak_menu.selectedIdentifier.UTF8String ?: "";
          weak_menu.selectedIndex = -1;
          SHPanelHost *host = weak_self;
          if (pick == "delete") {
            [host sk_runOperator:"SEQUENCER_OT_strip_modifier_remove"
                           props:{{"name", quoted}}
                          target:OpTarget()];
          }
          else if (pick == "duplicate") {
            [host sk_runOperator:"SEQUENCER_OT_strip_modifier_duplicate"
                           props:{{"modifier", quoted}}
                          target:OpTarget()];
          }
          else if (pick == "copy_selected") {
            [host sk_runOperator:"SEQUENCER_OT_strip_modifier_copy"
                           props:{{"type", "'APPEND'"}, {"modifier", quoted}}
                          target:OpTarget()];
          }
          else if (pick == "first" || pick == "last") {
            [host sk_runOperator:"SEQUENCER_OT_strip_modifier_move_to_index"
                           props:{{"modifier", quoted},
                                  {"index", pick == "first" ? "0" : std::to_string(last_index)}}
                          target:OpTarget()];
          }
        }]
      forControlEvents:UIControlEventValueChanged];
  [accessories addObject:menu];
  section.headerAccessoryViews = accessories;
  section.showsReorderGrip = YES;
}

/** Blender's scene effect panel header (`interface_template_scene_compositor_effects.cc`,
 * `draw_effect_panel_header`), native: the fold, the compositing icon (red without a node group;
 * a tap makes the effect the active one, as Blender's icon does), the name, the Preview and Render
 * toggles, the extra menu (Duplicate, Move to First, Move to Last, Show Node Group Selector), the
 * delete X, and the reorder grip; every target 44 pt. */
- (void)sk_compositorEffectHeader:(SKSection *)section
                             data:(const PointerRNA &)data
                          context:(bContext *)C
                            roots:(const Roots &)roots
{
  const SceneCompositorEffect *effect = static_cast<const SceneCompositorEffect *>(data.data);
  if (effect == nullptr) {
    return;
  }
  const std::string name = effect->name;
  const std::string quoted = "'" + name + "'";
  __weak SHPanelHost *weak_self = self;
  [self sk_itemHeader:section
                 data:data
              context:C
                roots:roots
                 icon:@"NODE_COMPOSITING"
                 kind:"compositor_effect"
                alert:effect->node_group == nullptr || ID_MISSING(effect->node_group)];
  if ([section.headerLeadingView isKindOfClass:UIStackView.class]) {
    UIView *first = ((UIStackView *)section.headerLeadingView).arrangedSubviews.firstObject;
    if ([first isKindOfClass:SKButton.class]) {
      SKButton *icon = (SKButton *)first;
      icon.userInteractionEnabled = YES;
      icon.isAccessibilityElement = YES;
      icon.accessibilityLabel = @"Set Active Scene Effect";
      [icon addAction:[UIAction actionWithHandler:^(UIAction *) {
              [weak_self sk_runOperator:"SCENE_OT_set_active_compositor_effect"
                                  props:{{"name", quoted}}
                                 target:OpTarget()];
            }]
          forControlEvents:UIControlEventPrimaryActionTriggered];
    }
  }

  NSMutableArray<UIView *> *accessories = [NSMutableArray array];
  /* Preview and Render, as Blender's header (their RNA icons). */
  const std::pair<const char *, std::pair<NSString *, NSString *>> toggles[] = {
      {"enable_for_preview", {@"RESTRICT_VIEW_ON", @"RESTRICT_VIEW_OFF"}},
      {"enable_for_render", {@"RESTRICT_RENDER_ON", @"RESTRICT_RENDER_OFF"}},
  };
  for (const auto &toggle : toggles) {
    LiveRow live;
    live.key = "compositor_effect/" + name + "/" + toggle.first;
    live.binding = resolve_property(roots, data, toggle.first, -1);
    if (!live.binding.valid()) {
      continue;
    }
    live.info = prop_info(C, live.binding);
    SKToggleButton *t = [SKToggleButton buttonWithTitle:nil
                                                   icon:toggle.second.first
                                                  style:SKButtonStyleBareIcon];
    t.onIcon = toggle.second.second;
    t.accessibilityLabel = ns(live.info.name);
    const size_t index = _rows.size();
    live.controls = [NSMutableArray arrayWithObject:t];
    _rows.push_back(std::move(live));
    [self sk_bindToggle:t rowIndex:index componentIndex:-1];
    [t.widthAnchor constraintEqualToConstant:44.0].active = YES;
    [t.heightAnchor constraintEqualToConstant:44.0].active = YES;
    [accessories addObject:t];
  }

  /* The extra menu. */
  int last_index = 0;
  for (const SceneCompositorEffect *e = effect; e->next; e = e->next) {
    last_index++;
  }
  for (const SceneCompositorEffect *e = effect->previous; e; e = e->previous) {
    last_index++;
  }
  const bool selector = flag_is_set(effect->flags,
                                    SceneCompositorEffectFlags::ShowNodeGroupSelector);
  NSMutableArray<SKEnumItem *> *items = [NSMutableArray array];
  [items addObject:[SKEnumItem itemWithIdentifier:@"duplicate" name:@"Duplicate" icon:@"DUPLICATE"]];
  if (effect->previous) {
    [items addObject:[SKEnumItem itemWithIdentifier:@"first" name:@"Move to First" icon:@"TRIA_UP"]];
  }
  if (effect->next) {
    [items addObject:[SKEnumItem itemWithIdentifier:@"last" name:@"Move to Last" icon:@"TRIA_DOWN"]];
  }
  [items addObject:[SKEnumItem itemWithIdentifier:@"selector"
                                             name:@"Show Node Group Selector"
                                             icon:selector ? @"CHECKBOX_HLT" : @"CHECKBOX_DEHLT"]];
  /* Delete, last and red (plan decision 29: the name has the header's room; the X stood 6 pt
   * from the grip a finger drags). */
  [items addObject:[SKEnumItem separatorWithName:nil]];
  {
    SKEnumItem *remove_item = [SKEnumItem itemWithIdentifier:@"delete" name:@"Remove" icon:@"TRASH"];
    remove_item.destructive = YES;
    [items addObject:remove_item];
  }
  SKPullDownButton *menu = [SKPullDownButton menuButtonWithItems:items];
  menu.style = SKPullDownStylePlain;
  menu.iconOnly = YES;
  menu.hidesChevron = YES; /* (One glyph.) */
  menu.icon = @"THREE_DOTS";
  [menu.widthAnchor constraintEqualToConstant:44.0].active = YES;
  [menu.heightAnchor constraintEqualToConstant:44.0].active = YES;
  menu.menuTitle = ns(name);
  menu.accessibilityLabel = @"Scene Effect Options";
  Binding selector_binding = resolve_property(roots, data, "show_node_group_selector", -1);
  binding_keyed(selector_binding); /* (Kept by the menu's handler: F2.) */
  __weak SKPullDownButton *weak_menu = menu;
  [menu addAction:[UIAction actionWithHandler:^(UIAction *) {
          const std::string pick = weak_menu.selectedIdentifier.UTF8String ?: "";
          weak_menu.selectedIndex = -1;
          SHPanelHost *host = weak_self;
          if (pick == "delete") {
            [host sk_runOperator:"SCENE_OT_remove_compositor_effect"
                           props:{{"name", quoted}}
                          target:OpTarget()];
          }
          else if (pick == "duplicate") {
            [host sk_runOperator:"SCENE_OT_duplicate_compositor_effect"
                           props:{{"name", quoted}}
                          target:OpTarget()];
          }
          else if (pick == "first" || pick == "last") {
            [host sk_runOperator:"SCENE_OT_move_compositor_effect_to_index"
                           props:{{"name", quoted},
                                  {"index", pick == "first" ? "0" : std::to_string(last_index)}}
                          target:OpTarget()];
          }
          else if (pick == "selector" && selector_binding.valid()) {
            const Binding b = selector_binding;
            host_run(host, nullptr, [h = hold(b), selector](bContext *C2) {
    const std::optional<Binding> found = binding_now(C2, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
              set_bool(C2, b, -1, !selector);
            });
          }
        }]
      forControlEvents:UIControlEventValueChanged];
  [accessories addObject:menu];
  section.headerAccessoryViews = accessories;
  section.showsReorderGrip = YES;
}

/** A pick in a constraint's extra menu: Blender's operators with the arguments its menu gives. */
- (void)sk_constraintPick:(const std::string &)pick target:(const OpTarget &)target last:(int)last
{
  if (pick == "delete") {
    [self sk_runOperator:"CONSTRAINT_OT_delete" props:{} target:target];
  }
  else if (pick == "apply") {
    [self sk_runOperator:"CONSTRAINT_OT_apply" props:{} target:target];
  }
  else if (pick == "duplicate") {
    [self sk_runOperator:"CONSTRAINT_OT_copy" props:{} target:target];
  }
  else if (pick == "copy_selected") {
    [self sk_runOperator:"CONSTRAINT_OT_copy_to_selected" props:{} target:target];
  }
  else if (pick == "first") {
    [self sk_runOperator:"CONSTRAINT_OT_move_to_index" props:{{"index", "0"}} target:target];
  }
  else if (pick == "last") {
    [self sk_runOperator:"CONSTRAINT_OT_move_to_index"
                   props:{{"index", std::to_string(last)}}
                  target:target];
  }
}

/** Blender's modifier panel header (`MOD_ui_common.cc`, `modifier_panel_header`), native: the
 * fold (the section's own), the type icon, the name (editable), the On Cage, Edit Mode, Viewport
 * and Render toggles Blender shows for the type, the extra menu (Apply, Apply as / Save as Shape
 * Key where Blender offers them, Duplicate, Copy to Selected, Move to First, Move to Last), the
 * delete X, and the reorder grip. Icon toggle buttons and a pull-down button (HIG); every target
 * 44 pt (the kit's minimum hit region). */
- (void)sk_modifierHeader:(SKSection *)section
                     data:(const PointerRNA &)data
                  context:(bContext *)C
                    roots:(const Roots &)roots
{
  ModifierData *md = static_cast<ModifierData *>(data.data);
  const ModifierTypeInfo *mti = BKE_modifier_get_info(ModifierType(md->type));
  Object *ob = (data.owner_id && GS(data.owner_id->name) == ID_OB) ?
                   reinterpret_cast<Object *>(data.owner_id) :
                   nullptr;
  if (mti == nullptr || ob == nullptr) {
    return;
  }
  Scene *scene = CTX_data_scene(C);
  const OpTarget target = op_target(data, "modifier");
  __weak SHPanelHost *weak_self = self;

  /* The fold, the type icon and the name. */
  std::string type_icon;
  {
    PointerRNA ptr = data;
    PropertyRNA *type_prop = RNA_struct_find_property(&ptr, "type");
    const EnumPropertyItem *items = nullptr;
    bool free_items = false;
    if (type_prop) {
      RNA_property_enum_items(C, &ptr, type_prop, &items, nullptr, &free_items);
      const int value = RNA_property_enum_get(&ptr, type_prop);
      for (const EnumPropertyItem *it = items; it && it->identifier; it++) {
        if (it->value == value && it->icon) {
          type_icon = icon_name(it->icon);
          break;
        }
      }
      if (free_items) {
        MEM_delete(const_cast<EnumPropertyItem *>(items));
      }
    }
  }
  [self sk_itemHeader:section
                 data:data
              context:C
                roots:roots
                 icon:type_icon.empty() ? @"MODIFIER" : ns(type_icon)
                 kind:"modifier"
                alert:NO];

  /* The show toggles Blender's header has for this modifier: here the card's first row ("Show"):
   * at the dock's 340 pt, four 44 pt toggles, the menu, delete and the grip in the header would
   * leave the name a few points (Blender's narrow header cuts it to "Su..."), and smaller targets
   * would overlap (HIG, Buttons: 44 x 44 pt). */
  NSMutableArray<UIView *> *accessories = [NSMutableArray array];
  NSMutableArray<UIView *> *show_toggles = [NSMutableArray array];
  auto toggle = [&](const char *prop, NSString *icon_name, NSString *name_text) {
    LiveRow live;
    live.key = "modifier/" + std::string(md->name) + "/" + prop;
    live.binding = resolve_property(roots, data, prop, -1);
    if (!live.binding.valid()) {
      return;
    }
    live.info = prop_info(C, live.binding);
    SKToggleButton *t = [SKToggleButton buttonWithTitle:nil
                                                   icon:icon_name
                                                  style:SKButtonStyleBareIcon];
    t.onIcon = icon_name;
    t.tintsWhenOn = YES;
    t.accessibilityLabel = name_text;
    const size_t index = _rows.size();
    live.controls = [NSMutableArray arrayWithObject:t];
    _rows.push_back(std::move(live));
    [self sk_bindToggle:t rowIndex:index componentIndex:-1];
    [t.widthAnchor constraintEqualToConstant:44.0].active = YES;
    [t.heightAnchor constraintEqualToConstant:44.0].active = YES;
    [show_toggles addObject:t];
  };
  if (ob->type == OB_MESH && scene) {
    int last_cage_index;
    BKE_modifiers_get_cage_index(scene, ob, &last_cage_index, false);
    int index = 0;
    for (const ModifierData *m = md->prev; m; m = m->prev) {
      index++;
    }
    if (BKE_modifier_supports_cage(scene, md) && index <= last_cage_index) {
      toggle("show_on_cage", @"MESH_DATA", @"On Cage");
    }
  }
  if (!ELEM(md->type, eModifierType_Collision, eModifierType_Surface)) {
    if (ob->type != OB_EMPTY && (mti->flags & eModifierTypeFlag_SupportsEditmode) != 0) {
      toggle("show_in_editmode", @"EDITMODE_HLT", @"Edit Mode");
    }
    toggle("show_viewport", @"RESTRICT_VIEW_OFF", @"Realtime");
    toggle("show_render", @"RESTRICT_RENDER_OFF", @"Render");
  }

  /* The extra menu. */
  NSMutableArray<SKEnumItem *> *items = [NSMutableArray array];
  [items addObject:[SKEnumItem itemWithIdentifier:@"apply" name:@"Apply" icon:@"CHECKMARK"]];
  if (BKE_modifier_is_same_topology(md) && !BKE_modifier_is_non_geometrical(md)) {
    [items addObject:[SKEnumItem itemWithIdentifier:@"apply_shape"
                                               name:@"Apply as Shape Key"
                                               icon:@"SHAPEKEY_DATA"]];
    [items addObject:[SKEnumItem itemWithIdentifier:@"save_shape"
                                               name:@"Save as Shape Key"
                                               icon:nil]];
  }
  if (!ELEM(md->type,
            eModifierType_Fluidsim,
            eModifierType_Softbody,
            eModifierType_ParticleSystem,
            eModifierType_Cloth,
            eModifierType_Fluid))
  {
    [items addObject:[SKEnumItem itemWithIdentifier:@"duplicate" name:@"Duplicate" icon:@"DUPLICATE"]];
  }
  [items addObject:[SKEnumItem itemWithIdentifier:@"copy_selected" name:@"Copy to Selected" icon:nil]];
  if (md->prev) {
    [items addObject:[SKEnumItem itemWithIdentifier:@"first" name:@"Move to First" icon:@"TRIA_UP"]];
  }
  if (md->next) {
    [items addObject:[SKEnumItem itemWithIdentifier:@"last" name:@"Move to Last" icon:@"TRIA_DOWN"]];
  }
  const int last_index = int(ob->modifiers.count()) - 1;
  /* Delete, last and red (plan decision 29: the name has the header's room; the X stood 6 pt
   * from the grip a finger drags). */
  [items addObject:[SKEnumItem separatorWithName:nil]];
  {
    SKEnumItem *remove_item = [SKEnumItem itemWithIdentifier:@"delete" name:@"Delete" icon:@"TRASH"];
    remove_item.destructive = YES;
    [items addObject:remove_item];
  }
  SKPullDownButton *menu = [SKPullDownButton menuButtonWithItems:items];
  menu.style = SKPullDownStylePlain;
  menu.iconOnly = YES;
  menu.hidesChevron = YES; /* (One glyph.) */
  menu.icon = @"THREE_DOTS";
  [menu.widthAnchor constraintEqualToConstant:44.0].active = YES;
  [menu.heightAnchor constraintEqualToConstant:44.0].active = YES;
  menu.menuTitle = ns(md->name);
  menu.accessibilityLabel = @"Modifier Options";
  __weak SKPullDownButton *weak_menu = menu;
  [menu addAction:[UIAction actionWithHandler:^(UIAction *) {
          const std::string pick = weak_menu.selectedIdentifier.UTF8String ?: "";
          weak_menu.selectedIndex = -1;
          [weak_self sk_modifierPick:pick target:target last:last_index];
        }]
      forControlEvents:UIControlEventValueChanged];
  [accessories addObject:menu];
  section.headerAccessoryViews = accessories;
  section.showsReorderGrip = YES;
  if (show_toggles.count) {
    UIStackView *show = [[UIStackView alloc] initWithArrangedSubviews:show_toggles];
    show.axis = UILayoutConstraintAxisHorizontal;
    /* Four toggles (a mesh modifier that supports On Cage) are 176 pt of targets: side by side
     * with no gap, in a row that keeps no keyframe column, they fit the dock's value column
     * (180 pt of its 300). With a gap and the column kept they were 188 pt in 150: Render lay
     * over Realtime, which no touch reached. */
    show.spacing = show_toggles.count > 3 ? 0.0 : 4.0;
    show.alignment = UIStackViewAlignmentCenter;
    UIView *spacer = [[UIView alloc] init];
    [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow
                              forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:@[ show, spacer ]];
    line.axis = UILayoutConstraintAxisHorizontal;
    SKPropertyRow *show_row = [[SKPropertyRow alloc] initWithLabel:@"Show"
                                                           control:line
                                                         decorator:nil];
    show_row.reservesDecoratorSpace = NO;
    [section addRow:show_row];
  }
}

/** A pick in a modifier's extra menu: Blender's operators with the arguments its menu gives. */
- (void)sk_modifierPick:(const std::string &)pick target:(const OpTarget &)target last:(int)last
{
  if (pick == "delete") {
    [self sk_runOperator:"OBJECT_OT_modifier_remove" props:{} target:target];
  }
  else if (pick == "apply") {
    [self sk_runOperator:"OBJECT_OT_modifier_apply" props:{} target:target];
  }
  else if (pick == "apply_shape") {
    [self sk_runOperator:"OBJECT_OT_modifier_apply_as_shapekey"
                   props:{{"keep_modifier", "False"}}
                  target:target];
  }
  else if (pick == "save_shape") {
    [self sk_runOperator:"OBJECT_OT_modifier_apply_as_shapekey"
                   props:{{"keep_modifier", "True"}}
                  target:target];
  }
  else if (pick == "duplicate") {
    [self sk_runOperator:"OBJECT_OT_modifier_copy" props:{} target:target];
  }
  else if (pick == "copy_selected") {
    [self sk_runOperator:"OBJECT_OT_modifier_copy_to_selected" props:{} target:target];
  }
  else if (pick == "first") {
    [self sk_runOperator:"OBJECT_OT_modifier_move_to_index" props:{{"index", "0"}} target:target];
  }
  else if (pick == "last") {
    [self sk_runOperator:"OBJECT_OT_modifier_move_to_index"
                   props:{{"index", std::to_string(last)}}
                  target:target];
  }
}

/** Runs an operator the way Blender's own button in this editor would: queued, with the window,
 * the Properties editor's area and region, and an `each` section's item in the context (found
 * again by its ID's session id and RNA path, as the item may be gone by then). */
- (void)sk_runOperator:(const std::string &)idname
                 props:(const std::vector<std::pair<std::string, std::string>> &)props
                target:(const OpTarget &)target
{
  __weak SHPanelHost *weak_host = self;
  /* In the Properties editor this button stands in, as Blender's own button there runs its
   * operator (the door sets the host's region): an operator that opens a menu or a popup (Add
   * Modifier's `wm.call_menu`) needs the window, and others poll on the editor. */
  door::run([self sk_where], [idname, props, target, weak_host](bContext *C) {
    wmOperatorType *op_type = WM_operatortype_find(idname.c_str(), true);
    SHPanelHost *host = weak_host;
    if (op_type == nullptr || host == nil) {
      return;
    }
    /* A set about the main editor (the Image Editor's sidebar in the dock's Tool tab): its
     * operators run there, as from that editor's own sidebar. In the region the row's operator
     * context names (the Sequencer's Preview for its Set Overlay Region); else, or without
     * one, the editor's main region. */
    std::optional<door::Scope> in_main;
    if (panel_set_get(host.panelSetName.UTF8String)->main_context && !sk_host_is_its_editor(C)) {
      if (target.region_type >= 0) {
        in_main.emplace(
            C, door::Where::editor(SPACE_EMPTY, door::Role::Main, short(target.region_type)));
      }
      if (!in_main || !in_main->ok()) {
        in_main.emplace(C, door::Where::main_view());
      }
    }
    /* (A button that starts a tool running on from the cursor: its start is prepared.) */
    if (op_type->modal != nullptr) {
      door::tool_start(C);
    }
    Vector<std::unique_ptr<bContextStore>> stores;
    const bContextStore *prev_store = CTX_store_get(C);
    if (!target.ctx.empty() && target.code != 0) {
      ID *item_id = BKE_libblock_find_session_uid(CTX_data_main(C), target.code, target.uid);
      if (item_id == nullptr) {
        return;
      }
      PointerRNA item = RNA_id_pointer_create(item_id);
      if (!target.path.empty()) {
        PointerRNA r_ptr;
        PropertyRNA *r_prop = nullptr;
        if (!RNA_path_resolve(&item, target.path.c_str(), &r_ptr, &r_prop)) {
          return;
        }
        item = r_ptr;
      }
      CTX_store_set(C, CTX_store_add(stores, target.ctx, &item));
    }
    const wmOperatorStatus status = door::operator_call(C, op_type, true, props);
    trace("panel operator %s: status 0x%x", idname.c_str(), unsigned(status));
    CTX_store_set(C, prev_store);
  });
  /* A menu shown as a popover of its rows (C2): an operator picked in it closes it, as picking
   * one closes Blender's menu (after the operator, which runs in this host's context). */
  if (popups_is_menu_popover(self.panelSetName.UTF8String)) {
    const std::string set = self.panelSetName.UTF8String;
    enqueue(nullptr, [set](bContext * /*C*/) { popups_menu_popover_close(set.c_str()); });
  }
}

- (UIView *)sk_buildOperatorRow:(const RowDesc &)rd
                           data:(const PointerRNA &)data
                    contextName:(const std::string &)context_name
{
  wmOperatorType *ot = WM_operatortype_find(rd.op.c_str(), true);
  if (ot == nullptr) {
    return nil;
  }
  /* Blender's `text=""` ("-" here): the icon alone, the operator's name for VoiceOver (with no
   * icon, the name shows). */
  NSString *op_name = ns(WM_operatortype_name(ot, nullptr));
  const bool icon_only = rd.text == "-" && !rd.icon.empty();
  NSString *title = (rd.text.empty() || rd.text == "-") ? (icon_only ? nil : op_name) : ns(rd.text);
  if (!rd.op_enum_menu.empty()) {
    return [self sk_buildOperatorMenu:rd type:ot title:title ?: op_name data:data contextName:context_name];
  }
  SKButton *button = [SKButton buttonWithTitle:title
                                          icon:rd.icon.empty() ? nil : ns(rd.icon)
                                         style:SKButtonStyleField];
  if (icon_only) {
    button.accessibilityLabel = op_name;
  }
  button.tooltip = ot->description ? ns(ot->description) : nil;
  /* (An icon-only menu: what Blender's tooltip says of the menu, for VoiceOver and the pointer.)
   * -=S=- 12-09 */
  if (icon_only && rd.op == "wm.call_menu") {
    for (const auto &prop : rd.op_props) {
      std::string name = prop.second;
      if (name.size() > 2 && (name.front() == '\'' || name.front() == '"')) {
        name = name.substr(1, name.size() - 2);
      }
      MenuType *mt = prop.first == "name" ? WM_menutype_find(name, true) : nullptr;
      if (mt && mt->description && mt->description[0]) {
        button.tooltip = ns(mt->description);
        button.accessibilityHint = ns(mt->description);
      }
    }
  }
  /* (Its operator, for the checks' press: an operator row isn't one of the host's live rows.) */
  button.accessibilityIdentifier = ns("op:" + rd.op);
  const std::string idname = rd.op;
  /* -=S=- (12-06): a value "@each_index" is the `each` item's place in its collection (Blender's
   * `operator(...).index = i` in a loop over the items). */
  auto props = rd.op_props;
  for (auto &prop : props) {
    if (prop.second == "@each_index" || prop.second == "'@each_index'" ||
        prop.second == "\"@each_index\"")
    {
      prop.second = std::to_string(std::max(_building_each_index, 0));
    }
    /* "@data:<name>": a number of the row's data (Blender's `props.index = studio_light.index`
     * in a loop over the items: the item's own index, not its place). */
    std::string value = prop.second;
    if (value.size() > 2 && (value.front() == '\'' || value.front() == '"')) {
      value = value.substr(1, value.size() - 2);
    }
    if (StringRef(value).startswith("@data:")) {
      PointerRNA owner = data;
      PropertyRNA *p = owner.data ? RNA_struct_find_property(&owner, value.c_str() + 6) : nullptr;
      if (p && RNA_property_type(p) == PROP_INT) {
        prop.second = std::to_string(RNA_property_int_get(&owner, p));
      }
      else if (p && RNA_property_type(p) == PROP_BOOLEAN) {
        prop.second = RNA_property_boolean_get(&owner, p) ? "True" : "False";
      }
    }
  }
  /* An `each` section's operators act on its item (Blender's `context_pointer_set`); a row's own
   * context pointer (`op_context`: `edit_image=image`) is the data-block its path names. */
  OpTarget target = op_target(data, context_name);
  const size_t equals = rd.op_context.find('=');
  if (equals != std::string::npos) {
    const Binding named = resolve_property(Roots(), data, rd.op_context.substr(equals + 1), -1);
    PointerRNA owner = named.ptr;
    const PointerRNA pointed = (named.valid() && RNA_property_type(named.prop) == PROP_POINTER) ?
                                   RNA_property_pointer_get(&owner, named.prop) :
                                   PointerRNA();
    if (pointed.data == nullptr) {
      return nil; /* (Nothing to act on: Blender draws no button either.) */
    }
    target = op_target(pointed, rd.op_context.substr(0, equals));
  }
  /* Blender's operator context (`INVOKE_REGION_PREVIEW`): the main editor's region it runs in. */
  const int op_region = op_context_region(rd.op_context);
  if (op_region >= 0) {
    target.region_type = op_region;
  }
  /* Greyed out while its operator can't run (as Blender's own button is): see #poll_buttons_tick.
   * Not an `each` section's item buttons: their poll needs the item in the context. Not a row
   * with an operator context either: its poll is the region's it names, not the one polled. */
  if (context_name.empty() && rd.op_context.empty()) {
    if (g_poll_buttons == nil) {
      g_poll_buttons = [NSMapTable weakToStrongObjectsMapTable];
    }
    [g_poll_buttons setObject:ns(rd.op) forKey:button];
  }
  __weak SHPanelHost *weak_host = self;
  __weak SKButton *weak_button = button;
  [button addAction:[UIAction actionWithHandler:^(UIAction *action) {
            /* A menu or popup the operator opens hangs from this button. */
            popups_anchor_next(weak_button);
            [weak_host sk_runOperator:idname props:props target:target];
          }]
      forControlEvents:UIControlEventPrimaryActionTriggered];
  return button;
}

/** An operator row as Blender's `operator_menu_enum`: a pull-down of the operator's enum
 * property's choices (read with Blender's context, as its item function gives them); a pick runs
 * the operator with that choice (its invoke may then ask more, as Add Texture Paint Slot's
 * dialog does). */
- (UIView *)sk_buildOperatorMenu:(const RowDesc &)rd
                            type:(wmOperatorType *)ot
                           title:(NSString *)title
                            data:(const PointerRNA &)data
                     contextName:(const std::string &)context_name
{
  PointerRNA op_ptr = WM_operator_properties_create_ptr(ot);
  PropertyRNA *prop = RNA_struct_find_property(&op_ptr, rd.op_enum_menu.c_str());
  NSMutableArray<SKEnumItem *> *items = [NSMutableArray array];
  if (prop && RNA_property_type(prop) == PROP_ENUM) {
    const EnumPropertyItem *enum_items = nullptr;
    int totitem = 0;
    bool free_items = false;
    RNA_property_enum_items_gettexted(door::context(), &op_ptr, prop, &enum_items, &totitem, &free_items);
    for (int i = 0; enum_items && i < totitem; i++) {
      const EnumPropertyItem &it = enum_items[i];
      if (it.identifier == nullptr) {
        continue;
      }
      if (it.identifier[0] == '\0') {
        [items addObject:[SKEnumItem separatorWithName:ns(it.name ? it.name : "")]];
        continue;
      }
      [items addObject:[SKEnumItem itemWithIdentifier:ns(it.identifier)
                                                 name:ns(it.name ? it.name : it.identifier)
                                                 icon:it.icon ? ns(icon_name(it.icon)) : nil]];
    }
    if (free_items) {
      MEM_delete(const_cast<EnumPropertyItem *>(enum_items));
    }
  }
  WM_operator_properties_free(&op_ptr);
  SKPullDownButton *menu = [SKPullDownButton menuButtonWithItems:items];
  menu.title = title;
  menu.icon = rd.icon.empty() ? nil : ns(rd.icon);
  menu.menuTitle = title;
  menu.accessibilityLabel = title;
  menu.selectedIndex = -1;
  const std::string idname = rd.op;
  const std::string prop_name = rd.op_enum_menu;
  const auto props = rd.op_props;
  const OpTarget target = op_target(data, context_name);
  __weak SHPanelHost *weak_host = self;
  __weak SKPullDownButton *weak_menu = menu;
  [menu addAction:[UIAction actionWithHandler:^(UIAction *) {
          const std::string pick = weak_menu.selectedIdentifier.UTF8String ?: "";
          weak_menu.selectedIndex = -1;
          if (pick.empty()) {
            return;
          }
          auto with = props;
          with.emplace_back(prop_name, "'" + pick + "'");
          popups_anchor_next(weak_menu);
          [weak_host sk_runOperator:idname props:with target:target];
        }]
      forControlEvents:UIControlEventValueChanged];
  return menu;
}

/* Automatic layout (decision 15): every editable property of a struct, by type. Used for what
 * Blender builds while it runs (custom properties here; modifier inputs, node settings and
 * operator redo panels later). */
/** -=S=- (12-07): Preferences > Add-ons' and Get Extensions' Tags (`bl_pkg` `tags_panel_draw`
 * with "addon_tags" or "extension_tags"): each tag's Show switch
 * (`window_manager.<attr>[tag].show_tag`), by the tag's name, in
 * Blender's sorted order; "No visible tags." (greyed) when there are none. */
- (void)sk_addTagRowsTo:(SKSection *)section
                    attr:(const std::string &)attr
                 context:(bContext *)C
                   roots:(const Roots &)roots
                     key:(const std::string &)key
{
  std::vector<std::string> tags;
  if (std::unique_ptr<io::serialize::Value> value = addons_parse(g_tags_json[attr])) {
    if (const io::serialize::ArrayValue *array = value->as_array_value()) {
      for (const std::shared_ptr<io::serialize::Value> &item : array->elements()) {
        if (const io::serialize::StringValue *tag = item->as_string_value()) {
          tags.push_back(tag->value());
        }
      }
    }
  }
  if (tags.empty()) {
    SKLabel *none = [SKLabel labelWithText:@"No visible tags." icon:nil];
    none.alpha = 0.45;
    [section addRow:none];
    return;
  }
  for (const std::string &tag : tags) {
    auto generated = std::make_unique<RowDesc>();
    generated->kind = RowKind::Property;
    std::string escaped;
    for (const char c : tag) {
      if (c == '"' || c == '\\') {
        escaped += '\\';
      }
      escaped += c;
    }
    generated->prop = attr + "[\"" + escaped + "\"].show_tag";
    generated->text = tag;
    const RowDesc *desc_ptr = generated.get();
    _auto_descs.push_back(std::move(generated));
    if (UIView *row = [self sk_buildRow:*desc_ptr
                                   data:roots.window_manager
                                context:C
                                  roots:roots
                                    key:key + "/tag/" + tag])
    {
      [section addRow:row];
    }
  }
}

/** A line of an add-on's details as Blender's `addon_draw_item_expanded` lays them out: its
 * caption (Website, Maintainer, Version...) and its value, read-only. */
static SKPropertyRow *addon_line(NSString *caption, UIView *value)
{
  SKPropertyRow *row = [[SKPropertyRow alloc] initWithLabel:caption control:value decorator:nil];
  return row;
}

static UILabel *addon_value_label(NSString *text, UITraitCollection *traits)
{
  UILabel *value = [[UILabel alloc] init];
  value.text = text;
  value.textColor = SKTheme.labelSecondary;
  value.font = [SKTheme bodyFontForTraits:traits];
  value.numberOfLines = 0;
  value.isAccessibilityElement = YES;
  return value;
}

/** -=S=- (12-07, decision 40): Preferences > Add-ons' list, as the extensions add-on draws it
 * (`bl_pkg` `addons_panel_draw_items`, `addon_draw_item_expanded`): each add-on by its name, a
 * section of its own (closed, as Blender's rows start; open or closed as left), its enable
 * switch where Blender's checkbox is (`preferences.addon_enable` / `addon_disable`), a warning
 * mark when it has warnings. Open: its description, Built-in (core) or Uninstall (a user's legacy
 * add-on, `preferences.addon_remove`), then Website, Feedback, Type, Maintainer, Version,
 * Warning and File as Blender lists them (greyed while disabled), and Preferences... when the
 * add-on draws preferences of its own: that box is the add-on's own Python drawing, shown in
 * Blender's page (#preferences_addon_open_in_blender). */
- (void)sk_addAddonRowsTo:(SKSection *)section key:(const std::string &)key
{
  std::unique_ptr<io::serialize::Value> value = addons_parse(g_addons_json);
  const io::serialize::ArrayValue *array = value ? value->as_array_value() : nullptr;
  if (array == nullptr || array->elements().is_empty()) {
    SKLabel *none = [SKLabel labelWithText:@"No add-ons" icon:nil];
    none.alpha = 0.45;
    [section addRow:none];
    return;
  }
  __weak SHPanelHost *weak_self = self;
  UITraitCollection *traits = self.traitCollection;
  for (const std::shared_ptr<io::serialize::Value> &element : array->elements()) {
    const io::serialize::DictionaryValue *item = element->as_dictionary_value();
    if (item == nullptr) {
      continue;
    }
    auto str = [&](const char *name) -> std::string {
      const std::optional<StringRefNull> v = item->lookup_str(name);
      return v ? std::string(*v) : std::string();
    };
    const std::string module = str("module");
    const std::string name = str("name");
    const std::string type = str("type");
    const bool enabled = item->lookup_bool("enabled").value_or(false);
    const bool has_preferences = item->lookup_bool("has_preferences").value_or(false);
    std::vector<std::string> warnings;
    if (const io::serialize::ArrayValue *list = item->lookup_array("warnings")) {
      for (const std::shared_ptr<io::serialize::Value> &w : list->elements()) {
        if (const io::serialize::StringValue *text = w->as_string_value()) {
          warnings.push_back(text->value());
        }
      }
    }

    NSString *identifier = ns(key + "/addon/" + module);
    SKSection *sub = [[SKSection alloc] initWithTitle:ns(name) identifier:identifier];
    sub.subsection = YES;
    NSNumber *open = open_states()[identifier];
    /* -=S=- (12-08): Blender's own open state (`show_expanded`: View Details sets it) opens the
     * row; folding it clears Blender's too (`preferences.addon_expand`, its own toggle), so the
     * two agree. */
    const bool blender_open = item->lookup_bool("expanded").value_or(false);
    sub.expanded = blender_open || (open ? open.boolValue : NO);
    const std::vector<std::pair<std::string, std::string>> expand_props = {{"module", py_quoted(module)}};
    sub.onToggle = ^(SKSection *s, BOOL expanded) {
      open_states()[s.identifier] = @(expanded);
      if (!expanded && blender_open) {
        [weak_self sk_runOperator:"preferences.addon_expand" props:expand_props target:OpTarget()];
      }
    };

    SKSwitch *sw = [SKSwitch switchWithLabel:nil style:SKCheckStyleSwitch];
    sw.value = enabled;
    sw.accessibilityLabel = ns(name);
    sw.accessibilityIdentifier = ns("addon.enable:" + module);
    const std::string op = enabled ? "preferences.addon_disable" : "preferences.addon_enable";
    const std::vector<std::pair<std::string, std::string>> module_props = {
        {"module", py_quoted(module)}};
    [sw addAction:[UIAction actionWithHandler:^(UIAction *) {
          [weak_self sk_runOperator:op props:module_props target:OpTarget()];
        }]
        forControlEvents:UIControlEventValueChanged];
    sub.headerLeadingView = sw;
    if (!warnings.empty()) {
      SKLabel *mark = [SKLabel labelWithText:nil icon:@"STATUS_WARNING"];
      mark.accessibilityLabel = @"Warning";
      sub.headerAccessoryViews = @[ mark ];
    }

    if (const std::string description = str("description"); !description.empty()) {
      SKLabel *text = [SKLabel labelWithText:ns(description) icon:nil];
      text.numberOfLines = 0;
      text.style = SKLabelStyleBody;
      [sub addRow:text];
    }
    if (type == "core") {
      SKLabel *builtin = [SKLabel labelWithText:@"Built-in" icon:nil];
      builtin.alpha = 0.45;
      [sub addRow:builtin];
    }
    else if (type == "user") {
      SKButton *uninstall = [SKButton buttonWithTitle:@"Uninstall"
                                                 icon:nil
                                                style:SKButtonStyleField];
      uninstall.accessibilityIdentifier = ns("op:preferences.addon_remove");
      [uninstall addAction:[UIAction actionWithHandler:^(UIAction *) {
                   [weak_self sk_runOperator:"preferences.addon_remove"
                                       props:module_props
                                      target:OpTarget()];
                 }]
          forControlEvents:UIControlEventPrimaryActionTriggered];
      [sub addRow:uninstall];
    }

    /* The details (Blender greys them while the add-on is disabled). */
    NSMutableArray<UIView *> *lines = [NSMutableArray array];
    static const char *const link_fields[][3] = {{"Website", "website", "website_text"},
                                                 {"Feedback", "feedback", "feedback_text"}};
    for (const auto &field_names : link_fields) {
      const char *caption = field_names[0];
      const char *url_key = field_names[1];
      const char *text_key = field_names[2];
      const std::string url = str(url_key);
      if (url.empty()) {
        continue;
      }
      const std::string text = str(text_key);
      SKButton *link = [SKButton buttonWithTitle:ns(text.empty() ? url : text)
                                            icon:@"URL"
                                           style:SKButtonStyleField];
      link.accessibilityIdentifier = ns(std::string("addon.") + url_key + ":" + module);
      const std::vector<std::pair<std::string, std::string>> url_props = {{"url", py_quoted(url)}};
      [link addAction:[UIAction actionWithHandler:^(UIAction *) {
              [weak_self sk_runOperator:"wm.url_open" props:url_props target:OpTarget()];
            }]
          forControlEvents:UIControlEventPrimaryActionTriggered];
      [lines addObject:addon_line(ns(caption), link)];
    }
    [lines addObject:addon_line(@"Type", addon_value_label(ns(str("type_name")), traits))];
    static const char *const text_fields[][2] = {{"Maintainer", "maintainer"},
                                                 {"Version", "version"}};
    for (const auto &field_names : text_fields) {
      const char *caption = field_names[0];
      const char *field = field_names[1];
      if (const std::string text = str(field); !text.empty()) {
        [lines addObject:addon_line(ns(caption), addon_value_label(ns(text), traits))];
      }
    }
    for (size_t i = 0; i < warnings.size(); i++) {
      [lines addObject:addon_line(i == 0 ? @"Warning" : @"",
                                  addon_value_label(ns(warnings[i]), traits))];
    }
    if (const std::string file = str("file"); !file.empty()) {
      [lines addObject:addon_line(@"File", addon_value_label(ns(file), traits))];
    }
    for (UIView *line : lines) {
      line.alpha = enabled ? 1.0 : 0.45;
      [sub addRow:line];
    }

    if (has_preferences) {
      SKButton *preferences = [SKButton buttonWithTitle:@"Preferences…"
                                                   icon:@"PREFERENCES"
                                                  style:SKButtonStyleField];
      preferences.accessibilityIdentifier = ns("addon.preferences:" + module);
      preferences.accessibilityHint = @"Opens in Blender's Preferences";
      const std::string module_copy = module;
      [preferences addAction:[UIAction actionWithHandler:^(UIAction *) {
                     preferences_addon_open_in_blender(module_copy.c_str());
                   }]
          forControlEvents:UIControlEventPrimaryActionTriggered];
      [sub addRow:preferences];
    }
    [section addRow:sub];
  }
}

/** -=S=- (12-07, decision 40): Preferences > Get Extensions as the extensions add-on draws it
 * (`bl_pkg` `extensions_panel_draw`, `extensions_panel_draw_impl`, `extension_draw_item`,
 * `USERPREF_MT_extensions_item`; read by `sharit_addons.extensions_json`): the status box (only
 * it while an operation runs), the Online Extensions request, the update notice, the Repository
 * Alert with its dismiss, then Installed (Update All while updates wait) and Available. Each
 * extension is a folded section by its name (greyed while installed and disabled, a warning mark
 * when blocked or warned); open: its tagline, Install or Update (or Blocked, Orphan), the item
 * menu's entries as buttons (View Details, Set or Clear Theme, Visit Website, Uninstall), then
 * Blocked, Warning, Website, Permissions, Maintainer, Version, Size, License, Repository, Path. */
- (void)sk_addExtensionRowsTo:(SKSection *)section key:(const std::string &)key
{
  std::unique_ptr<io::serialize::Value> value = addons_parse(g_extensions_json);
  const io::serialize::DictionaryValue *page = value ? value->as_dictionary_value() : nullptr;
  if (page == nullptr) {
    return;
  }
  __weak SHPanelHost *weak_self = self;
  UITraitCollection *traits = self.traitCollection;
  using Props = std::vector<std::pair<std::string, std::string>>;
  /* (By value: a picked package's card is filled after this build returns.) */
  auto button = [weak_self](NSString *title, NSString *icon, const std::string &op, const Props &props,
                            const std::string &ident) -> SKButton * {
    SKButton *b = [SKButton buttonWithTitle:title icon:icon style:SKButtonStyleField];
    b.accessibilityIdentifier = ns(ident);
    const std::string op_copy = op;
    const Props props_copy = props;
    /* (A copy, not the lambda's reference: a block keeps a captured C++ reference as one, to a
     * variable gone once this build returns.) */
    __weak SHPanelHost *host = weak_self;
    [b addAction:[UIAction actionWithHandler:^(UIAction *) {
         [host sk_runOperator:op_copy props:props_copy target:OpTarget()];
       }]
        forControlEvents:UIControlEventPrimaryActionTriggered];
    return b;
  };
  auto dim_label = [](NSString *text, NSString *icon) -> SKLabel * {
    SKLabel *label = [SKLabel labelWithText:text icon:icon];
    label.numberOfLines = 0;
    return label;
  };
  auto strs = [](const io::serialize::DictionaryValue &d, const char *name) {
    std::vector<std::string> out;
    if (const io::serialize::ArrayValue *list = d.lookup_array(name)) {
      for (const std::shared_ptr<io::serialize::Value> &v : list->elements()) {
        if (const io::serialize::StringValue *text = v->as_string_value()) {
          out.push_back(text->value());
        }
      }
    }
    return out;
  };
  const bool busy = page->lookup_bool("operation_in_progress").value_or(false);

  /* The status box. */
  if (const io::serialize::DictionaryValue *status = page->lookup_dict("status")) {
    const std::optional<StringRefNull> title = status->lookup_str("title");
    SKSection *box = [[SKSection alloc] initWithTitle:ns(title ? std::string(*title) : "")
                                           identifier:ns(key + "/extensions/status")];
    box.subsection = YES;
    box.expanded = YES;
    if (const io::serialize::ArrayValue *lines = status->lookup_array("lines")) {
      for (const std::shared_ptr<io::serialize::Value> &v : lines->elements()) {
        const io::serialize::DictionaryValue *line = v->as_dictionary_value();
        if (line == nullptr) {
          continue;
        }
        const std::optional<StringRefNull> text = line->lookup_str("text");
        NSString *ns_text = ns(text ? std::string(*text) : "");
        if (const std::shared_ptr<io::serialize::Value> *progress = line->lookup("progress")) {
          double factor = 0.0;
          if (const io::serialize::DoubleValue *d = (*progress)->as_double_value()) {
            factor = d->value();
          }
          else if (const io::serialize::IntValue *i = (*progress)->as_int_value()) {
            factor = double(i->value());
          }
          UIProgressView *bar = [[UIProgressView alloc]
              initWithProgressViewStyle:UIProgressViewStyleDefault];
          bar.progress = float(factor);
          bar.accessibilityLabel = ns_text;
          [box addRow:addon_line(ns_text, bar)];
        }
        else {
          [box addRow:dim_label(ns_text, nil)];
        }
      }
    }
    [section addRow:box];
    if (status->lookup_bool("running").value_or(false)) {
      return; /* (Blender shows nothing else while it runs.) */
    }
  }

  /* The Online Extensions request (`extensions_panel_draw_online_extensions_request_impl`). */
  if (page->lookup_bool("online_request").value_or(false)) {
    SKSection *box = [[SKSection alloc] initWithTitle:@"Online Extensions"
                                           identifier:ns(key + "/extensions/online")];
    box.subsection = YES;
    NSNumber *open = open_states()[box.identifier];
    box.expanded = open ? open.boolValue : YES;
    box.onToggle = ^(SKSection *s, BOOL expanded) {
      open_states()[s.identifier] = @(expanded);
    };
    [box addRow:dim_label(@"Internet access is required to install and update online extensions. ", nil)];
    [box addRow:dim_label(@"You can adjust this later from \"System\" preferences.", nil)];
    [box addRow:dim_label(@"While offline, use \"Install from Disk\" instead.", nil)];
    const std::optional<StringRefNull> docs = page->lookup_str("online_docs_url");
    if (docs) {
      [box addRow:button(@"Installing Extensions", @"URL", "wm.url_open",
                         {{"url", py_quoted(*docs)}}, "extensions.online.docs")];
    }
    [box addRow:button(@"Continue Offline", @"X", "wm.context_set_boolean",
                       {{"data_path", "'preferences.extensions.use_online_access_handled'"},
                        {"value", "True"}},
                       "extensions.online.continue_offline")];
    [box addRow:button(@"Allow Online Access", @"CHECKMARK", "extensions.userpref_allow_online", {},
                       "extensions.online.allow")];
    [section addRow:box];
  }

  if (const std::optional<StringRefNull> notice = page->lookup_str("update_text");
      notice && !notice->is_empty())
  {
    [section addRow:dim_label(ns(std::string(*notice)), @"STATUS_INFO")];
  }

  /* The Repository Alert (`display_errors.draw`). */
  if (const std::vector<std::string> errors = strs(*page, "errors"); !errors.empty()) {
    SKSection *box = [[SKSection alloc] initWithTitle:@"Repository Alert:"
                                           identifier:ns(key + "/extensions/errors")];
    box.subsection = YES;
    box.expanded = YES;
    for (const std::string &error : errors) {
      [box addRow:dim_label(ns(error), @"STATUS_WARNING_FILLED")];
    }
    [box addRow:button(@"Dismiss", @"X", "extensions.status_clear_errors", {},
                       "extensions.errors.dismiss")];
    [section addRow:box];
  }

  const bool show_type = page->lookup_bool("show_type").value_or(true);
  /* (The page's data, kept while a picked package's card can be filled from it.) */
  std::shared_ptr<io::serialize::Value> page_value = std::move(value);
  /* One package's rows (`extension_draw_item`'s right side, its item menu, its expanded
   * lines) into `sub`: for an installed package's card, and for the one package picked in the
   * Available list. */
  auto fill_item = [=](SKSection *sub, const io::serialize::DictionaryValue *item) {
    auto str = [&](const char *name) -> std::string {
      const std::optional<StringRefNull> v = item->lookup_str(name);
      return v ? std::string(*v) : std::string();
    };
    const std::string pkg_id = str("pkg_id");
    const std::string repo_index = std::to_string(item->lookup_int("repo_index").value_or(0));
    const std::string type = str("type");
    const std::string state = str("state");
    const bool installed = item->lookup_bool("installed").value_or(false);
    const bool enabled = item->lookup_bool("enabled").value_or(false);
    const std::vector<std::string> warnings = strs(*item, "warnings");
    const std::string blocked = str("blocked");
    const Props pkg_props = {{"repo_index", repo_index}, {"pkg_id", py_quoted(pkg_id)}};
    const std::string ident = repo_index + ":" + pkg_id;

    if (const std::string tagline = str("tagline"); !tagline.empty()) {
      SKLabel *text = dim_label(ns(tagline), nil);
      text.style = SKLabelStyleBody;
      text.alpha = enabled || !installed ? 1.0 : 0.45;
      [sub addRow:text];
    }
    /* The right side of Blender's row. */
    if (state == "update") {
      [sub addRow:addon_line(@"Update", addon_value_label(ns(str("version_change")), traits))];
      SKButton *update = button(@"Update", nil, "extensions.package_install",
                                {{"repo_index", repo_index},
                                 {"pkg_id", py_quoted(pkg_id)},
                                 {"enable_on_install", enabled ? "True" : "False"}},
                                "extension.update:" + ident);
      update.enabled = !busy;
      [sub addRow:update];
    }
    else if (state == "install") {
      SKButton *install = button(@"Install", @"IMPORT", "extensions.package_install", pkg_props,
                                 "extension.install:" + ident);
      install.enabled = !busy;
      [sub addRow:install];
    }
    else if (state == "blocked" || state == "orphan") {
      SKLabel *label = dim_label(state == "blocked" ? @"Blocked" : @"Orphan", nil);
      label.alpha = 0.45;
      [sub addRow:label];
    }
    /* The item menu's entries (`USERPREF_MT_extensions_item`). */
    if (installed && type == "add-on") {
      [sub addRow:button(@"View Details", nil, "preferences.addon_show",
                         {{"module", py_quoted(str("module"))}}, "extension.details:" + ident)];
    }
    else if (installed && type == "asset-library") {
      [sub addRow:button(@"View Details", nil, "extensions.package_asset_library_show", pkg_props,
                         "extension.details:" + ident)];
    }
    else if (installed && type == "theme") {
      const bool active = item->lookup_bool("theme_active").value_or(false);
      [sub addRow:button(active ? @"Clear Theme" : @"Set Theme", nil,
                         active ? "extensions.package_theme_disable" :
                                  "extensions.package_theme_enable",
                         pkg_props, "extension.theme:" + ident)];
    }
    const std::string website = str("website");
    SKButton *visit = button(@"Visit Website", @"URL", "wm.url_open",
                             {{"url", py_quoted(website)}}, "extension.website:" + ident);
    visit.enabled = !website.empty();
    [sub addRow:visit];
    if (installed) {
      [sub addRow:button(@"Uninstall", nil,
                         item->lookup_bool("system").value_or(false) ?
                             "extensions.package_uninstall_system" :
                             "extensions.package_uninstall",
                         pkg_props, "extension.uninstall:" + ident)];
    }
    /* The expanded lines. */
    NSMutableArray<UIView *> *lines = [NSMutableArray array];
    if (!blocked.empty()) {
      [lines addObject:addon_line(@"Blocked", addon_value_label(ns(blocked), traits))];
    }
    for (size_t i = 0; i < warnings.size(); i++) {
      [lines addObject:addon_line(i == 0 ? @"Warning" : @"",
                                  addon_value_label(ns(warnings[i]), traits))];
    }
    if (!website.empty()) {
      [lines addObject:addon_line(@"Website",
                                  addon_value_label(ns(str("website_text")), traits))];
    }
    static const char *const fields[][2] = {{"Permissions", "permissions"},
                                            {"Maintainer", "maintainer"},
                                            {"Version", "version"},
                                            {"Size", "size"},
                                            {"License", "license"},
                                            {"Repository", "repository"},
                                            {"Path", "path"}};
    for (const auto &field : fields) {
      const std::string text = str(field[1]);
      const bool always = STREQ(field[1], "maintainer") || STREQ(field[1], "version") ||
                          STREQ(field[1], "license") || STREQ(field[1], "repository");
      if (!text.empty() || always) {
        [lines addObject:addon_line(ns(field[0]), addon_value_label(ns(text), traits))];
      }
    }
    for (UIView *line : lines) {
      line.alpha = enabled || !installed ? 1.0 : 0.45;
      [sub addRow:line];
    }
  };
  auto add_items = [&](const char *list_name, NSString *title, const std::string &group) {
    const io::serialize::ArrayValue *items = page->lookup_array(list_name);
    if (items == nullptr || items->elements().is_empty()) {
      return;
    }
    NSString *group_id = ns(key + "/extensions/" + group);
    SKSection *group_section = [[SKSection alloc] initWithTitle:title identifier:group_id];
    group_section.subsection = YES;
    NSNumber *group_open = open_states()[group_id];
    group_section.expanded = group_open ? group_open.boolValue : YES;
    group_section.onToggle = ^(SKSection *s, BOOL expanded) {
      open_states()[s.identifier] = @(expanded);
    };
    if (group == "installed") {
      const std::optional<int64_t> updates = page->lookup_int("updates");
      if (updates && *updates > 0) {
        SKButton *all = button(@"Update All", nil, "extensions.package_upgrade_all", {},
                               "extensions.update_all");
        all.enabled = !busy;
        [group_section addRow:all];
      }
      /* (The user's own packages: a card each, as Blender's rows.) */
      for (const std::shared_ptr<io::serialize::Value> &element : items->elements()) {
        const io::serialize::DictionaryValue *item = element->as_dictionary_value();
        if (item == nullptr) {
          continue;
        }
        const std::string ident = std::to_string(item->lookup_int("repo_index").value_or(0)) + ":" +
                                  std::string(item->lookup_str("pkg_id").value_or(""));
        NSString *identifier = ns(key + "/extension/" + ident);
        SKSection *sub = [[SKSection alloc]
            initWithTitle:ns(std::string(item->lookup_str("name").value_or("")))
               identifier:identifier];
        sub.subsection = YES;
        NSNumber *open = open_states()[identifier];
        sub.expanded = open ? open.boolValue : NO;
        sub.onToggle = ^(SKSection *s, BOOL expanded) {
          open_states()[s.identifier] = @(expanded);
        };
        sub.accessibilityIdentifier = ns("extension:" + ident);
        NSMutableArray<UIView *> *accessories = [NSMutableArray array];
        const io::serialize::ArrayValue *warnings = item->lookup_array("warnings");
        if (!std::string(item->lookup_str("blocked").value_or("")).empty() ||
            (warnings && !warnings->elements().is_empty()))
        {
          SKLabel *mark = [SKLabel labelWithText:nil icon:@"STATUS_WARNING"];
          mark.accessibilityLabel = @"Warning";
          [accessories addObject:mark];
        }
        if (show_type) {
          SKLabel *kind = [SKLabel labelWithText:ns(std::string(item->lookup_str("type_label").value_or("")))
                                            icon:nil];
          kind.alpha = 0.45;
          [accessories addObject:kind];
        }
        sub.headerAccessoryViews = accessories;
        if (item->lookup_bool("installed").value_or(false) &&
            !item->lookup_bool("enabled").value_or(false))
        {
          sub.headerView.alpha = 0.6;
        }
        fill_item(sub, item);
        [group_section addRow:sub];
      }
      [section addRow:group_section];
      return;
    }
    /* -=S=- (12-08): a repository's whole listing (extensions.blender.org: 1438 packages) as one
     * list that makes only the rows on screen (`SKListView`, a reusing table), and one card for
     * the package picked in it: a card per package made the app run out of memory. */
    NSMutableArray<SKListItem *> *list_items = [NSMutableArray array];
    for (const std::shared_ptr<io::serialize::Value> &element : items->elements()) {
      const io::serialize::DictionaryValue *item = element->as_dictionary_value();
      if (item == nullptr) {
        continue;
      }
      const std::string ident = std::to_string(item->lookup_int("repo_index").value_or(0)) + ":" +
                                std::string(item->lookup_str("pkg_id").value_or(""));
      const bool warn = !std::string(item->lookup_str("blocked").value_or("")).empty() ||
                        (item->lookup_array("warnings") &&
                         !item->lookup_array("warnings")->elements().is_empty());
      SKListItem *li = [SKListItem itemWithIdentifier:ns(ident)
                                                 name:ns(std::string(item->lookup_str("name").value_or("")))
                                                 icon:warn ? @"STATUS_WARNING" : nil];
      if (show_type) {
        li.detail = ns(std::string(item->lookup_str("type_label").value_or("")));
      }
      li.inactive = item->lookup_bool("installed").value_or(false) &&
                    !item->lookup_bool("enabled").value_or(false);
      li.renamable = NO;
      li.representedObject = [NSValue valueWithPointer:item];
      [list_items addObject:li];
    }
    SKListView *list = [[SKListView alloc] init];
    list.accessibilityIdentifier = ns("extensions.list:" + group);
    list.allowsReorder = NO;
    list.allowsRename = NO;
    list.minimumRows = 3;
    list.maximumRows = 30;
    list.visibleRows = 10;
    list.items = list_items;
    [group_section addRow:list];
    /* -=S=- (12-08): the page is built again whenever Blender's listing changes (its "Checking
     * for Extension Updates" ending, a search): the new list takes the old one's place in the
     * listing, so a finger scrolling it doesn't lose its place. */
    {
      static __weak SKListView *last_list = nil;
      UITableView *(^table_of)(UIView *) = ^UITableView *(UIView *root) {
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
        while (queue.count) {
          UIView *v = queue.firstObject;
          [queue removeObjectAtIndex:0];
          if ([v isKindOfClass:UITableView.class]) {
            return (UITableView *)v;
          }
          [queue addObjectsFromArray:v.subviews];
        }
        return nil;
      };
      SKListView *old = last_list;
      const CGPoint offset = old ? (table_of(old).contentOffset) : CGPointZero;
      last_list = list;
      if (old && offset.y > 0.0) {
        __weak SKListView *weak_list = list;
        dispatch_async(dispatch_get_main_queue(), ^{
          SKListView *l = weak_list;
          UITableView *table = l ? table_of(l) : nil;
          if (table) {
            const CGFloat end = MAX(0.0, table.contentSize.height - table.bounds.size.height);
            table.contentOffset = CGPointMake(0.0, MIN(offset.y, end));
          }
        });
      }
    }
    SKSection *card = [[SKSection alloc] initWithTitle:@"" identifier:ns(key + "/extensions/picked")];
    card.subsection = YES;
    card.expanded = YES;
    card.hidden = YES;
    card.accessibilityIdentifier = @"extensions.picked";
    static NSString *picked = nil; /* (The package picked, kept across the page's builds.) */
    std::shared_ptr<io::serialize::Value> keep = page_value;
    auto show = [fill_item, keep](SKSection *card, SKListItem *li) {
      const auto *item = static_cast<const io::serialize::DictionaryValue *>(
          [(NSValue *)li.representedObject pointerValue]);
      [card removeAllRows];
      card.title = li.name;
      card.accessibilityIdentifier = ns("extension:" + std::string(li.identifier.UTF8String));
      fill_item(card, item);
      card.hidden = NO;
    };
    __weak SKSection *weak_card = card;
    list.onActivate = ^(SKListItem *li) {
      picked = li.identifier;
      if (SKSection *c = weak_card) {
        show(c, li);
        [c.superview setNeedsLayout];
      }
    };
    for (SKListItem *li in list_items) {
      if (picked && [li.identifier isEqualToString:picked]) {
        list.activeIdentifier = li.identifier;
        show(card, li);
        break;
      }
    }
    [group_section addRow:card];
    [section addRow:group_section];
  };
  add_items("installed", @"Installed", "installed");
  add_items("available", @"Available", "available");
}

- (void)sk_addAutoRowsTo:(SKSection *)section
                    desc:(const RowDesc &)rd
                    data:(const PointerRNA &)data
                 context:(bContext *)C
                   roots:(const Roots &)roots
                     key:(const std::string &)key
{
  if (StringRef(rd.prop).startswith("node_view:")) {
    [self sk_addNodeViewRowsTo:section desc:rd data:data context:C roots:roots key:key];
    return;
  }
  if (rd.prop == "framerate") {
    [section addRow:[self sk_framerateRowWithRoots:roots]];
    return;
  }
  if (rd.prop == "texture_user") {
    [section addRow:[self sk_textureUserRow]];
    return;
  }
  if (rd.prop == "addons") {
    [self sk_addAddonRowsTo:section key:key];
    return;
  }
  if (rd.prop == "addon_tags" || rd.prop == "extension_tags") {
    [self sk_addTagRowsTo:section attr:rd.prop context:C roots:roots key:key];
    return;
  }
  if (rd.prop == "extensions") {
    [self sk_addExtensionRowsTo:section key:key];
    return;
  }
  if (rd.prop == "gamepad_status") {
    /* Preferences > Navigation > Gamepad: the controller and its battery (live, its own view:
     * `sharit_gamepad_status.mm`). */
    [section addRow:gamepad_status_live_view()];
    return;
  }
  std::vector<std::string> paths;
  /* Generated labels, by path (when not the property's own name). */
  std::map<std::string, std::string> labels;
  /* A Geometry Nodes input's row (its value or its attribute name) -> its `type` path, for the
   * attribute toggle beside it. */
  std::map<std::string, std::string> attribute_toggles;
  /* Rows Blender would draw inactive (greyed out, still editable). */
  std::set<std::string> inactive;
  /* A compositor group's expanded menus. */
  std::set<std::string> expanded_menus;
  /* A node group's own panels: the panel each input's row belongs in (none: the section). */
  std::map<std::string, const bNodeTreeInterfacePanel *> row_panels;
  const bNodeTreeInterfacePanel *root_panel = nullptr;
  bNodeTreeInterface *tree_interface = nullptr;
  PointerRNA rows_data = data;
  if (rd.prop == "nodes_inputs") {
    /* A Geometry Nodes modifier's inputs, as `geometry_nodes_caller_ui.cc` draws them: one row
     * per input of the node group's interface, by its name, bound to the modifier's
     * `properties.inputs.<identifier>.value` (which carries the interface's limits and subtype).
     * Geometry, matrix, bundle and closure inputs have no value to show, as there. */
    if (!RNA_struct_is_a(data.type, RNA_NodesModifier)) {
      return;
    }
    const NodesModifierData *nmd = static_cast<const NodesModifierData *>(data.data);
    if (nmd->node_group == nullptr) {
      [section addRow:[self sk_placeholder:@"No node group"]];
      return;
    }
    nmd->node_group->ensure_interface_cache();
    /* Which inputs the node group uses with the values as they are, as Blender's own panel asks
     * (`geometry_nodes_caller_ui.cc`): an input the group hides isn't shown, one it doesn't use
     * (the Array's Distance while its offset isn't by distance) is shown greyed out. (Else, as
     * the user found, "the distance field dosent seem to do anything".) */
    const bNodeTree *tree = nmd->node_group;
    const Object *object = (data.owner_id && GS(data.owner_id->name) == ID_OB) ?
                               reinterpret_cast<const Object *>(data.owner_id) :
                               nullptr;
    if (object && nmd->runtime) {
      nmd->runtime->usage_cache.ensure(*object, *nmd);
    }
    for (const bNodeTreeInterfaceSocket *socket : tree->interface_inputs()) {
      const bke::bNodeSocketType *typeinfo = socket->socket_typeinfo();
      const eNodeSocketDatatype type = typeinfo ? typeinfo->type : SOCK_CUSTOM;
      if (socket->identifier == nullptr ||
          ELEM(type, SOCK_GEOMETRY, SOCK_MATRIX, SOCK_BUNDLE, SOCK_CLOSURE, SOCK_CUSTOM))
      {
        continue;
      }
      if (socket->flag & NODE_INTERFACE_SOCKET_HIDE_IN_MODIFIER) {
        continue;
      }
      std::string path = std::string("properties.inputs.") + socket->identifier + ".value";
      /* An input that can take an attribute (Blender's spreadsheet toggle beside it): taken from
       * an attribute, the row is the attribute's name (a picker of the geometry's attributes);
       * the toggle switches between the two (`object.geometry_nodes_input_attribute_toggle`
       * sets the same `type`). */
      const int toggle_index = tree->interface_input_index(*socket);
      if (toggle_index >= 0 && nodes::input_has_attribute_toggle(*tree, toggle_index)) {
        const std::string type_path = std::string("properties.inputs.") + socket->identifier +
                                      ".type";
        const Binding type_binding = resolve_property(roots, data, type_path, -1);
        if (type_binding.valid()) {
          if (get_enum(type_binding) == int(nodes::GeometryNodesInputType::Attribute)) {
            path = std::string("properties.inputs.") + socket->identifier + ".attribute_name";
          }
          attribute_toggles[path] = type_path;
        }
      }
      if (object && nmd->runtime) {
        const int index = tree->interface_input_index(*socket);
        if (index >= 0 && index < nmd->runtime->usage_cache.inputs.size()) {
          const nodes::socket_usage_inference::SocketUsage &usage =
              nmd->runtime->usage_cache.inputs[index];
          if (!usage.is_visible) {
            continue;
          }
          if (!usage.is_used) {
            inactive.insert(path);
          }
        }
      }
      if (!resolve_property(roots, data, path, -1).valid()) {
        continue;
      }
      paths.push_back(path);
      labels[path] = socket->name();
      /* (The lookup isn't const in Blender's own header; nothing is changed.) */
      tree_interface = &const_cast<bNodeTree *>(tree)->tree_interface;
      root_panel = &tree_interface->root_panel;
      row_panels[path] = tree_interface->root_panel.find_parent_recursive(socket->item);
    }
    if (paths.empty()) {
      [section addRow:[self sk_placeholder:@"No inputs"]];
      return;
    }
  }
  else if (rd.prop == "compositor_inputs") {
    /* A Compositor modifier's or a Compositor strip's node group inputs, as
     * `compositor_nodes_caller_ui.cc` draws them: one row per input of the group's interface, by
     * its name, bound to `properties.inputs.<identifier>.value`, in the group's panels; the
     * inputs the strip or the modifier supplies itself (the strip's image, the mask) left out as
     * there (`find_automatic_inputs`); hidden or greyed out by Blender's own usage (the
     * modifier's `infer_group_interface_inputs_usage`, the strip's
     * `compositor_effect_nodes_input_usages`); an expanded menu as its segments. (Object, Font
     * and Matrix inputs, untyped ID pointers and a matrix: the tab is Blender's,
     * #strip_tab_complete.) */
    const bNodeTree *tree = nullptr;
    int floats = 0, colors = 0;
    /* A scene effect's first input is the scene's image, whatever its type. */
    bool skip_first = false;
    Vector<bool> used, visible;
    const bool have_usage = compositor_usage(data, used, visible);
    if (RNA_struct_is_a(data.type, RNA_SequencerCompositorModifierData)) {
      const auto *cmd = static_cast<const SequencerCompositorModifierData *>(data.data);
      tree = cmd->node_group;
      const StripModifierData &smd = cmd->modifier;
      const bool mask_used = smd.mask_input_type == STRIP_MASK_INPUT_STRIP ? smd.mask_strip != nullptr :
                                                                           smd.mask_id != nullptr;
      colors = mask_used ? 2 : 1;
    }
    else if (RNA_struct_is_a(data.type, RNA_SceneCompositorEffect)) {
      tree = static_cast<const SceneCompositorEffect *>(data.data)->node_group;
      skip_first = true;
    }
    else if (RNA_struct_is_a(data.type, RNA_CompositorStrip)) {
      Strip *strip = static_cast<Strip *>(data.data);
      const auto *comp = static_cast<const CompositorEffectVars *>(strip->effectdata);
      tree = comp ? comp->node_group : nullptr;
      floats = 1;
      colors = strip->effect_num_inputs_get();
    }
    else {
      return;
    }
    if (tree == nullptr || ID_MISSING(tree)) {
      return; /* (The node group's picker, a row of its own, says there is none.) */
    }
    const_cast<bNodeTree *>(tree)->ensure_interface_cache();
    /* (`find_automatic_inputs`: the first float inputs and colour inputs the caller supplies.) */
    const Span<const bNodeTreeInterfaceSocket *> inputs = tree->interface_inputs();
    for (const int i : inputs.index_range()) {
      const bNodeTreeInterfaceSocket *socket = inputs[i];
      const bke::bNodeSocketType *typeinfo = socket->socket_typeinfo();
      const eNodeSocketDatatype type = typeinfo ? typeinfo->type : SOCK_CUSTOM;
      if (skip_first && i == 0) {
        continue;
      }
      if (floats > 0 && type == SOCK_FLOAT) {
        floats--;
        continue;
      }
      if (colors > 0 && type == SOCK_RGBA) {
        colors--;
        continue;
      }
      if (socket->identifier == nullptr || (socket->flag & NODE_INTERFACE_SOCKET_HIDE_IN_MODIFIER) ||
          !ELEM(type, SOCK_FLOAT, SOCK_INT, SOCK_BOOLEAN, SOCK_VECTOR, SOCK_INT_VECTOR, SOCK_RGBA,
                SOCK_ROTATION, SOCK_MENU, SOCK_STRING))
      {
        continue;
      }
      if (have_usage && i < visible.size() && !visible[i]) {
        continue;
      }
      const std::string path = std::string("properties.inputs.") + socket->identifier + ".value";
      if (!resolve_property(roots, data, path, -1).valid()) {
        continue;
      }
      if (have_usage && i < used.size() && !used[i]) {
        inactive.insert(path);
      }
      paths.push_back(path);
      labels[path] = socket->name();
      if (type == SOCK_MENU && (socket->flag & NODE_INTERFACE_SOCKET_MENU_EXPANDED)) {
        expanded_menus.insert(path);
      }
      tree_interface = &const_cast<bNodeTree *>(tree)->tree_interface;
      root_panel = &tree_interface->root_panel;
      row_panels[path] = tree_interface->root_panel.find_parent_recursive(socket->item);
    }
    if (paths.empty()) {
      [section addRow:[self sk_placeholder:@"No inputs"]];
      return;
    }
  }
  else if (rd.prop == "last_operator") {
    /* Adjust Last Operation: the redo operator's settings (Blender's redo panel draws them
     * with `uiDefAutoButsRNA` when the operator has no `ui` callback of its own). */
    wmOperator *op = WM_operator_last_redo(C);
    if (op == nullptr || op->ptr == nullptr) {
      [section addRow:[self sk_placeholder:@"Nothing to adjust"]];
      return;
    }
    rows_data = *op->ptr;
    section.title = ns(WM_operatortype_name(op->type, op->ptr));
    /* Only the settings the operator's `poll_property` lets Blender's redo panel draw
     * (`layout_operator_buts_poll_property`; a Move hides its Constraint Axis), asked where the
     * operator ran, as Blender's panel is drawn there. */
    ContextScope poll_scope(C);
    redo_context_set(C);
    const bool can_poll = op->type->poll_property && CTX_wm_area(C) && CTX_wm_region(C);
    RNA_STRUCT_BEGIN (&rows_data, prop) {
      if ((RNA_property_flag(prop) & PROP_HIDDEN) ||
          STREQ(RNA_property_identifier(prop), "rna_type") ||
          RNA_property_type(prop) == PROP_COLLECTION)
      {
        continue;
      }
      if (can_poll && !op->type->poll_property(C, op, prop)) {
        continue;
      }
      paths.push_back(RNA_property_identifier(prop));
    }
    RNA_STRUCT_END;
  }
  else if (rd.prop == "custom") {
    /* Custom properties: the data's own ID properties (an ID's; a bone collection's, which
     * isn't an ID). */
    PointerRNA own = data;
    if (own.data) {
      if (IDProperty *group = RNA_struct_idprops(&own, false)) {
        for (IDProperty &idp : group->data.group) {
          if (ELEM(idp.type, IDP_INT, IDP_FLOAT, IDP_DOUBLE, IDP_BOOLEAN, IDP_STRING, IDP_ARRAY))
          {
            paths.push_back(std::string("[\"") + idp.name + "\"]");
          }
        }
      }
    }
    if (paths.empty()) {
      [section addRow:[self sk_placeholder:@"No custom properties"]];
      return;
    }
  }
  else if (rd.prop == "theme") {
    /* -=S=- (12-07, Preferences > Themes): a theme struct's settings as Blender's generated
     * theme panels draw them (`space_userpref.py`, `PreferenceThemeSpacePanel._theme_generic`):
     * every property but `rna_type` and the pointers (those are sub-panels), grouped by
     * (type, subtype) in that order, each group in the struct's own order. */
    std::vector<std::pair<std::string, std::string>> sorted; /* (type/subtype key, path) */
    RNA_STRUCT_BEGIN (&rows_data, prop) {
      const PropertyType type = RNA_property_type(prop);
      if ((RNA_property_flag(prop) & PROP_HIDDEN) ||
          STREQ(RNA_property_identifier(prop), "rna_type") ||
          ELEM(type, PROP_POINTER, PROP_COLLECTION))
      {
        continue;
      }
      const char *type_id = "", *subtype_id = "";
      RNA_enum_identifier(rna_enum_property_type_items, type, &type_id);
      RNA_enum_identifier(rna_enum_property_subtype_items, RNA_property_subtype(prop), &subtype_id);
      sorted.emplace_back(std::string(type_id) + "\x1f" + subtype_id, RNA_property_identifier(prop));
    }
    RNA_STRUCT_END;
    std::stable_sort(sorted.begin(), sorted.end(), [](const auto &a, const auto &b) {
      return a.first < b.first;
    });
    for (const auto &entry : sorted) {
      paths.push_back(entry.second);
    }
  }
  else {
    PointerRNA ptr = resolve_data(roots, rd.prop);
    if (ptr.data == nullptr) {
      ptr = data;
    }
    /* A modifier's or a constraint's own settings, not those every modifier or constraint has:
     * the card's header shows those (name, fold, show toggles, enabled), and the constraints'
     * description places their spaces and influence where Blender's panels have them. */
    StructRNA *base = RNA_struct_is_a(ptr.type, RNA_Constraint) ? RNA_Constraint :
                      RNA_struct_is_a(ptr.type, RNA_Modifier)   ? RNA_Modifier :
                      RNA_struct_is_a(ptr.type, RNA_ShaderFx)   ? RNA_ShaderFx :
                                                                  nullptr;
    RNA_STRUCT_BEGIN (&ptr, prop) {
      const int flag = RNA_property_flag(prop);
      if (flag & PROP_HIDDEN) {
        continue;
      }
      if (base && ptr.type != base &&
          RNA_struct_type_find_property(base, RNA_property_identifier(prop)))
      {
        continue;
      }
      const PropertyType type = RNA_property_type(prop);
      if (ELEM(type, PROP_COLLECTION) || STREQ(RNA_property_identifier(prop), "rna_type")) {
        continue;
      }
      /* An operator's settings beside its file selector (the native Save sheet): the file it is
       * given is the selector's own, and Blender's File Browser hides these four from its
       * operator panel too (`file_panel_operator`, file_panels.cc). */
      if (RNA_struct_is_a(ptr.type, RNA_OperatorProperties) &&
          (StringRef(RNA_property_identifier(prop)) == "filepath" ||
           StringRef(RNA_property_identifier(prop)) == "files" ||
           StringRef(RNA_property_identifier(prop)) == "directory" ||
           StringRef(RNA_property_identifier(prop)) == "filename"))
      {
        continue;
      }
      if (type == PROP_POINTER) {
        StructRNA *ptype = RNA_property_pointer_type(&ptr, prop);
        if (ptype == nullptr || !RNA_struct_is_ID(ptype)) {
          continue;
        }
      }
      if (!RNA_property_editable(&ptr, prop)) {
        continue;
      }
      paths.push_back(RNA_property_identifier(prop));
    }
    RNA_STRUCT_END;
  }
  /* The node group's panels as sub-sections, in the interface's order, nested as there, open or
   * closed as the group says until the user toggles one (as `geometry_nodes_caller_ui.cc` lays
   * them out). A panel's toggle input is its first row (not in its header, for now). */
  std::map<const bNodeTreeInterfacePanel *, SKSection *> panel_sections;
  std::function<SKSection *(const bNodeTreeInterfacePanel *)> section_for =
      [&](const bNodeTreeInterfacePanel *panel) -> SKSection * {
    if (panel == nullptr || panel == root_panel || tree_interface == nullptr) {
      return section;
    }
    if (auto it = panel_sections.find(panel); it != panel_sections.end()) {
      return it->second;
    }
    SKSection *parent = section_for(tree_interface->root_panel.find_parent_recursive(panel->item));
    NSString *identifier = ns(key + "/panel/" + std::to_string(panel->identifier));
    SKSection *sub = [[SKSection alloc] initWithTitle:ns(panel->name().c_str())
                                           identifier:identifier];
    sub.subsection = YES;
    /* Open or closed as Blender keeps it: the modifier's own `properties.panels.open_<the
     * panel's identifier>`, which Blender's layout panel is bound to (`node_caller_ui.cc`,
     * `draw_interface_panel_as_panel`). Without that property (not a Nodes modifier's
     * properties): the group's default, remembered until the next file load. */
    const Binding panel_open = resolve_property(
        roots, data, "properties.panels.open_" + std::to_string(panel->identifier), -1);
    if (panel_open.valid()) {
      sub.expanded = get_bool(panel_open, -1);
      __weak SHPanelHost *weak_host = self;
      const HeldBinding held = hold(panel_open);
      sub.onToggle = ^(SKSection *, BOOL expanded) {
        host_run(weak_host, nullptr, [held, expanded](bContext *C2) {
          if (const std::optional<Binding> b = binding_now(C2, held)) {
            set_bool(C2, *b, -1, expanded);
          }
        });
      };
    }
    else {
      NSNumber *open = open_states()[identifier];
      sub.expanded = open ? open.boolValue : !(panel->flag & NODE_INTERFACE_PANEL_DEFAULT_CLOSED);
      sub.onToggle = ^(SKSection *s, BOOL expanded) {
        open_states()[s.identifier] = @(expanded);
      };
    }
    [parent addRow:sub];
    panel_sections[panel] = sub;
    return sub;
  };
  const bool relative = rd.prop.empty() ||
                        ELEM(rd.prop, "custom", "nodes_inputs", "compositor_inputs", "last_operator",
                             "theme");
  /* Adjust Last Operation: its settings are laid out where the operator ran, as Blender's redo
   * panel draws in that area, so an enum's item function gets that context (the active object's
   * modifier types, the editor's own choices). */
  std::optional<ContextScope> redo_scope;
  if (rd.prop == "last_operator") {
    redo_scope.emplace(C);
    redo_context_set(C);
  }
  for (const std::string &path : paths) {
    auto generated = std::make_unique<RowDesc>();
    generated->kind = RowKind::Property;
    generated->prop = relative ? path : rd.prop + "." + path;
    if (rd.prop == "custom") {
      generated->text = path.substr(2, path.size() - 4);
    }
    if (auto it = labels.find(path); it != labels.end()) {
      generated->text = it->second;
    }
    if (expanded_menus.count(path)) {
      generated->expand = true;
    }
    if (auto it = attribute_toggles.find(path); it != attribute_toggles.end()) {
      TrailingDesc toggle;
      toggle.prop = it->second;
      toggle.icon_on = "SPREADSHEET";
      toggle.icon_off = "SPREADSHEET";
      toggle.enum_on = int(nodes::GeometryNodesInputType::Attribute);
      toggle.enum_off = int(nodes::GeometryNodesInputType::Value);
      generated->trailing.push_back(toggle);
    }
    const RowDesc *desc_ptr = generated.get();
    _auto_descs.push_back(std::move(generated));
    UIView *row = [self sk_buildRow:*desc_ptr
                               data:rows_data
                            context:C
                              roots:roots
                                key:key + "/auto/" + path];
    if (row) {
      if (inactive.count(path)) {
        row.alpha = 0.45;
        row.accessibilityHint = @"Not used with the current settings";
      }
      auto panel = row_panels.find(path);
      [(panel != row_panels.end() ? section_for(panel->second) : section) addRow:row];
    }
    /* A custom property's Edit and Remove buttons (`rna_prop_ui.draw`), on the object or the
     * collection (the context path Blender's operators take for it). */
    const char *custom_path = !data.owner_id                       ? nullptr :
                              GS(data.owner_id->name) == ID_OB     ? "object" :
                              GS(data.owner_id->name) == ID_GR     ? "collection" :
                                                                     nullptr;
    if (rd.prop == "custom" && custom_path) {
      const std::string name = path.substr(2, path.size() - 4);
      for (const char *idname : {"wm.properties_edit", "wm.properties_remove"}) {
        auto op = std::make_unique<RowDesc>();
        op->kind = RowKind::Operator;
        op->op = idname;
        op->text = std::string(STREQ(idname, "wm.properties_edit") ? "Edit " : "Remove ") + name;
        op->icon = STREQ(idname, "wm.properties_edit") ? "PREFERENCES" : "X";
        op->op_props.emplace_back("data_path", std::string("'") + custom_path + "'");
        op->op_props.emplace_back("property_name", "'" + name + "'");
        const RowDesc *op_ptr = op.get();
        _auto_descs.push_back(std::move(op));
        if (UIView *button = [self sk_buildRow:*op_ptr
                                          data:rows_data
                                       context:C
                                         roots:roots
                                           key:key + "/auto/" + path + "/op"])
        {
          [section addRow:button];
        }
      }
    }
  }
}

/** A list row, as Blender's list panels draw one (`template_list` and the column of buttons
 * beside it: add, remove the active item, the specials menu, move up and down): the kit's list
 * (a tap makes an item active, a double tap renames it, a hold and drag moves it, by Blender's
 * move operator; a hold and lift: Rename, Delete), the row toggles at each item's end. */
- (UIView *)sk_buildListRow:(const RowDesc &)rd
                       data:(const PointerRNA &)data
                    context:(bContext *)C
                      roots:(const Roots &)roots
{
  const ListDesc &ld = rd.list;
  ListRowState s;
  s.desc = &rd;
  s.data_key = keys::Data::of(data);
  if (!s.data_key) {
    s.data_unkeyed = data;
  }
  s.target = op_target(data, _building_each_context);
  list_rebind(C, roots, s);
  int active = -1;
  const std::vector<ListEntry> entries = list_entries(C, roots, s, &active);
  SKListView *list = [[SKListView alloc] init];
  list.items = list_items(s, entries);
  list.activeIdentifier = active >= 0 ? [NSString stringWithFormat:@"%d", active] : nil;
  list.visibleRows = ld.rows > 0 ? ld.rows : (active >= 0 && !entries.empty() ? 5 : 3);
  list.allowsReorder = !ld.move.empty() && ld.children.empty();
  list.allowsRename = YES;
  /* Its name (VoiceOver): the row's text (the panel's name; "-" is no text), else the
   * collection's. */
  if (!rd.text.empty() && rd.text != "-") {
    list.accessibilityLabel = ns(rd.text);
  }
  else if (s.collection.valid()) {
    list.accessibilityLabel = ns(std::string(RNA_property_ui_name(s.collection.prop)));
  }
  const size_t list_index = _list_rows.size();
  __weak SHPanelHost *weak_self = self;
  __weak SKListView *weak_list = list;
  list.onActivate = ^(SKListItem *item) {
    [weak_self sk_listActivate:list_index index:item.identifier.intValue];
  };
  list.onRename = ^BOOL(SKListItem *item, NSString *name) {
    [weak_self sk_listRename:list_index index:item.identifier.intValue name:name];
    return YES;
  };
  list.onToggle = ^(SKListItem *item, SKListToggle *toggle) {
    [weak_self sk_listToggle:list_index index:item.identifier.intValue toggle:toggle.identifier];
  };
  list.onMove = ^(SKListItem *item, NSInteger to, SKListItem *) {
    [weak_self sk_listMove:list_index index:item.identifier.intValue to:to];
  };
  list.onExpand = ^(SKListItem *item, BOOL expanded) {
    [weak_self sk_listExpand:list_index index:item.identifier.intValue expanded:expanded];
  };
  const bool can_remove = !ld.remove.empty();
  list.rowMenuItems = ^NSArray<SKEnumItem *> *(SKListItem *) {
    NSMutableArray<SKEnumItem *> *menu = [NSMutableArray
        arrayWithObject:[SKEnumItem itemWithIdentifier:@"rename" name:@"Rename" icon:nil]];
    if (can_remove) {
      [menu addObject:[SKEnumItem itemWithIdentifier:@"delete" name:@"Delete" icon:@"X"]];
    }
    return menu;
  };
  list.onRowMenuPick = ^(SKListItem *item, SKEnumItem *pick) {
    if ([pick.identifier isEqualToString:@"rename"]) {
      [weak_list beginRenamingItem:item];
    }
    else if ([pick.identifier isEqualToString:@"delete"]) {
      [weak_self sk_listRemove:list_index index:item.identifier.intValue];
    }
  };
  s.view = list;
  for (const ListEntry &e : entries) {
    s.order.push_back(e.index);
    s.paths.push_back(e.path);
  }
  s.stamp = list_stamp(entries, active);
  _list_rows.push_back(std::move(s));

  /* Blender's column beside the list. */
  NSMutableArray<UIView *> *column = [NSMutableArray array];
  auto button = [&](NSString *icon, NSString *name, void (^action)(void)) {
    SKButton *b = [SKButton buttonWithTitle:nil icon:icon style:SKButtonStyleBareIcon];
    b.accessibilityLabel = name;
    b.tooltip = name;
    [b addAction:[UIAction actionWithHandler:^(UIAction *) {
         action();
       }]
        forControlEvents:UIControlEventPrimaryActionTriggered];
    [b.widthAnchor constraintEqualToConstant:44.0].active = YES;
    [b.heightAnchor constraintEqualToConstant:44.0].active = YES;
    [column addObject:b];
  };
  const std::string add = ld.add, remove = ld.remove, menu = ld.menu, move = ld.move,
                    move_prop = ld.move_prop;
  const OpTarget target = op_target(data, _building_each_context);
  const std::vector<std::pair<std::string, std::string>> add_props = ld.add_props,
                                                         remove_props = ld.remove_props;
  if (!add.empty()) {
    button(@"ADD", @"Add", ^{
      [weak_self sk_runOperator:add props:add_props target:target];
    });
  }
  if (can_remove) {
    button(@"REMOVE", @"Remove", ^{
      [weak_self sk_runOperator:remove props:remove_props target:target];
    });
  }
  if (!menu.empty()) {
    button(@"DOWNARROW_HLT", @"More", ^{
      [weak_self sk_runOperator:"WM_OT_call_menu"
                          props:{{"name", "'" + menu + "'"}}
                         target:target];
    });
  }
  if (!move.empty()) {
    button(@"TRIA_UP", @"Move Up", ^{
      [weak_self sk_runOperator:move props:{{move_prop, "'UP'"}} target:target];
    });
    button(@"TRIA_DOWN", @"Move Down", ^{
      [weak_self sk_runOperator:move props:{{move_prop, "'DOWN'"}} target:target];
    });
  }
  UIStackView *side = [[UIStackView alloc] initWithArrangedSubviews:column];
  side.axis = UILayoutConstraintAxisVertical;
  side.alignment = UIStackViewAlignmentCenter;
  side.spacing = 0.0;
  UIView *spacer = [[UIView alloc] init];
  [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisVertical];
  [side addArrangedSubview:spacer];
  [list setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
  [side setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
  UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ list, side ]];
  row.axis = UILayoutConstraintAxisHorizontal;
  row.alignment = UIStackViewAlignmentTop;
  row.spacing = 4.0;
  return row;
}

- (ListRowState *)sk_list:(size_t)list_index
{
  return list_index < _list_rows.size() ? &_list_rows[list_index] : nullptr;
}

/** A tap on an item: it becomes the active one (one undo step, as Blender's list). */
- (void)sk_listActivate:(size_t)list_index index:(int)index
{
  const ListRowState *s = [self sk_list:list_index];
  if (s != nullptr && !s->active_ptrs.empty()) {
    /* A tree: the item becomes the active one of its type (a layer or a layer group). */
    const Binding collection = s->collection;
    const std::string children = s->desc->list.children;
    const std::vector<int> path = list_path(*s, index);
    const std::vector<Binding> ptrs = s->active_ptrs;
    host_run(self, nullptr, [collection, children, path, ptrs](bContext *C) {
      PointerRNA item;
      if (!list_item_by_path(collection, children, path, &item)) {
        return;
      }
      for (const Binding &b : ptrs) {
        if (!b.valid() || RNA_property_type(b.prop) != PROP_POINTER) {
          continue;
        }
        PointerRNA owner = b.ptr;
        if (RNA_struct_is_a(item.type, RNA_property_pointer_type(&owner, b.prop))) {
          if (set_pointer(C, b, item)) {
            finish_edit(C, b, -1);
          }
          break;
        }
      }
    });
    return;
  }
  if (s == nullptr || !s->active.valid()) {
    return;
  }
  const Binding b = s->active;
  host_run(self, nullptr, [h = hold(b), index](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
    set_number(C, b, -1, index);
    finish_edit(C, b, -1);
  });
}

/** A tree item opened or closed: its own flag (`is_expanded`), as Blender's tree view keeps it. */
- (void)sk_listExpand:(size_t)list_index index:(int)index expanded:(BOOL)expanded
{
  const ListRowState *s = [self sk_list:list_index];
  if (s == nullptr || s->desc->list.expanded.empty()) {
    return;
  }
  const Binding collection = s->collection;
  const std::string children = s->desc->list.children, prop = s->desc->list.expanded;
  const std::vector<int> path = list_path(*s, index);
  const bool open = expanded;
  host_run(self, nullptr, [collection, children, prop, path, open](bContext *C) {
    PointerRNA item;
    if (!list_item_by_path(collection, children, path, &item)) {
      return;
    }
    const Binding b = resolve_property(Roots(), item, prop, -1);
    if (b.valid()) {
      set_bool(C, b, -1, open);
    }
  });
}

- (void)sk_listRename:(size_t)list_index index:(int)index name:(NSString *)name
{
  const ListRowState *s = [self sk_list:list_index];
  if (s == nullptr) {
    return;
  }
  const Binding collection = s->collection;
  const std::string text = name.UTF8String ?: "";
  const std::string children = s->desc->list.children;
  const std::vector<int> path = list_path(*s, index);
  host_run(self, nullptr, [collection, children, path, text](bContext *C) {
    PointerRNA item;
    if (!list_item_by_path(collection, children, path, &item)) {
      return;
    }
    const Binding b = resolve_property(Roots(), item, "name", -1);
    if (b.valid()) {
      set_string(C, b, text);
      finish_edit(C, b, -1);
    }
  });
}

/** An item's toggle: its own setting flipped, or the item marked (the render color attribute,
 * by Blender's operator with its name when the description gives one). */
- (void)sk_listToggle:(size_t)list_index index:(int)index toggle:(NSString *)toggle_id
{
  const ListRowState *s = [self sk_list:list_index];
  if (s == nullptr) {
    return;
  }
  const ListDesc &ld = s->desc->list;
  const Binding collection = s->collection;
  const std::string children = ld.children;
  const std::vector<int> path = list_path(*s, index);
  if ([toggle_id isEqualToString:@"mark"]) {
    if (!ld.index_toggle_op.empty()) {
      PointerRNA item;
      if (list_item_by_path(collection, children, path, &item)) {
        [self sk_runOperator:ld.index_toggle_op
                       props:{{"name", "'" + pointer_name(item) + "'"}}
                      target:s->target];
      }
    }
    else if (s->index_prop.valid()) {
      const Binding b = s->index_prop;
      host_run(self, nullptr, [h = hold(b), index](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
        set_number(C, b, -1, index);
        finish_edit(C, b, -1);
      });
    }
    return;
  }
  const size_t k = size_t([toggle_id substringFromIndex:1].integerValue);
  if (k >= ld.toggles.size()) {
    return;
  }
  const TrailingDesc t = ld.toggles[k];
  if (!t.op.empty()) {
    /* A button: Blender's operator with the item's (and the list owner's) name, as its panel's
     * own button sets them (a bone's collection row: `armature.collection_unassign_named`). */
    PointerRNA item;
    if (!list_item_by_path(collection, children, path, &item)) {
      return;
    }
    auto props = t.op_props;
    for (auto &kv : props) {
      if (kv.second == "'@item'") {
        kv.second = "'" + pointer_name(item) + "'";
      }
      else if (kv.second == "'@owner'") {
        kv.second = "'" + pointer_name(collection.ptr) + "'";
      }
    }
    [self sk_runOperator:t.op props:props target:s->target];
    return;
  }
  host_run(self, nullptr, [collection, children, path, t](bContext *C) {
    PointerRNA item;
    if (!list_item_by_path(collection, children, path, &item)) {
      return;
    }
    const Binding b = resolve_property(Roots(), item, t.prop, t.index);
    if (!b.valid()) {
      return;
    }
    if (!t.enum_on_id.empty()) {
      /* An enum's toggle: the other identifier (Link: Object <-> Data). */
      PointerRNA p = b.ptr;
      const char *id = nullptr;
      RNA_property_enum_identifier(C, &p, b.prop, RNA_property_enum_get(&p, b.prop), &id);
      const std::string &next = (id && t.enum_on_id == id) ? t.enum_off_id : t.enum_on_id;
      int value = 0;
      if (RNA_property_enum_value(C, &p, b.prop, next.c_str(), &value)) {
        set_enum(C, b, value);
        finish_edit(C, b, -1);
      }
      return;
    }
    set_bool(C, b, t.index, !get_bool(b, t.index));
    finish_edit(C, b, t.index);
  });
}

/** An item dragged to another place: made active, then moved one step at a time by Blender's
 * move operator (as many Move Up or Move Down as places). */
- (void)sk_listMove:(size_t)list_index index:(int)index to:(NSInteger)to
{
  const ListRowState *s = [self sk_list:list_index];
  if (s == nullptr || s->desc->list.move.empty()) {
    return;
  }
  const auto it = std::find(s->order.begin(), s->order.end(), index);
  if (it == s->order.end()) {
    return;
  }
  const int delta = int(to) - int(it - s->order.begin());
  if (delta == 0) {
    return;
  }
  const std::string move = s->desc->list.move;
  const std::string move_prop = s->desc->list.move_prop;
  [self sk_listActivate:list_index index:index];
  for (int k = 0; k < std::abs(delta); k++) {
    [self sk_runOperator:move
                   props:{{move_prop, delta < 0 ? "'UP'" : "'DOWN'"}}
                  target:s->target];
  }
}

- (void)sk_listRemove:(size_t)list_index index:(int)index
{
  const ListRowState *s = [self sk_list:list_index];
  if (s == nullptr || s->desc->list.remove.empty()) {
    return;
  }
  const std::string remove = s->desc->list.remove;
  const std::vector<std::pair<std::string, std::string>> props = s->desc->list.remove_props;
  [self sk_listActivate:list_index index:index];
  [self sk_runOperator:remove props:props target:s->target];
}

/** A data-block picker's New: Blender's operator (`material.new`, `texture.new`) run as its
 * button runs it in this editor, then what it made assigned to the picker's property (one undo
 * step for the assignment, as Blender's button gives). */
- (void)sk_idNew:(size_t)row_index
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr || live->desc == nullptr || live->desc->id_new.empty()) {
    return;
  }
  const Binding b = live->binding;
  const std::string op = live->desc->id_new;
  __weak SHPanelHost *weak_host = self;
  door::run([self sk_where], [h = hold(b), op, weak_host](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
    SHPanelHost *host = weak_host;
    wmOperatorType *ot = WM_operatortype_find(op.c_str(), true);
    if (host == nil || ot == nullptr || !b.valid()) {
      return;
    }
    PointerRNA owner = b.ptr;
    StructRNA *type = RNA_property_pointer_type(&owner, b.prop);
    const short code = type ? RNA_type_to_ID_code(type) : 0;
    ListBaseT<ID> *lb = code ? which_libbase(CTX_data_main(C), code) : nullptr;
    if (lb == nullptr) {
      return;
    }
    std::set<const ID *> before;
    for (ID &id : *lb) {
      before.insert(&id);
    }
    {
      /* (In the host's region: the door set it.) A scene effect's New acts on its own card's effect (Blender's panel context "effect";
       * without it the operator takes the active effect). */
      Vector<std::unique_ptr<bContextStore>> stores;
      const bContextStore *prev_store = CTX_store_get(C);
      if (RNA_struct_is_a(owner.type, RNA_SceneCompositorEffect)) {
        CTX_store_set(C, CTX_store_add(stores, "effect", &owner));
      }
      door::operator_call(C, ot, false);
      CTX_store_set(C, prev_store);
    }
    ID *made = nullptr;
    for (ID &id : *lb) {
      if (!before.count(&id)) {
        made = &id;
      }
    }
    if (made) {
      if (set_pointer(C, b, RNA_id_pointer_create(made))) {
        finish_edit(C, b, -1);
      }
    }
  });
}

/** A material's, world's or light's shader, as Blender's Surface, Volume and Displacement
 * panels show it
 * (`panel_node_draw`, `template_node_view`): the node linked to the material output's input, by
 * name, then its inputs in the node's order: a value where nothing is linked (the socket's own
 * value: a color, a factor, a vector), "<input>: <node>" where a node is linked; the node's own
 * panels (Principled BSDF's Subsurface, Specular, Transmission...) as foldable sub-sections,
 * closed as the node declares them. Choosing another node, or linking one to an input, stays in
 * the Shader Editor for now. */
- (void)sk_addNodeViewRowsTo:(SKSection *)section
                        desc:(const RowDesc &)rd
                        data:(const PointerRNA &)data
                     context:(bContext *)C
                       roots:(const Roots &)roots
                         key:(const std::string &)key
{
  const std::string input_name = rd.prop.substr(strlen("node_view:"));
  bNodeTree *ntree = nullptr;
  if (data.data && RNA_struct_is_a(data.type, RNA_Material)) {
    ntree = static_cast<Material *>(data.data)->nodetree;
  }
  else if (data.data && RNA_struct_is_a(data.type, RNA_World)) {
    ntree = static_cast<World *>(data.data)->nodetree; /* (The World tab's Surface, Volume.) */
  }
  else if (data.data && RNA_struct_is_a(data.type, RNA_Light)) {
    ntree = static_cast<Light *>(data.data)->nodetree; /* (A light's Nodes panel.) */
  }
  /* The output Blender's panel uses: Cycles' while the engine is Cycles, else EEVEE's (an
   * output for All serves both). */
  const int target = roots.engine == "CYCLES" ? SHD_OUTPUT_CYCLES : SHD_OUTPUT_EEVEE;
  bNode *output = ntree ? ntreeShaderOutputNode(ntree, target) : nullptr;
  if (output == nullptr) {
    [section addRow:[self sk_placeholder:@"No output node"]];
    return;
  }
  ntree->ensure_topology_cache();
  const bNodeSocket *input = nullptr;
  for (const bNodeSocket *s : output->input_sockets()) {
    if (s->is_available() && input_name == s->name) {
      input = s;
      break;
    }
  }
  if (input == nullptr) {
    [section addRow:[self sk_placeholder:@"Incompatible output node"]];
    return;
  }
  if (!input->is_directly_linked()) {
    [section addRow:[self sk_placeholder:@"None"]];
    return;
  }
  const bNode &node = input->directly_linked_sockets()[0]->owner_node();
  auto label_row = [&](const std::string &text) -> UIView * {
    auto d = std::make_unique<RowDesc>();
    d->kind = RowKind::Label;
    d->text = text;
    const RowDesc *p = d.get();
    _auto_descs.push_back(std::move(d));
    return [self sk_buildRow:*p data:data context:C roots:roots key:key + "/label/" + text];
  };
  if (UIView *name = label_row(bke::node_label(*ntree, node))) {
    [section addRow:name];
  }
  std::map<const nodes::PanelDeclaration *, SKSection *> panels;
  std::function<SKSection *(const nodes::PanelDeclaration *)> section_for =
      [&](const nodes::PanelDeclaration *panel) -> SKSection * {
    if (panel == nullptr) {
      return section;
    }
    if (auto it = panels.find(panel); it != panels.end()) {
      return it->second;
    }
    SKSection *parent = section_for(panel->parent_panel);
    const std::string title(panel->name.c_str());
    NSString *identifier = ns(key + "/ndpanel/" + title);
    SKSection *sub = [[SKSection alloc] initWithTitle:ns(title) identifier:identifier];
    sub.subsection = YES;
    /* Open or closed as Blender keeps it: a layout panel's state in the Panel the node view is
     * drawn in, by the name Blender's own node view gives it (`node_templates.cc`: the tree's
     * name, the node's identifier, the panel's; `Layout::panel` ->
     * `BKE_panel_layout_panel_state_ensure`). Read from the Panel when Blender has one for the
     * section and it knows this name; else the declaration's default. A tap writes it, the
     * Panel made by Blender's own lines when it is not there (#blender_panel_ensure). */
    const std::string section_id = key.substr(0, key.find('/'));
    const std::string blender_panel = [self panelIdFor:section_id];
    const std::string state_name = std::string(ntree->id.name) + "_" +
                                   std::to_string(node.identifier) + "_" +
                                   std::to_string(panel->identifier);
    const bool default_closed = panel->default_collapsed;
    PanelType *panel_type = blender_panel_type(self.region, blender_panel);
    if (panel_type != nullptr) {
      bool is_open = !default_closed;
      if (Panel *blender = blender_panel_find(self.region, panel_type)) {
        for (LayoutPanelState &state : blender->layout_panel_states) {
          if (state_name == state.idname) {
            is_open = (state.flag & LAYOUT_PANEL_STATE_FLAG_OPEN) != 0;
          }
        }
      }
      sub.expanded = is_open;
      std::vector<std::string> earlier = _blender_panels_built;
      while (!earlier.empty() && earlier.back() == blender_panel) {
        earlier.pop_back();
      }
      __weak SHPanelHost *weak_host = self;
      sub.onToggle = ^(SKSection *, BOOL expanded) {
        host_run(weak_host, nullptr,
                 [weak_host, blender_panel, earlier, state_name, default_closed, expanded](bContext *) {
                   SHPanelHost *strong = weak_host;
                   if (strong == nil || strong.region == nullptr) {
                     return;
                   }
                   PanelType *pt = blender_panel_type(strong.region, blender_panel);
                   if (pt == nullptr) {
                     return;
                   }
                   Panel *blender = blender_panel_ensure(strong.region, pt, earlier);
                   LayoutPanelState *state = BKE_panel_layout_panel_state_ensure(
                       blender, state_name, default_closed);
                   SET_FLAG_FROM_TEST(state->flag, expanded, LAYOUT_PANEL_STATE_FLAG_OPEN);
                 });
      };
    }
    else {
      NSNumber *open = open_states()[identifier];
      sub.expanded = open ? open.boolValue : !default_closed;
      sub.onToggle = ^(SKSection *s, BOOL expanded) {
        open_states()[s.identifier] = @(expanded);
      };
    }
    [parent addRow:sub];
    panels[panel] = sub;
    return sub;
  };
  for (const bNodeSocket *socket : node.input_sockets()) {
    if (!socket->is_available() || !socket->is_visible()) {
      continue;
    }
    const nodes::SocketDeclaration *sd = socket->runtime->declaration;
    UIView *row = nil;
    if (socket->is_directly_linked()) {
      const bNode &from = socket->directly_linked_sockets()[0]->owner_node();
      row = label_row(std::string(socket->name) + ": " + bke::node_label(*ntree, from));
    }
    else {
      PointerRNA sock_ptr = RNA_pointer_create_discrete(
          &ntree->id, RNA_NodeSocket, const_cast<bNodeSocket *>(socket));
      if ((sd && sd->hide_value) || !RNA_struct_find_property(&sock_ptr, "default_value")) {
        continue;
      }
      auto d = std::make_unique<RowDesc>();
      d->kind = RowKind::Property;
      d->prop = "default_value";
      d->text = socket->name;
      const RowDesc *p = d.get();
      _auto_descs.push_back(std::move(d));
      row = [self sk_buildRow:*p
                         data:sock_ptr
                      context:C
                        roots:roots
                          key:key + "/socket/" + socket->identifier];
    }
    if (row) {
      [section_for(sd ? sd->parent : nullptr) addRow:row];
    }
  }
}

/** A colour ramp, as Blender's `template_color_ramp`: the kit's ramp (tap a stop to make it
 * active, drag it, hold the track to add one, hold a stop for its menu: delete, flip,
 * distribute, reset), the active stop's position and colour (the picker as a popover from the
 * swatch), then the ramp's Color Mode, Interpolation and Hue Interpolation. Every change is
 * written as it happens; one undo step when a gesture ends. */
- (UIView *)sk_buildRampRow:(const RowDesc &)rd
                       data:(const PointerRNA &)data
                    context:(bContext *)C
                      roots:(const Roots &)roots
                        key:(const std::string &)key
{
  RampRow row;
  row.binding = resolve_property(roots, data, rd.prop, -1);
  ColorBand *band = ramp_band(row.binding);
  if (band == nullptr) {
    return nil;
  }
  const size_t index = _ramp_rows.size();
  __weak SHPanelHost *weak_self = self;
  SKColorRampModel *model = [[SKColorRampModel alloc] init];
  ramp_read(band, model);
  row.stamp = ramp_stamp(band);
  SKColorRamp *ramp = [[SKColorRamp alloc] init];
  ramp.model = model;
  ramp.accessibilityLabel = (rd.text.empty() || rd.text == "-") ? @"Color Ramp" : ns(rd.text);
  [ramp.heightAnchor constraintGreaterThanOrEqualToConstant:44.0].active = YES;
  [ramp addAction:[UIAction actionWithHandler:^(UIAction *) {
          [weak_self sk_ramp:index editing:YES];
        }]
      forControlEvents:UIControlEventEditingDidBegin];
  [ramp addAction:[UIAction actionWithHandler:^(UIAction *) {
          [weak_self sk_rampWrite:index finish:NO];
        }]
      forControlEvents:UIControlEventValueChanged];
  [ramp addAction:[UIAction actionWithHandler:^(UIAction *) {
          [weak_self sk_rampWrite:index finish:YES];
          [weak_self sk_ramp:index editing:NO];
        }]
      forControlEvents:UIControlEventEditingDidEnd];
  row.view = ramp;
  __weak SKColorRampModel *weak_model = model;

  /* The active stop: Position and Color. */
  SKNumberField *position = [[SKNumberField alloc] init];
  position.label = @"Position";
  position.hardMin = 0.0;
  position.hardMax = 1.0;
  position.softMin = 0.0;
  position.softMax = 1.0;
  position.step = 1.0;
  position.precision = 3;
  position.accessibilityLabel = @"Active stop position";
  __weak SKNumberField *weak_position = position;
  [position addAction:[UIAction actionWithHandler:^(UIAction *) {
              SKColorRampModel *m = weak_model;
              if (m && m.activeIndex >= 0) {
                m.activeIndex = [m moveStopAtIndex:m.activeIndex toPosition:weak_position.value];
                [weak_self sk_rampWrite:index finish:NO];
              }
            }]
      forControlEvents:UIControlEventValueChanged];
  [position addAction:[UIAction actionWithHandler:^(UIAction *) {
              [weak_self sk_rampWrite:index finish:YES];
            }]
      forControlEvents:UIControlEventEditingDidEnd];
  SKColorSwatch *color = [[SKColorSwatch alloc] init];
  color.showsAlpha = YES;
  color.accessibilityLabel = @"Active stop color";
  __weak SKColorSwatch *weak_color = color;
  [color addAction:[UIAction actionWithHandler:^(UIAction *) {
           [SKColorPicker presentFromSwatch:weak_color];
         }]
      forControlEvents:UIControlEventPrimaryActionTriggered];
  [color addAction:[UIAction actionWithHandler:^(UIAction *) {
           SKColorRampModel *m = weak_model;
           if (m && m.activeIndex >= 0) {
             [m setColor:weak_color.color forStopAtIndex:m.activeIndex];
             [weak_self sk_rampWrite:index finish:NO];
           }
         }]
      forControlEvents:UIControlEventValueChanged];
  [color addAction:[UIAction actionWithHandler:^(UIAction *) {
           [weak_self sk_rampWrite:index finish:YES];
         }]
      forControlEvents:UIControlEventEditingDidEnd];
  row.position = position;
  row.color = color;
  UIStackView *stop = [[UIStackView alloc] initWithArrangedSubviews:@[ position, color ]];
  stop.axis = UILayoutConstraintAxisHorizontal;
  stop.distribution = UIStackViewDistributionFillEqually;
  stop.spacing = 8.0;
  NSMutableArray<UIView *> *parts = [NSMutableArray arrayWithObjects:ramp, stop, nil];

  /* The ramp's modes: ordinary rows on the ColorRamp. */
  PointerRNA owner = row.binding.ptr;
  const PointerRNA ramp_ptr = RNA_property_pointer_get(&owner, row.binding.prop);
  _ramp_rows.push_back(std::move(row));
  for (const char *prop : {"color_mode", "interpolation", "hue_interpolation"}) {
    auto d = std::make_unique<RowDesc>();
    d->kind = RowKind::Property;
    d->prop = prop;
    const RowDesc *p = d.get();
    _auto_descs.push_back(std::move(d));
    if (UIView *v = [self sk_buildRow:*p
                                 data:ramp_ptr
                              context:C
                                roots:roots
                                  key:key + "/ramp/" + prop])
    {
      [parts addObject:v];
    }
  }
  UIStackView *card = [[UIStackView alloc] initWithArrangedSubviews:parts];
  card.axis = UILayoutConstraintAxisVertical;
  card.spacing = 8.0;
  [self sk_rampFieldsFor:index];
  return card;
}

- (void)sk_ramp:(size_t)index editing:(BOOL)editing
{
  if (index < _ramp_rows.size()) {
    _ramp_rows[index].editing = editing;
  }
  [self sk_rampFieldsFor:index];
}

- (void)sk_rampWrite:(size_t)index finish:(BOOL)finish
{
  if (index >= _ramp_rows.size()) {
    return;
  }
  RampRow &row = _ramp_rows[index];
  const RampSnapshot snapshot = ramp_snapshot(row.view.model);
  const Binding b = row.binding;
  const bool push = finish;
  host_run(self, push ? nullptr : (__bridge const void *)row.view, [h = hold(b), snapshot, push](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
    ColorBand *band = ramp_band(b);
    if (band == nullptr) {
      return;
    }
    ramp_write(band, snapshot);
    PointerRNA ptr = b.ptr;
    RNA_property_update(C, &ptr, b.prop);
    if (push) {
      finish_edit(C, b, -1);
    }
  });
  row.stamp.clear(); /* (Our own write: the next read is the new baseline.) */
  [self sk_rampFieldsFor:index];
}

/** The active stop's fields from the model. */
- (void)sk_rampFieldsFor:(size_t)index
{
  if (index >= _ramp_rows.size()) {
    return;
  }
  RampRow &row = _ramp_rows[index];
  SKColorRampStop *stop = row.view.model.activeStop;
  row.position.enabled = stop != nil;
  row.color.enabled = stop != nil;
  if (stop) {
    if (!row.position.dragging && !row.position.typedEditing) {
      row.position.value = stop.position;
    }
    row.color.color = stop.color;
  }
}

/** Ramps changed elsewhere (undo, another editor): read again. */
- (void)sk_refreshRamps
{
  for (size_t i = 0; i < _ramp_rows.size(); i++) {
    RampRow &row = _ramp_rows[i];
    ColorBand *band = ramp_band(row.binding);
    if (row.editing || band == nullptr) {
      continue;
    }
    const std::string stamp = ramp_stamp(band);
    if (row.stamp.empty()) {
      row.stamp = stamp;
      continue;
    }
    if (stamp != row.stamp) {
      row.stamp = stamp;
      ramp_read(band, row.view.model);
      [row.view setNeedsDisplay];
      [self sk_rampFieldsFor:i];
    }
  }
}

/** A palette, as Blender's `template_palette`: its colours as swatches (the active one marked as
 * Blender marks it); a tap paints with the colour (Blender's own click: the palette's active
 * colour, then the brush colour, unified or the brush's, or the active gradient stop); a hold
 * edits the palette colour itself (Blender's Ctrl+click: the picker); Add and Remove are
 * Blender's (`palette.color_add` takes the brush colour, `palette.color_delete` the active one). */
- (UIView *)sk_buildPaletteRow:(const RowDesc &)rd
                          data:(const PointerRNA &)data
                       context:(bContext *)C
                         roots:(const Roots &)roots
                           key:(const std::string &)key
{
  PaletteRow row;
  row.binding = resolve_property(roots, data, rd.prop, -1);
  if (!row.binding.valid()) {
    return nil;
  }
  PointerRNA owner = row.binding.ptr;
  PointerRNA palette_ptr = RNA_property_pointer_get(&owner, row.binding.prop);
  if (palette_ptr.data == nullptr || !RNA_struct_is_a(palette_ptr.type, RNA_Palette)) {
    return nil;
  }
  const Palette *palette = static_cast<const Palette *>(palette_ptr.data);
  PropertyRNA *colors = RNA_struct_find_property(&palette_ptr, "colors");
  if (colors == nullptr) {
    return nil;
  }
  const size_t palette_index = _palette_rows.size();
  __weak SHPanelHost *weak_self = self;
  row.swatches = [NSMutableArray array];
  row.active = palette->active_color;
  int count = 0;
  RNA_PROP_BEGIN (&palette_ptr, item, colors) {
    const int color_index = count++;
    LiveRow live;
    live.key = key + "/palette/" + std::to_string(color_index);
    live.binding = Binding{item, RNA_struct_find_property(&item, "color"), -1};
    if (!live.binding.valid()) {
      continue;
    }
    live.info = prop_info(C, live.binding);
    float rgb[3] = {0, 0, 0};
    RNA_property_float_get_array_at_most(&item, live.binding.prop, rgb, 3);
    SKColorSwatch *swatch = [[SKColorSwatch alloc] init];
    swatch.color = [UIColor colorWithRed:rgb[0] green:rgb[1] blue:rgb[2] alpha:1.0];
    swatch.paletteActive = color_index == palette->active_color;
    swatch.accessibilityLabel = [NSString stringWithFormat:@"Palette color %d", color_index + 1];
    swatch.accessibilityHint = @"Paints with this color; hold to edit it";
    const size_t row_index = _rows.size();
    __weak SKColorSwatch *weak_swatch = swatch;
    [swatch addAction:[UIAction actionWithHandler:^(UIAction *) {
              [weak_self sk_paletteUse:palette_index color:color_index];
            }]
        forControlEvents:UIControlEventPrimaryActionTriggered];
    [swatch addAction:[UIAction actionWithHandler:^(UIAction *) {
              [weak_self sk_colorChanged:row_index swatch:weak_swatch finish:NO];
            }]
        forControlEvents:UIControlEventValueChanged];
    [swatch addAction:[UIAction actionWithHandler:^(UIAction *) {
              [weak_self sk_colorChanged:row_index swatch:weak_swatch finish:YES];
            }]
        forControlEvents:UIControlEventEditingDidEnd];
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc]
        initWithTarget:self
                action:@selector(sk_paletteHold:)];
    [swatch addGestureRecognizer:hold];
    [swatch.widthAnchor constraintEqualToConstant:44.0].active = YES;
    [swatch.heightAnchor constraintEqualToConstant:44.0].active = YES;
    live.controls = [NSMutableArray arrayWithObject:swatch];
    _rows.push_back(std::move(live));
    [row.swatches addObject:swatch];
  }
  RNA_PROP_END;
  row.count = count;
  NSArray<SKColorSwatch *> *swatches = [row.swatches copy];
  _palette_rows.push_back(std::move(row));

  /* As many 44 pt targets to a line as the row's width holds (#SHPaletteGrid), then Add and
   * Remove. */
  NSMutableArray<UIView *> *lines = [NSMutableArray array];
  if (swatches.count) {
    [lines addObject:[[SHPaletteGrid alloc] initWithItems:swatches]];
  }
  SKButton * (^button)(NSString *, NSString *, const char *) =
      ^SKButton *(NSString *icon, NSString *name, const char *op) {
        SKButton *b = [SKButton buttonWithTitle:nil icon:icon style:SKButtonStyleBareIcon];
        b.accessibilityLabel = name;
        b.tooltip = name;
        const std::string idname = op;
        [b addAction:[UIAction actionWithHandler:^(UIAction *) {
             [weak_self sk_runOperator:idname props:{} target:OpTarget()];
           }]
            forControlEvents:UIControlEventPrimaryActionTriggered];
        [b.widthAnchor constraintEqualToConstant:44.0].active = YES;
        [b.heightAnchor constraintEqualToConstant:44.0].active = YES;
        return b;
      };
  UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[
    button(@"ADD", @"Add Color", "PALETTE_OT_color_add"),
    button(@"REMOVE", @"Remove Color", "PALETTE_OT_color_delete"),
  ]];
  buttons.axis = UILayoutConstraintAxisHorizontal;
  buttons.spacing = 4.0;
  UIView *rest = [[UIView alloc] init]; /* (The buttons at the line's start, the rest empty.) */
  [rest setContentHuggingPriority:UILayoutPriorityDefaultLow
                          forAxis:UILayoutConstraintAxisHorizontal];
  [buttons addArrangedSubview:rest];
  [lines addObject:buttons];
  UIStackView *grid = [[UIStackView alloc] initWithArrangedSubviews:lines];
  grid.axis = UILayoutConstraintAxisVertical;
  grid.spacing = 6.0;
  grid.alignment = UIStackViewAlignmentFill; /* (The grid as wide as the row: its columns.) */
  return grid;
}

/** A hold on a palette swatch: Blender's Ctrl+click, the colour's own picker. */
- (void)sk_paletteHold:(UILongPressGestureRecognizer *)hold
{
  if (hold.state == UIGestureRecognizerStateBegan &&
      [hold.view isKindOfClass:SKColorSwatch.class])
  {
    [SKColorPicker presentFromSwatch:(SKColorSwatch *)hold.view];
  }
}

/** A tap on a palette colour, as Blender's (`interface_handlers.cc`, `do_but_COLOR` on release):
 * it becomes the palette's active colour, then the brush paints with it: the active gradient
 * stop while the brush uses a gradient, else the brush colour (`BKE_brush_color_set`: the
 * unified colour or the brush's), from sRGB for a gamma colour. */
- (void)sk_paletteUse:(size_t)palette_index color:(int)color_index
{
  if (palette_index >= _palette_rows.size()) {
    return;
  }
  const Binding b = _palette_rows[palette_index].binding;
  host_run(self, nullptr, [h = hold(b), color_index](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
    PointerRNA owner = b.ptr;
    PointerRNA palette_ptr = RNA_property_pointer_get(&owner, b.prop);
    Palette *palette = static_cast<Palette *>(palette_ptr.data);
    PropertyRNA *colors = palette ? RNA_struct_find_property(&palette_ptr, "colors") : nullptr;
    PointerRNA item;
    if (colors == nullptr ||
        !RNA_property_collection_lookup_int(&palette_ptr, colors, color_index, &item))
    {
      return;
    }
    palette->active_color = color_index;
    PropertyRNA *color_prop = RNA_struct_find_property(&item, "color");
    Paint *paint = BKE_paint_get_active_from_context(C);
    Brush *brush = paint ? BKE_paint_brush(paint) : nullptr;
    if (brush == nullptr || color_prop == nullptr) {
      WM_main_add_notifier(NC_BRUSH | NA_EDITED, nullptr);
      return;
    }
    float color[3] = {0, 0, 0};
    RNA_property_float_get_array_at_most(&item, color_prop, color, 3);
    if (RNA_property_subtype(color_prop) == PROP_COLOR_GAMMA) {
      IMB_colormanagement_srgb_to_scene_linear_v3(color, color);
    }
    if ((brush->flag & BRUSH_USE_GRADIENT) && brush->gradient) {
      float *target = &brush->gradient->data[brush->gradient->cur].r;
      target[0] = color[0];
      target[1] = color[1];
      target[2] = color[2];
      BKE_brush_tag_unsaved_changes(brush);
    }
    else {
      BKE_brush_color_set(paint, brush, float3(color[0], color[1], color[2]));
    }
    PointerRNA brush_ptr = RNA_id_pointer_create(&brush->id);
    PropertyRNA *brush_color = RNA_struct_find_property(&brush_ptr, "color");
    RNA_property_update(C, &brush_ptr, brush_color);
    finish_edit(C, Binding{brush_ptr, brush_color, -1}, -1);
  });
}

/** -=S=-: the tab's add-ons' panels, by add-on ("Fast64: 14 panels"), and the button that shows
 * the tab in Blender's layout with them. */
- (SKSection *)sk_addonPanelsSection
{
  SKSection *section = [[SKSection alloc] initWithTitle:@"Add-ons" identifier:@"sharit.addon_panels"];
  for (const AddonPanels &a : _addon_panels) {
    std::string name = addon_display_name(a.module);
    name += ": " + std::to_string(a.count) + (a.count == 1 ? " panel" : " panels");
    UILabel *label = [[UILabel alloc] init];
    label.text = ns(name);
    label.numberOfLines = 0;
    label.textColor = SKTheme.labelPrimary;
    label.font = [SKTheme bodyFontForTraits:self.traitCollection];
    [section addRow:label];
  }
  const int tab = _addon_panels_tab;
  __weak SHPanelHost *weak_self = self;
  SKButton *button = [SKButton buttonWithTitle:@"Show in Blender's Layout"
                                          icon:@"WINDOW"
                                         style:SKButtonStyleField];
  button.accessibilityIdentifier = @"addons.show_blender_layout";
  button.tooltip = @"Show this tab as Blender lays it out, with these add-ons' panels";
  [button addAction:[UIAction actionWithHandler:^(UIAction *) {
            blender_layout_tabs().insert(tab);
            SHPanelHost *host = weak_self;
            trace("panels: tab %d in Blender's layout", tab);
            if (host) {
              host_run(host, nullptr, [](bContext *C) {
                if (ARegion *region = CTX_wm_region(C)) {
                  ED_region_tag_redraw(region);
                }
              });
            }
          }]
        forControlEvents:UIControlEventPrimaryActionTriggered];
  [section addRow:button];
  return section;
}

- (UIView *)sk_placeholder:(NSString *)text
{
  UILabel *none = [[UILabel alloc] init];
  none.text = text;
  none.textColor = SKTheme.labelTertiary;
  none.font = [SKTheme bodyFontForTraits:self.traitCollection];
  return none;
}

/* -------------------------------------------------------------------- */
/* Updating values and states in place. */

- (void)sk_updateValuesWithContext:(bContext *)C roots:(const Roots &)roots
{
  /* Value labels: each expression run once for this refresh (two rows with the same expression
   * and data share the run), in this host's region context. */
  if (!_value_labels.empty() && self.region) {
    std::map<std::string, std::optional<std::string>> cache;
    const door::Scope scope(C, [self sk_where]);
    for (const ValueLabel &v : _value_labels) {
      const std::string key = v.expr + "|" + v.data_path;
      auto found = cache.find(key);
      if (found == cache.end()) {
        found = cache.emplace(key, v.expr.empty() ? std::optional<std::string>(std::string()) :
                                                    value_label_eval(C, v))
                    .first;
      }
      const bool hidden = !found->second.has_value();
      if (v.row.hidden != hidden) {
        v.row.hidden = hidden;
      }
      NSString *text = ns(found->second.value_or(""));
      if (![v.value.text isEqualToString:text]) {
        v.value.text = text;
        v.row.accessibilityValue = text;
      }
    }
  }
  /* Labels naming Blender's data (a line set's and its line style's names): a rename shows. */
  for (const TemplateLabel &t : _template_labels) {
    const std::optional<keys::DataFound> now = t.data.resolve(C);
    if (!now) {
      continue; /* (Gone: the next refresh builds again.) */
    }
    NSString *text = ns(label_text(t.text, roots, now->ptr));
    if (![t.label.text isEqualToString:text]) {
      t.label.text = text;
    }
  }
  /* The active tool header's icon: the tool in use (the tool column may read it after the rows
   * were built). */
  if (_tool_labels.count) {
    const int icon = touch_active_tool_icon();
    NSString *name = icon ? [NSString stringWithFormat:@"tool:%d", icon] : nil;
    NSString *tool_name = ns(touch_active_tool_label());
    for (SKLabel *label in _tool_labels) {
      if (!(label.icon == name || [label.icon isEqualToString:name])) {
        label.icon = name;
      }
      if ([label.accessibilityIdentifier isEqualToString:@"@tool"] &&
          ![label.text isEqualToString:tool_name])
      {
        label.text = tool_name;
      }
    }
  }
  for (SKPullDownButton *menu in _framerate_menus) {
    bool custom = false;
    menu.title = ns(framerate_label(static_cast<const Scene *>(roots.scene.data), &custom));
  }
  /* The texture user menu: other users (a modifier added, a brush picked) or another one current
   * (picked in Blender's own menu, a node made active) show without a rebuild. */
  if (_texture_user_menu && !_texture_user_menu.isMenuOpen) {
    const TextureUsers users = texture_users(self.area);
    if (users.items.count == 0) {
      _signature = nil; /* (None left: the row becomes Blender's "No textures in context".) */
    }
    else if (users.stamp != _texture_user_stamp) {
      _texture_user_stamp = users.stamp;
      _texture_user_menu.items = users.items;
      _texture_user_menu.selectedIndex = users.selected;
      _texture_user_menu.title = users.title;
      _texture_user_menu.icon = users.icon;
    }
  }
  for (LiveRow &live : _rows) {
    if (!live.binding.valid()) {
      continue;
    }
    const PropInfo &info = live.info;
    const NSUInteger count = live.controls.count;
    /* One rule for what can be edited: the row's `enabled` and RNA's own "editable now" (Weight
     * Paint's Y and Z mirror while Mirror Vertex Groups is on); `active` only dims. */
    PointerRNA editable_ptr = live.binding.ptr;
    const bool editable = live.enabled &&
                          RNA_property_editable(&editable_ptr, live.binding.prop);
    const bool active = live.active && (!live.leading.valid() || get_bool(live.leading, -1));
    for (NSUInteger c = 0; c < count; c++) {
      UIView *view = live.controls[c];
      const int component = (count > 1) ? int(c) : live.binding.index;
      const uint32_t bits = info.animatable ? prop_state(C, live.binding, component) : 0;
      if ([view isKindOfClass:SKControl.class]) {
        ((SKControl *)view).propertyState = kit_state(bits, active);
        ((SKControl *)view).enabled = editable;
      }
      else {
        view.userInteractionEnabled = editable;
      }
      if (c < live.decorators.count) {
        ((SKDecorator *)live.decorators[c]).propertyState = kit_state(bits, true);
      }
      if ([view isKindOfClass:SKNumberField.class]) {
        SKNumberField *field = (SKNumberField *)view;
        if (!field.dragging && !field.typedEditing) {
          /* The range as it is now: one read when the row was built clamped what the field
           * showed from then on (a Multires card's levels stayed at 1 after more Subdivides:
           * their range ends at the subdivisions so far; the user's iPad test, 11-30). */
          double hard_min, hard_max, soft_min, soft_max;
          if (prop_range_now(live.binding, &hard_min, &hard_max, &soft_min, &soft_max)) {
            const double f = live.factor;
            if (field.hardMin != hard_min * f || field.hardMax != hard_max * f ||
                field.softMin != soft_min * f || field.softMax != soft_max * f)
            {
              field.hardMin = hard_min * f;
              field.hardMax = hard_max * f;
              field.softMin = soft_min * f;
              field.softMax = soft_max * f;
            }
          }
          field.value = get_number(live.binding, component) * live.factor;
        }
      }
      else if ([view isKindOfClass:SKSwitch.class]) {
        ((SKSwitch *)view).value = get_bool(live.binding, component);
      }
      else if ([view isKindOfClass:SKToggleButton.class]) {
        ((SKToggleButton *)view).value = get_bool(live.binding, component);
      }
      else if ([view isKindOfClass:SKSegmentedControl.class]) {
        const int value = get_enum(live.binding);
        for (const EnumItemInfo &item : info.items) {
          if (item.value == value && !item.separator) {
            ((SKSegmentedControl *)view).selectedIdentifier = ns(item.identifier);
          }
        }
      }
      else if ([view isKindOfClass:SKNormalSphere.class]) {
        SKNormalSphere *ball = (SKNormalSphere *)view;
        if (!ball.tracking) {
          float xyz[3] = {0.0f, 0.0f, 1.0f};
          PointerRNA ptr = live.binding.ptr;
          RNA_property_float_get_array_at_most(&ptr, live.binding.prop, xyz, 3);
          [ball setX:xyz[0] y:xyz[1] z:xyz[2]];
        }
      }
      else if ([view isKindOfClass:SHIconViewStrip.class]) {
        /* The items again (a flipped MatCap has other previews), then the chosen one. */
        SHIconViewStrip *strip = (SHIconViewStrip *)view;
        const PropInfo fresh = prop_info(C, live.binding);
        strip.items = icon_view_items(fresh);
        const int value = get_enum(live.binding);
        for (const EnumItemInfo &item : fresh.items) {
          if (item.value == value && !item.separator) {
            strip.selectedIdentifier = ns(item.identifier);
          }
        }
      }
      else if ([view isKindOfClass:SHEnumFlagList.class]) {
        const int value = get_enum(live.binding);
        for (SKToggleButton *t in ((SHEnumFlagList *)view).toggles) {
          t.value = (value & int(t.tag)) != 0;
          t.enabled = editable;
          t.propertyState = kit_state(bits, live.active);
        }
      }
      else if ([view isKindOfClass:SHEnumAdaptive.class]) {
        const int value = get_enum(live.binding);
        for (const EnumItemInfo &item : info.items) {
          if (item.value == value && !item.separator) {
            [(SHEnumAdaptive *)view setSelectedIdentifier:ns(item.identifier)];
          }
        }
      }
      else if ([view isKindOfClass:SKInlineColorPicker.class]) {
        float rgba[4] = {0, 0, 0, 1};
        PointerRNA ptr = live.binding.ptr;
        RNA_property_float_get_array_at_most(&ptr, live.binding.prop, rgba, 4);
        SKInlineColorPicker *picker = (SKInlineColorPicker *)view;
        [picker setRed:rgba[0] green:rgba[1] blue:rgba[2]];
        if (!picker.editingColor) {
          picker.swatch.color = [UIColor colorWithRed:rgba[0]
                                                green:rgba[1]
                                                 blue:rgba[2]
                                                alpha:info.array_length == 4 ? rgba[3] : 1.0];
        }
      }
      else if ([view isKindOfClass:SKColorSwatch.class]) {
        float rgba[4] = {0, 0, 0, 1};
        PointerRNA ptr = live.binding.ptr;
        RNA_property_float_get_array_at_most(&ptr, live.binding.prop, rgba, 4);
        ((SKColorSwatch *)view).color = [UIColor colorWithRed:rgba[0]
                                                        green:rgba[1]
                                                         blue:rgba[2]
                                                        alpha:info.array_length == 4 ? rgba[3] :
                                                                                       1.0];
      }
      else if ([view isKindOfClass:SKTextField.class]) {
        SKTextField *text = (SKTextField *)view;
        if (!text.textField.isFirstResponder) {
          text.text = ns(get_string(live.binding));
        }
      }
      else if ([view isKindOfClass:SHNameSearchField.class]) {
        ((SHNameSearchField *)view).text = ns(get_string(live.binding));
      }
      else if ([view isKindOfClass:SKSearchField.class]) {
        ((SKSearchField *)view).text = ns(pointer_name(get_pointer(live.binding)));
      }
      else if ([view isKindOfClass:SKPullDownButton.class]) {
        const int value = get_enum(live.binding);
        for (const EnumItemInfo &item : info.items) {
          if (item.value == value && !item.separator) {
            ((SKPullDownButton *)view).selectedIdentifier = ns(item.identifier);
          }
        }
      }
    }
    for (size_t t = 0; t < live.trailing.size() && t < live.trailing_views.count; t++) {
      /* (editors, 12-09) A toggle's own gate (a type's pointer: while its eye is open): it only
       * dims, the toggle still answers, as Blender's `rowsub.active = False`. */
      const bool gate = t >= live.trailing_gate.size() || !live.trailing_gate[t].valid() ||
                        get_bool(live.trailing_gate[t], -1) != live.trailing_gate_not[t];
      live.trailing_views[t].enabled = live.enabled;
      /* Dimmed with the row's control: Blender's `sub.active` (the row's `active`, its leading
       * switch) covers the toggles beside it too. */
      live.trailing_views[t].propertyState = kit_state(0, active && gate);
      const std::pair<int, int> e = t < live.trailing_enum.size() ? live.trailing_enum[t] :
                                                                    std::pair<int, int>(-1, -1);
      live.trailing_views[t].value = e.first >= 0 ?
                                         get_enum(live.trailing[t]) == e.first :
                                         get_bool(live.trailing[t], live.trailing_index[t]);
    }
  }
  /* Palettes: the active colour marked; another number of colours builds the rows again. */
  for (PaletteRow &p : _palette_rows) {
    PointerRNA owner = p.binding.ptr;
    PointerRNA palette_ptr = p.binding.valid() ? RNA_property_pointer_get(&owner, p.binding.prop) :
                                                 PointerRNA();
    const Palette *palette = static_cast<const Palette *>(palette_ptr.data);
    PropertyRNA *colors = palette ? RNA_struct_find_property(&palette_ptr, "colors") : nullptr;
    const int count = colors ? RNA_property_collection_length(&palette_ptr, colors) : -1;
    if (count != p.count) {
      _signature = nil;
      continue;
    }
    if (palette->active_color != p.active) {
      p.active = palette->active_color;
      for (NSUInteger i = 0; i < p.swatches.count; i++) {
        p.swatches[i].paletteActive = int(i) == p.active;
      }
    }
  }
  /* Lists: their items and active one, updated in place when they changed. */
  for (ListRowState &s : _list_rows) {
    list_rebind(C, roots, s);
    int active = -1;
    const std::vector<ListEntry> entries = list_entries(C, roots, s, &active);
    std::string stamp = list_stamp(entries, active);
    if (stamp == s.stamp) {
      continue;
    }
    s.stamp = std::move(stamp);
    s.order.clear();
    s.paths.clear();
    for (const ListEntry &e : entries) {
      s.order.push_back(e.index);
      s.paths.push_back(e.path);
    }
    s.view.items = list_items(s, entries);
    s.view.activeIdentifier = active >= 0 ? [NSString stringWithFormat:@"%d", active] : nil;
    [s.view reloadData];
  }
}

/* -------------------------------------------------------------------- */
/* Edits (queued). */

- (const LiveRow *)sk_row:(size_t)row_index
{
  /* The row a control's action reads. None while the rows are from before an undo, a redo or a
   * file load and the host has not refreshed since (it then resolves them again): their
   * bindings may point into freed data, and an action queued now would run on it (11-29: a
   * text entry ended by the rebuild itself after a file load). */
  if (_seen_generation != g_data_generation.load()) {
    return nullptr;
  }
  return row_index < _rows.size() ? &_rows[row_index] : nullptr;
}

- (void)sk_numberChanged:(size_t)row_index component:(int)component field:(SKNumberField *)field
{
  const LiveRow *live = [self sk_row:row_index];
  /* (Fault finding, `sharit_field_trace.hh`: the brush's size and strength rows.) */
  const bool traced = field != nil && field.sk_traceHandler != nil;
  if (live == nullptr || field == nil) {
    if (traced) {
      [field sk_trace:[NSString
                          stringWithFormat:@"value %g NOT SENT: %s", field.value,
                                           row_index >= _rows.size() ?
                                               "the row is gone" :
                                               "an undo, redo or file load came and the panel "
                                               "was not refreshed since"]];
    }
    return;
  }
  const Binding b = live->binding;
  const double value = field.value / live->factor;
  __weak SKNumberField *weak_field = traced ? field : nil;
  if (traced) {
    [field sk_trace:[NSString stringWithFormat:@"value %g sent", value]];
  }
  host_run(self, (__bridge const void *)field, [h = hold(b), component, value, weak_field](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
    set_number(C, b, component, value);
    if (SKNumberField *f = weak_field) {
      [f sk_trace:[NSString stringWithFormat:@"value %g ran; Blender now: %s", value,
                                             field_trace::describe(b)]];
    }
  });
}

/* -------------------------------------------------------------------- */
/* -=S=- (interface, 12-09) Blender's own value buttons (#RowKind::BlenderButton): the 3D view's
 * Transform (Dimensions, the edit modes' Median, Global / Local), read by the layout reader. The
 * value is Blender's, read at each refresh; a change runs the button through Blender as a click
 * (`layout_reader_button_apply`): its function, the block's handle function, its undo step. */

/** Where a Blender button row's panel is laid out and run: the region the host's set reads its
 * panels in (an add-on's or the 3D view's sidebar category: the main editor's sidebar). */
- (void)sk_setSidebarCategory:(const std::string &)category
{
  _view3d_category = category;
}

- (ARegion *)sk_blenderButtonRegion:(ScrArea **)r_area
{
  ScrArea *area = nullptr;
  if ([_panelSetName isEqualToString:@(k_sidebar_set)] ||
      [_panelSetName isEqualToString:@(k_view3d_sidebar_set)])
  {
    ARegion *sidebar = main_sidebar(self.wmWin, &area);
    *r_area = area;
    return sidebar;
  }
  *r_area = self.area;
  return self.region;
}

- (UIView *)sk_buildBlenderButtonRow:(const RowDesc &)rd
{
  const BlenderButtonDesc &bd = rd.blender_button;
  const RowDesc *desc = &rd;
  __weak SHPanelHost *weak_self = self;
  UIControl *control = nil;
  NSString *ident = [NSString stringWithFormat:@"blender_button:%s:%d", rd.prop.c_str(), rd.index];
  if (bd.number) {
    SKNumberField *field = [[SKNumberField alloc] initWithFrame:CGRectZero];
    field.integer = bd.integer;
    field.hardMin = bd.min;
    field.hardMax = bd.max;
    field.softMin = bd.soft_min;
    field.softMax = bd.soft_max;
    field.step = bd.step;
    field.precision = bd.precision;
    field.showsSlider = bd.slider;
    PropInfo info;
    info.kind = bd.integer ? ValueKind::Int : ValueKind::Float;
    info.precision = bd.precision;
    info.unit_type = bd.unit == "length"   ? RNA_SUBTYPE_UNIT_VALUE(PROP_UNIT_LENGTH) :
                     bd.unit == "rotation" ? RNA_SUBTYPE_UNIT_VALUE(PROP_UNIT_ROTATION) :
                                             0;
    field.formatter = ^NSString *(double value) {
      if (door::context() == nullptr) {
        return [NSString stringWithFormat:@"%.*f", int(info.precision), value];
      }
      return ns(format_number(door::context(), Binding(), info, value));
    };
    field.parser = ^BOOL(NSString *text, double *out_value) {
      if (door::context() == nullptr) {
        return [SKNumberField evaluateExpression:text unitSuffix:nil value:out_value];
      }
      return parse_number(door::context(), info, text.UTF8String, out_value);
    };
    __weak SKNumberField *weak_field = field;
    /* (A drag applies as it goes, as Blender's does; its end, or a typed value, is one undo
     * step. A cancel puts the first value back, with none.) */
    [field addAction:[UIAction actionWithHandler:^(UIAction *) {
             [weak_self sk_applyBlenderButton:desc value:weak_field.value undo:NO];
           }]
        forControlEvents:UIControlEventValueChanged];
    [field addAction:[UIAction actionWithHandler:^(UIAction *) {
             [weak_self sk_applyBlenderButton:desc value:weak_field.value undo:YES];
           }]
        forControlEvents:UIControlEventEditingDidEnd];
    control = field;
  }
  else {
    SKSwitch *sw = [SKSwitch switchWithLabel:ns(rd.text) style:SKCheckStyleSwitch];
    __weak SKSwitch *weak_sw = sw;
    [sw addAction:[UIAction actionWithHandler:^(UIAction *) {
          [weak_self sk_applyBlenderButton:desc value:weak_sw.value ? 1.0 : 0.0 undo:YES];
        }]
        forControlEvents:UIControlEventValueChanged];
    control = sw;
  }
  control.accessibilityIdentifier = ident;
  control.accessibilityLabel = ns(rd.text);
  _blender_button_rows.push_back({desc, control});
  const BOOL label_beside = !bd.number;
  SKPropertyRow *row = [[SKPropertyRow alloc] initWithLabel:label_beside ? nil : ns(rd.text)
                                                    control:control
                                                  decorator:nil];
  if (label_beside) {
    row.splitFraction = 0.0;
  }
  return row;
}

- (void)sk_applyBlenderButton:(const RowDesc *)desc value:(double)value undo:(BOOL)undo
{
  bContext *C = door::context();
  if (C == nullptr || !region_exists(self.wmWin, self.area, self.region)) {
    return;
  }
  ScrArea *area = nullptr;
  ARegion *region = [self sk_blenderButtonRegion:&area];
  if (region == nullptr) {
    return;
  }
  const std::string panel = desc->prop;
  const int index = desc->index;
  const bool number = desc->blender_button.number;
  bool ran = false;
  with_region_context(C, self.wmWin, area, region, [&]() {
    ran = layout_reader_button_apply(C, region, panel, index, number, value, undo);
  });
  trace("panels: Blender's button %s #%d %s %g%s", panel.c_str(), index,
        ran ? "set to" : "not there now, not set to", value, undo ? " (undo step)" : "");
}

- (void)sk_refreshBlenderButtonsWithContext:(bContext *)C
{
  if (_blender_button_rows.empty() || C == nullptr) {
    return;
  }
  ScrArea *area = nullptr;
  ARegion *region = [self sk_blenderButtonRegion:&area];
  if (region == nullptr) {
    return;
  }
  /* (Each panel laid out once.) */
  std::map<std::string, std::vector<BlenderButtonValue>> values;
  with_region_context(C, self.wmWin, area, region, [&]() {
    for (const BlenderButtonRow &r : _blender_button_rows) {
      if (!values.count(r.desc->prop)) {
        values[r.desc->prop] = layout_reader_button_values(C, region, r.desc->prop);
      }
    }
  });
  for (const BlenderButtonRow &r : _blender_button_rows) {
    UIControl *control = r.control;
    const std::vector<BlenderButtonValue> &v = values[r.desc->prop];
    if (control == nil || r.desc->index < 0 || size_t(r.desc->index) >= v.size() ||
        !v[size_t(r.desc->index)].found)
    {
      continue;
    }
    const BlenderButtonValue &bv = v[size_t(r.desc->index)];
    if ([control isKindOfClass:SKNumberField.class]) {
      SKNumberField *field = (SKNumberField *)control;
      if (!field.dragging && !field.typedEditing && field.value != bv.value) {
        field.value = bv.value;
      }
    }
    else if ([control isKindOfClass:SKSwitch.class]) {
      SKSwitch *sw = (SKSwitch *)control;
      if (sw.value != bv.pushed) {
        [sw setValue:bv.pushed animated:NO];
      }
    }
  }
}

- (void)sk_editFinished:(size_t)row_index component:(int)component
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr) {
    return;
  }
  const Binding b = live->binding;
  host_run(self, nullptr, [h = hold(b), component](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found; finish_edit(C, b, component); });
  [SKModifiers.shared consumeLatched];
}

- (void)sk_boolChanged:(size_t)row_index component:(int)component value:(BOOL)value
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr) {
    return;
  }
  const Binding b = live->binding;
  host_run(self, nullptr, [h = hold(b), component, value](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
    set_bool(C, b, component, value);
    finish_edit(C, b, component);
  });
}

- (void)sk_trailingChanged:(size_t)row_index slot:(size_t)slot
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr || slot >= live->trailing.size()) {
    return;
  }
  const Binding b = live->trailing[slot];
  const int index = live->trailing_index[slot];
  const BOOL value = live->trailing_views[slot].value;
  const std::pair<int, int> e = slot < live->trailing_enum.size() ? live->trailing_enum[slot] :
                                                                   std::pair<int, int>(-1, -1);
  host_run(self, nullptr, [h = hold(b), index, value, e](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
    if (e.first >= 0) {
      set_enum(C, b, value ? e.first : e.second);
    }
    else {
      set_bool(C, b, index, value);
    }
    finish_edit(C, b, index);
  });
}

- (void)sk_enumPicked:(size_t)row_index identifier:(NSString *)identifier
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr || identifier == nil) {
    return;
  }
  int value = 0;
  for (const EnumItemInfo &item : live->info.items) {
    if (item.identifier == identifier.UTF8String) {
      value = item.value;
    }
  }
  const Binding b = live->binding;
  host_run(self, nullptr, [h = hold(b), value](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
    set_enum(C, b, value);
    finish_edit(C, b, -1);
  });
}

/** A `categories` row's pick: kept for the session; the sections that follow it show at the next
 * refresh (their conditions read it). */
- (void)sk_categoryPicked:(const std::string &)group identifier:(NSString *)identifier
{
  if (identifier == nil || panel_category_get(group) == identifier.UTF8String) {
    return;
  }
  panel_category_set(group, identifier.UTF8String);
  /* The refresh itself, as a message-bus change asks for it: nothing of Blender's changed, so no
   * redraw or message would bring one. (The mark
   * alone is only looked at when a refresh is already under way.) */
  _messagePending = YES;
  host_schedule_message_refresh(self);
}

/** A multi-select enum's item added or removed (Blender's Shift-click: the value with that bit
 * flipped). */
- (void)sk_enumFlagToggled:(size_t)row_index bit:(int)bit
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr || bit == 0) {
    return;
  }
  const Binding b = live->binding;
  host_run(self, nullptr, [h = hold(b), bit](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
    set_enum(C, b, get_enum(b) ^ bit);
    finish_edit(C, b, -1);
  });
}

/** Output's Frame Rate as Blender's (`RENDER_PT_format.draw_framerate`): the frame-rate presets in a
 * menu titled with the rate ("24 fps", "Custom (12.5 fps)"); a preset runs Blender's
 * `script.execute_preset`; Custom (or a rate no preset has) shows FPS and Base (their rows'
 * `framerate_custom`). */
/** The Texture tab's user menu (Blender's `template_texture_user`: which modifier's, brush's,
 * particle system's, field's or node's texture the tab shows): a pull-down over the users Blender
 * gathered for this Properties editor, under their categories; a pick makes that one the tab's
 * user as Blender's own menu does (`ED_buttons_texture_user_select`), and the tab follows it
 * (its `texture`, `texture_slot` and `texture_user` roots). */
- (UIView *)sk_textureUserRow
{
  const TextureUsers users = texture_users(self.area);
  if (users.items.count == 0) {
    return [self sk_placeholder:@"No textures in context"];
  }
  SKPullDownButton *menu = [SKPullDownButton menuButtonWithItems:users.items];
  menu.menuTitle = @"Texture User";
  menu.accessibilityLabel = @"Texture User";
  menu.selectedIndex = users.selected;
  menu.title = users.title;
  menu.icon = users.icon;
  __weak SHPanelHost *weak_host = self;
  __weak SKPullDownButton *weak_menu = menu;
  [menu addAction:[UIAction actionWithHandler:^(UIAction *action) {
          NSString *picked = weak_menu.selectedIdentifier;
          if (picked == nil) {
            return;
          }
          const int index = picked.intValue;
          SHPanelHost *strong_host = weak_host;
          if (strong_host == nil) {
            return;
          }
          /* In this Properties editor, as Blender's own menu there (it looks the editor up by
           * the screen and the active object): the door sets the host's region. */
          door::run([strong_host sk_where], [index, weak_host](bContext *C) {
            SHPanelHost *host = weak_host;
            if (host == nil || host.area == nullptr || host.area->spacetype != SPACE_PROPERTIES) {
              return;
            }
            ED_buttons_texture_user_select(
                C, reinterpret_cast<SpaceProperties *>(host.area->spacedata.first()), index);
            /* (Blender's button redraws its region; the draw gathers the users again and the
             * native tab follows.) */
            ED_area_tag_redraw(host.area);
          });
        }]
      forControlEvents:UIControlEventValueChanged];
  _texture_user_menu = menu;
  _texture_user_stamp = users.stamp;
  return menu;
}

- (UIView *)sk_framerateRowWithRoots:(const Roots &)roots
{
  NSMutableArray<SKEnumItem *> *items = [NSMutableArray array];
  for (const auto &[path, name] : preset_files("framerate")) {
    [items addObject:[SKEnumItem itemWithIdentifier:ns(path) name:ns(name) icon:nil]];
  }
  SKPullDownButton *menu = [SKPullDownButton menuButtonWithItems:items];
  menu.menuTitle = @"Frame Rate";
  menu.selectedIndex = -1;
  bool custom = false;
  menu.title = ns(framerate_label(static_cast<const Scene *>(roots.scene.data), &custom));
  menu.accessibilityLabel = @"Frame Rate";
  __weak SHPanelHost *weak_self = self;
  __weak SKPullDownButton *weak_menu = menu;
  [menu addAction:[UIAction actionWithHandler:^(UIAction *action) {
          NSString *picked = weak_menu.selectedIdentifier;
          weak_menu.selectedIndex = -1;
          if (picked == nil) {
            return;
          }
          framerate_custom_picked_set(
              [picked.lastPathComponent.stringByDeletingPathExtension isEqualToString:@"Custom"]);
          std::string quoted = "'";
          for (const char c : std::string(picked.UTF8String)) {
            if (c == '\\' || c == '\'') {
              quoted += '\\';
            }
            quoted += c;
          }
          quoted += "'";
          [weak_self sk_runOperator:"script.execute_preset"
                              props:{{"filepath", quoted},
                                     {"menu_idname", "'RENDER_MT_framerate_presets'"}}
                             target:OpTarget()];
        }]
      forControlEvents:UIControlEventValueChanged];
  if (_framerate_menus == nil) {
    _framerate_menus = [NSMutableArray array];
  }
  [_framerate_menus addObject:menu];
  return [[SKPropertyRow alloc] initWithLabel:@"Frame Rate" control:menu decorator:nil];
}

/** A header's preset menu: each preset runs Blender's operator on its file (as the preset panel's
 * buttons do: `script.execute_preset` with the panel as `menu_idname`), Add Preset runs the
 * add-preset operator (Blender asks for the name). */
- (SKPullDownButton *)sk_presetMenu:(const PresetDesc &)preset
{
  NSMutableArray<SKEnumItem *> *items = [NSMutableArray array];
  for (const auto &[path, name] : preset_files(preset.subdir)) {
    [items addObject:[SKEnumItem itemWithIdentifier:ns(path) name:ns(name) icon:nil]];
  }
  if (items.count == 0) {
    [items addObject:[SKEnumItem separatorWithName:@"No presets"]];
  }
  if (!preset.add.empty()) {
    [items addObject:[SKEnumItem separatorWithName:nil]];
    [items addObject:[SKEnumItem itemWithIdentifier:@"sharit:add-preset" name:@"Add Preset..." icon:@"ADD"]];
  }
  SKPullDownButton *menu = [SKPullDownButton menuButtonWithItems:items];
  menu.menuTitle = @"Presets";
  menu.icon = @"PRESET";
  menu.iconOnly = YES;
  menu.style = SKPullDownStylePlain;
  menu.selectedIndex = -1;
  menu.accessibilityLabel = @"Presets";
  const std::string op = preset.op, menu_id = preset.menu, add = preset.add;
  __weak SHPanelHost *weak_self = self;
  __weak SKPullDownButton *weak_menu = menu;
  [menu addAction:[UIAction actionWithHandler:^(UIAction *action) {
          NSString *picked = weak_menu.selectedIdentifier;
          weak_menu.selectedIndex = -1; /* (A menu of actions, not a choice that stays.) */
          if (picked == nil) {
            return;
          }
          if ([picked isEqualToString:@"sharit:add-preset"]) {
            [weak_self sk_runOperator:add props:{} target:OpTarget()];
            return;
          }
          std::string quoted = "'";
          for (const char c : std::string(picked.UTF8String)) {
            if (c == '\\' || c == '\'') {
              quoted += '\\';
            }
            quoted += c;
          }
          quoted += "'";
          std::vector<std::pair<std::string, std::string>> props = {{"filepath", quoted}};
          if (op == "script.execute_preset") {
            props.emplace_back("menu_idname", "'" + menu_id + "'");
          }
          [weak_self sk_runOperator:op props:props target:OpTarget()];
        }]
      forControlEvents:UIControlEventValueChanged];
  return menu;
}

- (void)sk_presentEnumMenu:(size_t)row_index from:(UIView *)source items:(NSArray *)items
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr) {
    return;
  }
  const int current = get_enum(live->binding);
  for (SKEnumItem *item in items) {
    item.checked = !item.separator && item.value == current;
  }
  __weak SHPanelHost *weak_self = self;
  [SKMenuPopover presentItems:items
                        title:ns(live->info.name)
                     fromView:source
                      handler:^(SKEnumItem *item) {
                        [weak_self sk_enumPicked:row_index identifier:item.identifier];
                      }];
}

- (void)sk_textCommitted:(size_t)row_index text:(NSString *)text
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr) {
    return;
  }
  const Binding b = live->binding;
  const std::string value = text.UTF8String;
  host_run(self, nullptr, [h = hold(b), value](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
    set_string(C, b, value);
    finish_edit(C, b, -1);
  });
}

/** The direction ball turned: the three values written live, one undo step when the finger
 * lifts (a cancelled turn writes the old direction back and pushes none). */
- (void)sk_directionChanged:(size_t)row_index ball:(SKNormalSphere *)ball finish:(BOOL)finish
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr || ball == nil) {
    return;
  }
  const Binding b = live->binding;
  const float xyz[3] = {float(ball.x), float(ball.y), float(ball.z)};
  host_run(self, (__bridge const void *)ball, [h = hold(b), xyz, finish](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
    set_floats(C, b, xyz, 3);
    if (finish) {
      finish_edit(C, b, -1);
    }
  });
}

- (void)sk_colorChanged:(size_t)row_index swatch:(SKColorSwatch *)swatch finish:(BOOL)finish
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr) {
    return;
  }
  CGFloat r = 0, g = 0, bl = 0, a = 1;
  [swatch.color getRed:&r green:&g blue:&bl alpha:&a];
  const Binding b = live->binding;
  const float rgba[4] = {float(r), float(g), float(bl), float(a)};
  const int length = live->info.array_length;
  host_run(self, (__bridge const void *)swatch, [h = hold(b), rgba, length, finish](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
    set_floats(C, b, rgba, std::min(length, 4));
    if (finish) {
      finish_edit(C, b, -1);
    }
  });
}

- (void)sk_presentPicker:(size_t)row_index from:(UIView *)source
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr || door::context() == nullptr) {
    return;
  }
  /* (Asked in this host's editor: a path from a root, a candidate's poll. See #HostContext.) */
  const HostContext in_host(door::context(), self.wmWin, self.area, self.region);
  PointerRNA search_ptr = {};
  PropertyRNA *search_prop = nullptr;
  if (live->desc && !live->desc->search.empty()) {
    /* `prop_search`: "parent.data.bones" is relative to the row's data; a path starting with a
     * root the data has no property of that name ("object.particle_systems": Dynamic Paint's
     * and Fluid's particle system) from that root. */
    Roots roots = [self sk_rootsWithContext:door::context()];
    PointerRNA owner = live->binding.ptr;
    std::string path = live->desc->search;
    /* `id_data.`: from the data-block that owns the row's data (a shape key's Key). */
    if (StringRef(path).startswith("id_data.") && owner.owner_id) {
      owner = RNA_id_pointer_create(owner.owner_id);
      path = path.substr(8);
    }
    const size_t dot = path.find('.');
    if (dot != std::string::npos) {
      const std::string head = path.substr(0, dot);
      if (!RNA_struct_find_property(&owner, head.c_str())) {
        const PointerRNA base = resolve_data(roots, head);
        if (base.data) {
          owner = base;
          path = path.substr(dot + 1);
        }
      }
    }
    PointerRNA r_ptr;
    if (RNA_path_resolve(&owner, path.c_str(), &r_ptr, &search_prop)) {
      search_ptr = r_ptr;
    }
  }
  auto candidates = pointer_candidates(door::context(), live->binding, search_ptr, search_prop);
  NSMutableArray<SKSearchItem *> *items = [NSMutableArray array];
  _picker_candidates.clear();
  for (auto &c : candidates) {
    SKSearchItem *item = [SKSearchItem itemWithIdentifier:ns(c.first) name:ns(c.first) icon:nil];
    item.representedObject = @(_picker_candidates.size());
    _picker_candidates.push_back({c.second.data == nullptr, keys::Data::of(c.second)});
    [items addObject:item];
  }
  SKSearchList *list = [[SKSearchList alloc] initWithItems:items];
  list.title = ns(live->info.name);
  list.currentIdentifier = ns(pointer_name(get_pointer(live->binding)));
  __weak SHPanelHost *weak_self = self;
  list.onPick = ^(SKSearchItem *item) {
    [weak_self sk_pointerPicked:row_index candidate:item.representedObject];
  };
  [list presentFromView:source];
}

/** A name picker: the names there are now (the object's vertex groups, UV maps...), searchable
 * when long; a pick writes the name as typing it would. */
- (void)sk_presentNamePicker:(size_t)row_index from:(UIView *)source
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr || door::context() == nullptr) {
    return;
  }
  /* (Without the host's editor as the context there was no object, and every list read from
   * "object..." was empty: the Vertex Group and UV Map fields of 23 modifier types.) */
  std::vector<std::string> names;
  {
    const HostContext in_host(door::context(), self.wmWin, self.area, self.region);
    names = name_candidates(door::context(), live->desc, live->binding);
  }
  NSMutableArray<SKSearchItem *> *items = [NSMutableArray array];
  for (const std::string &name : names) {
    [items addObject:[SKSearchItem itemWithIdentifier:ns(name) name:ns(name) icon:nil]];
  }
  SKSearchList *list = [[SKSearchList alloc] initWithItems:items];
  list.title = ns(live->info.name);
  list.currentIdentifier = ns(get_string(live->binding));
  __weak SHPanelHost *weak_self = self;
  list.onPick = ^(SKSearchItem *item) {
    [weak_self sk_textCommitted:row_index text:item.identifier ?: @""];
  };
  [list presentFromView:source];
}

/* -------------------------------------------------------------------- */
/* Curve widgets. */

/** The curve card: Blender's `template_curveprofile` as native controls: the canvas (square,
 * drag points and handles, tap to add, pinch to zoom, hold for its menu), then one toolbar row
 * (Preset and Apply, Zoom Out and In, Reset View, Reverse, Clipping, Delete), then the active
 * point's X, Y and Handle. Liquid Glass only on the toolbar (HIG, Materials: not in the content
 * layer); every button 44 pt (HIG, Buttons). */
- (UIView *)sk_buildCurveRow:(const RowDesc &)rd
                        data:(const PointerRNA &)data
                       roots:(const Roots &)roots
{
  CurveRow row;
  row.binding = resolve_property(roots, data, rd.prop, -1);
  if (!row.binding.valid()) {
    return nil;
  }
  binding_keyed(row.binding); /* (Found again by it at each refresh and write.) */
  const std::unique_ptr<CurveSource> source = curve_source_for(row.binding.ptr, row.binding.prop);
  if (!source || !source->valid()) {
    return nil;
  }
  const size_t index = _curve_rows.size();
  __weak SHPanelHost *weak_self = self;
  SKCurveModel *model = [[SKCurveModel alloc] initWithKind:SKCurveKind(source->kind())];
  source->read(model, &row.origins);
  row.stamp = source->stamp();
  SKCurveView *view = [[SKCurveView alloc] initWithKind:SKCurveKind(source->kind())];
  view.model = model;
  /* A profile (Bevel's Custom) or a mapping (a brush's falloff, `template_curve_mapping`): the
   * mapping has no profile presets and no Reverse Path, and Auto, Auto Clamped and Vector
   * handles. */
  const bool profile = source->kind() == int(SKCurveKindProfile);
  view.accessibilityLabel = profile ? @"Custom Profile" : @"Curve";
  view.translatesAutoresizingMaskIntoConstraints = NO;
  if (_plain) {
    /* In a node's body (a plain set): Blender's proportions, eight rows tall whatever the node's
     * width (`8 * UI_UNIT_X` in Blender's node), so a curve node keeps its place in the graph
     * (square by a 240-unit node's width it was twelve rows; Hue Correct more). Still far above
     * the 44 pt a touch needs; the square curve stays in the cards, where there is room. */
    [view.heightAnchor constraintEqualToConstant:8.0 * 44.0].active = YES;
  }
  else {
    NSLayoutConstraint *square = [view.heightAnchor constraintEqualToAnchor:view.widthAnchor];
    square.priority = UILayoutPriorityDefaultHigh;
    square.active = YES;
    [view.heightAnchor constraintGreaterThanOrEqualToConstant:240.0].active = YES;
  }
  [view addAction:[UIAction actionWithHandler:^(UIAction *) {
          [weak_self sk_curve:index editing:YES];
        }]
      forControlEvents:UIControlEventEditingDidBegin];
  [view addAction:[UIAction actionWithHandler:^(UIAction *) {
          [weak_self sk_curveChanged:index];
        }]
      forControlEvents:UIControlEventValueChanged];
  [view addAction:[UIAction actionWithHandler:^(UIAction *) {
          [weak_self sk_curve:index editing:NO];
          [weak_self sk_curveCommit:index];
        }]
      forControlEvents:UIControlEventEditingDidEnd];
  [view addAction:[UIAction actionWithHandler:^(UIAction *) {
          [weak_self sk_curve:index editing:NO];
        }]
      forControlEvents:SKControlEventEditingCancelled];
  row.view = view;
  __weak SKCurveModel *weak_model = model;
  __weak SKCurveView *weak_view = view;

  /* The toolbar. */
  SKButton * (^tool)(NSString *, NSString *, void (^)(void)) =
      ^SKButton *(NSString *icon, NSString *name, void (^act)(void)) {
        SKButton *b = [SKButton buttonWithTitle:nil icon:icon style:SKButtonStyleBareIcon];
        b.accessibilityLabel = name;
        b.tooltip = name;
        [b addAction:[UIAction actionWithHandler:^(UIAction *) {
               act();
             }]
            forControlEvents:UIControlEventPrimaryActionTriggered];
        [b.widthAnchor constraintEqualToConstant:44.0].active = YES;
        [b.heightAnchor constraintEqualToConstant:44.0].active = YES;
        return b;
      };
  NSArray<NSString *> *preset_names =
      @[ @"Line", @"Support Loops", @"Cornice Molding", @"Crown Molding", @"Steps" ];
  NSMutableArray<SKEnumItem *> *preset_items = [NSMutableArray array];
  for (NSUInteger i = 0; i < preset_names.count; i++) {
    [preset_items
        addObject:[SKEnumItem itemWithIdentifier:[NSString stringWithFormat:@"%lu", (unsigned long)i]
                                            name:preset_names[i]
                                            icon:nil]];
  }
  SKPullDownButton *preset = [SKPullDownButton menuButtonWithItems:preset_items];
  preset.menuTitle = @"Preset";
  preset.accessibilityLabel = @"Preset";
  __weak SKPullDownButton *weak_preset = preset;
  [preset addAction:[UIAction actionWithHandler:^(UIAction *) {
            weak_model.preset = SKCurveProfilePreset(weak_preset.selectedIdentifier.integerValue);
          }]
      forControlEvents:UIControlEventValueChanged];
  row.preset = preset;
  SKToggleButton *clip = [SKToggleButton buttonWithTitle:nil
                                                    icon:@"CLIPUV_DEHLT"
                                                   style:SKButtonStyleBareIcon];
  clip.onIcon = @"CLIPUV_HLT";
  clip.accessibilityLabel = @"Clipping";
  __weak SKToggleButton *weak_clip = clip;
  [clip addAction:[UIAction actionWithHandler:^(UIAction *) {
          weak_model.clipping = weak_clip.value;
          [weak_self sk_curveCommit:index];
        }]
      forControlEvents:UIControlEventValueChanged];
  [clip.widthAnchor constraintEqualToConstant:44.0].active = YES;
  [clip.heightAnchor constraintEqualToConstant:44.0].active = YES;
  row.clip = clip;
  NSMutableArray<UIView *> *tool_views = [NSMutableArray array];
  if (profile) {
    [tool_views addObject:preset];
    [tool_views addObject:tool(@"CHECKMARK", @"Apply Preset", ^{
                  [weak_model applyPreset:weak_model.preset];
                  [weak_self sk_curveCommit:index];
                })];
  }
  [tool_views addObject:tool(@"ZOOM_OUT", @"Zoom Out", ^{
                [weak_view zoomBy:0.8];
              })];
  [tool_views addObject:tool(@"ZOOM_IN", @"Zoom In", ^{
                [weak_view zoomBy:1.25];
              })];
  [tool_views addObject:tool(@"ZOOM_ALL", @"Reset View", ^{
                [weak_model resetView];
              })];
  if (profile) {
    [tool_views addObject:tool(@"ARROW_LEFTRIGHT", @"Reverse Path", ^{
                  [weak_model reversePath];
                  [weak_self sk_curveCommit:index];
                })];
  }
  [tool_views addObject:clip];
  [tool_views addObject:tool(@"X", @"Delete Points", ^{
                [weak_model removeSelectedPoints];
                [weak_self sk_curveCommit:index];
              })];
  UIStackView *tools = [[UIStackView alloc] initWithArrangedSubviews:tool_views];
  tools.axis = UILayoutConstraintAxisHorizontal;
  tools.spacing = 2.0;
  tools.alignment = UIStackViewAlignmentCenter;
  tools.translatesAutoresizingMaskIntoConstraints = NO;
  UIScrollView *tool_scroll = [[UIScrollView alloc] init];
  tool_scroll.showsHorizontalScrollIndicator = NO;
  tool_scroll.translatesAutoresizingMaskIntoConstraints = NO;
  [tool_scroll addSubview:tools];
  SKGlassView *bar = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular
                                                  shape:SKGlassShapeCapsule];
  [bar.contentView addSubview:tool_scroll];
  [NSLayoutConstraint activateConstraints:@[
    [tools.leadingAnchor constraintEqualToAnchor:tool_scroll.contentLayoutGuide.leadingAnchor],
    [tools.trailingAnchor constraintEqualToAnchor:tool_scroll.contentLayoutGuide.trailingAnchor],
    [tools.topAnchor constraintEqualToAnchor:tool_scroll.contentLayoutGuide.topAnchor],
    [tools.bottomAnchor constraintEqualToAnchor:tool_scroll.contentLayoutGuide.bottomAnchor],
    [tool_scroll.heightAnchor constraintEqualToAnchor:tools.heightAnchor],
    [tool_scroll.leadingAnchor constraintEqualToAnchor:bar.contentView.leadingAnchor constant:6.0],
    [tool_scroll.trailingAnchor constraintEqualToAnchor:bar.contentView.trailingAnchor
                                               constant:-6.0],
    [tool_scroll.topAnchor constraintEqualToAnchor:bar.contentView.topAnchor],
    [tool_scroll.bottomAnchor constraintEqualToAnchor:bar.contentView.bottomAnchor],
  ]];

  /* The active point. */
  SKNumberField * (^field)(NSString *, BOOL) = ^SKNumberField *(NSString *name, BOOL is_x) {
    SKNumberField *f = [[SKNumberField alloc] init];
    f.label = name;
    f.step = 1.0;
    f.precision = 3;
    f.hardMin = -1.0;
    f.hardMax = 2.0;
    f.softMin = 0.0;
    f.softMax = 1.0;
    f.accessibilityLabel = [@"Active point " stringByAppendingString:name];
    __weak SKNumberField *weak_f = f;
    [f addAction:[UIAction actionWithHandler:^(UIAction *) {
         SKCurveModel *m = weak_model;
         const NSInteger active = m ? m.activeIndex : -1;
         if (active < 0 || active >= NSInteger(m.points.count)) {
           return;
         }
         CGPoint at = m.points[active].location;
         if (is_x) {
           at.x = weak_f.value;
         }
         else {
           at.y = weak_f.value;
         }
         [m movePointAtIndex:active to:at];
         [weak_self sk_curveChanged:index];
       }]
        forControlEvents:UIControlEventValueChanged];
    [f addAction:[UIAction actionWithHandler:^(UIAction *) {
         [weak_self sk_curveCommit:index];
       }]
        forControlEvents:UIControlEventEditingDidEnd];
    return f;
  };
  row.x = field(@"X", YES);
  row.y = field(@"Y", NO);
  SKFieldStack *xy = [[SKFieldStack alloc] initWithFields:@[ row.x, row.y ]];
  NSArray<NSArray<NSString *> *> *handle_types =
      profile ? @[ @[ @"0", @"Auto" ], @[ @"2", @"Vector" ], @[ @"3", @"Free" ], @[ @"4", @"Aligned" ] ] :
                @[ @[ @"0", @"Auto" ], @[ @"1", @"Auto Clamped" ], @[ @"2", @"Vector" ] ];
  NSMutableArray<SKEnumItem *> *handle_items = [NSMutableArray array];
  for (NSArray<NSString *> *h in handle_types) {
    [handle_items addObject:[SKEnumItem itemWithIdentifier:h[0] name:h[1] icon:nil]];
  }
  SKPullDownButton *handle = [SKPullDownButton menuButtonWithItems:handle_items];
  handle.menuTitle = @"Handle Type";
  handle.accessibilityLabel = @"Handle Type";
  __weak SKPullDownButton *weak_handle = handle;
  [handle addAction:[UIAction actionWithHandler:^(UIAction *) {
            [weak_model setHandleTypeOfSelection:SKCurveHandleType(
                                                     weak_handle.selectedIdentifier.integerValue)];
            [weak_self sk_curveCommit:index];
          }]
      forControlEvents:UIControlEventValueChanged];
  row.handle = handle;

  row.point_rows = @[
    [[SKPropertyRow alloc] initWithLabel:@"Active Point" control:xy decorator:nil],
    [[SKPropertyRow alloc] initWithLabel:@"Handle" control:handle decorator:nil],
  ];
  UIStackView *card = [[UIStackView alloc]
      initWithArrangedSubviews:@[ view, bar, row.point_rows[0], row.point_rows[1] ]];
  card.axis = UILayoutConstraintAxisVertical;
  /* (In a node's body, a plain set: rows on rows, as the set's own rows.) */
  card.spacing = _plain ? 0.0 : 8.0;
  _curve_rows.push_back(std::move(row));
  [self sk_curveFieldsFor:index];
  return card;
}

- (void)sk_curve:(size_t)index editing:(BOOL)editing
{
  if (index < _curve_rows.size()) {
    _curve_rows[index].editing = editing;
  }
}

/** While a gesture runs: Blender's curve follows (no undo step yet). */
- (void)sk_curveChanged:(size_t)index
{
  [self sk_curveWrite:index finish:NO];
  [self sk_curveFieldsFor:index];
}

/** A finished edit (a gesture's end, a toolbar button, a menu item): one undo step. */
- (void)sk_curveCommit:(size_t)index
{
  [self sk_curveWrite:index finish:YES];
  [self sk_curveFieldsFor:index];
}

- (void)sk_curveWrite:(size_t)index finish:(BOOL)finish
{
  if (index >= _curve_rows.size()) {
    return;
  }
  CurveRow &row = _curve_rows[index];
  const CurveSnapshot snapshot = curve_snapshot(row.view.model, row.origins);
  const Binding b = row.binding;
  const bool push = finish;
  host_run(self, nullptr, [h = hold(b), snapshot, push](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
    if (!b.valid()) {
      return;
    }
    /* The source again (the rows may have been built anew since). */
    std::unique_ptr<CurveSource> source = curve_source_for(b.ptr, b.prop);
    if (!source) {
      return;
    }
    source->write(snapshot);
    PointerRNA ptr = b.ptr;
    RNA_property_update(C, &ptr, b.prop);
    if (push) {
      finish_edit(C, b, -1);
    }
  });
  /* What was written is what Blender will have: taken as the new baseline, not as an outside
   * change. */
  row.stamp.clear();
}

/** The active point's X, Y and handle type, the preset and the clipping, from the model. */
- (void)sk_curveFieldsFor:(size_t)index
{
  if (index >= _curve_rows.size()) {
    return;
  }
  CurveRow &row = _curve_rows[index];
  SKCurveModel *m = row.view.model;
  const NSInteger active = m.activeIndex;
  const bool has = active >= 0 && active < NSInteger(m.points.count);
  row.x.enabled = has;
  row.y.enabled = has;
  row.handle.enabled = has;
  if (_plain) {
    /* In a node's body the point's rows show only while a point is active, as in Blender's node
     * (`curvemap_buttons_layout`: the point's fields only with a selected point), so a curve node
     * is no taller than Blender's until one is. The height asked for the node follows
     * (#sk_curvePointsKey). In a card they stay, greyed out. */
    for (UIView *point_row in row.point_rows) {
      if (point_row.hidden != !has) {
        point_row.hidden = !has;
      }
    }
  }
  if (has) {
    SKCurvePoint *pt = m.points[active];
    if (!row.x.dragging && !row.x.typedEditing) {
      row.x.value = pt.location.x;
    }
    if (!row.y.dragging && !row.y.typedEditing) {
      row.y.value = pt.location.y;
    }
    row.handle.selectedIdentifier = [NSString stringWithFormat:@"%ld", (long)pt.handleType];
  }
  row.preset.selectedIdentifier = [NSString stringWithFormat:@"%ld", (long)m.preset];
  row.clip.value = m.clipping;
}

/** Blender's curve changed elsewhere (undo, another editor, a script): read it again, unless a
 * gesture is running here. */
- (void)sk_refreshCurvesWithContext:(bContext *)C
{
  for (size_t i = 0; i < _curve_rows.size(); i++) {
    CurveRow &row = _curve_rows[i];
    if (row.editing) {
      continue;
    }
    /* The curve found again now (F2): by the row's key, never the build's pointer. */
    const std::optional<Binding> now = binding_now(C, hold(row.binding));
    if (!now || !now->valid()) {
      continue;
    }
    const std::unique_ptr<CurveSource> source = curve_source_for(now->ptr, now->prop);
    if (!source || !source->valid()) {
      continue;
    }
    const std::string stamp = source->stamp();
    if (row.stamp.empty()) {
      row.stamp = stamp; /* Our own write landed: the new baseline. */
      continue;
    }
    if (stamp != row.stamp) {
      row.stamp = stamp;
      source->read(row.view.model, &row.origins);
      [self sk_curveFieldsFor:i];
    }
  }
}

- (void)sk_pointerPicked:(size_t)row_index candidate:(NSNumber *)candidate
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr) {
    return;
  }
  PickerCandidate picked = {true, std::nullopt};
  if (candidate && candidate.unsignedLongValue < _picker_candidates.size()) {
    picked = _picker_candidates[candidate.unsignedLongValue];
  }
  const Binding b = live->binding;
  host_run(self, nullptr, [h = hold(b), picked](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    /* The picked data-block found again now (F2); none when it went meanwhile. */
    PointerRNA value = {};
    if (!picked.none) {
      const std::optional<keys::DataFound> now = picked.key ? picked.key->resolve(C) : std::nullopt;
      if (!now) {
        return;
      }
      value = now->ptr;
    }
    const Binding &b = *found;
    if (set_pointer(C, b, value)) {
      finish_edit(C, b, -1);
    }
  });
}

/* -------------------------------------------------------------------- */
/* Keyframe dot and the property context menu: Blender's own operators. */

static wmOperatorStatus run_property_operator(bContext *C,
                                  SHPanelHost *host,
                                  const Binding &b,
                                  int component,
                                  const char *idname,
                                  const door::OpSettings &settings)
{
  wmOperatorType *ot = WM_operatortype_find(idname, true);
  if (ot == nullptr || host.region == nullptr) {
    return OPERATOR_CANCELLED;
  }
  /* (In the host's region: the caller's door action set it.) */
  g_override.active = true;
  g_override.ptr = b.ptr;
  g_override.prop = b.prop;
  g_override.index = component;
  g_override.state = int(prop_state(C, b, component));

  const wmOperatorStatus status = door::operator_call(C, ot, true, settings);

  g_override.active = false;
  g_override.ptr = {};
  g_override.prop = nullptr;
  return status;
}

- (void)sk_queueOperator:(const char *)idname
                     row:(size_t)row_index
               component:(int)component
                     all:(int)all
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr) {
    return;
  }
  const Binding b = live->binding;
  const std::string op = idname;
  __weak SHPanelHost *weak_self = self;
  door::run([self sk_where], [h = hold(b), component, op, all, weak_self](bContext *C) {
    const std::optional<Binding> found = binding_now(C, h);
    if (!found) {
      return; /* (Its data is gone: nothing to edit.) */
    }
    const Binding &b = *found;
    SHPanelHost *host = weak_self;
    if (host == nil) {
      return;
    }
    const wmOperatorStatus status = run_property_operator(
        C,
        host,
        b,
        component,
        op.c_str(),
        (all < 0) ? door::OpSettings() :
                    door::OpSettings{{(op == "UI_OT_copy_data_path_button") ? "full_path" : "all",
                                      all != 0 ? "True" : "False"}});
    /* Reset to Default and Copy to Selected leave their undo step to the button they were run
     * from (`operator_button_property_finish_with_undo`, `interface_ops.cc`: "as if we pressed
     * the button"; they carry no undo flag of their own). The native row is that button: the
     * step is pushed here, named as Blender names a button's, by its property. Without it Undo
     * after Reset to Default skipped the reset (found by test_row_actions, 12-01). */
    if ((status & OPERATOR_FINISHED) &&
        (op == "UI_OT_reset_default_button" || op == "UI_OT_copy_to_selected_button") &&
        b.valid())
    {
      door::undo_push(C, RNA_property_ui_name(b.prop));
    }
    if (host.region) {
      ED_region_tag_redraw(host.region);
    }
  });
}

/** Where this host's actions belong: its own region (found again when the action runs: a host
 * whose editor is gone by then drops the action), as Blender's own button runs in its panel. */
- (door::Where)sk_where
{
  /* -=S=-: an add-on's sidebar category runs where Blender runs it, in the main editor's
   * sidebar (its operators' polls ask for the 3D view). */
  if ([_panelSetName isEqualToString:@(k_sidebar_set)]) {
    ScrArea *area = nullptr;
    if (ARegion *sidebar = main_sidebar(self.wmWin, &area)) {
      return door::Where::region_of(self.wmWin, area, sidebar);
    }
  }
  return door::Where::region_of(self.wmWin, self.area, self.region);
}

- (void)sk_decoratorTapped:(size_t)row_index component:(int)component
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr || door::context() == nullptr) {
    return;
  }
  /* Blender's decorator: insert a keyframe, or delete the one on this frame. */
  const uint32_t bits = prop_state(door::context(), live->binding, component);
  if (bits & 4) {
    return;
  }
  [self sk_queueOperator:(bits & 2) ? "ANIM_OT_keyframe_delete_button" :
                                      "ANIM_OT_keyframe_insert_button"
                     row:row_index
               component:component
                     all:(component < 0) ? 1 : 0];
}

- (UIMenu *)sk_contextMenuForRow:(size_t)row_index component:(int)component
{
  const LiveRow *live = [self sk_row:row_index];
  if (live == nullptr || door::context() == nullptr) {
    return nil;
  }
  const uint32_t bits = live->info.animatable ? prop_state(door::context(), live->binding, component) : 0;
  const bool is_array = live->info.array_length > 0;
  __weak SHPanelHost *weak_self = self;
  auto action = ^UIAction *(NSString *title, NSString *symbol, const char *op, int all) {
    const std::string idname = op;
    return [UIAction actionWithTitle:title
                               image:symbol ? [UIImage systemImageNamed:symbol] : nil
                          identifier:nil
                             handler:^(UIAction *a) {
                               [weak_self sk_queueOperator:idname.c_str()
                                                       row:row_index
                                                 component:component
                                                       all:all];
                             }];
  };
  NSMutableArray<UIMenuElement *> *anim = [NSMutableArray array];
  if (live->info.animatable) {
    if (bits & 4) {
      [anim addObject:action(@"Delete Driver", @"minus.circle", "ANIM_OT_driver_button_remove",
                             is_array ? 1 : -1)];
      if (is_array) {
        [anim addObject:action(@"Delete Single Driver", nil, "ANIM_OT_driver_button_remove", 0)];
      }
    }
    else {
      [anim addObject:action(is_array ? @"Insert Keyframes" : @"Insert Keyframe",
                             @"diamond",
                             "ANIM_OT_keyframe_insert_button",
                             1)];
      if (is_array) {
        [anim addObject:action(@"Insert Single Keyframe", nil, "ANIM_OT_keyframe_insert_button",
                               0)];
      }
      if (bits & 1) {
        [anim addObject:action(is_array ? @"Delete Keyframes" : @"Delete Keyframe",
                               @"diamond.slash",
                               "ANIM_OT_keyframe_delete_button",
                               1)];
        [anim addObject:action(is_array ? @"Clear Keyframes" : @"Clear Keyframe",
                               @"xmark",
                               "ANIM_OT_keyframe_clear_button",
                               1)];
      }
      [anim addObject:action(@"Add Driver", @"steeringwheel", "ANIM_OT_driver_button_add", -1)];
    }
  }
  NSMutableArray<UIMenuElement *> *edit = [NSMutableArray array];
  [edit addObject:action(is_array ? @"Reset All to Default Values" : @"Reset to Default Value",
                         @"arrow.uturn.backward",
                         "UI_OT_reset_default_button",
                         1)];
  if (is_array) {
    [edit addObject:action(@"Reset Single to Default Value", nil, "UI_OT_reset_default_button",
                           0)];
  }
  [edit addObject:action(is_array ? @"Copy All to Selected" : @"Copy to Selected",
                         @"square.on.square",
                         "UI_OT_copy_to_selected_button",
                         1)];
  NSMutableArray<UIMenuElement *> *paths = [NSMutableArray array];
  [paths addObject:action(@"Copy Data Path", @"link", "UI_OT_copy_data_path_button", 0)];
  [paths addObject:action(@"Copy Full Data Path", nil, "UI_OT_copy_data_path_button", 1)];

  return [UIMenu menuWithTitle:ns(live->info.description)
                      children:@[
                        [UIMenu menuWithTitle:@""
                                        image:nil
                                   identifier:nil
                                      options:UIMenuOptionsDisplayInline
                                     children:anim],
                        [UIMenu menuWithTitle:@""
                                        image:nil
                                   identifier:nil
                                      options:UIMenuOptionsDisplayInline
                                     children:edit],
                        [UIMenu menuWithTitle:@""
                                        image:nil
                                   identifier:nil
                                      options:UIMenuOptionsDisplayInline
                                     children:paths],
                      ]];
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Region Tracking
 * \{ */

std::map<keys::Place, SHPanelHost *> &blender::ed::sharit::panels_private::hosts()
{
  /* (By place, not by the region's address: Blender gives a freed region's address to the next
   * one at once, F2.) */
  static std::map<keys::Place, SHPanelHost *> map;
  return map;
}

/** Passes touches through except on a native editor. */
@interface SHPassthroughView : UIView
@end
@implementation SHPassthroughView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
  UIView *hit = [super hitTest:point withEvent:event];
  return (hit == self) ? nil : hit;
}
@end

/** One of Blender's popovers or dialogs is open over part of the window: only the native views
 * under it are hidden (by alpha; their own `hidden` is theirs), the rest stay, and a tap on one
 * of those closes the popup (a tap outside it). Rectangles in the container's points. */
static bool g_way_partial = false;
static std::vector<CGRect> g_way_rects;

extern "C" void GHOST_iosCommitTextEntry(void);

@interface SHOverlayWindow : UIWindow
@end
@implementation SHOverlayWindow
/** A touch on a native control while one of Blender's fields is being edited ends the entry and
 * applies it, as a click elsewhere does in Blender (only Esc or the
 * keyboard bar's Cancel cancels). The overlay only gets touches that land on a native view.
 *
 * Not while the native search list shows (11-29): the entry being edited is that search's own,
 * and every touch on the list or beside it is in this window. Applying the entry is Return,
 * which runs the row Blender has active: a tap outside the list ran it (an Armature was added)
 * before the list's cancel arrived, and a tap on a row ran the active row, not the tapped one.
 * The list gives Blender its pick and its cancel itself (`present_search`). */
- (void)sendEvent:(UIEvent *)event
{
  if (event.type == UIEventTypeTouches && !blender::ed::sharit::search_list_showing()) {
    for (UITouch *touch in event.allTouches) {
      if (touch.window == self && touch.phase == UITouchPhaseBegan) {
        GHOST_iosCommitTextEntry();
        break;
      }
    }
  }
  if (event.type == UIEventTypeTouches) {
    for (UITouch *touch in event.allTouches) {
      if (touch.phase == UITouchPhaseBegan) {
        blender::ed::sharit::field_trace::touch_began(touch);
      }
    }
  }
  [super sendEvent:event];
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
  UIView *hit = [super hitTest:point withEvent:event];
  /* -=S=- (12-08, GitHub issue 1): on iPadOS 26 UIKit puts a plain UIView between the window's
   * drop-shadow view and the root view controller's view (iPadOS 27 has none). The root view lets
   * a touch through by answering nil, so the hit is then that wrapper: neither the window nor the
   * root view, and this window kept every touch meant for the window below. The app took no touch
   * outside a native control ("it freezes when the welcome sheet closes"). Whatever the root view
   * sits in is the window's own wrapping, never a control: all of it lets the touch through.
   * (`isDescendantOfView:` holds for the view itself.) */
  UIView *root = self.rootViewController.view;
  if (hit == self || (hit != nil && root != nil && [root isDescendantOfView:hit])) {
    return nil;
  }
  /* Only a real touch: UIKit and SHARiT also hit-test with no event (the bench's view list,
   * whether a place can be reached), and a nil event's type reads as 0, which is
   * UIEventTypeTouches: each such test closed the popup. Blender's name panels
   * (`TOPBAR_PT_name_marker`) closed so, their entry ending as it began (editors, 12-03). */
  if (hit != nil && g_way_partial && event != nil && event.type == UIEventTypeTouches) {
    blender::ed::sharit::field_trace::line(
        "a touch on a native view while one of Blender's popups is open: the popup is closed");
    /* A touch on a native control beside one of Blender's popups is a touch outside the popup:
     * it closes, as a click outside does. */
    static double last = 0.0;
    const double now = CACurrentMediaTime();
    if (now - last > 0.3) {
      last = now;
      blender::ed::sharit::enqueue_edit(nullptr, [](blender::bContext *C) {
        blender::ed::sharit::popups_close_blender(C);
      });
    }
  }
  return hit;
}
@end

static SHOverlayWindow *g_overlay_window = nil;
/** Blender has one of its own popups, menus or other temporary regions open (not a tooltip):
 * it draws in its own window, under SHARiT's, so the native views step aside until it closes. */
static bool g_give_way = false;

/** The overlay shows when it has native views and Blender has no popup of its own open. */
/** The native views under Blender's popup hide (alpha), the others show again. */
static void overlay_apply_give_way()
{
  if (g_overlay_window == nil) {
    return;
  }
  UIView *root = g_overlay_window.rootViewController.view;
  NSMutableArray<UIView *> *views = [NSMutableArray array];
  for (UIView *v in root.subviews) {
    /* The touch layout's own view holds the groups; hosts are views of their own. */
    if ([NSStringFromClass(v.class) isEqualToString:@"SHTouchLayoutView"]) {
      [views addObjectsFromArray:v.subviews];
    }
    else {
      [views addObject:v];
    }
  }
  for (UIView *v in views) {
    bool under = false;
    if (g_way_partial) {
      const CGRect frame = [v convertRect:v.bounds toView:root];
      for (const CGRect &r : g_way_rects) {
        under = under || CGRectIntersectsRect(frame, CGRectInset(r, 4.0, 4.0));
      }
    }
    NSNumber *hidden = objc_getAssociatedObject(v, "sharit.way");
    if (under && hidden == nil) {
      objc_setAssociatedObject(v, "sharit.way", @(v.alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      v.alpha = 0.0;
    }
    else if (!under && hidden != nil) {
      v.alpha = hidden.doubleValue;
      objc_setAssociatedObject(v, "sharit.way", nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
  }
}

static void overlay_update_visibility()
{
  if (g_overlay_window == nil) {
    return;
  }
  const bool empty = g_overlay_window.rootViewController.view.subviews.count == 0;
  const BOOL hidden = (empty || g_give_way) ? YES : NO;
  if (g_overlay_window.hidden != hidden) {
    g_overlay_window.hidden = hidden;
  }
}

/** The window running one of Blender's eyedroppers (they all set the eyedropper cursor). */
wmWindow *blender::ed::sharit::panels_private::blender_eyedropper_window()
{
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  if (wm == nullptr) {
    return nullptr;
  }
  for (wmWindow &win : wm->windows) {
    if (win.modalcursor == WM_CURSOR_EYEDROPPER) {
      return &win;
    }
  }
  return nullptr;
}

/** Ends a running eyedropper as Esc does (its modal map's Cancel). */
void blender::ed::sharit::panels_private::blender_eyedropper_cancel()
{
  if (wmWindow *win = blender_eyedropper_window()) {
    wmEvent event = *win->runtime->eventstate;
    event.type = EVT_ESCKEY;
    event.val = KM_PRESS;
    event.flag = eWM_EventFlag(0);
    WM_event_add(win, &event);
  }
}

/** Classic Touch: while an eyedropper runs, a glass bar says what to do and has a visible
 * Cancel (design §12: no Esc key on a touch screen). */
static SKGlassView *g_eyedropper_bar = nil;
bool blender::ed::sharit::panels_private::g_eyedropper_bar_seen = false;

static void eyedropper_bar_update(bool running)
{
  UIView *container = running ? native_container() : g_eyedropper_bar.superview;
  if (!running) {
    [g_eyedropper_bar removeFromSuperview];
    g_eyedropper_bar = nil;
    native_container_tidy();
    return;
  }
  if (container == nil || g_eyedropper_bar != nil) {
    return;
  }
  SKGlassView *bar = [[SKGlassView alloc] initWithStyle:SKGlassStyleOverlay
                                                  shape:SKGlassShapeCapsule];
  SKLabel *hint = [SKLabel labelWithText:@"Tap what to pick" icon:@"EYEDROPPER"];
  SKButton *cancel = [SKButton buttonWithTitle:@"Cancel" icon:nil style:SKButtonStyleGlass];
  [cancel addAction:[UIAction actionWithHandler:^(UIAction *action) {
            enqueue(nullptr, [](bContext *) { blender_eyedropper_cancel(); });
          }]
      forControlEvents:UIControlEventPrimaryActionTriggered];
  UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ hint, cancel ]];
  row.axis = UILayoutConstraintAxisHorizontal;
  row.spacing = 12.0;
  row.alignment = UIStackViewAlignmentCenter;
  row.translatesAutoresizingMaskIntoConstraints = NO;
  [bar.contentView addSubview:row];
  [NSLayoutConstraint activateConstraints:@[
    [row.leadingAnchor constraintEqualToAnchor:bar.contentView.leadingAnchor constant:16.0],
    [row.trailingAnchor constraintEqualToAnchor:bar.contentView.trailingAnchor constant:-6.0],
    [row.centerYAnchor constraintEqualToAnchor:bar.contentView.centerYAnchor],
  ]];
  const CGFloat width = 300.0;
  bar.frame = CGRectMake((container.bounds.size.width - width) * 0.5, 56.0, width, 52.0);
  bar.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin |
                         UIViewAutoresizingFlexibleRightMargin;
  [container addSubview:bar];
  g_eyedropper_bar = bar;
  g_eyedropper_bar_seen = true;
}

/** Whether any window's screen has a temporary region open other than its tooltip. */
bool blender::ed::sharit::panels_private::blender_popup_open()
{
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  if (wm == nullptr) {
    return false;
  }
  for (wmWindow &win : wm->windows) {
    const bScreen *screen = WM_window_get_active_screen(&win);
    if (screen == nullptr) {
      continue;
    }
    const ARegion *tooltip = screen->tool_tip ? screen->tool_tip->region : nullptr;
    for (const ARegion &region : screen->regionbase) {
      if (&region != tooltip && !popup_is_native(&region)) {
        return true;
      }
    }
  }
  return false;
}

namespace blender::ed::sharit {

UIWindow *blender_window()
{
  Class ghost_window = NSClassFromString(@"GHOSTUIWindow");
  UIWindow *fallback = nil;
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) {
      continue;
    }
    for (UIWindow *w in ((UIWindowScene *)scene).windows) {
      if (w == g_overlay_window) {
        continue;
      }
      if (ghost_window && [w isKindOfClass:ghost_window]) {
        return w;
      }
      if (fallback == nil && w.isKeyWindow) {
        fallback = w;
      }
    }
  }
  return fallback;
}

void sharit_host_background(UIView *host)
{
  if (!frame_active()) {
    host.backgroundColor = SKTheme.contentCard;
    return;
  }
  sharit_host_glass(host);
}

void sharit_host_glass(UIView *host)
{
  host.backgroundColor = UIColor.clearColor;
  SKGlassView *glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular
                                                    shape:SKGlassShapeConcentric];
  glass.frame = host.bounds;
  glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  glass.userInteractionEnabled = NO;
  [host insertSubview:glass atIndex:0];
}

void sharit_host_clip(UIView *host, UIView *content)
{
  /* The glass's soft rim reaches a little past its rounded shape: a host clipped to its
   * rectangle cut that rim straight, and at each corner of the dock it showed as a faint square
   * (the user, 12-03: "sharp, pointy corners", seen at 8x over a light mesh). So on glass the
   * host is not clipped, and its content is clipped to the glass's own rounded shape instead. */
  SKGlassView *glass = nil;
  for (UIView *sub in host.subviews) {
    if ([sub isKindOfClass:SKGlassView.class]) {
      glass = (SKGlassView *)sub;
    }
  }
  if (glass == nil) {
    host.clipsToBounds = YES; /* (A solid card: its rectangle.) */
    return;
  }
  host.clipsToBounds = NO;
  SKApplyShape(content, SKGlassShapeConcentric, glass.minimumCornerRadius);
  content.clipsToBounds = YES;
}

bool native_view_stepped_aside(UIView *view)
{
  /* (The key is this file's own string: asked for here, not by its text from another file.) */
  return objc_getAssociatedObject(view, "sharit.way") != nil;
}

bool native_views_giving_way()
{
  return g_way_partial;
}

UIView *native_container()
{
  UIWindow *blender = blender_window();
  if (blender == nil || blender.windowScene == nil) {
    return nil;
  }
  if (g_overlay_window == nil) {
    UIViewController *controller = [[UIViewController alloc] init];
    SHPassthroughView *container = [[SHPassthroughView alloc] initWithFrame:blender.bounds];
    container.backgroundColor = UIColor.clearColor;
    container.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                 UIViewAutoresizingFlexibleHeight;
    controller.view = container;
    g_overlay_window = [[SHOverlayWindow alloc] initWithWindowScene:blender.windowScene];
    g_overlay_window.backgroundColor = UIColor.clearColor;
    g_overlay_window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    g_overlay_window.rootViewController = controller;
    trace("native overlay window created");
  }
  /* Just above Blender's window, below GHOST's native interface overlay (its level + 1). */
  g_overlay_window.windowLevel = MAX(UIWindowLevelAlert, blender.windowLevel) + 0.5;
  if (!CGRectEqualToRect(g_overlay_window.frame, blender.frame)) {
    g_overlay_window.frame = blender.frame;
  }
  if (g_overlay_window.hidden && !g_give_way) {
    g_overlay_window.hidden = NO;
  }
  return g_overlay_window.rootViewController.view;
}

void native_container_tidy()
{
  overlay_update_visibility();
}

}  // namespace blender::ed::sharit

static UIWindow *key_window()
{
  return blender_window();
}

/** The region's rectangle in the UIKit window's points. */
static CGRect region_frame(wmWindow *win, ARegion *region, UIWindow *window)
{
  const int win_w = WM_window_native_pixel_x(win);
  const int win_h = WM_window_native_pixel_y(win);
  const CGFloat s = (window.bounds.size.width > 0.0) ? CGFloat(win_w) / window.bounds.size.width :
                                                       2.0;
  const rcti &r = region->winrct;
  const CGFloat x = r.xmin / s;
  const CGFloat w = (r.xmax - r.xmin + 1) / s;
  const CGFloat h = (r.ymax - r.ymin + 1) / s;
  const CGFloat y = (win_h - r.ymax - 1) / s;
  return CGRectMake(x, y, w, h);
}

static bool switch_on()
{
  if (@available(iOS 26.0, *)) {
    /* Native by default in Classic Touch's frame; elsewhere only by the development switch. */
    return frame_active() || SHARIT_DEV_SWITCH("sharit_panels_");
  }
  return false;
}

/** Whether `region` still exists in `area` of `win` (pointers kept from an earlier tick). */
static bool region_exists(wmWindow *win_ptr, ScrArea *area_ptr, ARegion *region_ptr)
{
  wmWindowManager *wm = static_cast<wmWindowManager *>(G_MAIN->wm.first());
  if (wm == nullptr) {
    return false;
  }
  for (wmWindow &win : wm->windows) {
    if (&win != win_ptr) {
      continue;
    }
    bScreen *screen = WM_window_get_active_screen(&win);
    for (ScrArea &area : screen->areabase) {
      if (&area != area_ptr) {
        continue;
      }
      for (ARegion &region : area.regionbase) {
        if (&region == region_ptr) {
          return true;
        }
      }
    }
  }
  return false;
}

/** The object a window's Properties editor shows (its view layer's active one). */
static const Object *window_active_object(wmWindow *win)
{
  Scene *scene = win ? WM_window_get_active_scene(win) : nullptr;
  ViewLayer *view_layer = win ? WM_window_get_active_view_layer(win) : nullptr;
  if (scene == nullptr || view_layer == nullptr) {
    return nullptr;
  }
  BKE_view_layer_synced_ensure(*G_MAIN, scene, view_layer);
  return BKE_view_layer_active_object_get(view_layer);
}

/** The workspace's tool for a mode (Sculpt, a paint mode) uses brushes (Sculpt's brush tool;
 * not Box Mask, Lasso Trim, Transform, a gradient...): the Tool tab then shows the brush's
 * settings. */
static bool mode_tool_uses_brush(WorkSpace *workspace, const int ctx_mode)
{
  if (workspace == nullptr) {
    return false;
  }
  const bToolKey tkey = {SPACE_VIEW3D, ctx_mode};
  const bToolRef *tref = WM_toolsystem_ref_find(workspace, &tkey);
  return tref && tref->runtime && (tref->runtime->flag & TOOLREF_FLAG_USE_BRUSHES);
}

/** The panel description of a Properties tab that has a native version (nullptr: none yet, or
 * not for this object or while the editor is pinned to another kind of ID, #pin_followed; the
 * Tool tab in Sculpt Mode and the mesh paint modes with a brush tool). */
/**
 * Whether the native Strip (or Strip Modifiers) tab shows every setting Blender's does for the
 * active strip now. The draft (`tools/sharit/strip_drafts/NOTES.md`) has no rows yet for: a
 * Compositor group's Object, Font and Matrix inputs (untyped ID pointers and a matrix; its other
 * inputs are the `compositor_inputs` rows).
 * Those strips show Blender's own tab instead (`r_why` says which), until the rows exist.
 */
static bool compositor_group_unshown(const bNodeTree *tree)
{
  if (tree == nullptr || ID_MISSING(tree)) {
    return false;
  }
  const_cast<bNodeTree *>(tree)->ensure_interface_cache();
  for (const bNodeTreeInterfaceSocket *socket : tree->interface_inputs()) {
    const bke::bNodeSocketType *typeinfo = socket->socket_typeinfo();
    const eNodeSocketDatatype type = typeinfo ? typeinfo->type : SOCK_CUSTOM;
    if (ELEM(type, SOCK_OBJECT, SOCK_FONT, SOCK_MATRIX) &&
        !(socket->flag & NODE_INTERFACE_SOCKET_HIDE_IN_MODIFIER))
    {
      return true;
    }
  }
  return false;
}

/** Whether the native Compositor tab shows every setting Blender's does: not while a scene
 * effect's node group has an Object, Font or Matrix input (as the strips' Compositor groups). */
static bool compositor_tab_complete(const Scene *scene)
{
  if (scene == nullptr) {
    return true;
  }
  for (const SceneCompositorEffect &effect : scene->compositor_effects) {
    if (compositor_group_unshown(effect.node_group)) {
      return false;
    }
  }
  return true;
}

static bool strip_tab_complete(const WorkSpace *workspace,
                               const bool modifiers,
                               std::string *r_why)
{
  const Scene *scene = workspace ? workspace->sequencer_scene : nullptr;
  const Strip *strip = scene ? seq::select_active_get(scene) : nullptr;
  if (strip == nullptr) {
    return true; /* (No active strip: the set's own `needs` gives Blender's tab.) */
  }
  const char *why = nullptr;
  if (modifiers) {
    for (const StripModifierData &smd : strip->modifiers) {
      if (smd.type == eSeqModifierType_Compositor &&
          compositor_group_unshown(
              reinterpret_cast<const SequencerCompositorModifierData &>(smd).node_group))
      {
        why = "a Compositor modifier (an Object, Font or Matrix input of its node group)";
      }
    }
  }
  else if (strip->type == STRIP_TYPE_COMPOSITOR && strip->effectdata &&
           compositor_group_unshown(
               static_cast<const CompositorEffectVars *>(strip->effectdata)->node_group))
  {
    why = "a Compositor strip (an Object, Font or Matrix input of its node group)";
  }
  if (r_why) {
    *r_why = why ? why : "";
  }
  return why == nullptr;
}

/**
 * Whether a pinned Properties editor can show the native set: the sets read their roots from the
 * editor's own context (`buttons_context`, which follows the pin), so a pin of an ID type the
 * tab's roots come from (a Scene for the scene tabs, an Object for the object tabs, a Collection)
 * shows that ID natively. Any other pin (a mesh, a material, a world itself) keeps Blender's
 * tab: the sets reach those through the object or the scene.
 */
static bool pin_followed(const SpaceProperties *sbuts, const std::initializer_list<short> codes)
{
  if (sbuts->pinid == nullptr) {
    return true;
  }
  const short code = GS(sbuts->pinid->name);
  for (const short c : codes) {
    if (c == code) {
      return true;
    }
  }
  return false;
}

static const char *panel_set_for_tab(const SpaceProperties *sbuts,
                                     const Object *ob,
                                     WorkSpace *workspace,
                                     const Scene *scene)
{
  if (sbuts == nullptr) {
    return nullptr;
  }
  switch (sbuts->mainb) {
    case BCONTEXT_TOOL: {
      if (sbuts->pinid != nullptr) {
        return nullptr;
      }
      /* An Image Editor as Classic Touch's main editor: its sidebar's panels (Mask, Image and
       * View tabs; its own sidebar is closed there), while the set's `needs` holds (the main
       * editor's space). */
      if (frame_active()) {
        wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
        wmWindow *win = wm ? wm->windows.first() : nullptr;
        const bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
        const ScrArea *main_area = screen ? frame_main_area(screen) : nullptr;
        if (main_area && main_area->spacetype == SPACE_IMAGE) {
          return panel_set_get("tooltab_image_editor")->sections.empty() ? nullptr :
                                                                         "tooltab_image_editor";
        }
        /* A Movie Clip editor as the main editor: the panels of its tool region and of its
         * sidebar (both closed there), by Blender's tabs as the set's categories. */
        if (main_area && main_area->spacetype == SPACE_CLIP) {
          return panel_set_get("tooltab_clip_editor")->sections.empty() ? nullptr :
                                                                        "tooltab_clip_editor";
        }
        /* A Video Sequencer as the main editor: its sidebar's panels (View, Cache, Proxy, Tool),
         * the set registered by the Sequencer's own files (none yet: Blender's Tool tab). */
        if (main_area && main_area->spacetype == SPACE_SEQ) {
          return panel_set_get("tooltab_sequence_editor")->sections.empty() ? nullptr :
                                                                            "tooltab_sequence_editor";
        }
      }
      /* The other modes (Object, Edit, Pose, Curves, Grease Pencil): every tool, described
       * once per mode (the active tool's settings by `tool`), where SHARiT has the mode's
       * description; Blender's own Tool tab for the rest. */
      {
        const Object *obedit = (ob && (ob->mode & OB_MODE_EDIT)) ? ob : nullptr;
        const int ctx_mode = ob ? CTX_data_mode_enum_ex(obedit, ob, eObjectMode(ob->mode)) :
                                  int(CTX_MODE_OBJECT);
        static const std::pair<int, const char *> modes[] = {
            {CTX_MODE_OBJECT, "properties_tool_object"},
            {CTX_MODE_EDIT_MESH, "properties_tool_edit_mesh"},
            {CTX_MODE_EDIT_ARMATURE, "properties_tool_edit_armature"},
            {CTX_MODE_POSE, "properties_tool_pose"},
            {CTX_MODE_EDIT_CURVES, "properties_tool_edit_curves"},
            {CTX_MODE_SCULPT_CURVES, "properties_tool_sculpt_curves"},
            {CTX_MODE_EDIT_GREASE_PENCIL, "properties_tool_edit_grease_pencil"},
            {CTX_MODE_PAINT_GREASE_PENCIL, "properties_tool_paint_grease_pencil"},
            {CTX_MODE_SCULPT_GREASE_PENCIL, "properties_tool_sculpt_grease_pencil"},
            {CTX_MODE_WEIGHT_GREASE_PENCIL, "properties_tool_weight_grease_pencil"},
            {CTX_MODE_VERTEX_GREASE_PENCIL, "properties_tool_vertex_grease_pencil"},
            {CTX_MODE_EDIT_CURVE, "properties_tool_edit_curve"},
            {CTX_MODE_EDIT_SURFACE, "properties_tool_edit_surface"},
            {CTX_MODE_EDIT_TEXT, "properties_tool_edit_text"},
            {CTX_MODE_EDIT_METABALL, "properties_tool_edit_metaball"},
            {CTX_MODE_EDIT_LATTICE, "properties_tool_edit_lattice"},
            {CTX_MODE_EDIT_POINTCLOUD, "properties_tool_edit_pointcloud"},
            {CTX_MODE_PARTICLE, "properties_tool_particle"},
        };
        for (const auto &m : modes) {
          if (ctx_mode == m.first) {
            /* (Particle Edit on a cloth's or a soft body's cache: its point cache settings have no
             * path to describe yet, so Blender's own tab.) */
            if (ctx_mode == CTX_MODE_PARTICLE && scene && scene->toolsettings &&
                scene->toolsettings->particle.edittype != PE_TYPE_PARTICLES)
            {
              return nullptr;
            }
            return panel_set_get(m.second)->sections.empty() ? nullptr : m.second;
          }
        }
      }
      if (ob == nullptr || ob->type != OB_MESH) {
        return nullptr;
      }
      /* Sculpt Mode and the mesh paint modes, each while its tool uses brushes. */
      struct ModeSet {
        int ob_mode, ctx_mode;
        const char *set;
      };
      /* (With a tool that uses no brushes: the mode's `_tools` set, `tool_drafts2`.) */
      static const ModeSet sets[] = {
          {OB_MODE_SCULPT, CTX_MODE_SCULPT, "properties_tool_sculpt"},
          {OB_MODE_VERTEX_PAINT, CTX_MODE_PAINT_VERTEX, "properties_tool_vertex_paint"},
          {OB_MODE_WEIGHT_PAINT, CTX_MODE_PAINT_WEIGHT, "properties_tool_weight_paint"},
          {OB_MODE_TEXTURE_PAINT, CTX_MODE_PAINT_TEXTURE, "properties_tool_texture_paint"},
      };
      for (const ModeSet &m : sets) {
        if (ob->mode == m.ob_mode) {
          if (mode_tool_uses_brush(workspace, m.ctx_mode)) {
            return m.set;
          }
          const std::string tools = std::string(m.set) + "_tools";
          static std::map<std::string, std::string> names;
          const std::string &name = names.emplace(tools, tools).first->second;
          return panel_set_get(name)->sections.empty() ? nullptr : name.c_str();
        }
      }
      return nullptr;
    }
    case BCONTEXT_DATA: {
      /* Meshes, cameras, lights, curves and text, armatures, Grease Pencil; empties, lattices,
       * speakers, light probes, hair curves, point clouds, volumes and metaballs while their
       * drafted sets exist (`data_drafts`); Blender's own while the editor is pinned to anything
       * but an object (#pin_followed). */
      if (ob == nullptr || !pin_followed(sbuts, {ID_OB})) {
        return nullptr;
      }
      switch (ob->type) {
        case OB_MESH:
          return "properties_data_mesh";
        case OB_CAMERA:
          return "properties_data_camera";
        case OB_LAMP:
          return "properties_data_light";
        case OB_CURVES_LEGACY:
        case OB_FONT:
        case OB_SURF:
          return "properties_data_curve";
        case OB_ARMATURE:
          return "properties_data_armature";
        case OB_GREASE_PENCIL:
          return "properties_data_grease_pencil";
        default: {
          const char *set = ob->type == OB_EMPTY      ? "properties_data_empty" :
                            ob->type == OB_LATTICE    ? "properties_data_lattice" :
                            ob->type == OB_SPEAKER    ? "properties_data_speaker" :
                            ob->type == OB_LIGHTPROBE ? "properties_data_lightprobe" :
                            ob->type == OB_CURVES     ? "properties_data_curves" :
                            ob->type == OB_POINTCLOUD ? "properties_data_pointcloud" :
                            ob->type == OB_VOLUME     ? "properties_data_volume" :
                            ob->type == OB_MBALL      ? "properties_data_metaball" :
                                                        nullptr;
          /* (Still Blender's: an empty showing an image, its image settings being Blender's C
           * template, not described; a volume whose grids aren't loaded yet, Blender's own tab
           * loading them as it draws, the native one after.) */
          if (ob->type == OB_EMPTY && ob->empty_drawtype == OB_EMPTY_IMAGE) {
            return nullptr;
          }
          if (ob->type == OB_VOLUME &&
              (ob->data == nullptr || !BKE_volume_is_loaded(reinterpret_cast<const Volume *>(ob->data))))
          {
            return nullptr;
          }
          return (set && !panel_set_get(set)->sections.empty()) ? set : nullptr;
        }
      }
    }
    case BCONTEXT_MATERIAL:
      /* (Grease Pencil's materials have panels of their own.) */
      if (ob == nullptr || !pin_followed(sbuts, {ID_OB})) {
        return nullptr;
      }
      return ob->type == OB_GREASE_PENCIL ? "properties_material_gpencil" : "properties_material";
    case BCONTEXT_OBJECT:
      return "properties_object";
    case BCONTEXT_MODIFIER:
      return "properties_modifiers";
    case BCONTEXT_CONSTRAINT:
      return "properties_constraints";
    case BCONTEXT_BONE_CONSTRAINT:
      return "properties_bone_constraints";
    case BCONTEXT_BONE:
      return pin_followed(sbuts, {ID_OB}) ? "properties_bone" : nullptr;
    case BCONTEXT_COLLECTION:
      return pin_followed(sbuts, {ID_GR}) ? "properties_collection" : nullptr;
    case BCONTEXT_TEXTURE:
      return "properties_texture";
    case BCONTEXT_SHADERFX:
      return (ob && pin_followed(sbuts, {ID_OB})) ? "properties_shaderfx" : nullptr;
    case BCONTEXT_SCENE:
      return pin_followed(sbuts, {ID_SCE}) ? "properties_scene" : nullptr;
    case BCONTEXT_VIEW_LAYER:
      /* (Freestyle's line sets and styles too: its panels follow the tab's own.) */
      return pin_followed(sbuts, {ID_SCE}) ? "properties_view_layer" : nullptr;
    case BCONTEXT_OUTPUT:
      return pin_followed(sbuts, {ID_SCE}) ? "properties_output" : nullptr;
    case BCONTEXT_PARTICLE:
      return (ob && pin_followed(sbuts, {ID_OB})) ? "properties_particles" : nullptr;
    case BCONTEXT_PHYSICS:
      return (ob && pin_followed(sbuts, {ID_OB})) ? "properties_physics" : nullptr;
    case BCONTEXT_WORLD:
      return pin_followed(sbuts, {ID_SCE}) ? "properties_world" : nullptr;
    case BCONTEXT_COMPOSITOR:
      /* (The scene's effects: Blender's own tab while one shows an input the cards can't.) */
      return pin_followed(sbuts, {ID_SCE}) && compositor_tab_complete(scene) ? "properties_compositor" :
                                                                         nullptr;
    case BCONTEXT_RENDER:
      /* (The scene's tabs: Blender's own while the editor is pinned to anything but a scene.) */
      return pin_followed(sbuts, {ID_SCE}) ? "properties_render" : nullptr;
    case BCONTEXT_STRIP:
      /* (The Video Sequencer's active strip: the workspace's sequencer scene's. Blender's own tab
       * while the strip shows a setting the native set has no row for: never a setting missing.) */
      return sbuts->pinid == nullptr && strip_tab_complete(workspace, false, nullptr) ? "properties_strip" :
                                                                              nullptr;
    case BCONTEXT_STRIP_MODIFIER:
      return sbuts->pinid == nullptr && strip_tab_complete(workspace, true, nullptr) ?
                 "properties_strip_modifier" :
                 nullptr;
    default:
      return nullptr;
  }
}

/**
 * The native panel set of a Properties region now, or nullptr (Blender's own tab there): its
 * tab's set (#panel_set_for_tab) while what the set needs is there (its `needs`: by default its
 * root, an object, a collection, a bone...), read in the region's own context (its pinned or
 * active object, its bone, collection or texture). The one rule for laying a tab out natively
 * and for keeping a host (two rules disagreed once, and an earlier tab's host stayed over
 * Blender's own on the Collection tab, as on the scene tabs).
 */
/* -------------------------------------------------------------------- */
/** \name An Add-on's Sidebar Category in the Dock (-=S=-, 12-08)
 *
 * The user's "Blender-drawn today, native after", for the main editor's sidebar (Blender's N
 * panel): editors' dock tab for an add-on's category (`sharit_addon_sidebar.cc`) opens Blender's
 * sidebar on it; when the reader reads every panel of that category whole, the dock's Properties
 * shows them natively instead (#addon_sidebar_native_show). The panels are read, and their rows
 * run, in the main editor's sidebar region, as Blender draws and runs them there.
 * \{ */

/** The main editor's sidebar region, and its editor (null: none now). */
static ARegion *main_sidebar(wmWindow *win, ScrArea **r_area)
{
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  ScrArea *area = screen ? frame_main_area(screen) : nullptr;
  *r_area = area;
  return area ? BKE_area_find_region_type(area, RGN_TYPE_UI) : nullptr;
}

/** -=S=- (interface, 12-09) Blender's own rule for a sidebar panel tagged for a mode
 * (`panel_add_check` with the 3D view sidebar's contexts, `ED_view3d_buttons_contexts`): a panel
 * whose `bl_context` is set shows only in that mode. (The add-on read of 12-08 skipped it, and a
 * panel an add-on tagged for one mode showed in the dock in every mode.) Other editors' sidebars
 * pass no contexts to Blender's check: every panel is in. */
static bool sidebar_panel_in_mode(const bContext *C, const ScrArea *area, const PanelType &pt)
{
  if (pt.context[0] == '\0' || area == nullptr || area->spacetype != SPACE_VIEW3D) {
    return true;
  }
  for (const char *c : ED_view3d_buttons_contexts(C)) {
    if (c && STREQ(c, pt.context)) {
      return true;
    }
  }
  return false;
}

/** A sidebar category's panels Blender would draw now (`panel_add_check`'s rules, the category
 * as the sidebar's tabs filter), read: their sections; false when one isn't read whole or none
 * shows. */
static bool sidebar_category_read(bContext *C,
                                  wmWindow *win,
                                  const std::string &category,
                                  std::string &r_sections,
                                  const bool partial,
                                  bool *r_addon_not_whole)
{
  if (r_addon_not_whole) {
    *r_addon_not_whole = false;
  }
  ScrArea *area = nullptr;
  ARegion *region = main_sidebar(win, &area);
  if (region == nullptr || region->runtime->type == nullptr || category.empty()) {
    return false;
  }
  bool whole = true;
  int count = 0;
  r_sections.clear();
  with_region_context(C, win, area, region, [&]() {
    const WorkSpace *workspace = CTX_wm_workspace(C);
    for (PanelType &pt : region->runtime->type->paneltypes) {
      if (pt.parent != nullptr || !STREQ(pt.category, category.c_str())) {
        continue;
      }
      if (!sidebar_panel_in_mode(C, area, pt)) {
        continue;
      }
      if (pt.owner_id[0] && workspace && !BKE_workspace_owner_id_check(workspace, pt.owner_id)) {
        continue;
      }
      if (pt.draw && pt.poll && !pt.poll(C, &pt)) {
        continue;
      }
      const ReadPanel read = layout_reader_read_panel(C, &pt, region->winx > 100 ? region->winx : 500);
      {
        /* (Each panel's reading, traced when it changes.) */
        static std::map<std::string, std::string> last;
        std::string what = read.whole ? (read.section_json.empty() ? "empty" : "whole") :
                                        "not whole:";
        for (const std::string &u : read.unread) {
          what += " " + u + ";";
        }
        what += " [" + std::to_string(read.buttons) + "]";
        std::string &was = last[pt.idname];
        if (was != what) {
          was = what;
          trace("reader: sidebar %s: %s (%s): %s", category.c_str(), pt.idname, pt.owner_id,
                what.c_str());
        }
      }
      if (!read.whole) {
        whole = false; /* (Read on: the trace names every panel that isn't.) */
        if (r_addon_not_whole && pt.owner_id[0]) {
          *r_addon_not_whole = true;
        }
        if (partial) {
          /* -=S=- (interface, 12-09) The 3D view's own sidebar shows what it reads whole, and
           * names each panel it doesn't yet (#view3d_sidebar_view): nothing Blender-drawn. */
          r_sections += std::string(r_sections.empty() ? "" : ", ") + "{\"id\": " +
                        layout_reader_json_string(pt.idname) + ", \"title\": " +
                        layout_reader_json_string(CTX_IFACE_(pt.translation_context, pt.label)) +
                        ", \"rows\": [{\"label\": \"Not shown here yet\"}]}";
          count++;
        }
        continue;
      }
      if (!read.section_json.empty()) {
        r_sections += std::string(r_sections.empty() ? "" : ", ") + read.section_json;
        count++;
      }
    }
  });
  return whole && count > 0;
}

bool blender::ed::sharit::addon_sidebar_native_show(bContext *C,
                                                   ScrArea * /*main_area*/,
                                                   const std::string &category)
{
  if (C == nullptr || !layout_reader_on()) {
    return false;
  }
  std::string sections;
  if (!sidebar_category_read(C, CTX_wm_window(C), category, sections, false)) {
    return false;
  }
  panel_set_register(k_sidebar_set, R"({"root": "scene", "needs": "", "sections": []})");
  g_sidebar_native = category;
  trace("panels: the sidebar's %s natively in the dock", category.c_str());
  if (bScreen *screen = CTX_wm_screen(C)) {
    for (ScrArea &a : screen->areabase) {
      if (a.spacetype == SPACE_PROPERTIES) {
        ED_area_tag_redraw(&a);
      }
    }
  }
  return true;
}

std::string blender::ed::sharit::addon_sidebar_native_shown()
{
  return g_sidebar_native;
}

void blender::ed::sharit::addon_sidebar_native_clear()
{
  g_sidebar_native.clear();
}

/* -------------------------------------------------------------------- */
/** -=S=- (interface, 12-09) The 3D view's own sidebar in Touch: a Liquid Glass panel at the
 * window's trailing edge (`sharit_touch_layout.mm`), its tabs Blender's categories, its panels
 * read in the main 3D view's sidebar region. Open and closed, and the chosen tab, stay Blender's
 * (the region's hidden flag; its active category). */

std::vector<std::string> blender::ed::sharit::view3d_sidebar_categories(
    bContext *C, wmWindow *win, std::vector<std::string> *r_addon_only)
{
  std::vector<std::string> out;
  /* (Each category shown now, in Blender's order, and whether a panel of Blender's own is in it:
   * an add-on's panel has its module as owner.) -=S=- (interface, 12-09) */
  std::vector<std::pair<std::string, bool>> found;
  ScrArea *area = nullptr;
  ARegion *region = main_sidebar(win, &area);
  if (C == nullptr || region == nullptr || area->spacetype != SPACE_VIEW3D ||
      region->runtime->type == nullptr)
  {
    return out;
  }
  with_region_context(C, win, area, region, [&]() {
    const WorkSpace *workspace = CTX_wm_workspace(C);
    for (PanelType &pt : region->runtime->type->paneltypes) {
      if (pt.parent != nullptr || pt.category[0] == '\0' || (pt.flag & PANEL_TYPE_INSTANCED)) {
        continue;
      }
      if (!sidebar_panel_in_mode(C, area, pt)) {
        continue;
      }
      if (pt.owner_id[0] && workspace && !BKE_workspace_owner_id_check(workspace, pt.owner_id)) {
        continue;
      }
      if (pt.draw && pt.poll && !pt.poll(C, &pt)) {
        continue;
      }
      auto it = std::find_if(found.begin(), found.end(), [&](const auto &f) {
        return f.first == pt.category;
      });
      if (it == found.end()) {
        found.emplace_back(pt.category, pt.owner_id[0] == '\0');
      }
      else if (pt.owner_id[0] == '\0') {
        it->second = true;
      }
    }
  });
  for (const auto &[category, blender_own] : found) {
    if (blender_own || r_addon_only == nullptr) {
      out.push_back(category);
    }
    else {
      r_addon_only->push_back(category);
    }
  }
  return out;
}

std::string blender::ed::sharit::view3d_sidebar_category(wmWindow *win,
                                                        const std::vector<std::string> &categories)
{
  ScrArea *area = nullptr;
  ARegion *region = main_sidebar(win, &area);
  if (region == nullptr || categories.empty()) {
    return {};
  }
  /* (Blender's own record of the tabs chosen, latest first: the first that shows now. Blender's
   * `panel_category_active_get` asks its last layout's tabs, which a hidden region hasn't.) */
  for (PanelCategoryStack &pc : region->panels_category_active) {
    if (std::find(categories.begin(), categories.end(), pc.idname) != categories.end()) {
      return pc.idname;
    }
  }
  return categories.front();
}

void blender::ed::sharit::view3d_sidebar_category_set(wmWindow *win, const std::string &category)
{
  ScrArea *area = nullptr;
  if (ARegion *region = main_sidebar(win, &area)) {
    ui::panel_category_active_set(region, category.c_str());
  }
}

bool blender::ed::sharit::view3d_sidebar_open(wmWindow *win)
{
  ScrArea *area = nullptr;
  const ARegion *region = main_sidebar(win, &area);
  return region && area->spacetype == SPACE_VIEW3D && !(region->flag & RGN_FLAG_HIDDEN);
}

void *blender::ed::sharit::view3d_sidebar_view(wmWindow *win)
{
  ScrArea *area = nullptr;
  ARegion *region = main_sidebar(win, &area);
  if (region == nullptr) {
    return nullptr;
  }
  panel_set_register(k_view3d_sidebar_set, R"({"root": "scene", "needs": "", "sections": []})");
  SHPanelHost *host = [[SHPanelHost alloc] initWithFrame:CGRectMake(0, 0, 320, 600)];
  host.panelSetName = @(k_view3d_sidebar_set);
  host.accessibilityIdentifier = @"view3d-sidebar.panels";
  [host sk_setWin:win area:area region:region];
  return (__bridge_retained void *)host;
}

void blender::ed::sharit::view3d_sidebar_view_refresh(void *view,
                                                     bContext *C,
                                                     wmWindow *win,
                                                     const std::string &category)
{
  SHPanelHost *host = (__bridge SHPanelHost *)view;
  if (host == nil || C == nullptr) {
    return;
  }
  ScrArea *area = nullptr;
  ARegion *region = main_sidebar(win, &area);
  if (region == nullptr) {
    return;
  }
  /* (The main 3D view's sidebar region now: another workspace's, after a switch.) */
  [host sk_setWin:win area:area region:region];
  [host sk_setSidebarCategory:category];
  with_region_context(C, win, area, region, [&]() {
    [host refreshWithContext:C];
  });
}

bool blender::ed::sharit::view3d_sidebar_blender_draws()
{
  return g_view3d_sidebar_blender_draws;
}

/** \} */

static const char *native_set_for_region(bContext *C, wmWindow *win, ScrArea *area, ARegion *region)
{
  if (C == nullptr || area == nullptr || area->spacetype != SPACE_PROPERTIES) {
    return nullptr;
  }
  SpaceProperties *sbuts = reinterpret_cast<SpaceProperties *>(area->spacedata.first());
  if (sbuts == nullptr) {
    return nullptr;
  }
  /* -=S=-: an add-on's sidebar category shown natively in the dock (not the main editor's own
   * Properties, when the main editor is one). */
  if (!g_sidebar_native.empty() && win &&
      area != frame_main_area(WM_window_get_active_screen(win)))
  {
    return k_sidebar_set;
  }
  const char *set = nullptr;
  with_region_context(C, win, area, region, [&]() {
    const Object *ob = static_cast<const Object *>(
        CTX_data_pointer_get_type(C, "object", RNA_Object).data);
    /* A pin to an object: the set is that object's (a camera's Data tab). The context's "object"
     * follows the editor's path, which Blender computes when it draws the editor, and in Touch
     * the native view draws it: the path still names the active object (PN's first try: a
     * pinned camera showed the active mesh's Data rows). */
    if (sbuts->pinid && GS(sbuts->pinid->name) == ID_OB) {
      ob = reinterpret_cast<const Object *>(sbuts->pinid);
    }
    set = panel_set_for_tab(sbuts, ob, CTX_wm_workspace(C), CTX_data_scene(C));
    if (set == nullptr) {
      return;
    }
    std::shared_ptr<const PanelSetDesc> desc = panel_set_get(set);
    const Roots roots = roots_from_context(C);
    if (desc->sections.empty() || !desc->needs.evaluate(RnaResolver(roots, PointerRNA()))) {
      set = nullptr;
    }
    /* -=S=-: the user asked for Blender's layout of this tab, for its add-ons' panels. */
    else if (tab_in_blender_layout(C, region, sbuts->mainb)) {
      set = nullptr;
    }
  });
  return set;
}

/** Why `host`'s region no longer shows a tab with a native version (nullptr while it does). */
static const char *region_invalid_reason(SHPanelHost *host)
{
  wmWindowManager *wm = static_cast<wmWindowManager *>(G_MAIN->wm.first());
  if (wm == nullptr) {
    return "no window manager";
  }
  for (wmWindow &win : wm->windows) {
    if (&win != host.wmWin) {
      continue;
    }
    bScreen *screen = WM_window_get_active_screen(&win);
    for (ScrArea &area : screen->areabase) {
      if (&area != host.area) {
        continue;
      }
      if (area.spacetype != SPACE_PROPERTIES) {
        return "area is no longer a Properties editor";
      }
      SpaceProperties *sbuts = reinterpret_cast<SpaceProperties *>(area.spacedata.first());
      if (sbuts == nullptr) {
        return "no Properties space data";
      }
      for (ARegion &region : area.regionbase) {
        if (&region == host.region) {
          const char *set = native_set_for_region(door::context(), &win, &area, &region);
          if (set == nullptr) {
            static char buf[64];
            snprintf(buf, sizeof(buf), "tab %d has no native version now", int(sbuts->mainb));
            return buf;
          }
          if (!STREQ(set, host.panelSetName.UTF8String)) {
            /* Another native tab: the host is rebuilt with that tab's description. */
            host.panelSetName = @(set);
          }
          if (region.flag & RGN_FLAG_HIDDEN) {
            return "region hidden (RGN_FLAG_HIDDEN)";
          }
          if (!region.runtime->visible) {
            return "region runtime not visible";
          }
          return nullptr;
        }
      }
      return "region not in its area";
    }
    return "area not on the window's active screen";
  }
  return "window gone";
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Deferred UIKit Work
 *
 * Blender lays out and draws regions inside the display's update cycle, where UIKit is in the
 * middle of its own trait and layout pass; creating, attaching, resizing or removing views there
 * crashed UIKit (`-[UIView _ancestorTintColor]` during the pre-layout trait update). So Blender's
 * callbacks only record what changed, and all UIKit work runs on the next turn of the main run
 * loop, with Blender's context pointed at the region it is for.
 * \{ */

/** A region to refresh, by name (F2): found again when the refresh runs, a turn later. */
struct PendingRefresh {
  keys::Place place;
};
static std::vector<PendingRefresh> g_pending_refreshes;
static bool g_refresh_scheduled = false;
static bool g_sync_scheduled = false;


/** Runs `fn` with the context's window, area and region set, then restores them. */
void blender::ed::sharit::panels_private::with_region_context(
    bContext *C, wmWindow *win, ScrArea *area, ARegion *region, const std::function<void()> &fn)
{
  const door::Scope scope(C, door::Where::region_of(win, area, region));
  if (!scope.ok()) {
    /* (The region is no longer among Blender's: nothing of it to read or lay out.) */
    trace("panels: region %p is gone, its work is dropped", (void *)region);
    return;
  }
  fn();
}

/** A message-bus change: refresh the host in place on the next run-loop turn (outside Blender's
 * draw), with Blender's context pointed at its region. */
static void host_schedule_message_refresh(SHPanelHost *host)
{
  __weak SHPanelHost *weak_host = host;
  dispatch_async(dispatch_get_main_queue(), ^{
    SHPanelHost *h = weak_host;
    bContext *C = door::context();
    if (h == nil || C == nullptr || !h.messagePending || h.superview == nil ||
        region_invalid_reason(h) != nullptr)
    {
      return;
    }
    with_region_context(C, h.wmWin, h.area, h.region, [&]() {
      [h sk_applyPendingMessagesWithContext:C];
    });
  });
}

static void run_pending_refreshes()
{
  g_refresh_scheduled = false;
  std::vector<PendingRefresh> pending = std::move(g_pending_refreshes);
  g_pending_refreshes.clear();
  bContext *C = door::context();
  UIWindow *window = key_window();
  if (C == nullptr || window == nil || !switch_on()) {
    trace("panels refresh skipped (%s)",
          C == nullptr ? "no context" : (window == nil ? "no Blender window" : "switch off"));
    return;
  }
  for (const PendingRefresh &pending_one : pending) {
    const std::optional<keys::PlaceFound> found = pending_one.place.resolve(C);
    if (!found || found->region == nullptr) {
      trace("panels refresh skipped (region %s gone)", pending_one.place.describe().c_str());
      continue;
    }
    const keys::PlaceFound p{found->win, found->area, found->region};
    kit_setup_once(window);
    with_region_context(C, p.win, p.area, p.region, [&]() {
      __strong SHPanelHost *&host = hosts()[pending_one.place];
      if (host == nil) {
        UIView *container = native_container();
        if (container == nil) {
          trace("panels refresh skipped (no native container)");
          return;
        }
        host = [[SHPanelHost alloc] initWithFrame:CGRectZero];
        [container addSubview:host];
        touch_layout_raise();
        trace("panels: host attached");
      }
      [host sk_setWin:p.win area:p.area region:p.region];
      if (!g_sidebar_native.empty() &&
          p.area != frame_main_area(WM_window_get_active_screen(p.win)))
      {
        /* -=S=-: an add-on's sidebar category shown natively in the dock (#native_set_for_region). */
        host.panelSetName = @(k_sidebar_set);
      }
      else if (const SpaceProperties *sbuts = reinterpret_cast<const SpaceProperties *>(
                   p.area->spacedata.first()))
      {
        /* (A pin to an object: that object's set, as #native_set_for_region.) */
        const Object *pinned = (sbuts->pinid && GS(sbuts->pinid->name) == ID_OB) ?
                                   reinterpret_cast<const Object *>(sbuts->pinid) :
                                   nullptr;
        if (const char *set = panel_set_for_tab(sbuts,
                                                pinned ? pinned : window_active_object(p.win),
                                                WM_window_get_active_workspace(p.win),
                                                WM_window_get_active_scene(p.win)))
        {
          host.panelSetName = @(set);
        }
      }
      host.frame = region_frame(p.win, p.region, window);
      host.hidden = NO;
      if (host.nativeRegionAddress != 0 && host.nativeRegionAddress != uintptr_t(p.region)) {
        /* (Its place names another region now, an editor rebuilt: the old one is off the
         * frame's list; by its address, never read.) */
        frame_region_native_set(reinterpret_cast<const ARegion *>(host.nativeRegionAddress),
                                false);
      }
      frame_region_native_set(p.region, true);
      host.nativeRegionAddress = uintptr_t(p.region);
      [host refreshWithContext:C];
      trace("panels: refreshed");
    });
  }
}

static void schedule_panel_refresh(wmWindow *win, ScrArea *area, ARegion *region)
{
  const keys::Place place = keys::Place::of(win, area, region);
  if (place.region_index < 0) {
    return; /* (A region not on its window's screen: nothing to name it by.) */
  }
  for (const PendingRefresh &p : g_pending_refreshes) {
    if (p.place == place) {
      return;
    }
  }
  g_pending_refreshes.push_back({place});
  if (!g_refresh_scheduled) {
    g_refresh_scheduled = true;
    dispatch_async(dispatch_get_main_queue(), ^{
      run_pending_refreshes();
    });
  }
}

/** Hosts follow their regions (size, removal) and the self-test runs: outside Blender's loop. */
static void sync_hosts()
{
  g_sync_scheduled = false;
  bContext *C = door::context();
  if (C == nullptr) {
    return;
  }
  UIWindow *window = key_window();
  const bool on = switch_on();
  for (auto it = hosts().begin(); it != hosts().end();) {
    SHPanelHost *host = it->second;
    const char *reason = on ? region_invalid_reason(host) : "switch off";
    if (reason != nullptr) {
      trace("panels: host removed (%s)", reason);
      [host sk_unsubscribe];
      [host removeFromSuperview];
      /* (The frame's list of native regions is by address: the one this host put there, read
       * from no memory, so a freed region is fine.) */
      frame_region_native_set(reinterpret_cast<const ARegion *>(host.nativeRegionAddress), false);
      if (!on && host.region != nullptr) {
        /* Switching off: Blender's panels come back on the next layout. */
        ED_region_tag_redraw(host.region);
      }
      it = hosts().erase(it);
      continue;
    }
    if (window) {
      const CGRect frame = region_frame(host.wmWin, host.region, window);
      if (!CGRectEqualToRect(frame, host.frame)) {
        host.frame = frame;
      }
    }
    ++it;
  }
  native_container_tidy();
  if (on) {
    selftest_poll(C);
  }
}

namespace blender::ed::sharit {
std::string properties_host_report(bContext *C)
{
  std::string out;
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  wmWindow *win = wm ? wm->windows.first() : nullptr;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (screen == nullptr) {
    return "no screen";
  }
  for (ScrArea &area : screen->areabase) {
    if (area.spacetype != SPACE_PROPERTIES || frame_area_hidden(&area)) {
      continue;
    }
    ARegion *region = BKE_area_find_region_type(&area, RGN_TYPE_WINDOW);
    const SpaceProperties *sbuts = reinterpret_cast<const SpaceProperties *>(area.spacedata.first());
    if (region == nullptr || sbuts == nullptr) {
      continue;
    }
    const char *expected = native_set_for_region(C, win, &area, region);
    auto found = hosts().find(keys::Place::of(win, &area, region));
    SHPanelHost *host = found != hosts().end() ? found->second : nil;
    const bool shown = host && host.superview && !host.hidden && host.alpha > 0.01;
    const char *tab = nullptr;
    PointerRNA sptr = RNA_pointer_create_discrete(
        &screen->id, RNA_SpaceProperties, const_cast<SpaceProperties *>(sbuts));
    if (PropertyRNA *prop = RNA_struct_find_property(&sptr, "context")) {
      RNA_property_enum_identifier(C, &sptr, prop, sbuts->mainb, &tab);
    }
    out += std::string(out.empty() ? "" : "; ") + "tab " + (tab ? tab : "?") + " expects " +
           (expected ? expected : "-") + ", shows " +
           (shown ? host.panelSetName.UTF8String : "-");
  }
  return out.empty() ? "no Properties editor shown" : out;
}
}  // namespace blender::ed::sharit

static void schedule_sync()
{
  if (!g_sync_scheduled) {
    g_sync_scheduled = true;
    dispatch_async(dispatch_get_main_queue(), ^{
      sync_hosts();
    });
  }
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Self-test (development: `Documents/sharit_panels_selftest_request`)
 *
 * The trace, the stall watchdog and the off-screen build. The self-test itself (its poll and its
 * body) is in `sharit_panels_check.mm`.
 * \{ */

namespace blender::ed::sharit {
void trace(const char *fmt, ...)
{
  static FILE *file = nullptr;
  if (file == nullptr) {
    const char *home = getenv("HOME");
    if (home == nullptr) {
      return;
    }
    file = fopen((std::string(home) + "/Documents/run/sharit_trace.log").c_str(), "a");
    if (file == nullptr) {
      return;
    }
  }
  fprintf(file, "%.3f ", CACurrentMediaTime());
  va_list args;
  va_start(args, fmt);
  vfprintf(file, fmt, args);
  va_end(args);
  fputc('\n', file);
  fflush(file);
}

/* -------------------------------------------------------------------- */
/* Development stall watchdog (while a native switch is on): when the main loop stops ticking for
 * 3 s, a background thread pauses the main thread, walks its frame pointers and writes the call
 * stack to the trace as image+offset (symbolicated on the Mac with `atos`). */

static std::atomic<int64_t> g_ticks{0};
static mach_port_t g_main_thread = MACH_PORT_NULL;

static void watchdog_sample()
{
  if (g_main_thread == MACH_PORT_NULL || thread_suspend(g_main_thread) != KERN_SUCCESS) {
    return;
  }
  arm_thread_state64_t state;
  mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
  uintptr_t pcs[48];
  int n = 0;
  if (thread_get_state(g_main_thread, ARM_THREAD_STATE64, (thread_state_t)&state, &count) ==
      KERN_SUCCESS)
  {
    pcs[n++] = uintptr_t(arm_thread_state64_get_pc(state));
    pcs[n++] = uintptr_t(arm_thread_state64_get_lr(state));
    uintptr_t fp = uintptr_t(arm_thread_state64_get_fp(state));
    while (fp && n < 48 && (fp & 7) == 0) {
      const uintptr_t *frame = reinterpret_cast<const uintptr_t *>(fp);
      const uintptr_t next = frame[0];
      const uintptr_t ret = frame[1] & 0x0000000fffffffffULL; /* Strip pointer authentication. */
      if (ret == 0) {
        break;
      }
      pcs[n++] = ret;
      if (next <= fp) {
        break;
      }
      fp = next;
    }
  }
  thread_resume(g_main_thread);
  trace("WATCHDOG: main loop stalled; main thread stack (%d frames):", n);
  for (int i = 0; i < n; i++) {
    Dl_info info;
    const uintptr_t pc = pcs[i] & 0x0000000fffffffffULL;
    if (dladdr(reinterpret_cast<void *>(pc), &info) && info.dli_fname) {
      const char *image = strrchr(info.dli_fname, '/');
      trace("  #%02d %s+0x%lx %s+%ld",
            i,
            image ? image + 1 : info.dli_fname,
            (unsigned long)(pc - uintptr_t(info.dli_fbase)),
            info.dli_sname ? info.dli_sname : "?",
            info.dli_saddr ? long(pc - uintptr_t(info.dli_saddr)) : 0L);
    }
    else {
      trace("  #%02d 0x%lx", i, (unsigned long)pc);
    }
  }
}

static std::atomic<double> g_last_tick_time{0.0};
static std::atomic<bool> g_stall_sampling{false};

/** Kept so its memory stays counted after the measurement (development only). */
static SHPanelHost *g_offscreen_panel = nil;

void native_panel_build_offscreen(bContext *C, wmWindow *win, ScrArea *area, ARegion *region)
{
  g_offscreen_panel = nil;
  with_region_context(C, win, area, region, [&]() {
    SHPanelHost *host = [[SHPanelHost alloc] initWithFrame:CGRectMake(0, 0, 360, 1200)];
    [host sk_setWin:win area:area region:region];
    [host refreshWithContext:C];
    [host layoutIfNeeded];
    g_offscreen_panel = host;
  });
}

void stall_sampler_set(bool on)
{
  static dispatch_source_t timer = nullptr;
  g_stall_sampling = on;
  if (!on || timer != nullptr) {
    return;
  }
  dispatch_queue_t queue = dispatch_queue_create("SHARiT stall sampler", DISPATCH_QUEUE_SERIAL);
  timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
  __block int samples = 0;
  __block bool in_stall = false;
  dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_MSEC * 10, NSEC_PER_MSEC);
  dispatch_source_set_event_handler(timer, ^{
    if (!g_stall_sampling.load()) {
      in_stall = false;
      return;
    }
    const double gap = CACurrentMediaTime() - g_last_tick_time.load();
    if (gap < 0.060) {
      in_stall = false;
      return;
    }
    if (!in_stall && samples < 2) {
      in_stall = true;
      samples++;
      trace("STALL: no main-loop tick for %.0f ms", gap * 1000.0);
      watchdog_sample();
    }
  });
  dispatch_resume(timer);
}

static void watchdog_start()
{
  static bool started = false;
  if (started) {
    return;
  }
  started = true;
  g_main_thread = pthread_mach_thread_np(pthread_self());
  dispatch_queue_t queue = dispatch_queue_create("SHARiT stall watchdog", DISPATCH_QUEUE_SERIAL);
  static dispatch_source_t timer = dispatch_source_create(
      DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
  __block int64_t last = -1;
  __block int64_t last_second = 0;
  __block int quiet = 0;
  __block int samples = 0;
  __block int seconds = 0;
  dispatch_source_set_timer(timer,
                            dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4),
                            NSEC_PER_SEC / 4,
                            NSEC_PER_SEC / 40);
  dispatch_source_set_event_handler(timer, ^{
    const int64_t now = g_ticks.load();
    quiet = (now == last) ? quiet + 1 : 0;
    last = now;
    /* The main loop's rate, once a second for the first two minutes. */
    if (++seconds % 4 == 0 && seconds <= 4 * 120) {
      trace("watchdog: %lld main-loop ticks in the last second", (long long)(now - last_second));
      last_second = now;
    }
    /* A gap of a second or more: what is the main thread doing (at most 12 samples)? */
    if (quiet == 4 && samples < 12) {
      samples++;
      watchdog_sample();
    }
  });
  dispatch_resume(timer);
}

std::string documents_dir()
{
  const char *home = getenv("HOME");
  return home ? std::string(home) + "/Documents" : std::string();
}
}  // namespace blender::ed::sharit

/** \} */

/* -------------------------------------------------------------------- */
/** \name Public API
 * \{ */

namespace blender::ed::sharit {

void in_region_context(bContext *C,
                       wmWindow *win,
                       ScrArea *area,
                       ARegion *region,
                       const std::function<void()> &fn)
{
  with_region_context(C, win, area, region, fn);
}

void next_turn(std::function<void(bContext *C)> fn)
{
  dispatch_async(dispatch_get_main_queue(), ^{
    if (bContext *C = door::context()) {
      fn(C);
    }
  });
}

CGRect native_region_frame(wmWindow *win, ARegion *region, UIWindow *window)
{
  return region_frame(win, region, window);
}

bool properties_region_layout(const bContext *C_const, ARegion *region)
{
  if (!switch_on()) {
    return false;
  }
  bContext *C = const_cast<bContext *>(C_const);
  if (native_set_for_region(C, CTX_wm_window(C), CTX_wm_area(C), region) == nullptr) {
    /* Blender's own tab here: an earlier tab's host must not stay over it (removed on the
     * next run-loop turn, as every host change is). */
    door::context_set(C);
    schedule_sync();
    return false;
  }
  UIWindow *window = key_window();
  if (window == nil) {
    return false;
  }
  trace("panels layout: region %p (native views on the next run-loop turn)", (void *)region);
  door::context_set(C);
  schedule_panel_refresh(CTX_wm_window(C), CTX_wm_area(C), region);
  return true;
}

/** Redraws every editor of `spacetype` (so a switch turned on shows its native version at once:
 * the native views are built from the region's layout, which only runs on a redraw). */
static void tag_editors_redraw(short spacetype)
{
  wmWindowManager *wm = static_cast<wmWindowManager *>(G_MAIN->wm.first());
  if (wm == nullptr) {
    return;
  }
  for (wmWindow &win : wm->windows) {
    bScreen *screen = WM_window_get_active_screen(&win);
    for (ScrArea &area : screen->areabase) {
      if (area.spacetype == spacetype) {
        ED_area_tag_redraw(&area);
      }
    }
  }
}

/**
 * A native operator button is enabled only while its operator's poll passes in its Properties
 * editor, as Blender's own button would be (Object › Collections' "Add to Collection" in Pose
 * mode did nothing when pressed). Twice a second.
 */
static void poll_buttons_tick(bContext *C)
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (g_poll_buttons == nil || now - last < 0.5) {
    return;
  }
  last = now;
  for (SKButton *button in g_poll_buttons.keyEnumerator.allObjects) {
    if (button.window == nil) {
      continue;
    }
    SHPanelHost *host = nil;
    for (UIView *v = button.superview; v != nil && host == nil; v = v.superview) {
      if ([v isKindOfClass:SHPanelHost.class]) {
        host = (SHPanelHost *)v;
      }
    }
    wmOperatorType *ot = WM_operatortype_find([g_poll_buttons objectForKey:button].UTF8String,
                                              true);
    if (host == nil || host.region == nullptr || host.wmWin == nullptr || ot == nullptr) {
      continue;
    }
    /* Only an editor that is still there (a file load or a workspace switch frees them): the
     * door finds the host's region again. */
    const door::Scope in_host(C, [host sk_where]);
    if (!in_host.ok()) {
      continue;
    }
    std::optional<door::Scope> in_main;
    if (panel_set_get(host.panelSetName.UTF8String)->main_context && !sk_host_is_its_editor(C)) {
      /* A set about the main editor: its buttons run there (#sk_runOperator), so they are polled
       * there. In the Properties editor's context an editor's own operators fail their poll (the
       * Movie Clip editor's want its space: without this every clip button was
       * greyed in the dock, and Detect Features not run). */
      in_main.emplace(C, door::Where::main_view());
    }
    const bool can = WM_operator_poll(C, ot);
    if (button.enabled != can) {
      button.enabled = can;
    }
  }
}

/** The panel hosts shown in popovers (#panel_popover_view). */
static NSHashTable<SHPanelHost *> *popover_hosts()
{
  static NSHashTable<SHPanelHost *> *hosts = [NSHashTable weakObjectsHashTable];
  return hosts;
}

/** Popover hosts on screen: refreshed a few times a second with their 3D view as the context
 * (values, lists and rows follow Blender's data as the dock's do). */
static void popover_hosts_tick(bContext *C)
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 0.25) {
    return;
  }
  last = now;
  for (SHPanelHost *host in popover_hosts().allObjects) {
    if (host.window == nil) {
      continue;
    }
    if (!region_exists(host.wmWin, host.area, host.region)) {
      [SKPopover dismissCurrentAnimated:YES];
      continue;
    }
    with_region_context(C, host.wmWin, host.area, host.region, [&]() {
      [host refreshWithContext:C];
    });
    [host sk_fitPopoverAnimated:YES];
  }
}

void register_search_provider(const char *name, SearchProvider provider)
{
  search_providers()[name] = std::move(provider);
}

/** Heights measured for #panel_rows_height: by the set, the width and what the set shows for
 * the node (its visible sections and rows: the host's own signature). */
/** What #sk_curvePointsKey gives a host, without a view: the curves a plain set shows, "1" for
 * each whose data has a selected point. */
static void append_curve_points(const Roots &roots,
                                const std::vector<VisibleSection> &sections,
                                std::string &key)
{
  for (const VisibleSection &vs : sections) {
    for (const int i : vs.rows) {
      const RowDesc &rd = vs.desc->rows[i];
      if (rd.kind != RowKind::Curve) {
        continue;
      }
      const Binding binding = resolve_property(roots, vs.data, rd.prop, -1);
      std::unique_ptr<CurveSource> source = binding.valid() ?
                                                curve_source_for(binding.ptr, binding.prop) :
                                                nullptr;
      if (!source || !source->valid()) {
        continue; /* (No row is built for it either: #sk_buildCurveRow.) */
      }
      SKCurveModel *model = [[SKCurveModel alloc] initWithKind:SKCurveKind(source->kind())];
      std::vector<CurveOrigin> origins;
      source->read(model, &origins);
      key += model.activeIndex >= 0 ? '1' : '0';
    }
    append_curve_points(roots, vs.children, key);
  }
}

static std::map<std::string, float> &rows_height_cache()
{
  static std::map<std::string, float> cache;
  return cache;
}

void *panel_rows_view(const char *panel_set,
                      const PointerRNA &node,
                      wmWindow *win,
                      ScrArea *area,
                      ARegion *region,
                      const float width)
{
  bContext *C = door::context();
  if (C == nullptr || win == nullptr || area == nullptr || region == nullptr || node.data == nullptr)
  {
    return nullptr;
  }
  SHPanelHost *host = [[SHPanelHost alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 80.0f), 44)];
  host.panelSetName = @(panel_set);
  [host sk_setWin:win area:area region:region];
  [host sk_setRowsNode:node];
  with_region_context(C, win, area, region, [&]() {
    [host refreshWithContext:C];
  });
  CGRect frame = host.frame;
  frame.size.height = [host sk_rowsHeight];
  host.frame = frame;
  return (__bridge_retained void *)host;
}

float panel_rows_refresh(void *view, const PointerRNA &node)
{
  SHPanelHost *host = (__bridge SHPanelHost *)view;
  bContext *C = door::context();
  if (host == nil || C == nullptr || ![host isKindOfClass:SHPanelHost.class] ||
      !region_exists(host.wmWin, host.area, host.region))
  {
    return 0.0f;
  }
  [host sk_setRowsNode:node];
  with_region_context(C, host.wmWin, host.area, host.region, [&]() {
    [host refreshWithContext:C];
  });
  const float height = float([host sk_rowsHeight]);
  rows_height_cache()[std::string(host.signature.UTF8String ?: "") +
                      std::string([host sk_curvePointsKey].UTF8String ?: "") + "@" +
                      std::to_string(int(std::lround(host.bounds.size.width)))] = height;
  return height;
}

float panel_rows_height(const char *panel_set,
                        const PointerRNA &node,
                        wmWindow *win,
                        ScrArea *area,
                        ARegion *region,
                        const float width)
{
  bContext *C = door::context();
  if (C == nullptr || win == nullptr || area == nullptr || region == nullptr || node.data == nullptr)
  {
    return 0.0f;
  }
  /* What the set shows for this node, without a view: the signature a host would build by. */
  std::string sig = std::string(panel_set) + ":";
  with_region_context(C, win, area, region, [&]() {
    std::shared_ptr<const PanelSetDesc> desc = panel_set_get(panel_set);
    Roots roots = roots_from_context(C);
    roots.node = node;
    roots.tree = node.owner_id ? RNA_id_pointer_create(node.owner_id) : PointerRNA();
    PointerRNA root = resolve_data(roots, desc->root);
    std::vector<VisibleSection> visible;
    if (root.data) {
      for (const SectionDesc &section : desc->sections) {
        collect_visible(roots, section, root, visible);
      }
    }
    append_signature(visible, sig);
    append_nodes_usage(visible, sig);
    if (desc->plain) {
      std::string points;
      append_curve_points(roots, visible, points);
      if (!points.empty()) {
        sig += "~" + points;
      }
    }
  });
  const std::string key = sig + "@" + std::to_string(int(std::lround(MAX(width, 80.0f))));
  auto found = rows_height_cache().find(key);
  if (found != rows_height_cache().end()) {
    return found->second;
  }
  /* The first node that shows this: measured on a host built off screen, then remembered. */
  SHPanelHost *host = (__bridge_transfer SHPanelHost *)panel_rows_view(
      panel_set, node, win, area, region, width);
  const float height = host ? float([host sk_rowsHeight]) : 0.0f;
  [host sk_unsubscribe];
  rows_height_cache()[key] = height;
  return height;
}

const char *tool_tab_panel_set(bContext *C, wmWindow *win, ScrArea *area, ARegion *region)
{
  if (C == nullptr || win == nullptr || area == nullptr || region == nullptr) {
    return nullptr;
  }
  const char *set = nullptr;
  with_region_context(C, win, area, region, [&]() {
    /* The rule Touch's Properties keeps for its Tool tab (#panel_set_for_tab), for an editor
     * that is not pinned: the active object's mode, its tool. */
    SpaceProperties sbuts{};
    sbuts.mainb = BCONTEXT_TOOL;
    set = panel_set_for_tab(&sbuts, CTX_data_active_object(C), CTX_wm_workspace(C), CTX_data_scene(C));
    if (set == nullptr) {
      return;
    }
    std::shared_ptr<const PanelSetDesc> desc = panel_set_get(set);
    const Roots roots = roots_from_context(C);
    if (desc->sections.empty() || !desc->needs.evaluate(RnaResolver(roots, PointerRNA()))) {
      set = nullptr;
    }
  });
  return set;
}

bool redo_panel_wanted(bContext *C, std::string *r_name)
{
  wmOperator *op = WM_operator_last_redo(C);
  if (op == nullptr || op->ptr == nullptr) {
    return false;
  }
  /* As Blender's own panel polls (`interface_region_hud.cc`, `last_redo_poll`), where the
   * operator ran. */
  ContextScope scope(C);
  redo_context_set(C);
  /* (The settings' popover is hosted in the window's largest 3D view, #panel_popover_view: with
   * none on the screen there would be nothing to open.) */
  wmWindow *win = CTX_wm_window(C);
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (screen == nullptr || BKE_screen_find_big_area(screen, SPACE_VIEW3D, 0) == nullptr) {
    return false;
  }
  if (ScrArea *area = CTX_wm_area(C)) {
    const ARegion *hud = BKE_area_find_region_type(area, RGN_TYPE_HUD);
    if (hud && (hud->flag & RGN_FLAG_HIDDEN_BY_USER)) {
      return false;
    }
  }
  if (!(WM_operator_repeat_check(C, op) && WM_operator_ui_poll(op->type, op->ptr) &&
        WM_operator_poll(C, op->type)))
  {
    return false;
  }
  if (r_name) {
    *r_name = WM_operatortype_name(op->type, op->ptr);
  }
  return true;
}

void *panel_popover_view(const char *panel_set)
{
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  wmWindow *win = wm ? wm->windows.first() : nullptr;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  ScrArea *area = screen ? BKE_screen_find_big_area(screen, SPACE_VIEW3D, 0) : nullptr;
  ARegion *region = area ? BKE_area_find_region_type(area, RGN_TYPE_WINDOW) : nullptr;
  return panel_popover_view_in(panel_set, win, area, region);
}

void *panel_popover_view_in(const char *panel_set, wmWindow *win, ScrArea *area, ARegion *region)
{
  bContext *C = door::context();
  if (C == nullptr || win == nullptr || area == nullptr || region == nullptr) {
    return nullptr;
  }
  SHPanelHost *host = [[SHPanelHost alloc] initWithFrame:CGRectMake(0, 0, 340, 440)];
  host.panelSetName = @(panel_set);
  [host sk_setWin:win area:area region:region];
  [popover_hosts() addObject:host];
  with_region_context(C, win, area, region, [&]() {
    [host refreshWithContext:C];
  });
  /* Handed over retained: the hosts table holds it weakly, so without this the host was freed
   * as this returns and the popover got a dead view. */
  return (__bridge_retained void *)host;
}

void main_loop_tick(bContext *C)
{
  door::context_set(C);
  popover_hosts_tick(C);
  icon_previews_tick();
  g_ticks.fetch_add(1);
  g_last_tick_time = CACurrentMediaTime();
  /* A switch turned on: redraw so the native versions appear without waiting for a change. */
  static bool panels_were_on = false, outliner_was_on = false;
  const bool panels_on = switch_on();
  const bool outliner_on = outliner_switch_on();
  if ((panels_on || outliner_on) && !(panels_were_on || outliner_was_on)) {
    watchdog_start();
  }
  if (panels_on && !panels_were_on) {
    trace("tick: panels switch on, redrawing Properties");
    tag_editors_redraw(SPACE_PROPERTIES);
  }
  if (outliner_on && !outliner_was_on) {
    trace("tick: Outliner switch on, redrawing Outliners");
    tag_editors_redraw(SPACE_OUTLINER);
  }
  panels_were_on = panels_on;
  outliner_was_on = outliner_on;
  /* An eyedropper running (Blender's): show the bar with its Cancel. */
  if (switch_on() || outliner_on) {
    static bool eyedropping = false;
    const bool running = blender_eyedropper_window() != nullptr;
    if (running != eyedropping) {
      eyedropping = running;
      trace("eyedropper %s", running ? "running: bar shown" : "ended");
      dispatch_async(dispatch_get_main_queue(), ^{
        eyedropper_bar_update(running);
      });
    }
  }
  /* Blender's own popups draw in its window, under SHARiT's: step aside while one is open. */
  if (g_overlay_window != nil) {
    /* One of Blender's popups in the main window: only the native views under it give way. One
     * in another window (Preferences' panel): all of them, as before. */
    rcti rects[8];
    bool other_window = false;
    const int rects_num = std::min(popups_blender_rects(rects, 8, &other_window), 8);
    wmWindowManager *wm_now = CTX_wm_manager(C);
    wmWindow *win_now = wm_now ? wm_now->windows.first() : nullptr;
    UIWindow *uiwin_now = blender_window();
    std::vector<CGRect> way_rects;
    bool partial = rects_num > 0 && !other_window && win_now != nullptr && uiwin_now != nil;
    if (partial) {
      const float w = float(WM_window_native_pixel_x(win_now));
      const float h = float(WM_window_native_pixel_y(win_now));
      const CGFloat s = CGFloat(w) / MAX(uiwin_now.bounds.size.width, 1.0);
      for (int i = 0; i < rects_num; i++) {
        const rcti &r = rects[i];
        /* (However much of the window it covers: the views under it hide, and a native region
         * under them keeps showing the 3D view, not its own empty background.) */
        way_rects.push_back(CGRectMake(CGFloat(r.xmin) / s, CGFloat(h - float(r.ymax)) / s,
                                       CGFloat(BLI_rcti_size_x(&r)) / s,
                                       CGFloat(BLI_rcti_size_y(&r)) / s));
      }
    }
    bool rects_changed = partial != g_way_partial || way_rects.size() != g_way_rects.size();
    for (size_t i = 0; !rects_changed && i < way_rects.size(); i++) {
      rects_changed = !CGRectEqualToRect(way_rects[i], g_way_rects[i]);
    }
    if (rects_changed) {
      g_way_partial = partial;
      g_way_rects = partial ? way_rects : std::vector<CGRect>();
      dispatch_async(dispatch_get_main_queue(), ^{
        overlay_apply_give_way();
      });
    }
    const bool give_way = blender_popup_open() && !partial;
    if (give_way != g_give_way) {
      g_give_way = give_way;
      frame_native_hidden_set(give_way);
      trace("native views %s (Blender popup %s)", give_way ? "step aside" : "back",
            give_way ? "open" : "closed");
      dispatch_async(dispatch_get_main_queue(), ^{
        overlay_update_visibility();
      });
    }
  }
  frame_register();
  back_to_touch_register(); /* -=S=- */
  frame_tick();
  frame_check_tick(C);
  style_check_tick(C);
  panel_check_tick(C);
  touch_layout_tick(C);
  sculpt_rail_tick(C);
  sculpt_matcap_tick(C);
  popups_tick();
  number_pad_tick();
  number_pad_request_if_asked(C);
  popups_check_tick(C);
  files_sheet_watch(C); /* -=S=- */
  workspaces_check_tick(C);
  dock_check_tick(C);
  poll_buttons_tick(C);
  outliner_tick(C);
  bench_tick(C);
  /* (The actions' notifiers redraw the region, which refreshes the native panel.) */
  door::drain(C);
  if (!hosts().empty() || switch_on()) {
    schedule_sync();
  }
}

bool active_property_override(PointerRNA *r_ptr, PropertyRNA **r_prop, int *r_index, int *r_state)
{
  if (!g_override.active) {
    return false;
  }
  *r_ptr = g_override.ptr;
  *r_prop = g_override.prop;
  *r_index = g_override.index;
  *r_state = g_override.state;
  return true;
}

}  // namespace blender::ed::sharit

/** \} */

/* -------------------------------------------------------------------- */
/** \name Development: a row found, pressed or set by name
 *
 * (What the bench's checks and the self-test share. The self-test's body is in
 * `sharit_panels_check.mm`.)
 * \{ */

/** A row by its property identifier, generated rows included. */
LiveRow *blender::ed::sharit::panels_private::st_find_any(SHPanelHost *host, const char *identifier)
{
  for (LiveRow &live : [host rows]) {
    if (live.binding.valid() && live.info.identifier == identifier) {
      return &live;
    }
  }
  return nullptr;
}

std::string blender::ed::sharit::panel_rows_dev_press(void *view, const std::string &op)
{
  SHPanelHost *host = (__bridge SHPanelHost *)view;
  if (host == nil || ![host isKindOfClass:SHPanelHost.class]) {
    return "no rows FAIL";
  }
  for (LiveRow &live : [host rows]) {
    if (live.desc == nullptr || live.desc->op != op) {
      continue;
    }
    for (UIView *control in live.controls) {
      if ([control isKindOfClass:UIControl.class]) {
        [(UIControl *)control sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
        return "pressed";
      }
    }
    return "an operator row with no button FAIL";
  }
  /* An operator row (a set's, a popover's from Blender's button): its button by its operator. */
  NSString *wanted = ns("op:" + op);
  UIControl *found = nil;
  std::function<void(UIView *)> walk = [&](UIView *v) {
    if (found == nil && [v isKindOfClass:UIControl.class] &&
        [v.accessibilityIdentifier isEqualToString:wanted])
    {
      found = (UIControl *)v;
    }
    for (UIView *sub in v.subviews) {
      walk(sub);
    }
  };
  walk(host);
  if (found != nil) {
    [found sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
    return "pressed";
  }
  return "no such operator row FAIL";
}

std::string blender::ed::sharit::panel_rows_dev_set(void *view,
                                                    const std::string &identifier,
                                                    const std::string &value)
{
  SHPanelHost *host = (__bridge SHPanelHost *)view;
  bContext *C = door::context();
  if (host == nil || C == nullptr || ![host isKindOfClass:SHPanelHost.class]) {
    return "no rows FAIL";
  }
  LiveRow *live = st_find_any(host, identifier.c_str());
  if (live == nullptr) {
    return "no such row FAIL";
  }
  const Binding b = live->binding;
  std::string done = "set";
  with_region_context(C, host.wmWin, host.area, host.region, [&]() {
    PointerRNA ptr = b.ptr;
    switch (RNA_property_type(b.prop)) {
      case PROP_BOOLEAN:
        set_bool(C, b, -1, value == "1" || value == "true");
        break;
      case PROP_INT:
      case PROP_FLOAT:
        set_number(C, b, -1, atof(value.c_str()));
        break;
      case PROP_STRING:
        set_string(C, b, value);
        break;
      case PROP_ENUM: {
        int choice = 0;
        if (!RNA_property_enum_value(C, &ptr, b.prop, value.c_str(), &choice)) {
          done = "no such choice FAIL";
          return;
        }
        set_enum(C, b, choice);
        break;
      }
      default:
        done = "not a kind the checks set FAIL";
        return;
    }
    finish_edit(C, b, -1);
  });
  return done;
}

/** \} */
