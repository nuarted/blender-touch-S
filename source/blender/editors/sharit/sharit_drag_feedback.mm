/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Drag feedback in Touch (audit item 16, the master's word 2026-11-27). While one of Blender's drags lasts
 * (`wmDrag`: a Blender-drawn button's, a list row's, the File Browser's), Blender draws its feedback
 * at its cursor: the drag's picture, the item's name and the drop tip box (`wm_drags_draw`). Under
 * a finger that is hidden. In Classic Touch's frame, the hook in `wm_drags_draw` calls
 * #drag_feedback instead, and one native view in the overlay window shows the same things from the
 * same data, lifted above the finger as UIKit lifts a drag preview:
 *  - the picture: the drag's image buffer, the ID's preview (Blender's large preview, once it is
 *    finished), the documents symbol with the count for several files, else the drag's icon;
 *  - the item's name (not for several files, as Blender's);
 *  - the drop tip: the operator a drop would run (`drop_state.tooltip`) in a capsule, or the
 *    reason a drop is refused (`drop_state.disabled_info`) in red.
 * Per dropbox, as Blender's: no `draw_droptip`, all three; `WM_drag_draw_item_name_fn`, the name
 * only; any other droptip (the Sequencer's, which draws nothing), nothing natively and false
 * returned (Blender's own, unchanged). The dropbox's `draw_in_view` stays Blender's (content).
 * The view is filled on the next run-loop turn (never inside Blender's draw) and hides when Blender
 * has no drag any more, so a drop or a cancel never leaves it behind. Off switch `touch_drag_feedback_off_`.
 * The view is transient and, like the native drags, not counted by the no-overlap check while it
 * shows (the master's word).
 */

#import <UIKit/UIKit.h>

#include <memory>
#include <string>
#include <vector>

#import "SKItems.h"
#import "SKLabel.h"
#import "SKTheme.h"

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BLI_listbase.hh"
#include "BLI_sharit_dev_switch.hh"
#include "BKE_icons.hh"
#include "BKE_preview_image.hh"

#include "DNA_ID.h"
#include "DNA_windowmanager_types.h"

#include "ED_sharit_frame.hh"

#include "IMB_imbuf_types.hh"

#include "UI_interface_c.hh"
#include "UI_resources.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "sharit_internal.hh"
#include "sharit_panel_bind.hh"

extern "C" bool GHOST_iosForwardPointer(
    int phase, double x_px, double y_px, bool pencil, float pressure, float tilt_x, float tilt_y);

namespace blender::ed::sharit {

/** What one call saw (copied in Blender's draw, shown on the next turn). */
struct DragFeedbackData {
  enum class Parts { All, NameOnly } parts = Parts::All;
  enum class Picture { None, Pixels, Icon, Paths } picture = Picture::None;
  std::shared_ptr<std::vector<uint8_t>> pixels; /* RGBA, top row first. */
  int width = 0, height = 0;
  std::string icon;     /* Blender's icon name (Icon, Paths). */
  int count = 0;        /* Paths. */
  std::string name;
  std::string tip;
  bool refused = false; /* The tip is the reason a drop is refused. */
  CGPoint at = CGPointZero; /* In Blender's window's points. */
  bool pencil = false;
};

static DragFeedbackData g_data;
static double g_last_call = 0.0;
static bool g_turn_pending = false;
static bool g_watch = false;
static std::string g_state = "no drag feedback";

/** RGBA bytes, rows bottom first (Blender's), turned top first. */
static std::shared_ptr<std::vector<uint8_t>> flipped(const uint8_t *src, const int w, const int h)
{
  auto out = std::make_shared<std::vector<uint8_t>>(size_t(w) * size_t(h) * 4);
  for (int y = 0; y < h; y++) {
    memcpy(out->data() + size_t(y) * w * 4, src + size_t(h - 1 - y) * w * 4, size_t(w) * 4);
  }
  return out;
}

static UIImage *picture_image(const DragFeedbackData &d)
{
  if (!d.pixels || d.width <= 0 || d.height <= 0) {
    return nil;
  }
  const size_t w = size_t(d.width), h = size_t(d.height);
  NSData *data = [NSData dataWithBytes:d.pixels->data() length:w * h * 4];
  CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGImageRef image = CGImageCreate(w, h, 8, 32, w * 4, space,
                                   kCGBitmapByteOrderDefault | kCGImageAlphaLast, provider,
                                   nullptr, false, kCGRenderingIntentDefault);
  CGColorSpaceRelease(space);
  CGDataProviderRelease(provider);
  if (image == nullptr) {
    return nil;
  }
  UIImage *result = [UIImage imageWithCGImage:image];
  CGImageRelease(image);
  return result;
}

}  // namespace blender::ed::sharit

/** The native view: a picture, the name under it, the tip capsule under that. */
@interface SHDragFeedbackView : UIView
@property(nonatomic, strong) UIImageView *picture;
@property(nonatomic, strong) SKLabel *count;
@property(nonatomic, strong) SKLabel *name;
@property(nonatomic, strong) UIView *tipBack;
@property(nonatomic, strong) SKLabel *tip;
@end

@implementation SHDragFeedbackView

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    self.userInteractionEnabled = NO;
    self.accessibilityIdentifier = @"drag feedback";
    _picture = [[UIImageView alloc] initWithFrame:CGRectZero];
    _picture.contentMode = UIViewContentModeScaleAspectFit;
    _picture.alpha = 0.85;
    _picture.layer.cornerRadius = 8.0;
    _picture.layer.cornerCurve = kCACornerCurveContinuous;
    _picture.clipsToBounds = YES;
    [self addSubview:_picture];
    _count = [SKLabel labelWithText:@"" icon:nil];
    _count.style = SKLabelStyleBody;
    [self addSubview:_count];
    _name = [SKLabel labelWithText:@"" icon:nil];
    _name.style = SKLabelStyleBody;
    _name.textColor = UIColor.whiteColor;
    [self addSubview:_name];
    _tipBack = [[UIView alloc] initWithFrame:CGRectZero];
    _tipBack.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.85];
    _tipBack.layer.cornerRadius = 10.0;
    _tipBack.layer.cornerCurve = kCACornerCurveContinuous;
    [self addSubview:_tipBack];
    _tip = [SKLabel labelWithText:@"" icon:nil];
    _tip.style = SKLabelStyleBody;
    [self addSubview:_tip];
  }
  return self;
}

/** Fills and places the view for \a d; its frame in \a container's points. */
- (void)show:(const blender::ed::sharit::DragFeedbackData &)d in:(UIView *)container
{
  using namespace blender::ed::sharit;
  const bool all = d.parts == DragFeedbackData::Parts::All;
  UIImage *image = nil;
  CGFloat pic = 0.0;
  if (all) {
    switch (d.picture) {
      case DragFeedbackData::Picture::Pixels:
        image = picture_image(d);
        pic = 96.0;
        break;
      case DragFeedbackData::Picture::Icon:
      case DragFeedbackData::Picture::Paths:
        image = [SKIcons icon:[NSString stringWithUTF8String:d.icon.c_str()] size:32.0];
        pic = 40.0;
        break;
      case DragFeedbackData::Picture::None:
        break;
    }
  }
  _picture.image = image;
  _picture.tintColor = UIColor.whiteColor;
  _picture.hidden = image == nil;
  _count.hidden = d.picture != DragFeedbackData::Picture::Paths || !all;
  _count.text = [NSString stringWithFormat:@"%d", d.count];
  const bool show_name = !d.name.empty() && !(all && d.picture == DragFeedbackData::Picture::Paths);
  _name.hidden = !show_name;
  _name.text = [NSString stringWithUTF8String:d.name.c_str()] ?: @"";
  const bool show_tip = all && !d.tip.empty();
  _tip.hidden = _tipBack.hidden = !show_tip;
  _tip.text = [NSString stringWithUTF8String:d.tip.c_str()] ?: @"";
  _tip.textColor = d.refused ? UIColor.systemRedColor : UIColor.whiteColor;
  /* Sizes: the picture, then the name and the tip under it, each as wide as its text. */
  const CGSize name_size = show_name ? [_name sizeThatFits:CGSizeMake(320.0, 40.0)] : CGSizeZero;
  const CGSize tip_size = show_tip ? [_tip sizeThatFits:CGSizeMake(320.0, 40.0)] : CGSizeZero;
  const CGFloat width = MAX(MAX(pic, name_size.width), tip_size.width + 20.0);
  CGFloat y = 0.0;
  _picture.frame = CGRectMake((width - pic) / 2.0, y, pic, pic);
  _count.frame = CGRectMake((width + pic) / 2.0 - 4.0, y, 40.0, 20.0);
  y += pic > 0.0 ? pic + 4.0 : 0.0;
  _name.frame = CGRectMake((width - name_size.width) / 2.0, y, name_size.width, name_size.height);
  y += show_name ? name_size.height + 4.0 : 0.0;
  _tipBack.frame = CGRectMake((width - tip_size.width - 20.0) / 2.0, y, tip_size.width + 20.0, tip_size.height + 8.0);
  _tip.frame = CGRectInset(_tipBack.frame, 10.0, 4.0);
  y += show_tip ? tip_size.height + 8.0 : 0.0;
  /* Above a finger by UIKit's drag lift (the picture's middle 44 pt above the touch); at the point
   * for the Pencil, as Blender's (its tip under the point). Kept on screen. */
  CGPoint at = [container convertPoint:d.at fromView:blender::ed::sharit::blender_window()];
  CGFloat x0 = at.x - width / 2.0;
  CGFloat y0 = d.pencil ? at.y + 12.0 : at.y - 44.0 - MAX(pic, 24.0) / 2.0 - (y - pic);
  const CGRect bounds = container.bounds;
  x0 = MIN(MAX(x0, CGRectGetMinX(bounds) + 8.0), CGRectGetMaxX(bounds) - width - 8.0);
  y0 = MIN(MAX(y0, CGRectGetMinY(bounds) + 8.0), CGRectGetMaxY(bounds) - y - 8.0);
  self.frame = CGRectMake(x0, y0, width, y);
  self.hidden = NO;
}

@end

namespace blender::ed::sharit {

static __strong SHDragFeedbackView *g_view = nil;

static void feedback_hide()
{
  if (g_view != nil && !g_view.hidden) {
    g_view.hidden = YES;
  }
  g_state = "no drag feedback";
}

/** Each 0.05 s while the view shows: hidden once Blender has no drag any more (a drop or a
 * cancel), or Touch's frame is off. (Try 2, after 28920: Blender draws a drag only when something
 * changes, so a still drag got no call for a while and the first try's 0.1 s timeout hid it.) */
static void feedback_watch()
{
  if (g_watch) {
    return;
  }
  g_watch = true;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    g_watch = false;
    wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
    const bool dragging = wm && wm->runtime && !BLI_listbase_is_empty(&wm->runtime->drags);
    if (!dragging || !frame_active() || SHARIT_DEV_SWITCH("touch_drag_feedback_off_")) {
      feedback_hide();
      return;
    }
    feedback_watch();
  });
}

static const char *picture_name(const DragFeedbackData &d)
{
  switch (d.picture) {
    case DragFeedbackData::Picture::Pixels:
      return "pixels";
    case DragFeedbackData::Picture::Icon:
      return "icon";
    case DragFeedbackData::Picture::Paths:
      return "paths";
    default:
      return "none";
  }
}

bool drag_feedback(bContext *C, wmWindow *win, wmDrag *drag, const int xy[2])
{
  if (C == nullptr || win == nullptr || drag == nullptr || !frame_active() ||
      SHARIT_DEV_SWITCH("touch_drag_feedback_off_"))
  {
    return false;
  }
  wmWindowManager *wm = CTX_wm_manager(C);
  if (wm == nullptr || win != wm->windows.first()) {
    return false; /* (The main window only, as the native popups.) */
  }
  DragFeedbackData d;
  const wmDropBox *box = drag->drop_state.active_dropbox;
  if (box && box->draw_droptip) {
    if (box->draw_droptip != WM_drag_draw_item_name_fn) {
      return false; /* (Another droptip, today the Sequencer's that draws nothing: Blender's own.) */
    }
    d.parts = DragFeedbackData::Parts::NameOnly;
  }
  /* The picture, as `wm_drag_draw_icon` picks it. */
  const int64_t paths = WM_drag_get_paths(drag).size();
  if (paths > 1) {
    d.picture = DragFeedbackData::Picture::Paths;
    d.icon = "DOCUMENTS";
    d.count = int(paths);
  }
  else if (drag->imb && drag->imb->byte_buffer.data && drag->imb->x > 0 && drag->imb->y > 0) {
    d.picture = DragFeedbackData::Picture::Pixels;
    d.pixels = flipped(drag->imb->byte_buffer.data, drag->imb->x, drag->imb->y);
    d.width = drag->imb->x;
    d.height = drag->imb->y;
  }
  else if (drag->preview_icon_id) {
    PreviewImage *prv = ui::icon_to_preview(drag->preview_icon_id);
    const int size = ICON_SIZE_PREVIEW;
    if (prv && BKE_previewimg_is_finished(prv, size) && prv->rect[size] && prv->w[size] && prv->h[size]) {
      d.picture = DragFeedbackData::Picture::Pixels;
      d.pixels = flipped(reinterpret_cast<const uint8_t *>(prv->rect[size]), int(prv->w[size]), int(prv->h[size]));
      d.width = int(prv->w[size]);
      d.height = int(prv->h[size]);
    }
    else if (drag->icon) {
      d.picture = DragFeedbackData::Picture::Icon;
      d.icon = icon_name(drag->icon);
    }
  }
  else if (drag->icon) {
    d.picture = DragFeedbackData::Picture::Icon;
    d.icon = icon_name(drag->icon);
  }
  d.name = WM_drag_get_item_name(drag);
  if (!drag->drop_state.tooltip.empty()) {
    d.tip = drag->drop_state.tooltip;
  }
  else if (drag->drop_state.disabled_info && !drag->drop_state.disabled_info->empty()) {
    d.tip = *drag->drop_state.disabled_info;
    d.refused = true;
  }
  /* Blender's pixels (bottom-left origin) to its window's points. */
  const int2 size_px = WM_window_native_pixel_size(win);
  UIWindow *bw = blender_window();
  const CGSize pts = bw ? bw.bounds.size : CGSizeMake(1.0, 1.0);
  d.at = CGPointMake(size_px[0] > 0 ? CGFloat(xy[0]) * pts.width / size_px[0] : 0.0,
                     size_px[1] > 0 ? pts.height - CGFloat(xy[1]) * pts.height / size_px[1] : 0.0);
  d.pencil = win->runtime && win->runtime->eventstate &&
             win->runtime->eventstate->tablet.active != EVT_TABLET_NONE;
  g_data = d;
  g_last_call = CACurrentMediaTime();
  g_state = std::string("drag feedback shown: picture ") + picture_name(d) + ", name '" + d.name +
            "', tip '" + d.tip + "'" + (d.refused ? " (refused)" : "") +
            (d.parts == DragFeedbackData::Parts::NameOnly ? ", name only" : "");
  if (!g_turn_pending) {
    g_turn_pending = true;
    next_turn([](bContext * /*C*/) {
      g_turn_pending = false;
      UIView *container = native_container();
      if (container == nil) {
        return;
      }
      if (g_view == nil) {
        g_view = [[SHDragFeedbackView alloc] initWithFrame:CGRectZero];
      }
      if (g_view.superview != container) {
        [container addSubview:g_view];
      }
      [container bringSubviewToFront:g_view];
      const bool was_hidden = g_view.hidden || g_view.window == nil;
      [g_view show:g_data in:container];
      if (was_hidden) {
        NSString *say = [NSString stringWithFormat:@"Dragging %s. %s", g_data.name.c_str(), g_data.tip.c_str()];
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, say);
      }
      feedback_watch();
    });
  }
  return true;
}

/* -------------------------------------------------------------------- */
/** \name Development (the check)
 * \{ */

std::string dev_drag_feedback_state()
{
  return (g_view != nil && !g_view.hidden) ? g_state : std::string("no drag feedback");
}

bool dev_drag_start(bContext *C, const char *kind)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  if (wm == nullptr) {
    return false;
  }
  const std::string k = kind ? kind : "";
  if (k == "paths") {
    const char *paths[2] = {"/tmp/sht_drag_a.png", "/tmp/sht_drag_b.png"};
    wmDrag *drag = WM_drag_data_create(C, ICON_FILE_IMAGE, WM_DRAG_PATH,
                                       WM_drag_create_path_data(Span<const char *>(paths, 2)),
                                       WM_DRAG_FREE_DATA);
    WM_event_start_prepared_drag(C, drag);
    return true;
  }
  if (k == "id") {
    Object *ob = CTX_data_active_object(C);
    if (ob == nullptr) {
      return false;
    }
    wmDrag *drag = WM_drag_data_create(C, ICON_OBJECT_DATA, WM_DRAG_ID, nullptr, WM_DRAG_NOP);
    WM_drag_add_local_ID(drag, &ob->id, nullptr);
    WM_event_start_prepared_drag(C, drag);
    return true;
  }
  return false;
}

bool dev_drag_move(const float x_px, const float y_px)
{
  /* Blender's cursor moved there without a press (GHOST's own path, a cursor move only). */
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  wmWindow *win = wm ? wm->windows.first() : nullptr;
  if (win == nullptr) {
    return false;
  }
  return GHOST_iosForwardPointer(1, double(x_px), double(win->sizey - 1) - double(y_px), false, 1.0f, 0.0f, 0.0f);
}

bool dev_drag_cancel(bContext *C)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  if (wm == nullptr || BLI_listbase_is_empty(&wm->runtime->drags)) {
    return false;
  }
  WM_drag_free_list(&wm->runtime->drags);
  WM_main_add_notifier(NC_WINDOW, nullptr);
  return true;
}

/** \} */

}  // namespace blender::ed::sharit
