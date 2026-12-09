/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit
 *
 * The 3D view's asset shelf as SHARiT's own view, in the drawer's slot (the user:
 * "the brush library at the bottom ... is still using blenders interface shapes and design
 * ... redesign it to apple's human interface guidelines and liquid glass"). Blender's shelf
 * region stays hidden; this reads the same data Blender's grid does (`AssetView::build_items`):
 *
 * - the shelf instance of the main 3D view for its mode (Sculpt's and the paint modes' brushes,
 *   Pose mode's poses), its asset library, the assets the shelf type accepts, in the active
 *   catalog, matching the search;
 * - the tabs: All and the catalogs the shelf shows (Blender's own list, changed from the catalogs
 *   menu as Blender's catalog selector changes it);
 * - a tap runs the shelf type's activate operator (`BRUSH_OT_asset_activate`), as a click in
 *   Blender's grid does; the active asset (the paint's brush) is ringed;
 * - the active catalog, the search and the row count are the shelf's own settings, saved with
 *   the 3D view as Blender saves them.
 *
 * HIG: Liquid Glass for the controls only (the bar's capsules), not the thumbnails; catalogs as
 * scrolling chips (a segmented control holds a few short options, catalogs can be many); the
 * system's search field; the selected item marked with the accent ring.
 */

#import <UIKit/UIKit.h>

#include <algorithm>
#include <fnmatch.h>
#include <map>
#include <set>
#include <string>
#include <vector>

#include "AS_asset_catalog.hh"
#include "AS_asset_catalog_path.hh"
#include "AS_asset_catalog_tree.hh"
#include "AS_asset_library.hh"
#include "AS_asset_representation.hh"

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_preview_image.hh"
#include "BKE_screen.hh"

#include "BLI_string.hh"

#include "DNA_asset_types.h"
#include "DNA_screen_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "ED_asset_list.hh"
#include "ED_asset_menu_utils.hh"
#include "ED_asset_shelf.hh"
#include "ED_sharit_frame.hh"

#include "RNA_access.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "intern/asset_shelf.hh"

#include "sharit_asset_shelf.hh"
#include "sharit_door.hh"
#include "sharit_internal.hh"

#import "SKGlass.h"
#import "SKImageViews.h"
#import "SKTheme.h"

#if !__has_feature(objc_arc)
#  error "sharit_asset_shelf.mm must be compiled with -fobjc-arc"
#endif

#include "ED_sharit_frame.hh"

using namespace blender;
namespace shelf_ns = blender::ed::asset::shelf;

namespace {

struct TabModel {
  std::string name;
  std::string path; /* Empty: All. */
  bool active = false;
};

struct TileModel {
  std::string id; /* The asset's identifier in its library. */
  std::string name;
  bool active = false;
};

struct CatalogModel {
  std::string path;
  std::string name;
  int depth = 0;
  bool enabled = false;
};

struct ShelfModel {
  bool ok = false;
  bool loading = false;
  std::string type;
  std::string search;
  std::vector<TabModel> tabs;
  std::vector<TileModel> tiles;
  std::vector<CatalogModel> catalogs;

  std::string stamp() const
  {
    std::string s = type + "|" + search + "|" + (loading ? "l" : "") + "|";
    for (const TabModel &t : tabs) {
      s += t.path + (t.active ? "*" : "") + ";";
    }
    s += "|";
    for (const TileModel &t : tiles) {
      s += t.id + (t.active ? "*" : "") + ";";
    }
    s += "|";
    for (const CatalogModel &c : catalogs) {
      s += c.path + (c.enabled ? "+" : "") + ";";
    }
    return s;
  }
};

/** The shelf a view reads and edits instead of the main 3D view's: Blender's own shelf instance
 * for the asset shelf popover (`get_shelf_for_popup`: its catalog and search its own, the
 * drawer's left alone). Set by the view for the length of each read or edit. */
AssetShelf *g_source = nullptr;
struct SourceScope {
  AssetShelf *prev;
  explicit SourceScope(AssetShelf *shelf) : prev(g_source)
  {
    g_source = shelf;
  }
  ~SourceScope()
  {
    g_source = prev;
  }
};

/** An edit queued by a view: the popover's shelf found when it runs (F2: by then the popover may
 * have closed; then `ok()` is false and nothing is edited, not the drawer's shelf instead). */
struct ShelfEditScope {
  bool ok_;
  SourceScope scope_;
  explicit ShelfEditScope(const bool popup)
      : ok_(!popup || ed::sharit::popover_asset_shelf_now() != nullptr),
        scope_(popup ? ed::sharit::popover_asset_shelf_now() : nullptr)
  {
  }
  bool ok() const
  {
    return ok_;
  }
};

/** The main window, its main 3D view's area and window region. */
struct MainShelfView {
  wmWindow *win = nullptr;
  ScrArea *area = nullptr;
  ARegion *region = nullptr;
  AssetShelf *shelf = nullptr;
};

MainShelfView main_shelf_view(bContext *C)
{
  MainShelfView v;
  wmWindowManager *wm = CTX_wm_manager(C);
  v.win = wm ? wm->windows.first() : nullptr;
  bScreen *screen = v.win ? WM_window_get_active_screen(v.win) : nullptr;
  v.area = screen ? ed::sharit::frame_main_area(screen) : nullptr;
  if (v.area == nullptr || v.area->spacetype != SPACE_VIEW3D) {
    v.area = nullptr;
    return v;
  }
  v.region = BKE_area_find_region_type(v.area, RGN_TYPE_WINDOW);
  v.shelf = g_source ? g_source : shelf_ns::active_shelf_from_area(v.area);
  return v;
}

/** Runs `fn` with the main 3D view's window, area and region in the context (as Blender's grid,
 * a region of that area, has them). */
template<typename Fn> void in_main_view(bContext *C, const MainShelfView &v, Fn fn)
{
  const ed::sharit::door::Scope scope(C, ed::sharit::door::Where::given(v.win, v.area, v.region));
  fn();
}

/** Blender's filter (`AssetViewItem::should_be_filtered_visible`, the view's "*text*"). */
bool matches_search(const std::string &search, StringRefNull name)
{
  if (search.empty()) {
    return true;
  }
  const std::string pattern = "*" + search + "*";
  return fnmatch(pattern.c_str(), name.c_str(), FNM_CASEFOLD) == 0;
}

std::optional<asset_system::AssetCatalogFilter> catalog_filter(const AssetShelf &shelf,
                                                               const asset_system::AssetLibrary &library)
{
  if (shelf_ns::settings_is_all_catalog_active(shelf.settings) ||
      !shelf.settings.active_catalog_path)
  {
    return std::nullopt;
  }
  const asset_system::AssetCatalog *catalog = library.catalog_service().find_catalog_by_path(
      shelf.settings.active_catalog_path);
  if (catalog == nullptr) {
    return std::nullopt;
  }
  return library.catalog_service().create_catalog_filter(catalog->catalog_id);
}

ShelfModel build_model(bContext *C)
{
  ShelfModel m;
  const MainShelfView v = main_shelf_view(C);
  AssetShelf *shelf = v.shelf;
  if (shelf == nullptr || shelf->type == nullptr) {
    return m;
  }
  m.ok = true;
  m.type = shelf->idname;
  m.search = shelf->settings.search_string;
  AssetLibraryReference &library_ref = shelf_ns::settings_ensure_valid_library_ref(
      shelf->settings);
  ed::asset::list::storage_fetch(&library_ref, C);
  m.loading = !ed::asset::list::is_loaded(&library_ref);

  /* Tabs: All, then the catalogs the shelf shows, each path once (a list saved before Blender
   * kept it free of repeats may hold one twice: the 11-21 "catalogs repeat" note). */
  m.tabs.push_back({"All", "", shelf_ns::settings_is_all_catalog_active(shelf->settings)});
  std::set<std::string> tab_paths;
  shelf_ns::settings_foreach_enabled_catalog_path(
      *shelf, [&](const asset_system::AssetCatalogPath &path) {
        if (tab_paths.insert(path.str()).second) {
          m.tabs.push_back({path.name(), path.str(),
                            shelf_ns::settings_is_active_catalog(shelf->settings, path)});
        }
      });

  const asset_system::AssetLibrary *library = ed::asset::list::library_get_once_available(
      library_ref);
  if (library == nullptr) {
    return m;
  }
  std::optional<AssetWeakReference> active;
  if (shelf->type->get_active_asset) {
    /* Asked with the main 3D view in the context, as Blender's shelf asks it while drawing in
     * that area: the brush shelves' Python reads the active tool from `bpy.context`, and without
     * the area it finds none, so no brush was ringed (11-22: "active -1" in every mode). */
    in_main_view(C, v, [&]() {
      if (const AssetWeakReference *ref = shelf->type->get_active_asset(shelf->type)) {
        active = *ref;
      }
    });
  }
  const std::optional<asset_system::AssetCatalogFilter> filter = catalog_filter(*shelf, *library);
  ed::asset::list::iterate(library_ref, [&](asset_system::AssetRepresentation &asset) {
    if (!shelf_ns::type_asset_poll(*shelf->type, asset)) {
      return true;
    }
    if (filter && !filter->contains(asset.get_metadata().catalog_id)) {
      return true;
    }
    if (!matches_search(m.search, asset.get_name())) {
      return true;
    }
    TileModel t;
    t.id = asset.library_relative_identifier();
    t.name = asset.get_name();
    t.active = active && *active == asset.make_weak_reference();
    m.tiles.push_back(std::move(t));
    return true;
  });

  /* Every catalog of the library, for the catalogs menu, each path once (All Libraries merges
   * the libraries' catalog trees: the same path can come from two of them; a tab is by path). */
  if (std::shared_ptr<const asset_system::AssetCatalogTree> tree =
          library->catalog_service().catalog_tree())
  {
    std::set<std::string> menu_paths;
    tree->foreach_item([&](const asset_system::AssetCatalogTreeItem &item) {
      CatalogModel c;
      const asset_system::AssetCatalogPath path = item.catalog_path();
      if (!menu_paths.insert(path.str()).second) {
        return;
      }
      c.path = path.str();
      c.name = item.get_name();
      c.depth = int(std::count(c.path.begin(), c.path.end(), '/'));
      c.enabled = shelf_ns::settings_is_catalog_path_enabled(*shelf, path);
      m.catalogs.push_back(std::move(c));
    });
  }
  return m;
}

/** The asset `id` of the main shelf's library, or null. */
asset_system::AssetRepresentation *find_asset(const AssetShelf &shelf, const std::string &id)
{
  asset_system::AssetRepresentation *found = nullptr;
  ed::asset::list::iterate(shelf.settings.asset_library_reference,
                           [&](asset_system::AssetRepresentation &asset) {
                             if (asset.library_relative_identifier() == id) {
                               found = &asset;
                               return false;
                             }
                             return true;
                           });
  return found;
}

/** As a click on the asset in Blender's grid: the shelf type's activate operator. */
void activate_asset(bContext *C, const std::string &id)
{
  const MainShelfView v = main_shelf_view(C);
  if (v.shelf == nullptr || v.shelf->type == nullptr || v.region == nullptr) {
    return;
  }
  asset_system::AssetRepresentation *asset = find_asset(*v.shelf, id);
  if (asset == nullptr || asset->is_online_only()) {
    return;
  }
  wmOperatorType *ot = WM_operatortype_find(v.shelf->type->activate_operator.c_str(), true);
  if (ot == nullptr) {
    return;
  }
  in_main_view(C, v, [&]() {
    ed::sharit::door::operator_call(C, ot, wm::OpCallContext::InvokeRegionWin,
                                    [&](PointerRNA &props) {
                                      ed::asset::operator_asset_reference_props_set(*asset,
                                                                                    props);
                                    });
  });
  WM_main_add_notifier(NC_SPACE | ND_REGIONS_ASSET_SHELF, nullptr);
}

void set_tab(bContext *C, const std::string &path)
{
  const MainShelfView v = main_shelf_view(C);
  if (v.shelf == nullptr) {
    return;
  }
  if (path.empty()) {
    shelf_ns::settings_set_all_catalog_active(v.shelf->settings);
  }
  else {
    shelf_ns::settings_set_active_catalog(v.shelf->settings, asset_system::AssetCatalogPath(path));
  }
}

void set_search(bContext *C, const std::string &text)
{
  const MainShelfView v = main_shelf_view(C);
  if (v.shelf) {
    STRNCPY(v.shelf->settings.search_string, text.c_str());
  }
}

/** Shows or hides catalog `path` as a tab (Blender's catalog selector: the list cleared, then
 * the ones on enabled again). */
void toggle_catalog(bContext *C, const std::string &path)
{
  const MainShelfView v = main_shelf_view(C);
  if (v.shelf == nullptr) {
    return;
  }
  std::vector<std::string> enabled;
  shelf_ns::settings_foreach_enabled_catalog_path(
      *v.shelf, [&](const asset_system::AssetCatalogPath &p) { enabled.push_back(p.str()); });
  auto it = std::find(enabled.begin(), enabled.end(), path);
  if (it != enabled.end()) {
    /* (Every copy of it: an older list may hold one twice.) */
    enabled.erase(std::remove(enabled.begin(), enabled.end(), path), enabled.end());
  }
  else {
    enabled.push_back(path);
  }
  shelf_ns::settings_clear_enabled_catalogs(*v.shelf);
  for (const std::string &p : enabled) {
    shelf_ns::settings_set_catalog_path_enabled(*v.shelf, asset_system::AssetCatalogPath(p));
  }
  U.runtime.is_dirty = true; /* (Brush shelves keep their catalogs in the Preferences.) */
}

/** The asset's preview as an image (Blender's preview, loaded as Blender's grid loads it); nil
 * while it's being made. */
UIImage *preview_image(bContext *C, const AssetShelf &shelf, const std::string &id, bool *r_done)
{
  *r_done = false;
  asset_system::AssetRepresentation *asset = find_asset(shelf, id);
  if (asset == nullptr) {
    *r_done = true;
    return nil;
  }
  asset->ensure_previewable(*C);
  PreviewImage *prv = asset->get_preview();
  if (prv == nullptr) {
    *r_done = true; /* No preview: the placeholder stays. */
    return nil;
  }
  BKE_previewimg_ensure(prv, ICON_SIZE_PREVIEW);
  const uint w = prv->w[ICON_SIZE_PREVIEW], h = prv->h[ICON_SIZE_PREVIEW];
  const uint *rect = prv->rect[ICON_SIZE_PREVIEW];
  if (rect == nullptr || w == 0 || h == 0) {
    return nil; /* Still loading. */
  }
  *r_done = true;
  /* Blender's rows run bottom up, straight alpha: flipped into a premultiplied bitmap. */
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(nullptr, w, h, 8, w * 4, space,
                                           kCGImageAlphaPremultipliedLast |
                                               kCGBitmapByteOrder32Big);
  CGColorSpaceRelease(space);
  if (ctx == nullptr) {
    return nil;
  }
  uint8_t *dst = static_cast<uint8_t *>(CGBitmapContextGetData(ctx));
  const uint8_t *src = reinterpret_cast<const uint8_t *>(rect);
  for (uint y = 0; y < h; y++) {
    const uint8_t *row = src + size_t(h - 1 - y) * w * 4;
    uint8_t *out = dst + size_t(y) * w * 4;
    for (uint x = 0; x < w; x++) {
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

NSString *ns(const std::string &s)
{
  return [NSString stringWithUTF8String:s.c_str()] ?: @"";
}

}  // namespace

/* -------------------------------------------------------------------- */
/** \name The view
 * \{ */

static constexpr CGFloat k_card_radius = 14.0; /* The dock's. */
static constexpr CGFloat k_bar = 52.0;
static constexpr CGFloat k_spacing = 8.0;
static constexpr CGFloat k_inset = 12.0;
static constexpr CGFloat k_pad = 10.0;

/** (editors, 12-07: F5 "small") A catalog chip: its capsule stays small (Apple's small button
 * size), its touch area is the full height of the bar's 44 pt glass it sits in. */
@interface SHShelfChip : UIButton
@end

@implementation SHShelfChip

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  const CGFloat dy = MAX(0.0, (SKTheme.minimumHitSize - self.bounds.size.height) * 0.5);
  return CGRectContainsPoint(CGRectInset(self.bounds, 0.0, -dy), point);
}

@end

@interface SHAssetShelfView () <UICollectionViewDataSource,
                                UICollectionViewDelegate,
                                UISearchTextFieldDelegate>
@end

@implementation SHAssetShelfView {
  ShelfModel _model;
  std::string _stamp;
  double _last_build;
  bool _dirty;
  UIView *_card;
  SKGlassView *_chips_glass;
  /** The chips' row: clipped, its edges fading where more chips lie beyond (scroll to them). */
  UIView *_chips_clip;
  CAGradientLayer *_chips_fade;
  UIScrollView *_chips_scroll;
  UIStackView *_chips;
  /** In a popover: the active tile was scrolled into view since it opened. */
  BOOL _revealed_active;
  /** The chips (and which is active) last scrolled into view: only a change of them scrolls the
   * row again. */
  std::string _revealed_tabs;
  SKGlassView *_menu_glass;
  UIButton *_catalogs;
  UISearchTextField *_search;
  UICollectionView *_grid;
  UICollectionViewFlowLayout *_layout;
  /** Previews made, and the cells waiting for one (by asset). */
  NSMutableDictionary<NSString *, UIImage *> *_images;
  NSMutableDictionary<NSString *, NSMutableArray *> *_waiting;
  NSMutableDictionary<NSString *, NSNumber *> *_waiting_since;
  std::string _images_type;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.backgroundColor = UIColor.clearColor;
  self.accessibilityLabel = @"Asset shelf";
  _images = [NSMutableDictionary dictionary];
  _waiting = [NSMutableDictionary dictionary];
  _waiting_since = [NSMutableDictionary dictionary];
  _dirty = true;

  /* The card: the content's surface (no glass), the dock's corner radius on top; its bottom on
   * the status bar, square. */
  _card = [[UIView alloc] initWithFrame:self.bounds];
  _card.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  _card.backgroundColor = UIColor.secondarySystemBackgroundColor;
  _card.layer.cornerRadius = k_card_radius;
  _card.layer.cornerCurve = kCACornerCurveContinuous;
  _card.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
  _card.clipsToBounds = YES;
  [self addSubview:_card];

  /* The bar: the catalogs as chips in a glass capsule, the catalogs menu, the search field. */
  _chips_glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCapsule];
  _chips_scroll = [[UIScrollView alloc] init];
  _chips_scroll.showsHorizontalScrollIndicator = NO;
  _chips_scroll.alwaysBounceHorizontal = YES;
  _chips_scroll.delegate = self;
  _chips = [[UIStackView alloc] init];
  _chips.axis = UILayoutConstraintAxisHorizontal;
  _chips.spacing = 4.0;
  _chips.alignment = UIStackViewAlignmentCenter;
  [_chips_scroll addSubview:_chips];
  _chips_clip = [[UIView alloc] init];
  _chips_clip.clipsToBounds = YES;
  [_chips_clip addSubview:_chips_scroll];
  _chips_fade = [CAGradientLayer layer];
  _chips_fade.startPoint = CGPointMake(0.0, 0.5);
  _chips_fade.endPoint = CGPointMake(1.0, 0.5);
  [_chips_glass.contentView addSubview:_chips_clip];
  [_card addSubview:_chips_glass];

  _menu_glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCircle];
  _catalogs = [UIButton buttonWithType:UIButtonTypeSystem];
  [_catalogs setImage:[UIImage systemImageNamed:@"folder"] forState:UIControlStateNormal];
  _catalogs.showsMenuAsPrimaryAction = YES;
  _catalogs.accessibilityLabel = @"Catalogs";
  _catalogs.tintColor = SKTheme.labelPrimary;
  [_menu_glass.contentView addSubview:_catalogs];
  [_card addSubview:_menu_glass];

  _search = [[UISearchTextField alloc] init];
  _search.placeholder = @"Search";
  _search.delegate = self;
  _search.returnKeyType = UIReturnKeySearch;
  _search.autocorrectionType = UITextAutocorrectionTypeNo;
  [_search addTarget:self
                action:@selector(sk_searchChanged:)
      forControlEvents:UIControlEventEditingChanged];
  [_card addSubview:_search];

  /* The assets: a grid of tiles, scrolling down. */
  _layout = [[UICollectionViewFlowLayout alloc] init];
  _layout.scrollDirection = UICollectionViewScrollDirectionVertical;
  _layout.minimumInteritemSpacing = k_spacing;
  _layout.minimumLineSpacing = k_spacing;
  _layout.sectionInset = UIEdgeInsetsMake(0.0, k_inset, k_pad, k_inset);
  _grid = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:_layout];
  _grid.backgroundColor = UIColor.clearColor;
  _grid.dataSource = self;
  _grid.delegate = self;
  _grid.allowsSelection = YES;
  _grid.allowsMultipleSelection = NO;
  [_grid registerClass:SKPreviewTileCell.class
      forCellWithReuseIdentifier:SKPreviewTileCell.reuseIdentifier];
  [_card addSubview:_grid];

  /* HIG (Virtual keyboards): the field being typed in stays in view. The shelf lies along the
   * bottom, where a docked keyboard comes up: while its search is typed in, it rides above the
   * keys. */
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(sk_keyboard:)
                                             name:UIKeyboardWillChangeFrameNotification
                                           object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(sk_keyboard:)
                                             name:UIKeyboardWillHideNotification
                                           object:nil];
  return self;
}

- (void)dealloc
{
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)sk_keyboard:(NSNotification *)note
{
  CGFloat lift = 0.0;
  if (_search.isFirstResponder && self.window &&
      ![note.name isEqualToString:UIKeyboardWillHideNotification])
  {
    const CGRect kb_screen = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    UIScreen *screen = self.window.windowScene.screen;
    if (screen && kb_screen.size.height > 1.0) {
      const CGRect kb = [self.superview convertRect:kb_screen
                                fromCoordinateSpace:screen.coordinateSpace];
      /* Only a docked keyboard (along the bottom) covers the shelf. */
      if (CGRectGetMaxY(kb) >= CGRectGetMaxY(self.superview.bounds) - 1.0) {
        /* (Its bottom as laid out: the centre and bounds don't move with the lift.) */
        const CGFloat bottom = self.center.y + self.bounds.size.height * 0.5;
        lift = MAX(0.0, bottom - CGRectGetMinY(kb));
      }
    }
  }
  [UIView animateWithDuration:0.25
                   animations:^{
                     self.transform = CGAffineTransformMakeTranslation(0.0, -lift);
                   }];
}

- (void)textFieldDidEndEditing:(UITextField *)text_field
{
  [UIView animateWithDuration:0.25
                   animations:^{
                     self.transform = CGAffineTransformIdentity;
                   }];
}

+ (CGFloat)popoverWidthForColumns:(NSInteger)columns traits:(UITraitCollection *)traits
{
  const CGSize tile = [SKPreviewTile tileSizeForTraits:traits];
  const NSInteger n = MAX(NSInteger(1), columns);
  return 2.0 * k_inset + CGFloat(n) * tile.width + CGFloat(n - 1) * k_spacing;
}

+ (CGFloat)popoverHeightForRows:(CGFloat)rows traits:(UITraitCollection *)traits
{
  const CGSize tile = [SKPreviewTile tileSizeForTraits:traits];
  return k_bar + MAX(CGFloat(1.0), rows) * (tile.height + k_spacing);
}

/** One row of tiles and the bar (points), for the slot's size. */
- (CGSize)sk_tileSize
{
  return [SKPreviewTile tileSizeForTraits:self.traitCollection];
}

/** The tiles' size in the grid: the kit's size in the drawer (its row height sets the slot);
 * in a popover, as many columns as fit, the tiles widened to share the width evenly (the
 * thumbnail stays square, so as much taller): no wide gap between two columns. */
- (CGSize)sk_gridTileSize
{
  const CGSize base = [self sk_tileSize];
  if (!_inPopover) {
    return base;
  }
  const CGFloat avail = MAX(1.0, _grid.bounds.size.width - 2.0 * k_inset);
  const CGFloat cols = MAX(1.0, floor((avail + k_spacing) / (base.width + k_spacing)));
  const CGFloat w = floor((avail - (cols - 1.0) * k_spacing) / cols);
  return CGSizeMake(w, base.height + (w - base.width));
}

/** The chips' edges fade where more chips lie beyond them (the row scrolls sideways). */
- (void)sk_updateChipsFade
{
  const CGFloat w = _chips_scroll.bounds.size.width;
  const CGFloat x = _chips_scroll.contentOffset.x;
  const BOOL before = x > 1.0;
  const BOOL after = x + w < _chips_scroll.contentSize.width - 1.0;
  if ((!before && !after) || w <= 0.0) {
    _chips_clip.layer.mask = nil;
    return;
  }
  const CGFloat f = MIN(0.25, 24.0 / w);
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _chips_fade.frame = _chips_clip.bounds;
  _chips_fade.colors = @[
    (id)(before ? UIColor.clearColor : UIColor.blackColor).CGColor,
    (id)UIColor.blackColor.CGColor,
    (id)UIColor.blackColor.CGColor,
    (id)(after ? UIColor.clearColor : UIColor.blackColor).CGColor,
  ];
  _chips_fade.locations = @[ @0.0, @(f), @(1.0 - f), @1.0 ];
  [CATransaction commit];
  _chips_clip.layer.mask = _chips_fade;
}

- (void)scrollViewDidScroll:(UIScrollView *)scroll_view
{
  if (scroll_view == _chips_scroll) {
    [self sk_updateChipsFade];
  }
}

/** The active catalog's chip scrolled into view (a tab picked from the catalogs menu, or the
 * row scrolled away from it). */
- (void)sk_revealActiveChip
{
  for (UIView *chip in _chips.arrangedSubviews) {
    if (chip.accessibilityTraits & UIAccessibilityTraitSelected) {
      const CGRect r = [chip convertRect:CGRectInset(chip.bounds, -12.0, 0.0) toView:_chips_scroll];
      [_chips_scroll scrollRectToVisible:r animated:NO];
      break;
    }
  }
  [self sk_updateChipsFade];
}

/** In a popover: the active tile scrolled into view once it has opened (the current brush shows
 * ringed, as in the drawer). */
- (void)sk_revealActiveTile
{
  if (!_inPopover || _revealed_active || self.window == nil || _grid.bounds.size.height < 1.0) {
    return;
  }
  for (size_t i = 0; i < _model.tiles.size(); i++) {
    if (_model.tiles[i].active) {
      [_grid layoutIfNeeded];
      [_grid scrollToItemAtIndexPath:[NSIndexPath indexPathForItem:NSInteger(i) inSection:0]
                    atScrollPosition:UICollectionViewScrollPositionCenteredVertically
                            animated:NO];
      _revealed_active = YES;
      return;
    }
  }
}

- (void)didMoveToWindow
{
  [super didMoveToWindow];
  if (self.window == nil) {
    _revealed_active = NO;
    return;
  }
  /* After the popover has laid it out. */
  __weak SHAssetShelfView *weak_self = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    [weak_self sk_revealActiveTile];
  });
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  /* (editors, 12-07: F5 "small"; HIG "Layout") The bar's controls 44 pt tall, Apple's touch
   * target: the search field, the catalogs button and the chips' glass (the chips keep their
   * small capsules and take touches across the glass's height, #SHShelfChip). */
  const CGFloat control = SKTheme.minimumHitSize;
  const CGFloat y = (k_bar - control) * 0.5;
  /* (The catalogs button's extra width comes off the search field, so the chips keep their
   * room.) */
  const CGFloat search_w = MIN(260.0, b.size.width * 0.28) - (control - 36.0);
  _search.frame = CGRectMake(b.size.width - k_inset - search_w, y, search_w, control);
  _menu_glass.frame = CGRectMake(CGRectGetMinX(_search.frame) - k_spacing - control, y, control,
                                 control);
  _catalogs.frame = _menu_glass.contentView.bounds;
  _catalogs.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  const CGFloat chips_w = MAX(0.0, CGRectGetMinX(_menu_glass.frame) - k_spacing - k_inset);
  const CGSize chips_fit = [_chips systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
  _chips_glass.frame = CGRectMake(k_inset, y, MIN(chips_w, chips_fit.width + 8.0), control);
  _chips_clip.frame = _chips_glass.contentView.bounds;
  _chips_scroll.frame = _chips_clip.bounds;
  _chips.frame = CGRectMake(4.0, 0.0, chips_fit.width, control);
  _chips_scroll.contentSize = CGSizeMake(chips_fit.width + 8.0, control);
  [self sk_updateChipsFade];
  _grid.frame = CGRectMake(0.0, k_bar, b.size.width, MAX(0.0, b.size.height - k_bar));
  const CGSize tile = [self sk_gridTileSize];
  if (!CGSizeEqualToSize(_layout.itemSize, tile)) {
    _layout.itemSize = tile;
  }
  if (!_inPopover) {
    ed::sharit::frame_shelf_metrics_set(
        float(k_bar), float(tile.height + k_spacing), float(k_pad));
  }
}

- (void)refreshWithContext:(bContext *)C
{
  AssetShelf *src = self.popupShelf ? ed::sharit::popover_asset_shelf_now() : nullptr;
  if (self.popupShelf && src == nullptr) {
    return; /* (Its popover closed: nothing of it to read.) */
  }
  SourceScope scope(src);
  const double now = CACurrentMediaTime();
  if (_dirty || now - _last_build > 0.3) {
    _dirty = false;
    _last_build = now;
    ShelfModel m = build_model(C);
    const std::string stamp = m.stamp();
    if (m.type != _images_type) {
      _images_type = m.type;
      [_images removeAllObjects];
    }
    if (stamp != _stamp) {
      _stamp = stamp;
      _model = std::move(m);
      [self sk_apply];
    }
  }
  [self sk_pumpPreviewsWithContext:C];
}

- (void)sk_apply
{
  /* The chips. */
  for (UIView *v in _chips.arrangedSubviews) {
    [_chips removeArrangedSubview:v];
    [v removeFromSuperview];
  }
  for (size_t i = 0; i < _model.tabs.size(); i++) {
    const TabModel &tab = _model.tabs[i];
    UIButtonConfiguration *config = tab.active ? UIButtonConfiguration.filledButtonConfiguration :
                                                 UIButtonConfiguration.plainButtonConfiguration;
    config.title = ns(tab.name);
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.buttonSize = UIButtonConfigurationSizeSmall;
    if (!tab.active) {
      config.baseForegroundColor = SKTheme.labelPrimary;
    }
    UIButton *chip = [SHShelfChip buttonWithConfiguration:config primaryAction:nil];
    chip.tag = NSInteger(i);
    chip.accessibilityTraits |= tab.active ? UIAccessibilityTraitSelected : 0;
    [chip addTarget:self action:@selector(sk_chip:) forControlEvents:UIControlEventTouchUpInside];
    [_chips addArrangedSubview:chip];
  }
  /* The catalogs menu: every catalog of the library, checked where it is a tab. */
  NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
  __weak SHAssetShelfView *weak_self = self;
  for (const CatalogModel &c : _model.catalogs) {
    NSString *title = [[@"" stringByPaddingToLength:NSUInteger(c.depth * 3)
                                         withString:@" "
                                    startingAtIndex:0] stringByAppendingString:ns(c.name)];
    const std::string path = c.path;
    UIAction *a = [UIAction actionWithTitle:title
                                      image:nil
                                 identifier:nil
                                    handler:^(UIAction *) {
                                      const bool popup = weak_self.popupShelf;
                                      ed::sharit::enqueue_edit(nullptr, [path, popup](bContext *C2) {
                                        ShelfEditScope scope(popup);
                                        if (scope.ok()) {
                                          toggle_catalog(C2, path);
                                        }
                                      });
                                      [weak_self sk_markDirty];
                                    }];
    a.state = c.enabled ? UIMenuElementStateOn : UIMenuElementStateOff;
    [items addObject:a];
  }
  _catalogs.menu = [UIMenu menuWithTitle:@"Show as Tabs" children:items];
  _catalogs.enabled = items.count > 0;
  /* The search field follows the shelf's (another view of the same shelf may have changed it). */
  if (!_search.isFirstResponder && ![_search.text isEqualToString:ns(_model.search)]) {
    _search.text = ns(_model.search);
  }
  [_grid reloadData];
  for (size_t i = 0; i < _model.tiles.size(); i++) {
    if (_model.tiles[i].active) {
      [_grid selectItemAtIndexPath:[NSIndexPath indexPathForItem:NSInteger(i) inSection:0]
                          animated:NO
                    scrollPosition:UICollectionViewScrollPositionNone];
    }
  }
  [self setNeedsLayout];
  /* The active chip, and in a popover the active tile, into view: on the next run-loop turn,
   * once laid out (not inside Blender's draw, where UIKit layout work crashed). The chip only
   * when the chips or the active one changed: a rebuild for anything else (a search keystroke,
   * a brush picked, previews loading) leaves the row where a person scrolled it. */
  std::string tabs;
  for (const TabModel &tab : _model.tabs) {
    tabs += tab.path + (tab.active ? "*" : "") + ";";
  }
  const bool reveal_chip = tabs != _revealed_tabs;
  _revealed_tabs = tabs;
  dispatch_async(dispatch_get_main_queue(), ^{
    SHAssetShelfView *shelf = weak_self;
    [shelf layoutIfNeeded];
    if (reveal_chip) {
      [shelf sk_revealActiveChip];
    }
    [shelf sk_revealActiveTile];
  });
}

- (void)sk_markDirty
{
  _dirty = true;
}

- (void)sk_chip:(UIButton *)chip
{
  const NSInteger i = chip.tag;
  if (i < 0 || size_t(i) >= _model.tabs.size()) {
    return;
  }
  const std::string path = _model.tabs[size_t(i)].path;
  const bool popup = self.popupShelf;
  ed::sharit::enqueue_edit(nullptr, [path, popup](bContext *C) {
    ShelfEditScope scope(popup);
    if (scope.ok()) {
      set_tab(C, path);
    }
  });
  _dirty = true;
}

- (void)sk_searchChanged:(UISearchTextField *)field
{
  const std::string text = field.text.UTF8String ?: "";
  const bool popup = self.popupShelf;
  ed::sharit::enqueue_edit(nullptr, [text, popup](bContext *C) {
    ShelfEditScope scope(popup);
    if (scope.ok()) {
      set_search(C, text);
    }
  });
  _dirty = true;
}

- (BOOL)textFieldShouldReturn:(UITextField *)text_field
{
  [text_field resignFirstResponder];
  return NO;
}

/* Grid. */

- (NSInteger)collectionView:(UICollectionView *)view numberOfItemsInSection:(NSInteger)section
{
  return NSInteger(_model.tiles.size());
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)view
                  cellForItemAtIndexPath:(NSIndexPath *)index_path
{
  SKPreviewTileCell *cell = [view dequeueReusableCellWithReuseIdentifier:SKPreviewTileCell.reuseIdentifier
                                                            forIndexPath:index_path];
  const size_t i = size_t(index_path.item);
  if (i >= _model.tiles.size()) {
    return cell;
  }
  const TileModel &tile = _model.tiles[i];
  NSString *key = ns(tile.id);
  UIImage *image = _images[key];
  __weak SHAssetShelfView *weak_self = self;
  void (^loader)(void (^)(UIImage *)) = nil;
  if (image == nil) {
    loader = ^(void (^deliver)(UIImage *)) {
      [weak_self sk_wait:key deliver:deliver];
    };
  }
  [cell configureWithTitle:ns(tile.name) image:image loader:loader];
  cell.accessibilityLabel = ns(tile.name);
  return cell;
}

- (void)sk_wait:(NSString *)key deliver:(void (^)(UIImage *))deliver
{
  NSMutableArray *list = _waiting[key];
  if (list == nil) {
    list = [NSMutableArray array];
    _waiting[key] = list;
    _waiting_since[key] = @(CACurrentMediaTime());
  }
  [list addObject:[deliver copy]];
}

/** A few previews a tick (Blender loads them the same way, as the grid draws them). */
- (void)sk_pumpPreviewsWithContext:(bContext *)C
{
  if (_waiting.count == 0) {
    return;
  }
  const MainShelfView v = main_shelf_view(C);
  if (v.shelf == nullptr) {
    return;
  }
  int budget = 4;
  for (NSString *key in [_waiting.allKeys copy]) {
    if (budget-- <= 0) {
      break;
    }
    bool done = false;
    UIImage *image = preview_image(C, *v.shelf, key.UTF8String, &done);
    const bool timed_out = CACurrentMediaTime() - _waiting_since[key].doubleValue > 15.0;
    if (!done && !timed_out) {
      continue;
    }
    if (image) {
      _images[key] = image;
    }
    for (void (^deliver)(UIImage *) in _waiting[key]) {
      deliver(image);
    }
    [_waiting removeObjectForKey:key];
    [_waiting_since removeObjectForKey:key];
  }
}

- (void)collectionView:(UICollectionView *)view didSelectItemAtIndexPath:(NSIndexPath *)index_path
{
  const size_t i = size_t(index_path.item);
  if (i >= _model.tiles.size()) {
    return;
  }
  const std::string id = _model.tiles[i].id;
  const bool popup = self.popupShelf;
  /* (Queued before the popover's own close: it runs while the popover is still open.) */
  ed::sharit::enqueue_edit(nullptr, [id, popup](bContext *C) {
    ShelfEditScope scope(popup);
    if (scope.ok()) {
      activate_asset(C, id);
    }
  });
  _dirty = true;
  if (self.onActivate) {
    self.onActivate();
  }
}

/* Development. */

- (NSString *)checkState
{
  NSMutableString *s = [NSMutableString string];
  [s appendFormat:@"type %s, %s, search '%s', tabs %zu [", _model.type.c_str(),
                  _model.loading ? "loading" : "loaded", _model.search.c_str(), _model.tabs.size()];
  for (const TabModel &t : _model.tabs) {
    [s appendFormat:@"%s%s;", t.name.c_str(), t.active ? "*" : ""];
  }
  NSInteger active = -1;
  for (size_t i = 0; i < _model.tiles.size(); i++) {
    if (_model.tiles[i].active) {
      active = NSInteger(i);
    }
  }
  NSIndexPath *selected = _grid.indexPathsForSelectedItems.firstObject;
  [s appendFormat:@"], tiles %zu, active %ld (%s), selected %ld, catalogs %zu, previews %lu",
                  _model.tiles.size(), long(active),
                  active >= 0 ? _model.tiles[size_t(active)].name.c_str() : "-",
                  long(selected ? selected.item : -1), _model.catalogs.size(),
                  (unsigned long)_images.count];
  /* The bar's chips: how much of the row shows, and whether the current catalog's chip is in
   * view (the row scrolls sideways to the rest). */
  const CGRect seen = CGRectMake(_chips_scroll.contentOffset.x, 0.0,
                                 _chips_scroll.bounds.size.width, _chips_scroll.bounds.size.height);
  BOOL chip_in_view = NO;
  for (UIView *chip in _chips.arrangedSubviews) {
    if (chip.accessibilityTraits & UIAccessibilityTraitSelected) {
      const CGRect r = [chip convertRect:chip.bounds toView:_chips_scroll];
      chip_in_view = CGRectGetMinX(r) >= CGRectGetMinX(seen) - 1.0 &&
                     CGRectGetMaxX(r) <= CGRectGetMaxX(seen) + 1.0;
    }
  }
  [s appendFormat:@", chips %lu in %.0f of %.0f pt%s, chip in view %s",
                  (unsigned long)_chips.arrangedSubviews.count, seen.size.width,
                  _chips_scroll.contentSize.width,
                  _chips_scroll.contentSize.width > seen.size.width + 1.0 ? " (scrolls)" : "",
                  chip_in_view ? "yes" : "no"];
  /* The grid: its columns, the tile's width and the gap between columns (even: the layout's
   * spacing), and whether the current tile is in view. */
  const CGFloat avail = _grid.bounds.size.width - 2.0 * k_inset;
  const CGSize item = _layout.itemSize;
  const CGFloat cols = item.width > 0.0 ? MAX(1.0, floor((avail + k_spacing) / (item.width + k_spacing))) :
                                          0.0;
  const CGFloat gap = cols > 1.0 ? (avail - cols * item.width) / (cols - 1.0) : 0.0;
  BOOL tile_in_view = NO;
  if (active >= 0 && size_t(active) < size_t([_grid numberOfItemsInSection:0])) {
    UICollectionViewLayoutAttributes *a = [_grid
        layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:active inSection:0]];
    tile_in_view = a && CGRectContainsRect(CGRectInset(_grid.bounds, -1.0, -1.0), a.frame);
  }
  [s appendFormat:@", columns %.0f, tile %.0f pt, gap %.1f pt, tile in view %s", cols,
                  item.width, gap, tile_in_view ? "yes" : "no"];
  return s;
}

- (BOOL)checkTapTile:(NSInteger)index
{
  if (index < 0 || size_t(index) >= _model.tiles.size()) {
    return NO;
  }
  NSIndexPath *path = [NSIndexPath indexPathForItem:index inSection:0];
  [_grid selectItemAtIndexPath:path animated:NO scrollPosition:UICollectionViewScrollPositionNone];
  [self collectionView:_grid didSelectItemAtIndexPath:path];
  return YES;
}

- (BOOL)checkTapTab:(NSInteger)index
{
  if (index < 0 || index >= NSInteger(_chips.arrangedSubviews.count)) {
    return NO;
  }
  [self sk_chip:(UIButton *)_chips.arrangedSubviews[size_t(index)]];
  return YES;
}

- (void)checkSearch:(NSString *)text
{
  _search.text = text;
  [self sk_searchChanged:_search];
}

@end

/** \} */

void blender::ed::sharit::asset_shelf_file_loaded()
{
  shelf_ns::popup_shelves_new_file();
}

bool asset_shelf_native_available(bContext *C)
{
  return C && main_shelf_view(C).shelf != nullptr;
}

std::string asset_shelf_main_settings(bContext *C)
{
  /* (The main 3D view's own shelf, the drawer's: never a popup's.) */
  SourceScope scope(nullptr);
  const MainShelfView v = C ? main_shelf_view(C) : MainShelfView();
  if (v.shelf == nullptr) {
    return "no shelf";
  }
  const bool all = shelf_ns::settings_is_all_catalog_active(v.shelf->settings);
  return std::string("catalog '") +
         (all ? "All" : (v.shelf->settings.active_catalog_path ? v.shelf->settings.active_catalog_path : "")) +
         "' search '" + v.shelf->settings.search_string + "'";
}
