/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native File Browser and Asset Browser editors, their main region (A9a). Blender's file
 * list on the shared canvas host as a native collection: thumbnails in Blender's thumbnail
 * display, rows with Blender's detail columns in its list displays. Blender stays the source of
 * truth: the entries, their order (Blender's sorting and filtering), the selection, the previews
 * (Blender's preview cache and its job, asked for the entries in sight as `file_draw_list` does),
 * the online assets (their preview request and Blender's download operator, behind its own
 * poll: Allow Online Access). A tap is Blender's `FILE_OT_select` at the tile (a folder opens, as
 * Blender's click does), a double tap Blender's `FILE_OT_execute`, a long press Blender's file
 * context menu, a pinch the parameters' Display Size. When Blender would draw a hint instead of
 * the list (an invalid library, Online Access not allowed, a failed download), the hint is shown
 * natively, its buttons running the operators Blender's hint buttons run.
 * A9b: a tile is dragged the iPad's way (the system's drag lifts it and follows the finger) and the
 * drag is Blender's own: its drag data set as Blender's file drag buttons set it
 * (`sharit_file_drag_configure`), the finger's moves and the drop handed to Blender as its
 * pointer, so Blender's drop boxes (an object, a material, a world, a node group into the 3D view
 * or an editor) do what Blender does. A press and release without moving opens Blender's file
 * context menu instead.
 * Development switch `sharit_files_` (off by default), Touch only; `sharit_files_log_` for checks.
 */

#import <UIKit/UIKit.h>

#include <functional>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "AS_asset_representation.hh"
#include "AS_remote_library.hh"

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_idprop.hh"
#include "BKE_icons.hh"
#include "BKE_preferences.h"
#include "BKE_report.hh"
#include "BKE_screen.hh"
#include "BKE_wm_runtime.hh"

#include "BLI_fileops.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_memory_utils.hh"
#include "BLI_path_utils.hh"
#include "BLI_string.hh"

#include "BLT_date_string.hh"
#include "BLT_lang.hh"
#include "BLT_translation.hh"

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"

#include "ED_asset_menu_utils.hh"
#include "ED_fileselect.hh"
#include "ED_screen.hh"
#include "ED_sharit_file_browser.hh"
#include "ED_sharit_frame.hh"

#include "GPU_framebuffer.hh"

#include "RNA_access.hh"
#include "RNA_enum_types.hh"
#include "RNA_prototypes.hh"

#include "UI_interface.hh"
#include "UI_resources.hh"
#include "UI_view2d.hh"

#include "WM_api.hh"

#include "file_intern.hh"
#include "filelist.hh"
#include "interface_intern.hh"

#include "BLI_sharit_dev_switch.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh" /* next_turn, documents_dir. */
#include "../node/sharit_node_intern.hh" /* find_region. */

#import "SKItems.h"

/* The window's pointer, as GHOST's own touches make it (phase 1 a move, 2 a move and the release;
 * the window's pixels from its top). */
extern "C" bool GHOST_iosForwardPointer(
    int phase, double x_px, double y_px, bool pencil, float pressure, float tilt_x, float tilt_y);

using namespace blender;
using namespace blender::ed::sharit;

namespace blender::ed::sharit {

/** One file as the native view shows it (read when Blender draws). */
struct FileItem {
  int index = 0;
  std::string name, relpath, size, date;
  std::string icon; /* Blender's type icon, by name. */
  bool dir = false, selected = false, highlighted = false, hidden = false;
  bool preview_pending = false, online = false, can_download = false;
  /* Blender's preview (its icon buffer, RGBA): kept by id and a sample of its pixels. */
  int preview_id = 0, preview_w = 0, preview_h = 0;
  uint64_t preview_sample = 0;
  std::shared_ptr<std::vector<uint8_t>> preview;
};

/** A hint Blender would draw instead of the list, as native text and buttons. */
struct FileHint {
  std::string heading, message, detail;
  struct Action {
    std::string title;
    std::string idname;
    std::shared_ptr<PointerRNA> props; /* A copy of the button's operator properties. */
    int context = 0;
  };
  std::vector<Action> actions;
  bool shown = false;
};

struct FilesShared {
  __strong UIView *view = nil;
  const ARegion *region = nullptr;
  std::atomic<int> want_first{0};
  std::atomic<int> want_count{120};
  /* Main thread: what Blender gave. */
  int total = 0, first = 0;
  std::vector<FileItem> items;
  bool thumbnails = true, details = false;
  int thumbnail_size = 96;
  std::string column_names[ATTRIBUTE_COLUMN_MAX];
  bool column_on[ATTRIBUTE_COLUMN_MAX] = {};
  std::string directory;
  FileHint hint;
  uint64_t stamp = 0;
  bool has_stamp = false;
  int win_sizex = 0, win_sizey = 0; /* Blender's window, its pixels (the pointer's scale). */
  __strong UIColor *back = nil, *text = nil, *sel_back = nil, *sel_text = nil, *dim = nil;
};

namespace {

NSString *ns(const std::string &s)
{
  return @(s.c_str()) ?: @"";
}

UIColor *theme_color(const int id)
{
  uchar rgb[3];
  ui::theme::get_color_3ubv(id, rgb);
  return [UIColor colorWithRed:rgb[0] / 255.0 green:rgb[1] / 255.0 blue:rgb[2] / 255.0 alpha:1.0];
}

UIColor *color_ub(const uchar c[4])
{
  return [UIColor colorWithRed:c[0] / 255.0 green:c[1] / 255.0 blue:c[2] / 255.0 alpha:1.0];
}

std::string icon_name(const int icon)
{
  const char *name = nullptr;
  if (icon != ICON_NONE && RNA_enum_identifier(rna_enum_icon_items, icon, &name) && name) {
    return name;
  }
  return "";
}

void in_region(const ARegion *region_ptr, std::function<void(bContext &, ScrArea &, ARegion &)> fn)
{
  next_turn([region_ptr, fn](bContext *C) {
    wmWindow *win = nullptr;
    ScrArea *area = nullptr;
    if (!node::find_region(region_ptr, &win, &area) || area->spacetype != SPACE_FILE) {
      return;
    }
    wmWindow *prev_win = CTX_wm_window(C);
    ScrArea *prev_area = CTX_wm_area(C);
    ARegion *prev_region = CTX_wm_region(C);
    ARegion *region = const_cast<ARegion *>(region_ptr);
    CTX_wm_window_set(C, win);
    CTX_wm_area_set(C, area);
    CTX_wm_region_set(C, region);
    fn(*C, *area, *region);
    ED_area_tag_redraw(area);
    CTX_wm_window_set(C, prev_win);
    CTX_wm_area_set(C, prev_area);
    CTX_wm_region_set(C, prev_region);
  });
}

/** The entries [first, first + count) clamped to Blender's filtered list, with Blender's cache
 * window and preview job kept as `file_draw_list` keeps them (the sliding window over the asked
 * entries, the cache block at their middle, the previews' update and their notifier timer). */
void read_files(const bContext &C, SpaceFile &sfile, const ARegion &region, const int want_first, const int want_count,
                FilesShared &r, std::vector<FileItem> &r_items, int &r_total, int &r_first)
{
  wmWindowManager *wm = CTX_wm_manager(&C);
  wmWindow *win = CTX_wm_window(&C);
  FileSelectParams *params = ED_fileselect_get_active_params(&sfile);
  FileLayout *layout = ED_fileselect_get_layout(&sfile, const_cast<ARegion *>(&region));
  FileList *files = sfile.files;
  r_items.clear();
  r_total = 0;
  r_first = 0;
  if (params == nullptr || layout == nullptr || files == nullptr) {
    return;
  }
  const int numfiles = filelist_files_ensure(files);
  r_total = numfiles;
  const int first = std::clamp(want_first, 0, numfiles);
  const int end = std::clamp(first + std::max(want_count, 0), first, numfiles);
  r_first = first;
  filelist_file_cache_slidingwindow_set(files, size_t(std::max(end - first, 1)));
  if (numfiles > 0) {
    filelist_file_cache_block(files, std::min(first + (end - first) / 2, numfiles - 1));
    filelist_cache_previews_update(files);
    const bool previews_running = filelist_cache_previews_running(files) && !filelist_cache_previews_done(files);
    if (previews_running && !sfile.previews_timer) {
      sfile.previews_timer = WM_event_timer_add_notifier(wm, win, NC_SPACE | ND_SPACE_FILE_PREVIEW, 0.01);
    }
    if (!previews_running && sfile.previews_timer) {
      WM_event_timer_remove_notifier(wm, win, sfile.previews_timer);
      sfile.previews_timer = nullptr;
    }
  }
  const bool loading = !filelist_is_ready(files);
  const bool compact = FILE_LAYOUT_COMPACT(layout);
  /* As `draw_details_columns` asks: the cached strings remade when the layout's width changed. */
  const bool update_stat_strings = layout->width != layout->curr_size;
  r.thumbnails = params->display == FILE_IMGDISPLAY;
  r.details = params->display == FILE_VERTICALDISPLAY;
  r.thumbnail_size = params->thumbnail_size;
  for (int c = 0; c < ATTRIBUTE_COLUMN_MAX; c++) {
    r.column_names[c] = IFACE_(layout->attribute_columns[c].name ? layout->attribute_columns[c].name : "");
    r.column_on[c] = c != COLUMN_NAME && file_attribute_column_type_enabled(params, FileAttributeColumnType(c), layout);
  }
  wmOperatorType *download_ot = WM_operatortype_find("ASSET_OT_asset_download", true);
  const bool download_ok = download_ot && WM_operator_poll(const_cast<bContext *>(&C), download_ot);
  for (int i = first; i < end; i++) {
    FileDirEntry *file = filelist_file(files, i);
    if (file == nullptr) {
      continue;
    }
    FileItem item;
    item.index = i;
    item.name = file->name ? file->name : "";
    item.relpath = file->relpath ? file->relpath : "";
    item.dir = (file->typeflag & FILE_TYPE_DIR) != 0;
    eDirEntry_SelectFlag flag = filelist_entry_select_get(files, file, CHECK_ALL);
    item.selected = (flag & FILE_SEL_SELECTED) != 0;
    item.highlighted = params->highlight_file == i;
    item.hidden = (file->attributes & FILE_ATTR_HIDDEN) != 0;
    {
      int type_icon = filelist_geticon_file_type(files, i, !r.thumbnails);
      if (r.thumbnails && type_icon == ICON_NONE) {
        /* SHARiT: mirrored from file_draw.cc (file_draw_preview's large icon): in thumbnails a folder,
         * or a file without a type icon, shows Blender's large folder or document icon (A9a's first
         * try showed none). */
        type_icon = (file->typeflag & FILE_TYPE_DIR) ? ICON_FILE_FOLDER_LARGE : ICON_FILE_LARGE;
      }
      item.icon = icon_name(type_icon);
    }
    if (r.details) {
      const char *date = sharit_file_details_column_string(COLUMN_DATETIME, file, compact, update_stat_strings);
      const char *size = sharit_file_details_column_string(COLUMN_SIZE, file, compact, update_stat_strings);
      item.date = date ? IFACE_(date) : "";
      item.size = size ? IFACE_(size) : "";
    }
    if (file->asset && !loading) {
      file->asset->ensure_previewable(*const_cast<bContext *>(&C));
    }
    if ((file->typeflag & FILE_TYPE_ASSET_ONLINE) && !loading) {
      item.online = true;
      filelist_online_asset_preview_request(&C, file);
      if (!file->asset->is_local_id()) {
        if (PreviewImage *preview = file->asset->get_preview()) {
          ui::icon_render_id_ex(&C, nullptr, nullptr, ICON_SIZE_PREVIEW, true, preview);
        }
      }
    }
    item.can_download = file->asset && file->asset->needs_download() && download_ok;
    item.preview_pending = filelist_file_is_preview_pending(files, file);
    if (file->preview_icon_id) {
      if (std::optional<IconBufferRef> buf = BKE_icon_get_buffer(file->preview_icon_id, ICON_SIZE_PREVIEW)) {
        if (buf->channels == 4 && buf->width > 0 && buf->height > 0 &&
            buf->buffer.size() >= int64_t(buf->width) * buf->height * 4)
        {
          item.preview_id = file->preview_icon_id;
          item.preview_w = buf->width;
          item.preview_h = buf->height;
          uint64_t h = 1469598103934665603ull;
          const int64_t n = buf->buffer.size();
          for (int64_t k = 0; k < n; k += std::max<int64_t>(n / 64, 1)) {
            h = (h ^ buf->buffer[k]) * 1099511628211ull;
          }
          item.preview_sample = h;
          item.preview = std::make_shared<std::vector<uint8_t>>(buf->buffer.begin(), buf->buffer.end());
        }
      }
    }
    r_items.push_back(std::move(item));
  }
  char dir[FILE_MAX_LIBEXTRA];
  file_path_to_ui_path(params->dir, dir, sizeof(dir));
  r.directory = dir;
}

/** The hint Blender would draw instead of the list (`file_draw_hint_if_invalid`): Blender draws
 * it into its region under the canvas, its buttons are read from the blocks it made (their
 * operators and properties), its text from the same sources Blender's drawing uses. */
bool read_hint(const bContext &C, SpaceFile &sfile, ARegion &region, FileHint &r_hint)
{
  r_hint = {};
  View2D *v2d = &region.v2d;
  ui::view2d_totRect_set(v2d, sfile.layout->width, sfile.layout->height);
  ui::view2d_view_ortho(v2d);
  const bool hint = file_draw_hint_if_invalid(&C, &sfile, &region);
  ui::view2d_view_restore(&C);
  if (!hint) {
    return false;
  }
  r_hint.shown = true;
  std::string block_name;
  for (ui::Block &block : region.runtime->uiblocks) {
    if (block.name.find("hint") == std::string::npos) {
      continue;
    }
    block_name = block.name;
    for (const std::unique_ptr<ui::Button> &but_ptr : block.buttons_ptrs) {
      const ui::Button &but = *but_ptr;
      if (but.type == ui::ButtonType::Label && r_hint.heading.empty()) {
        r_hint.heading = but.str;
      }
      else if (but.optype != nullptr) {
        FileHint::Action action;
        action.title = but.str.empty() ? WM_operatortype_name(but.optype, nullptr) : but.str;
        action.idname = but.optype->idname;
        action.context = int(but.opcontext);
        if (but.opptr) {
          auto copy = std::shared_ptr<PointerRNA>(new PointerRNA(WM_operator_properties_create_ptr(but.optype)),
                                                  [](PointerRNA *p) {
                                                    WM_operator_properties_free(p);
                                                    delete p;
                                                  });
          if (but.opptr->data && copy->data) {
            IDP_CopyPropertyContent(static_cast<IDProperty *>(copy->data), static_cast<IDProperty *>(but.opptr->data));
          }
          action.props = copy;
        }
        r_hint.actions.push_back(std::move(action));
      }
    }
  }
  /* The text Blender draws with the hint (its own strings, translated as Blender translates them). */
  FileAssetSelectParams *asset_params = ED_fileselect_get_asset_params(&sfile);
  if (block_name == "file_draw_asset_library_internet_access_required_hint") {
    /* Copied from file_draw.cc:1902 (file_draw_asset_library_internet_access_required_hint). */
    r_hint.message = RPT_(
        "Allow Online Access in order to browse and download online assets, or turn off the "
        "\"Remote Assets\" filter to show only the downloaded assets.\n\nYou can adjust this "
        "later from the \"System\" preferences.");
  }
  else if (block_name == "file_draw_asset_library_remote_loading_failed_hint") {
    const bUserAssetLibrary *library = asset_params && asset_params->asset_library_ref.type == ASSET_LIBRARY_CUSTOM ?
                                           BKE_preferences_asset_library_find_index(&U, asset_params->asset_library_ref.custom_library_index) :
                                           nullptr;
    r_hint.message = library ? std::string(asset_system::RemoteLibraryLoadingStatus::failure_message(library->remote_url)
                                               .value_or("Unknown reason")) :
                               "Unknown reason"; /* As file_draw.cc:2015. */
  }
  else if (block_name == "file_draw_invalid_asset_library_hint" && asset_params) {
    char path[FILE_MAX_LIBEXTRA];
    file_path_to_ui_path(asset_params->base_params.dir, path, sizeof(path));
    /* Copied from file_draw.cc:1836 and :1850 (file_draw_invalid_asset_library_hint). */
    r_hint.heading = RPT_("Path to asset library does not exist:");
    r_hint.detail = path;
    r_hint.message = RPT_(
        "Asset Libraries are local directories that can contain .blend files with assets inside.\n"
        "Manage Asset Libraries from the Asset Libraries section in the Preferences");
  }
  else {
    /* `file_draw_invalid_library_hint`: an unreadable .blend, with Blender's reports. */
    char dir[FILE_MAX_LIBEXTRA], *group = nullptr;
    FileSelectParams *params = ED_fileselect_get_active_params(&sfile);
    filelist_islibrary(sfile.files, dir, &group);
    /* Copied from file_draw.cc:2098 (file_draw_invalid_library_hint). */
    r_hint.heading = RPT_("Unreadable Blender library file:");
    r_hint.detail = dir;
    std::string lines;
    for (Report &report : sfile.runtime->is_blendfile_readable_reports.list) {
      if (report.type <= RPT_INFO) {
        continue;
      }
      lines += std::string(RPT_(report.message)) + "\n";
    }
    r_hint.message = lines;
    UNUSED_VARS(params);
  }
  return true;
}

void files_dev_requests(const std::shared_ptr<FilesShared> &shared);

}  // namespace
}  // namespace blender::ed::sharit

using blender::ed::sharit::FileItem;
using blender::ed::sharit::FilesShared;

/* -------------------------------------------------------------------- */
/** \name The collection
 * \{ */

@interface SHFileCell : UICollectionViewCell
@property(nonatomic, strong) UIImageView *image;
@property(nonatomic, strong) UILabel *name;
@property(nonatomic, strong) UILabel *size;
@property(nonatomic, strong) UILabel *date;
@property(nonatomic, strong) UIButton *download;
@property(nonatomic) BOOL listStyle;
@end

@implementation SHFileCell

- (instancetype)initWithFrame:(CGRect)frame
{
  if ((self = [super initWithFrame:frame])) {
    _image = [[UIImageView alloc] init];
    _image.contentMode = UIViewContentModeScaleAspectFit;
    _name = [[UILabel alloc] init];
    _name.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _name.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _size = [[UILabel alloc] init];
    _date = [[UILabel alloc] init];
    for (UILabel *l in @[ _size, _date ]) {
      l.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
      l.textAlignment = NSTextAlignmentRight;
    }
    _download = [UIButton buttonWithType:UIButtonTypeSystem];
    [_download setImage:[UIImage systemImageNamed:@"arrow.down.circle.fill"] forState:UIControlStateNormal];
    _download.accessibilityLabel = @"Download";
    for (UIView *v in @[ _image, _name, _size, _date, _download ]) {
      [self.contentView addSubview:v];
    }
    self.contentView.layer.cornerRadius = 8;
    self.isAccessibilityElement = YES;
  }
  return self;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGSize s = self.contentView.bounds.size;
  if (_listStyle) {
    _image.frame = CGRectMake(8, (s.height - 24) / 2, 24, 24);
    const CGFloat date_w = _date.hidden ? 0 : 170, size_w = _size.hidden ? 0 : 90;
    _name.frame = CGRectMake(40, 0, MAX(s.width - 48 - date_w - size_w - 44, 40), s.height);
    _date.frame = CGRectMake(s.width - date_w - size_w - 52, 0, date_w, s.height);
    _size.frame = CGRectMake(s.width - size_w - 52, 0, size_w, s.height);
    _download.frame = CGRectMake(s.width - 44, 0, 44, s.height);
    _name.textAlignment = NSTextAlignmentLeft;
  }
  else {
    const CGFloat side = s.width - 12;
    _image.frame = CGRectMake(6, 6, side, side);
    _name.frame = CGRectMake(4, side + 8, s.width - 8, s.height - side - 10);
    _name.textAlignment = NSTextAlignmentCenter;
    _download.frame = CGRectMake((s.width - 44) / 2, 6 + (side - 44) / 2, 44, 44);
  }
}

@end

@interface SHFileView : UIView <UICollectionViewDataSource,
                                 UICollectionViewDelegateFlowLayout,
                                 UICollectionViewDelegate,
                                 UICollectionViewDragDelegate,
                                 UIDropInteractionDelegate,
                                 UIGestureRecognizerDelegate> {
 @public
  std::shared_ptr<FilesShared> shared;
}
@property(nonatomic, strong) UICollectionView *collection;
@property(nonatomic, strong) UIView *hintView;
@property(nonatomic, strong) NSCache<NSString *, UIImage *> *previews;
@property(nonatomic) CGFloat pinchStart;
/* A9b: the drag in progress (the tile, whether it moved and dropped), the long press's menu. */
@property(nonatomic) int dragIndex;
@property(nonatomic) BOOL dragMoved;
@property(nonatomic) BOOL dragDropped;
@property(nonatomic) CGPoint dragStart;
@property(nonatomic) int menuPending;
@property(nonatomic, strong) UIDropInteraction *dropInteraction;
- (void)blenderDragIndex:(int)index at:(CGPoint)window_pt;
- (void)blenderPointer:(int)phase at:(CGPoint)window_pt;
- (void)blenderDragCancel;
- (CGPoint)windowPointFromBlender:(CGPoint)px;
- (void)filesChanged;
- (void)tapIndex:(int)index twice:(BOOL)twice;
- (void)menuIndex:(int)index;
- (void)downloadIndex:(int)index;
- (void)setDisplaySize:(int)size;
@end

static UIImage *image_from_rgba(const FileItem &item)
{
  if (!item.preview || item.preview_w <= 0) {
    return nil;
  }
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  NSData *data = [NSData dataWithBytes:item.preview->data() length:item.preview->size()];
  CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
  CGImageRef cg = CGImageCreate(size_t(item.preview_w), size_t(item.preview_h), 8, 32, size_t(item.preview_w) * 4, space,
                                kCGBitmapByteOrderDefault | kCGImageAlphaLast, provider, nullptr, false,
                                kCGRenderingIntentDefault);
  /* Blender's buffers are rows bottom to top. */
  UIImage *image = cg ? [UIImage imageWithCGImage:cg scale:1.0 orientation:UIImageOrientationDownMirrored] : nil;
  if (cg) {
    CGImageRelease(cg);
  }
  CGDataProviderRelease(provider);
  CGColorSpaceRelease(space);
  return image;
}

@implementation SHFileView

- (instancetype)initWithShared:(std::shared_ptr<FilesShared>)s
{
  if ((self = [super initWithFrame:CGRectZero])) {
    shared = s;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _previews = [[NSCache alloc] init];
    _previews.countLimit = 600;
    UICollectionViewFlowLayout *layout = [[UICollectionViewFlowLayout alloc] init];
    layout.minimumInteritemSpacing = 8;
    layout.minimumLineSpacing = 8;
    layout.sectionInset = UIEdgeInsetsMake(8, 8, 8, 8);
    _collection = [[UICollectionView alloc] initWithFrame:self.bounds collectionViewLayout:layout];
    _collection.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _collection.dataSource = self;
    _collection.delegate = self;
    _collection.alwaysBounceVertical = YES;
    [_collection registerClass:[SHFileCell class] forCellWithReuseIdentifier:@"file"];
    [self addSubview:_collection];
    UITapGestureRecognizer *twice = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(doubleTap:)];
    twice.numberOfTapsRequired = 2;
    twice.delaysTouchesBegan = NO;
    [_collection addGestureRecognizer:twice];
    UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(pinch:)];
    [_collection addGestureRecognizer:pinch];
    /* A9b: the system's drag lifts a tile; a press held without moving is Blender's menu. */
    _collection.dragDelegate = self;
    _collection.dragInteractionEnabled = YES;
    _dragIndex = -1;
    _menuPending = -1;
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(hold:)];
    hold.minimumPressDuration = 0.5;
    hold.cancelsTouchesInView = NO;
    hold.delegate = self;
    [_collection addGestureRecognizer:hold];
    self.accessibilityLabel = @"Files";
  }
  return self;
}

- (const FileItem *)itemAt:(NSInteger)index
{
  const FilesShared &s = *shared;
  const NSInteger local = index - s.first;
  return (local >= 0 && local < NSInteger(s.items.size())) ? &s.items[size_t(local)] : nullptr;
}

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section
{
  return shared->hint.shown ? 0 : shared->total;
}

- (CGSize)collectionView:(UICollectionView *)cv layout:(UICollectionViewLayout *)l sizeForItemAtIndexPath:(NSIndexPath *)ip
{
  if (!shared->thumbnails) {
    return CGSizeMake(MAX(cv.bounds.size.width - 16, 100), 44);
  }
  /* Blender's thumbnail size is in its pixels at 1x: points here, at least a 44-point target. */
  const CGFloat side = MAX(CGFloat(shared->thumbnail_size), 44.0) + 12;
  return CGSizeMake(side, side + 34);
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)cv cellForItemAtIndexPath:(NSIndexPath *)ip
{
  SHFileCell *cell = [cv dequeueReusableCellWithReuseIdentifier:@"file" forIndexPath:ip];
  const FilesShared &s = *shared;
  cell.listStyle = !s.thumbnails;
  const FileItem *item = [self itemAt:ip.item];
  if (item == nullptr) {
    cell.name.text = @"";
    cell.image.image = [UIImage systemImageNamed:@"hourglass"];
    cell.download.hidden = YES;
    cell.size.hidden = cell.date.hidden = YES;
    return cell;
  }
  cell.name.text = ns(item->name);
  UIColor *fg = item->selected ? s.sel_text : s.text;
  cell.name.textColor = item->hidden ? [fg colorWithAlphaComponent:0.5] : fg;
  cell.size.text = ns(item->size);
  cell.date.text = ns(item->date);
  cell.size.textColor = cell.date.textColor = s.dim;
  cell.size.hidden = !s.details || !s.column_on[COLUMN_SIZE];
  cell.date.hidden = !s.details || !s.column_on[COLUMN_DATETIME];
  UIImage *image = nil;
  if (item->preview && s.thumbnails) {
    NSString *key = [NSString stringWithFormat:@"%d:%llu", item->preview_id, (unsigned long long)item->preview_sample];
    image = [_previews objectForKey:key];
    if (image == nil) {
      image = image_from_rgba(*item);
      if (image != nil) {
        [_previews setObject:image forKey:key];
      }
    }
  }
  if (image == nil && item->preview_pending) {
    image = [UIImage systemImageNamed:@"hourglass"];
  }
  if (image == nil) {
    image = [SKIcons icon:ns(item->icon) size:s.thumbnails ? 48 : 20];
  }
  cell.image.image = image;
  cell.image.tintColor = fg;
  cell.image.alpha = item->hidden ? 0.5 : 1.0;
  cell.download.hidden = !item->can_download;
  cell.download.tag = item->index;
  [cell.download removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];
  [cell.download addTarget:self action:@selector(downloadTapped:) forControlEvents:UIControlEventTouchUpInside];
  cell.contentView.backgroundColor = item->selected ? s.sel_back : UIColor.clearColor;
  cell.accessibilityLabel = ns(item->name);
  cell.accessibilityValue = [NSString stringWithFormat:@"%@%@%@", item->dir ? @"folder" : @"file",
                                                       item->selected ? @", selected" : @"",
                                                       item->online ? @", online" : @""];
  cell.accessibilityTraits = UIAccessibilityTraitButton | (item->selected ? UIAccessibilityTraitSelected : 0);
  return cell;
}

- (void)downloadTapped:(UIButton *)sender
{
  [self downloadIndex:int(sender.tag)];
}

- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)ip
{
  [cv deselectItemAtIndexPath:ip animated:NO];
  [self tapIndex:int(ip.item) twice:NO];
}

- (void)doubleTap:(UITapGestureRecognizer *)g
{
  NSIndexPath *ip = [_collection indexPathForItemAtPoint:[g locationInView:_collection]];
  if (ip != nil) {
    [self tapIndex:int(ip.item) twice:YES];
  }
}

- (void)pinch:(UIPinchGestureRecognizer *)g
{
  if (g.state == UIGestureRecognizerStateBegan) {
    _pinchStart = shared->thumbnail_size;
  }
  if (g.state == UIGestureRecognizerStateChanged || g.state == UIGestureRecognizerStateEnded) {
    [self setDisplaySize:int(std::clamp(_pinchStart * g.scale, CGFloat(16), CGFloat(256)))];
  }
}

/** The tile of `index` brought into Blender's view (its region is under the canvas, its scroll
 * free to follow) and its middle in region pixels: where Blender's own click on it would be. */
static bool tile_point(blender::SpaceFile &sfile, blender::ARegion &region, const int index, int r_xy[2])
{
  FileLayout *layout = ED_fileselect_get_layout(&sfile, &region);
  if (layout == nullptr) {
    return false;
  }
  View2D *v2d = &region.v2d;
  int tx, ty;
  ED_fileselect_layout_tilepos(layout, index, &tx, &ty);
  const float x0 = v2d->tot.xmin + tx, x1 = x0 + layout->tile_w;
  const float y1 = v2d->tot.ymax - ty, y0 = y1 - layout->tile_h;
  float dx = 0, dy = 0;
  if (x0 < v2d->cur.xmin) {
    dx = x0 - v2d->cur.xmin;
  }
  else if (x1 > v2d->cur.xmax) {
    dx = x1 - v2d->cur.xmax;
  }
  if (y1 > v2d->cur.ymax - layout->offset_top) {
    dy = y1 - (v2d->cur.ymax - layout->offset_top);
  }
  else if (y0 < v2d->cur.ymin) {
    dy = y0 - v2d->cur.ymin;
  }
  if (dx != 0 || dy != 0) {
    BLI_rctf_translate(&v2d->cur, dx, dy);
    blender::ui::view2d_curRect_validate(v2d);
  }
  float rx, ry;
  blender::ui::view2d_view_to_region_fl(v2d, (x0 + x1) / 2, (y0 + y1) / 2, &rx, &ry);
  r_xy[0] = int(rx);
  r_xy[1] = int(ry);
  return true;
}

/** Blender's click on the tile: the highlight at it, then `FILE_OT_select` there (a folder opens,
 * as Blender's click opens it); twice: then Blender's `FILE_OT_execute`, as its double click. */
- (void)tapIndex:(int)index twice:(BOOL)twice
{
  blender::ed::sharit::in_region(shared->region, [index, twice](blender::bContext &C, blender::ScrArea &, blender::ARegion &region) {
    blender::SpaceFile *sfile = CTX_wm_space_file(&C);
    int xy[2];
    if (sfile == nullptr || !tile_point(*sfile, region, index, xy)) {
      return;
    }
    file_highlight_set(sfile, &region, region.winrct.xmin + xy[0], region.winrct.ymin + xy[1]);
    wmOperatorType *ot = WM_operatortype_find("FILE_OT_select", false);
    if (ot == nullptr) {
      return;
    }
    PointerRNA ptr = WM_operator_properties_create_ptr(ot);
    RNA_int_set(&ptr, "mouse_x", xy[0]);
    RNA_int_set(&ptr, "mouse_y", xy[1]);
    RNA_boolean_set(&ptr, "deselect_all", true);
    WM_operator_name_call_ptr(&C, ot, blender::wm::OpCallContext::ExecDefault, &ptr, nullptr);
    WM_operator_properties_free(&ptr);
    if (twice) {
      WM_operator_name_call(&C, "FILE_OT_execute", blender::wm::OpCallContext::ExecDefault, nullptr, nullptr);
    }
    ED_region_tag_redraw(&region);
  });
}

/** Blender's right click: the file activated (selected only if it isn't), then Blender's file
 * context menu (shown natively by SHARiT's menus). */
- (void)menuIndex:(int)index
{
  blender::ed::sharit::in_region(shared->region, [index](blender::bContext &C, blender::ScrArea &, blender::ARegion &region) {
    blender::SpaceFile *sfile = CTX_wm_space_file(&C);
    int xy[2];
    if (sfile == nullptr || !tile_point(*sfile, region, index, xy)) {
      return;
    }
    file_highlight_set(sfile, &region, region.winrct.xmin + xy[0], region.winrct.ymin + xy[1]);
    wmOperatorType *ot = WM_operatortype_find("FILE_OT_select", false);
    PointerRNA ptr = WM_operator_properties_create_ptr(ot);
    RNA_int_set(&ptr, "mouse_x", xy[0]);
    RNA_int_set(&ptr, "mouse_y", xy[1]);
    RNA_boolean_set(&ptr, "open", false);
    RNA_boolean_set(&ptr, "only_activate_if_selected", true);
    WM_operator_name_call_ptr(&C, ot, blender::wm::OpCallContext::ExecDefault, &ptr, nullptr);
    WM_operator_properties_free(&ptr);
    WM_menu_name_call(&C, "FILEBROWSER_MT_context_menu", blender::wm::OpCallContext::InvokeDefault);
  });
}

/** Blender's download button: `ASSET_OT_asset_download` for the asset, its poll deciding
 * (Allow Online Access). */
- (void)downloadIndex:(int)index
{
  blender::ed::sharit::in_region(shared->region, [index](blender::bContext &C, blender::ScrArea &, blender::ARegion &) {
    blender::SpaceFile *sfile = CTX_wm_space_file(&C);
    if (sfile == nullptr || sfile->files == nullptr) {
      return;
    }
    FileDirEntry *file = filelist_file(sfile->files, index);
    wmOperatorType *ot = WM_operatortype_find("ASSET_OT_asset_download", false);
    if (file == nullptr || file->asset == nullptr || ot == nullptr) {
      return;
    }
    PointerRNA ptr = WM_operator_properties_create_ptr(ot);
    blender::ed::asset::operator_asset_reference_props_set(*file->asset, ptr);
    WM_operator_name_call_ptr(&C, ot, blender::wm::OpCallContext::ExecDefault, &ptr, nullptr);
    WM_operator_properties_free(&ptr);
  });
}

/** The parameters' Display Size through RNA (its range and its update, as Blender's slider). */
- (void)setDisplaySize:(int)size
{
  blender::ed::sharit::in_region(shared->region, [size](blender::bContext &C, blender::ScrArea &, blender::ARegion &) {
    blender::SpaceFile *sfile = CTX_wm_space_file(&C);
    FileSelectParams *params = sfile ? ED_fileselect_get_active_params(sfile) : nullptr;
    if (params == nullptr) {
      return;
    }
    PointerRNA ptr = RNA_pointer_create_discrete(&CTX_wm_screen(&C)->id, RNA_FileSelectParams, params);
    PropertyRNA *prop = RNA_struct_find_property(&ptr, "display_size");
    if (prop) {
      RNA_property_int_set(&ptr, prop, size);
      RNA_property_update(&C, &ptr, prop);
    }
  });
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b
{
  return YES;
}

/** A press held on a tile: Blender's file context menu when it ends without the tile being
 * dragged (the drag, once it moves, takes the press over). */
- (void)hold:(UILongPressGestureRecognizer *)g
{
  if (g.state == UIGestureRecognizerStateBegan) {
    NSIndexPath *ip = [_collection indexPathForItemAtPoint:[g locationInView:_collection]];
    _menuPending = ip ? int(ip.item) : -1;
  }
  else if (g.state == UIGestureRecognizerStateEnded) {
    if (_menuPending >= 0 && !_dragMoved) {
      [self menuIndex:_menuPending];
    }
    _menuPending = -1;
  }
  /* Cancelled (the system's drag lifted the tile): the drag's end decides. */
}

static NSString *const k_drag_token = @"sharit.file.drag";

- (NSArray<UIDragItem *> *)collectionView:(UICollectionView *)cv
             itemsForBeginningDragSession:(id<UIDragSession>)session
                              atIndexPath:(NSIndexPath *)ip
{
  const FileItem *item = [self itemAt:ip.item];
  if (item == nullptr || item->name == "..") {
    return @[];
  }
  _dragIndex = int(ip.item);
  _dragMoved = NO;
  _dragDropped = NO;
  _dragStart = [session locationInView:self.window];
  session.localContext = k_drag_token;
  if (_dropInteraction == nil && self.window != nil) {
    _dropInteraction = [[UIDropInteraction alloc] initWithDelegate:self];
  }
  if (_dropInteraction != nil && _dropInteraction.view != self.window) {
    [self.window addInteraction:_dropInteraction];
  }
  UIDragItem *drag = [[UIDragItem alloc] initWithItemProvider:[[NSItemProvider alloc] init]];
  drag.localObject = @(ip.item);
  return @[ drag ];
}

- (UIDragPreviewParameters *)collectionView:(UICollectionView *)cv dragPreviewParametersForItemAtIndexPath:(NSIndexPath *)ip
{
  UIDragPreviewParameters *p = [[UIDragPreviewParameters alloc] init];
  UICollectionViewCell *cell = [cv cellForItemAtIndexPath:ip];
  if (cell != nil) {
    p.visiblePath = [UIBezierPath bezierPathWithRoundedRect:cell.bounds cornerRadius:8];
  }
  return p;
}

- (BOOL)collectionView:(UICollectionView *)cv dragSessionIsRestrictedToDraggingApplication:(id<UIDragSession>)session
{
  return YES; /* Blender's drag: inside the app only. */
}

- (void)collectionView:(UICollectionView *)cv dragSessionDidEnd:(id<UIDragSession>)session
{
  if (!_dragMoved && _menuPending >= 0) {
    [self menuIndex:_menuPending];
  }
  else if (_dragMoved && !_dragDropped) {
    [self blenderDragCancel];
  }
  _menuPending = -1;
  _dragIndex = -1;
  _dragMoved = NO;
}

- (BOOL)dropInteraction:(UIDropInteraction *)interaction canHandleSession:(id<UIDropSession>)session
{
  return [session.localDragSession.localContext isEqual:k_drag_token];
}

- (UIDropProposal *)dropInteraction:(UIDropInteraction *)interaction sessionDidUpdate:(id<UIDropSession>)session
{
  const CGPoint p = [session locationInView:self.window];
  if (!_dragMoved && _dragIndex >= 0 && hypot(p.x - _dragStart.x, p.y - _dragStart.y) > 10.0) {
    _dragMoved = YES;
    _menuPending = -1;
    [self blenderDragIndex:_dragIndex at:p];
  }
  else if (_dragMoved) {
    [self blenderPointer:1 at:p];
  }
  return [[UIDropProposal alloc] initWithDropOperation:UIDropOperationCopy];
}

- (void)dropInteraction:(UIDropInteraction *)interaction performDrop:(id<UIDropSession>)session
{
  if (_dragMoved) {
    _dragDropped = YES;
    [self blenderPointer:2 at:[session locationInView:self.window]];
  }
}

/** The window's point in GHOST's pixels (Blender's window, from its top). */
- (CGPoint)ghostPixels:(CGPoint)window_pt
{
  const CGSize w = self.window ? self.window.bounds.size : self.bounds.size;
  const CGFloat sx = (shared->win_sizex > 0 && w.width > 0) ? shared->win_sizex / w.width : UIScreen.mainScreen.scale;
  const CGFloat sy = (shared->win_sizey > 0 && w.height > 0) ? shared->win_sizey / w.height : UIScreen.mainScreen.scale;
  return CGPointMake(window_pt.x * sx, window_pt.y * sy);
}

/** Blender's window pixels (from its bottom left) as the window's points (the checks). */
- (CGPoint)windowPointFromBlender:(CGPoint)px
{
  const CGSize w = self.window ? self.window.bounds.size : self.bounds.size;
  const CGFloat sx = (shared->win_sizex > 0 && w.width > 0) ? shared->win_sizex / w.width : UIScreen.mainScreen.scale;
  const CGFloat sy = (shared->win_sizey > 0 && w.height > 0) ? shared->win_sizey / w.height : UIScreen.mainScreen.scale;
  return CGPointMake(px.x / sx, (shared->win_sizey - 1 - px.y) / sy);
}

- (void)blenderPointer:(int)phase at:(CGPoint)window_pt
{
  const CGPoint px = [self ghostPixels:window_pt];
  GHOST_iosForwardPointer(phase, px.x, px.y, false, 1.0f, 0.0f, 0.0f);
}

/** Blender's drag of the file, started as its drag button starts it (`button_drag_start` on a
 * button whose drag Blender's file drawing sets), then the pointer at the finger. */
- (void)blenderDragIndex:(int)index at:(CGPoint)window_pt
{
  const CGPoint px = [self ghostPixels:window_pt];
  blender::ed::sharit::in_region(shared->region, [index, px](blender::bContext &C, blender::ScrArea &, blender::ARegion &) {
    blender::SpaceFile *sfile = CTX_wm_space_file(&C);
    if (sfile == nullptr) {
      return;
    }
    blender::ui::Block *block = blender::ui::block_begin(
        &C, CTX_data_scene(&C), CTX_wm_window(&C), nullptr, "sharit_file_drag", blender::ui::EmbossType::None);
    BLI_SCOPED_DEFER([&]() { blender::ui::block_free(&C, block); });
    blender::ui::Button *but = uiDefBut(block, blender::ui::ButtonType::Label, "", 0, 0, 1, 1, nullptr, 0.0, 0.0, std::nullopt);
    if (blender::sharit_file_drag_configure(but, sfile, index) && blender::ui::button_drag_is_draggable(but)) {
      blender::ui::button_drag_start(&C, but);
      GHOST_iosForwardPointer(1, px.x, px.y, false, 1.0f, 0.0f, 0.0f);
    }
  });
}

/** The drag given up (not dropped): Blender's drags freed, as its Escape does. */
- (void)blenderDragCancel
{
  blender::ed::sharit::next_turn([](blender::bContext *C) {
    wmWindowManager *wm = CTX_wm_manager(C);
    if (wm && !wm->runtime->drags.is_empty()) {
      WM_drag_free_list(&wm->runtime->drags);
      for (wmWindow &win : wm->windows) {
        WM_window_get_active_screen(&win)->do_draw_drag = true;
        WM_event_add_mousemove(&win);
      }
    }
  });
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
  [self askItems];
}

/** The entries in sight and a margin asked of Blender when they aren't the ones read. */
- (void)askItems
{
  FilesShared &s = *shared;
  NSArray<NSIndexPath *> *visible = _collection.indexPathsForVisibleItems;
  if (visible.count == 0) {
    return;
  }
  NSInteger lo = NSIntegerMax, hi = 0;
  for (NSIndexPath *ip in visible) {
    lo = MIN(lo, ip.item);
    hi = MAX(hi, ip.item);
  }
  if (lo >= s.first && hi < s.first + NSInteger(s.items.size())) {
    return;
  }
  const NSInteger span = hi - lo + 1;
  s.want_first = int(MAX(lo - span, 0));
  s.want_count = int(span * 3);
  blender::ed::sharit::in_region(s.region, [](blender::bContext &, blender::ScrArea &, blender::ARegion &region) {
    ED_region_tag_redraw(&region);
  });
}

/** Blender's hint, natively: heading, path, message, and its buttons running its operators. */
- (void)showHint
{
  [_hintView removeFromSuperview];
  _hintView = nil;
  const blender::ed::sharit::FileHint &h = shared->hint;
  if (!h.shown) {
    return;
  }
  UIStackView *stack = [[UIStackView alloc] init];
  stack.axis = UILayoutConstraintAxisVertical;
  stack.spacing = 12;
  stack.alignment = UIStackViewAlignmentCenter;
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  for (NSString *t in @[ ns(h.heading), ns(h.detail), ns(h.message) ]) {
    if (t.length == 0) {
      continue;
    }
    UILabel *l = [[UILabel alloc] init];
    l.text = t;
    l.numberOfLines = 0;
    l.textAlignment = NSTextAlignmentCenter;
    l.textColor = shared->text;
    l.font = [UIFont preferredFontForTextStyle:(t == ns(h.heading) ? UIFontTextStyleHeadline : UIFontTextStyleBody)];
    [stack addArrangedSubview:l];
  }
  UIStackView *buttons = [[UIStackView alloc] init];
  buttons.spacing = 12;
  for (size_t i = 0; i < h.actions.size(); i++) {
    UIButtonConfiguration *config = i + 1 == h.actions.size() ? [UIButtonConfiguration filledButtonConfiguration] :
                                                                [UIButtonConfiguration grayButtonConfiguration];
    config.title = ns(h.actions[i].title);
    UIButton *b = [UIButton buttonWithConfiguration:config primaryAction:nil];
    b.tag = NSInteger(i);
    [b addTarget:self action:@selector(hintAction:) forControlEvents:UIControlEventTouchUpInside];
    [buttons addArrangedSubview:b];
  }
  if (!h.actions.empty()) {
    [stack addArrangedSubview:buttons];
  }
  UIView *box = [[UIView alloc] initWithFrame:self.bounds];
  box.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  box.backgroundColor = shared->back;
  [box addSubview:stack];
  [NSLayoutConstraint activateConstraints:@[
    [stack.centerXAnchor constraintEqualToAnchor:box.centerXAnchor],
    [stack.centerYAnchor constraintEqualToAnchor:box.centerYAnchor],
    [stack.widthAnchor constraintLessThanOrEqualToAnchor:box.widthAnchor multiplier:0.8],
  ]];
  [self addSubview:box];
  _hintView = box;
}

- (void)hintAction:(UIButton *)sender
{
  const size_t i = size_t(sender.tag);
  if (i >= shared->hint.actions.size()) {
    return;
  }
  const blender::ed::sharit::FileHint::Action action = shared->hint.actions[i];
  blender::ed::sharit::in_region(shared->region, [action](blender::bContext &C, blender::ScrArea &, blender::ARegion &) {
    wmOperatorType *ot = WM_operatortype_find(action.idname.c_str(), false);
    if (ot == nullptr) {
      return;
    }
    WM_operator_name_call_ptr(&C, ot, blender::wm::OpCallContext(action.context), action.props.get(), nullptr);
  });
}

- (void)filesChanged
{
  self.backgroundColor = shared->back;
  _collection.backgroundColor = shared->back;
  [_collection.collectionViewLayout invalidateLayout];
  [_collection reloadData];
  [self showHint];
}

@end

/** \} */

namespace blender::ed::sharit {

namespace {

NSString *json_string(id obj)
{
  NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{}";
}

/** Development (`sharit_files_log_`): Documents/sharit_files_request, answered in
 * run/sharit_files_answer.txt. Steps: "want:<first>:<count>", "read" (JSON: total, first, display,
 * directory, the entries read: index, name, relpath, dir, selected, icon, preview size, pending,
 * online, can_download, size, date; the hint), "tap:<index>", "twice:<index>", "menu:<index>",
 * "download:<index>", "size:<n>", "hint:<action>" (runs the hint's button), "state". */
void files_dev_requests(const std::shared_ptr<FilesShared> &shared)
{
  if (!SHARIT_DEV_SWITCH("sharit_files_log_")) {
    return;
  }
  const std::string path = documents_dir() + "/sharit_files_request";
  NSString *req = [NSString stringWithContentsOfFile:@(path.c_str()) encoding:NSUTF8StringEncoding error:nil];
  if (req == nil) {
    return;
  }
  [[NSFileManager defaultManager] removeItemAtPath:@(path.c_str()) error:nil];
  req = [req stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
  const NSRange bar = [req rangeOfString:@"|"];
  NSString *tag = bar.location == NSNotFound ? @"" : [req substringToIndex:bar.location];
  NSString *step = bar.location == NSNotFound ? req : [req substringFromIndex:bar.location + 1];
  SHFileView *view = (SHFileView *)shared->view;
  NSString *answer = @"no view";
  NSArray<NSString *> *f = [step componentsSeparatedByString:@":"];
  if (view != nil) {
    const int n = f.count > 1 ? f[1].intValue : 0;
    if ([f[0] isEqualToString:@"want"] && f.count == 3) {
      shared->want_first = n;
      shared->want_count = f[2].intValue;
      in_region(shared->region, [](bContext &, ScrArea &, ARegion &region) { ED_region_tag_redraw(&region); });
      answer = @"asked";
    }
    else if ([f[0] isEqualToString:@"read"]) {
      NSMutableArray *items = [NSMutableArray array];
      for (const FileItem &it : shared->items) {
        [items addObject:@{@"index" : @(it.index), @"name" : ns(it.name), @"relpath" : ns(it.relpath), @"dir" : @(it.dir),
                           @"selected" : @(it.selected), @"icon" : ns(it.icon), @"preview" : @[ @(it.preview_w), @(it.preview_h) ],
                           @"pending" : @(it.preview_pending), @"online" : @(it.online), @"can_download" : @(it.can_download),
                           @"size" : ns(it.size), @"date" : ns(it.date), @"hidden" : @(it.hidden)}];
      }
      NSMutableArray *actions = [NSMutableArray array];
      for (const FileHint::Action &a : shared->hint.actions) {
        [actions addObject:ns(a.idname)];
      }
      NSArray *cells = view.collection.visibleCells;
      answer = json_string(@{@"total" : @(shared->total), @"first" : @(shared->first), @"thumbnails" : @(shared->thumbnails),
                             @"details" : @(shared->details), @"directory" : ns(shared->directory), @"items" : items,
                             @"thumbnail_size" : @(shared->thumbnail_size), @"visible_cells" : @(cells.count),
                             @"hint" : @{@"shown" : @(shared->hint.shown), @"heading" : ns(shared->hint.heading),
                                         @"message" : ns(shared->hint.message), @"detail" : ns(shared->hint.detail), @"actions" : actions},
                             @"hint_view" : @(view.hintView != nil)});
    }
    else if ([f[0] isEqualToString:@"tap"] || [f[0] isEqualToString:@"twice"]) {
      [view tapIndex:n twice:[f[0] isEqualToString:@"twice"]];
      answer = @"tapped";
    }
    else if ([f[0] isEqualToString:@"menu"]) {
      [view menuIndex:n];
      answer = @"menu";
    }
    else if ([f[0] isEqualToString:@"download"]) {
      [view downloadIndex:n];
      answer = @"download";
    }
    else if ([f[0] isEqualToString:@"size"]) {
      [view setDisplaySize:n];
      answer = @"size";
    }
    else if ([f[0] isEqualToString:@"hint"]) {
      UIButton *b = [[UIButton alloc] init];
      b.tag = n;
      [view hintAction:b];
      answer = @"hint action";
    }
    else if ([f[0] isEqualToString:@"drag"] && f.count == 4) {
      /* A9b: "drag:<index>:<x>:<y>" (Blender's window pixels, from its bottom left): Blender's
       * drag of the tile started and dropped there, through the calls the system's drag makes. */
      const CGPoint to = [view windowPointFromBlender:CGPointMake(f[2].doubleValue, f[3].doubleValue)];
      [view blenderDragIndex:n at:to];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [view blenderPointer:1 at:to];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
          [view blenderPointer:2 at:to];
        });
      });
      answer = @"dragging";
    }
    else if ([f[0] isEqualToString:@"dragcancel"] && f.count == 4) {
      const CGPoint to = [view windowPointFromBlender:CGPointMake(f[2].doubleValue, f[3].doubleValue)];
      [view blenderDragIndex:n at:to];
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [view blenderDragCancel];
      });
      answer = @"cancelling";
    }
    else if ([f[0] isEqualToString:@"state"]) {
      answer = [NSString stringWithFormat:@"view %@ frame %.0fx%.0f cells %lu", view.window ? @"shown" : @"detached",
                                          view.bounds.size.width, view.bounds.size.height,
                                          (unsigned long)view.collection.visibleCells.count];
    }
  }
  NSString *line = [NSString stringWithFormat:@"%@ %@: %@\n", tag, step, answer];
  [line writeToFile:@((documents_dir() + "/run/sharit_files_answer.txt").c_str()) atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

uint64_t items_stamp(const std::vector<FileItem> &items, const int total, const int first, const FilesShared &s, const FileHint &hint)
{
  uint64_t h = 1469598103934665603ull;
  auto mix = [&](const uint64_t v) { h = (h ^ v) * 1099511628211ull; };
  auto mixs = [&](const std::string &str) {
    for (const char c : str) {
      mix(uint8_t(c));
    }
    mix(0xff);
  };
  mix(uint64_t(total));
  mix(uint64_t(first));
  mix(uint64_t(s.thumbnails) | (uint64_t(s.details) << 1) | (uint64_t(s.thumbnail_size) << 8));
  mixs(s.directory);
  for (const FileItem &it : items) {
    mixs(it.relpath);
    mixs(it.size);
    mixs(it.date);
    mix(uint64_t(it.selected) | (uint64_t(it.highlighted) << 1) | (uint64_t(it.preview_pending) << 2) |
        (uint64_t(it.can_download) << 3) | (uint64_t(it.hidden) << 4));
    mix(it.preview_sample);
  }
  mix(uint64_t(hint.shown));
  mixs(hint.heading);
  mixs(hint.message);
  return h;
}

class FilesDrawer final : public canvas::ContentDrawer {
 public:
  std::shared_ptr<FilesShared> shared;

  ~FilesDrawer() override
  {
    UIView *view = shared ? shared->view : nil;
    if (view != nil) {
      dispatch_async(dispatch_get_main_queue(), ^{
        [view removeFromSuperview];
      });
    }
  }

  void draw(const bContext &C, const ARegion &region, const canvas::DrawInfo & /*info*/) override
  {
    ui::theme::theme_set(SPACE_FILE, RGN_TYPE_WINDOW);
    float back[4];
    ui::theme::get_color_4fv(TH_BACK, back);
    GPU_framebuffer_clear_color(GPU_framebuffer_active_get(), double4(back[0], back[1], back[2], 1.0));
    SpaceFile *sfile = CTX_wm_space_file(&C);
    if (!shared || sfile == nullptr) {
      return;
    }
    shared->region = &region;
    if (const wmWindow *win = CTX_wm_window(&C)) {
      shared->win_sizex = win->sizex;
      shared->win_sizey = win->sizey;
    }
    auto items = std::make_shared<std::vector<FileItem>>();
    auto hint = std::make_shared<FileHint>();
    int total = 0, first = 0;
    FilesShared probe; /* Display settings read with the entries. */
    read_hint(C, *sfile, *const_cast<ARegion *>(&region), *hint);
    if (!hint->shown) {
      read_files(C, *sfile, region, shared->want_first.load(), shared->want_count.load(), probe, *items, total, first);
    }
    const uint64_t stamp = items_stamp(*items, total, first, probe, *hint);
    std::shared_ptr<FilesShared> keep = shared;
    if (shared->has_stamp && stamp == shared->stamp && shared->view != nil) {
      dispatch_async(dispatch_get_main_queue(), ^{
        files_dev_requests(keep);
      });
      return;
    }
    shared->has_stamp = true;
    shared->stamp = stamp;
    const uiWidgetColors wcol = ui::theme::theme_get()->tui.wcol_list_item;
    UIColor *back_c = theme_color(TH_BACK), *text = color_ub(wcol.text), *sel_text = color_ub(wcol.text_sel);
    UIColor *sel_back = color_ub(wcol.inner_sel), *dim = [theme_color(TH_TEXT) colorWithAlphaComponent:0.7];
    const bool thumbnails = probe.thumbnails, details = probe.details;
    const int thumbnail_size = probe.thumbnail_size;
    auto names = std::make_shared<std::vector<std::string>>(probe.column_names, probe.column_names + ATTRIBUTE_COLUMN_MAX);
    auto on = std::make_shared<std::vector<bool>>(probe.column_on, probe.column_on + ATTRIBUTE_COLUMN_MAX);
    const std::string directory = probe.directory;
    ARegion *key = const_cast<ARegion *>(&region);
    dispatch_async(dispatch_get_main_queue(), ^{
      keep->items = std::move(*items);
      keep->total = total;
      keep->first = first;
      keep->hint = *hint;
      keep->thumbnails = thumbnails;
      keep->details = details;
      keep->thumbnail_size = thumbnail_size;
      for (int c = 0; c < ATTRIBUTE_COLUMN_MAX; c++) {
        keep->column_names[c] = (*names)[size_t(c)];
        keep->column_on[c] = (*on)[size_t(c)];
      }
      keep->directory = directory;
      keep->back = back_c;
      keep->text = text;
      keep->sel_text = sel_text;
      keep->sel_back = sel_back;
      keep->dim = dim;
      if (keep->view == nil) {
        SHFileView *view = [[SHFileView alloc] initWithShared:keep];
        keep->view = view;
        canvas::overlay_view_add(*key, (__bridge void *)view);
      }
      SHFileView *view = (SHFileView *)keep->view;
      if (view.superview != nil) {
        view.frame = view.superview.bounds;
      }
      [view filesChanged];
      files_dev_requests(keep);
    });
  }
};

std::unique_ptr<canvas::CanvasClient> make_client(ScrArea & /*area*/, ARegion & /*region*/)
{
  auto client = std::make_unique<canvas::CanvasClient>();
  client->accessibility_name = "Files";
  auto drawer = std::make_unique<FilesDrawer>();
  drawer->shared = std::make_shared<FilesShared>();
  client->drawer = std::move(drawer);
  return client;
}

}  // namespace

bool file_region_native(const bContext *C, ARegion *region)
{
  if (C == nullptr || region == nullptr || region->regiontype != RGN_TYPE_WINDOW) {
    return false;
  }
  const bool on = CTX_wm_space_file(C) != nullptr && SHARIT_DEV_SWITCH("sharit_files_") &&
                  U.interface_style.style == USER_INTERFACE_STYLE_TOUCH && frame_active();
  if (on) {
    return true;
  }
  /* Off: a host left from before is removed (the region is Blender's again). */
  canvas::region_draw(*C, *region, false, make_client);
  return false;
}

bool file_region_draw(const bContext *C, ARegion *region)
{
  return canvas::region_draw(*C, *region, true, make_client);
}

}  // namespace blender::ed::sharit
