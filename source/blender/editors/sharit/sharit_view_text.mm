/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Touch: the main 3D view's info text as native readouts (the master's decision of 11-23, S11).
 * Blender writes it in `view3d_draw_region_info`: the view's name (User Perspective), the
 * selection ("(1) Collection | Cube", its keyframe mark), the grid unit, the engine's info, the
 * playback's frame rate, the performance figures and the statistics (Objects 1/3, Vertices...).
 * Between #view3d_info_native_begin and #view3d_info_native_end, Blender's own text calls
 * (`BLF_draw_default`) hand their text and place here instead of drawing it, so the readouts say
 * exactly what Blender would, in Blender's order, as Blender's overlay settings choose (the
 * Text Info and Statistics overlays, the Preferences' View Name and Object Info). They show at
 * Blender's own place, top left inside the view's visible rectangle, as labels over the
 * picture: no glass, as Apple's camera and maps readouts; a statistics row as its two columns.
 * They take no touches. Only the main window's main 3D view (not a quad view); any other view
 * keeps Blender's text. Switch: `touch_view_text_off_` gives Blender's text back.
 */

#import <UIKit/UIKit.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <string>
#include <vector>

#include "BKE_context.hh"
#include "BKE_screen.hh"

#include "BLI_listbase_iterator.hh"
#include "BLI_sharit_dev_switch.hh"

#include "BLF_api.hh"

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "ED_screen.hh"
#include "ED_sharit_frame.hh"

#include "WM_api.hh"

#include "sharit_internal.hh"

namespace blender::ed::sharit {

namespace {

struct Piece {
  float x = 0.0f, y = 0.0f;
  std::string text;
  /** Blender's colour for it (the default font's at the call): a keyed object's name in the
   * keyframe colour, an error in red. */
  uint32_t rgba = 0xffffffffu;
};

/** Read while Blender writes the text (main thread, inside its draw). */
std::vector<Piece> g_pieces;
const ARegion *g_capturing = nullptr;
/** What the readouts show: the lines ("label\tvalue" for a statistics row), each line's colour
 * (its first piece's), and where. */
std::vector<std::string> g_lines;
std::vector<uint32_t> g_colors;
CGPoint g_origin = CGPointZero;
const ARegion *g_region = nullptr;
bool g_shown = false;

void capture(const float x,
             const float y,
             const char *str,
             const size_t str_len,
             const unsigned char rgba[4])
{
  Piece p;
  p.x = x;
  p.y = y;
  p.text.assign(str, strnlen(str, str_len));
  p.rgba = (uint32_t(rgba[0]) << 24) | (uint32_t(rgba[1]) << 16) | (uint32_t(rgba[2]) << 8) |
           uint32_t(rgba[3]);
  g_pieces.push_back(std::move(p));
}

}  // namespace

}  // namespace blender::ed::sharit

/** The readouts: one label per line, a statistics row as its label and its value in two
 * columns, as Blender lines them up. */
@interface SHViewTextReadout : UIView
- (void)sk_setLines:(const std::vector<std::string> &)lines colors:(const std::vector<uint32_t> &)colors;
@end

@implementation SHViewTextReadout {
  UIStackView *_stack;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitStaticText;
    self.accessibilityIdentifier = @"3D view text";
    _stack = [[UIStackView alloc] init];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.alignment = UIStackViewAlignmentLeading;
    _stack.spacing = 1.0;
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_stack];
    [NSLayoutConstraint activateConstraints:@[
      [_stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
      [_stack.topAnchor constraintEqualToAnchor:self.topAnchor],
      [_stack.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor],
      [_stack.bottomAnchor constraintLessThanOrEqualToAnchor:self.bottomAnchor],
    ]];
  }
  return self;
}

static UIColor *readout_color(const uint32_t rgba)
{
  return [UIColor colorWithRed:((rgba >> 24) & 0xff) / 255.0
                         green:((rgba >> 16) & 0xff) / 255.0
                          blue:((rgba >> 8) & 0xff) / 255.0
                         alpha:std::max(0.6, (rgba & 0xff) / 255.0)];
}

static UILabel *readout_label(NSString *text, const uint32_t rgba)
{
  UILabel *label = [[UILabel alloc] init];
  label.text = text;
  label.font = [UIFont monospacedDigitSystemFontOfSize:[UIFont preferredFontForTextStyle:
                                                                   UIFontTextStyleFootnote]
                                                           .pointSize
                                                weight:UIFontWeightMedium];
  label.adjustsFontForContentSizeCategory = YES;
  /* Over the picture: light text with a soft shadow, readable on any background (Blender's
   * outline, as a readout over a camera view). */
  /* (Blender's own colour for the line: its theme's text colour, a keyed object's name in the
   * keyframe colour.) */
  label.textColor = readout_color(rgba);
  label.layer.shadowColor = UIColor.blackColor.CGColor;
  label.layer.shadowOpacity = 0.75;
  label.layer.shadowRadius = 2.0;
  label.layer.shadowOffset = CGSizeZero;
  return label;
}

- (void)sk_setLines:(const std::vector<std::string> &)lines colors:(const std::vector<uint32_t> &)colors
{
  for (UIView *v in _stack.arrangedSubviews) {
    [_stack removeArrangedSubview:v];
    [v removeFromSuperview];
  }
  NSMutableArray<NSString *> *spoken = [NSMutableArray array];
  for (size_t i = 0; i < lines.size(); i++) {
    const std::string &line = lines[i];
    const uint32_t rgba = i < colors.size() ? colors[i] : 0xffffffffu;
    const size_t tab = line.find('\t');
    if (tab == std::string::npos) {
      NSString *text = [NSString stringWithUTF8String:line.c_str()] ?: @"";
      [_stack addArrangedSubview:readout_label(text, rgba)];
      [spoken addObject:text];
      continue;
    }
    NSString *key = [NSString stringWithUTF8String:line.substr(0, tab).c_str()] ?: @"";
    NSString *value = [NSString stringWithUTF8String:line.substr(tab + 1).c_str()] ?: @"";
    UILabel *k = readout_label(key, rgba);
    UILabel *v = readout_label(value, rgba);
    [k.widthAnchor constraintEqualToConstant:96.0].active = YES;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ k, v ]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 8.0;
    [_stack addArrangedSubview:row];
    [spoken addObject:[NSString stringWithFormat:@"%@ %@", key, value]];
  }
  self.accessibilityLabel = [spoken componentsJoinedByString:@", "];
}

@end

namespace blender::ed::sharit {

static SHViewTextReadout *g_view = nil;

/** The readouts as they should be now, given to UIKit (one change, on the main queue). */
static void publish()
{
  const std::vector<std::string> lines = g_lines;
  const std::vector<uint32_t> colors = g_colors;
  const CGPoint origin = g_origin;
  const bool show = !lines.empty();
  dispatch_async(dispatch_get_main_queue(), ^{
    UIView *container = native_container();
    if (!show || container == nil) {
      [g_view removeFromSuperview];
      g_view = nil;
      return;
    }
    if (g_view == nil || g_view.superview != container) {
      [g_view removeFromSuperview];
      g_view = [[SHViewTextReadout alloc] initWithFrame:CGRectZero];
      [container addSubview:g_view];
    }
    [g_view sk_setLines:lines colors:colors];
    /* (The origin is in the window's points; the container may be inset in it.) */
    const CGPoint at = container.window ? [container convertPoint:origin fromView:nil] : origin;
    const CGSize size = [g_view systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
    g_view.frame = CGRectMake(at.x, at.y, std::max(size.width, CGFloat(1.0)),
                              std::max(size.height, CGFloat(1.0)));
    [container bringSubviewToFront:g_view];
  });
}

static void clear()
{
  if (!g_shown && g_lines.empty() && g_region == nullptr) {
    return;
  }
  g_lines.clear();
  g_colors.clear();
  g_region = nullptr;
  g_shown = false;
  publish();
}

/** The main window (the first). */
static wmWindow *main_window(wmWindowManager *wm)
{
  if (wm == nullptr) {
    return nullptr;
  }
  for (wmWindow &w : wm->windows) {
    return &w;
  }
  return nullptr;
}

/** The main window's main 3D view's own region (not a quad view's), in Touch. */
static bool is_main_view_region(const ARegion *region)
{
  if (region == nullptr || !frame_active() || SHARIT_DEV_SWITCH("touch_view_text_off_") ||
      region->regiontype != RGN_TYPE_WINDOW || region->alignment == RGN_ALIGN_QSPLIT)
  {
    return false;
  }
  bContext *C = main_context();
  wmWindowManager *wm = C ? CTX_wm_manager(C) : nullptr;
  wmWindow *win = main_window(wm);
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  ScrArea *main = screen ? frame_main_area(screen) : nullptr;
  if (main == nullptr || main->spacetype != SPACE_VIEW3D) {
    return false;
  }
  return BKE_area_find_region_type(main, RGN_TYPE_WINDOW) == region;
}

bool view3d_info_native_takes(const ARegion *region)
{
  return is_main_view_region(region);
}

bool view3d_info_native_begin(const ARegion *region)
{
  if (!is_main_view_region(region)) {
    if (region == g_region) {
      clear(); /* (Touch turned off, the switch on, or a quad view: Blender's text again.) */
    }
    return false;
  }
  g_pieces.clear();
  g_capturing = region;
  BLF_draw_default_capture_set(capture);
  return true;
}

void view3d_info_native_end(const ARegion *region)
{
  BLF_draw_default_capture_set(nullptr);
  if (g_capturing != region) {
    return;
  }
  g_capturing = nullptr;
  /* Lines from the top (Blender writes downward from the view's top); a statistics row's
   * label and value share a line, left to right. */
  std::vector<Piece> pieces = std::move(g_pieces);
  std::stable_sort(pieces.begin(), pieces.end(), [](const Piece &a, const Piece &b) {
    if (std::fabs(a.y - b.y) > 0.5f) {
      return a.y > b.y;
    }
    return a.x < b.x;
  });
  std::vector<std::string> lines;
  std::vector<uint32_t> colors;
  float last_y = NAN;
  for (const Piece &p : pieces) {
    if (p.text.empty()) {
      continue;
    }
    if (!lines.empty() && std::fabs(p.y - last_y) <= 0.5f) {
      lines.back() += "\t" + p.text;
    }
    else {
      lines.push_back(p.text);
      colors.push_back(p.rgba);
    }
    last_y = p.y;
  }
  /* Blender's place: half a widget unit inside the visible rectangle's top left. */
  bContext *C = main_context();
  wmWindowManager *wm = C ? CTX_wm_manager(C) : nullptr;
  wmWindow *win = main_window(wm);
  CGPoint origin = CGPointZero;
  if (win) {
    const rcti *vis = ED_region_visible_rect(const_cast<ARegion *>(region));
    const int win_w = WM_window_native_pixel_x(win);
    const int win_h = WM_window_native_pixel_y(win);
    UIView *container = native_container();
    const CGFloat width_pt = container.window ? container.window.bounds.size.width : 0.0;
    const CGFloat s = width_pt > 0.0 ? CGFloat(win_w) / width_pt : 2.0;
    const float px = region->winrct.xmin + vis->xmin + 0.5f * U.widget_unit;
    const float py = region->winrct.ymin + vis->ymax - 0.1f * U.widget_unit;
    origin = CGPointMake(px / s, (win_h - py) / s);
  }
  const bool moved = std::fabs(origin.x - g_origin.x) > 0.5 || std::fabs(origin.y - g_origin.y) > 0.5;
  if (lines == g_lines && colors == g_colors && moved == false && g_region == region) {
    return;
  }
  g_lines = std::move(lines);
  g_colors = std::move(colors);
  g_origin = origin;
  g_region = region;
  g_shown = !g_lines.empty();
  publish();
}

void view_text_tick()
{
  /* The main area is no longer that 3D view (another editor, a file load), or Touch is off:
   * no readouts left over another editor. */
  if (g_region != nullptr && !is_main_view_region(g_region)) {
    clear();
  }
}

bool view_text_native()
{
  return g_region != nullptr;
}

std::string view_text_dev_state()
{
  std::string text = g_region ? "native" : "none";
  text += ", " + std::to_string(g_lines.size()) + " lines [";
  for (size_t i = 0; i < g_lines.size(); i++) {
    std::string line = g_lines[i];
    for (char &c : line) {
      if (c == '\t') {
        c = '=';
      }
    }
    text += (i ? "; " : "") + line;
  }
  text += "], colours [";
  for (size_t i = 0; i < g_colors.size(); i++) {
    char hex[16];
    snprintf(hex, sizeof(hex), "%s%06x", i ? "; #" : "#", unsigned(g_colors[i] >> 8));
    text += hex;
  }
  text += "]";
  if (g_view) {
    char buf[96];
    snprintf(buf, sizeof(buf), ", at %.0f,%.0f %.0fx%.0f%s", g_view.frame.origin.x,
             g_view.frame.origin.y, g_view.frame.size.width, g_view.frame.size.height,
             g_view.window ? ", shown" : ", NOT IN A WINDOW");
    text += buf;
  }
  return text;
}

}  // namespace blender::ed::sharit
