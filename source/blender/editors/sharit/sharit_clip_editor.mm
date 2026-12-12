/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * The native Movie Clip editor for Touch (style 1), stage C1: the main region's Clip view on the
 * shared canvas host (`sharit_editor_canvas`): the footage as Blender shows it, native navigation,
 * and Blender's own tools through the canvas's hand-over. Blender keeps all logic: the clip and
 * its buffers, proxies, stabilization, color management, the tracking and mask data, every
 * operator, tool and keymap.
 *
 * C1 draws: the editor's background, the frame (Blender's own image drawing with its color
 * management, `ED_draw_imbuf_ctx`: the picture itself, with the alpha checker under it), the
 * stabilized frame, muted footage, the empty editor's grid. It keeps the view state Blender's
 * draw keeps for the operators (`stabmat`, `unistabmat`, `loc`, `scale`, `angle`; the lock-to-
 * selection offset), since the early return in `clip_main_region_draw` skips `clip_draw_main`.
 *
 * The later stages, all in: Mask mode's splines and overlay (C2), markers, tracks, paths, bundles
 * and plane tracks (C3), the distortion grid, the stabilization border, the 2D cursor, annotations
 * (C4), the frame strip and the status line in place of Blender's cache line and notes, the Graph
 * and Dopesheet views of the preview region with the native time ruler (C5).
 *
 * On by default in Touch since 2026-11-24 (every view measured against Blender's own drawing,
 * playback checked at the scene's rate).
 *
 * Compiled with ARC.
 */

#import <UIKit/UIKit.h>

#include <limits>
#include <memory>
#include <string>
#include <vector>

#import "SKButton.h"
#import "SKLabel.h"
#import "SKTheme.h"

#include "BLI_listbase.hh"
#include "BLI_math_geom_c.hh"
#include "BLI_math_base_c.hh"
#include "BLI_math_matrix.hh"
#include "BLI_math_matrix_c.hh"
#include "BLI_math_vector.hh"
#include "BLI_math_vector_c.hh"
#include "BLI_rect.hh"

#include "BKE_context.hh"
#include "BKE_mask.hh"
#include "BKE_movieclip.hh"
#include "BKE_scene.hh"
#include "BKE_screen.hh"
#include "BKE_tracking.hh"

#include "DEG_depsgraph_query.hh"

#include "DNA_mask_types.h"
#include "DNA_movieclip_types.h"
#include "DNA_scene_types.h"
#include "DNA_tracking_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"

#include "BIF_glutil.hh"

#include "ED_anim_api.hh"
#include "ED_clip.hh"
#include "ED_mask.hh"
#include "ED_screen.hh"
#include "ED_sharit_clip.hh"
#include "ED_sharit_frame.hh"
#include "ED_space_api.hh"
#include "ED_time_scrub_ui.hh"
#include "ED_undo.hh"
#include "ED_uvedit.hh"

#include "GPU_context.hh"
#include "GPU_framebuffer.hh"
#include "GPU_immediate.hh"
#include "GPU_immediate_util.hh"
#include "GPU_matrix.hh"
#include "GPU_state.hh"

#include "IMB_imbuf.hh"
#include "IMB_imbuf_types.hh"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"
#include "UI_interface_c.hh"
#include "UI_resources.hh"
#include "UI_view2d.hh"

#include "../space_clip/clip_intern.hh"
#include "../space_clip/tracking_ops_intern.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "sharit_editor_canvas.hh"

/* A development switch file in Documents (`mtl_backend.mm`). */

/* -------------------------------------------------------------------- */
/** \name The Dopesheet's channel list: its native views (C6)
 *
 * Blender's channels region beside the Dopesheet's rows, one row a track: its name (highlighted
 * when the track is selected in the Dopesheet) and a lock toggle at the right. Here a column of
 * the editor's own over that region (content, so no glass under it: the kit's card color and a
 * hairline at its right edge), with the kit's label and bare-icon toggle in each row. The rows
 * keep Blender's own pitch and places (the names must stay beside their keyframe rows; decided
 * 2026-11-24); a touch is taken by the canvas's own tap, the lock's over 44 points at the row's right
 * end, so the views here only show.
 * \{ */

/** The width of the lock's touch area at a row's right end, for a column `column_width` points
 * wide: 44 points, less in a narrow column so the name keeps most of the row. One number for
 * where the toggle is laid out and for where a tap turns the lock. */
static inline CGFloat sh_clip_channel_lock_width(const CGFloat column_width)
{
  return MIN(44.0, column_width * 0.4);
}

namespace blender::ed::sharit {

struct ClipChannelRow {
  std::string name;
  bool selected = false;
  bool locked = false;
  bool dim = false;
  float top_pt = 0.0f; /* In the column, from its top. */
  float height_pt = 0.0f;
};

}  // namespace blender::ed::sharit

@interface SHClipChannelRowView : UIView
@property(nonatomic, strong) UIView *fill;
@property(nonatomic, strong) SKLabel *name;
@property(nonatomic, strong) SKToggleButton *lock;
@end

@implementation SHClipChannelRowView

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    self.userInteractionEnabled = NO;
    _fill = [[UIView alloc] initWithFrame:CGRectZero];
    _fill.backgroundColor = SKTheme.accentFill;
    _fill.layer.cornerRadius = 6.0;
    _fill.layer.cornerCurve = kCACornerCurveContinuous;
    _fill.hidden = YES;
    [self addSubview:_fill];
    _name = [SKLabel labelWithText:@"" icon:nil];
    _name.style = SKLabelStyleBody;
    [self addSubview:_name];
    _lock = [SKToggleButton buttonWithTitle:nil icon:@"UNLOCKED" style:SKButtonStyleBareIcon];
    _lock.onIcon = @"LOCKED";
    _lock.tintsWhenOn = NO;
    _lock.dragToggleEnabled = NO;
    [self addSubview:_lock];
    self.isAccessibilityElement = YES;
  }
  return self;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGSize size = self.bounds.size;
  const CGFloat lock_width = sh_clip_channel_lock_width(size.width);
  _fill.frame = CGRectInset(self.bounds, 4.0, 1.0);
  _name.frame = CGRectMake(12.0, 0.0, MAX(size.width - lock_width - 14.0, 0.0), size.height);
  _lock.frame = CGRectMake(size.width - lock_width, 0.0, lock_width, size.height);
}

@end

/** The column. The host owns it once it is added (#canvas::overlay_view_add). */
@interface SHClipChannelsView : UIView
- (void)setRows:(const std::vector<blender::ed::sharit::ClipChannelRow> &)rows;
/** Development (the canvas's text, for the checks): "channels 2: SHT_a sel lock @12.0+24.0;
 * SHT_b - - @39.0+24.0" (each row's top and height in points). */
- (NSString *)devState;
@end

@implementation SHClipChannelsView {
  NSMutableArray<SHClipChannelRowView *> *_rowViews;
  UIView *_hairline;
  std::vector<blender::ed::sharit::ClipChannelRow> _rows;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    self.backgroundColor = SKTheme.contentCard;
    self.clipsToBounds = YES;
    self.userInteractionEnabled = NO; /* (The canvas's own tap and pan take the touches.) */
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.accessibilityIdentifier = @"clip channels";
    self.accessibilityLabel = @"clip channels";
    _rowViews = [NSMutableArray array];
    _hairline = [[UIView alloc] initWithFrame:CGRectZero];
    _hairline.backgroundColor = SKTheme.separator;
    [self addSubview:_hairline];
  }
  return self;
}

- (void)didMoveToSuperview
{
  [super didMoveToSuperview];
  if (self.superview != nil) {
    self.frame = self.superview.bounds;
  }
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGFloat line = 1.0 / MAX(self.traitCollection.displayScale, 1.0);
  _hairline.frame = CGRectMake(self.bounds.size.width - line, 0.0, line, self.bounds.size.height);
  [self placeRows];
}

- (void)placeRows
{
  const CGFloat width = self.bounds.size.width;
  for (NSUInteger i = 0; i < _rowViews.count; i++) {
    const blender::ed::sharit::ClipChannelRow &row = _rows[i];
    _rowViews[i].frame = CGRectMake(0.0, row.top_pt, width, row.height_pt);
  }
}

- (void)setRows:(const std::vector<blender::ed::sharit::ClipChannelRow> &)rows
{
  _rows = rows;
  while (_rowViews.count < rows.size()) {
    SHClipChannelRowView *view = [[SHClipChannelRowView alloc] initWithFrame:CGRectZero];
    [self insertSubview:view belowSubview:_hairline];
    [_rowViews addObject:view];
  }
  while (_rowViews.count > rows.size()) {
    [_rowViews.lastObject removeFromSuperview];
    [_rowViews removeLastObject];
  }
  for (NSUInteger i = 0; i < _rowViews.count; i++) {
    const blender::ed::sharit::ClipChannelRow &row = rows[i];
    SHClipChannelRowView *view = _rowViews[i];
    NSString *name = [NSString stringWithUTF8String:row.name.c_str()] ?: @"";
    if (![view.name.text isEqualToString:name]) {
      view.name.text = name;
    }
    view.name.style = row.dim ? SKLabelStyleSecondary : SKLabelStyleBody;
    view.name.textColor = row.selected ? UIColor.whiteColor : nil;
    view.fill.hidden = !row.selected;
    if (view.lock.value != row.locked) {
      view.lock.value = row.locked;
    }
    view.accessibilityLabel = name;
    view.accessibilityValue = row.locked ? @"Locked" : @"Unlocked";
    view.accessibilityTraits = row.selected ? UIAccessibilityTraitSelected : UIAccessibilityTraitNone;
  }
  [self placeRows];
}

- (NSString *)devState
{
  NSMutableString *state = [NSMutableString stringWithFormat:@"channels %d:", int(_rows.size())];
  for (const blender::ed::sharit::ClipChannelRow &row : _rows) {
    [state appendFormat:@" %s %s %s @%.1f+%.1f;",
                        row.name.c_str(),
                        row.selected ? "sel" : "-",
                        row.locked ? "lock" : "-",
                        row.top_pt,
                        row.height_pt];
  }
  return state;
}

@end

/** \} */

namespace blender::ed::sharit {

using namespace canvas;

static SpaceClip *space_clip_of(ScrArea *area)
{
  if (area == nullptr || area->spacetype != SPACE_CLIP) {
    return nullptr;
  }
  return reinterpret_cast<SpaceClip *>(area->spacedata.first());
}

/** The frame's size with the aspect applied, as `movieclip_main_area_set_view2d` uses it. */
static float2 clip_size_aspect(const SpaceClip *sc)
{
  int width, height;
  float aspx, aspy;
  ED_space_clip_get_size(sc, &width, &height);
  ED_space_clip_get_aspect(sc, &aspx, &aspy);
  return float2(width * aspx, height * aspy);
}

/** Region px -> the frame's normalized space (`movieclip_main_area_set_view2d`'s placement). */
static float3x3 region_to_clip(const SpaceClip *sc, const ARegion &region)
{
  const float2 size = clip_size_aspect(sc);
  const float winx = BLI_rcti_size_x(&region.winrct) + 1;
  const float winy = BLI_rcti_size_y(&region.winrct) + 1;
  const float zoom = sc->zoom > 0.0f ? sc->zoom : 1.0f;
  const float x1 = (winx - zoom * size.x) / 2.0f - zoom * sc->xof;
  const float y1 = (winy - zoom * size.y) / 2.0f - zoom * sc->yof;
  float3x3 m = float3x3::identity();
  if (size.x <= 0.0f || size.y <= 0.0f) {
    return m;
  }
  m[0][0] = 1.0f / (zoom * size.x);
  m[1][1] = 1.0f / (zoom * size.y);
  m[2][0] = -x1 / (zoom * size.x);
  m[2][1] = -y1 / (zoom * size.y);
  return m;
}

/** `movieclip_main_area_set_view2d`'s result, for operators that read `region->v2d` between
 * draws. */
static void view2d_update(const SpaceClip *sc, ARegion &region)
{
  const float3x3 r2c = region_to_clip(sc, region);
  const float2 a = math::transform_point(r2c, float2(0.0f, 0.0f));
  const float2 b = math::transform_point(
      r2c, float2(BLI_rcti_size_x(&region.winrct) + 1, BLI_rcti_size_y(&region.winrct) + 1));
  region.v2d.cur.xmin = a.x;
  region.v2d.cur.ymin = a.y;
  region.v2d.cur.xmax = b.x;
  region.v2d.cur.ymax = b.y;
}

class ClipAdapter : public SpaceAdapter {
 public:
  /* The area this adapter was made for (the host is removed with it). */
  ScrArea *area = nullptr;

  float3x3 region_to_view(const ARegion &region) const override
  {
    const SpaceClip *sc = space_clip_of(area);
    return sc ? region_to_clip(sc, region) : float3x3::identity();
  }

  void pan(bContext &C, ARegion &region, const float2 delta_px) override
  {
    SpaceClip *sc = CTX_wm_space_clip(&C);
    if (sc == nullptr || sc->zoom <= 0.0f) {
      return;
    }
    /* As `clip.view_pan` (`view_pan_exec`): dragging right moves the frame right; with the view
     * locked to the selection the lock's own offset moves. */
    const float2 offset = -delta_px / sc->zoom;
    if (clip_view_has_locked_selection(&C)) {
      sc->xlockof += offset.x;
      sc->ylockof += offset.y;
    }
    else {
      sc->xof += offset.x;
      sc->yof += offset.y;
    }
    view2d_update(sc, region);
    ED_region_tag_redraw(&region);
  }

  void zoom(bContext &C, ARegion &region, const float factor, const float2 about_px) override
  {
    SpaceClip *sc = CTX_wm_space_clip(&C);
    if (sc == nullptr || factor <= 0.0f || sc->zoom <= 0.0f) {
      return;
    }
    /* `sclip_zoom_set` with the place under the fingers kept (its limits, its offsets). */
    const float2 location = math::transform_point(region_to_clip(sc, region), about_px);
    const float oldzoom = sc->zoom;
    sc->zoom = oldzoom * factor;
    int width, height;
    ED_space_clip_get_size(sc, &width, &height);
    if (sc->zoom < 0.1f || sc->zoom > 4.0f) {
      if ((width * sc->zoom < 4) && (height * sc->zoom < 4) && sc->zoom < oldzoom) {
        sc->zoom = oldzoom;
      }
      else if (BLI_rcti_size_x(&region.winrct) <= sc->zoom) {
        sc->zoom = oldzoom;
      }
      else if (BLI_rcti_size_y(&region.winrct) <= sc->zoom) {
        sc->zoom = oldzoom;
      }
    }
    const float2 size = clip_size_aspect(sc);
    const float dx = ((location.x - 0.5f) * size.x - sc->xof) * (sc->zoom - oldzoom) / sc->zoom;
    const float dy = ((location.y - 0.5f) * size.y - sc->yof) * (sc->zoom - oldzoom) / sc->zoom;
    if (clip_view_has_locked_selection(&C)) {
      sc->xlockof += dx;
      sc->ylockof += dy;
    }
    else {
      sc->xof += dx;
      sc->yof += dy;
    }
    view2d_update(sc, region);
    ED_region_tag_redraw(&region);
  }
};

/**
 * A finger's reach among the tracks (`GestureHandler::finger_reach`). Blender's pick
 * (`ed_tracking_pick_closest`, which Select and the slide operators ask) takes what lies within 12
 * pixels times the interface scale of the cursor. When it finds nothing at the touch: the nearest
 * of what it looks at within the finger's reach, in its own order (the handles first: a track's
 * point, the corners of its pattern, the two handles of a selected track's search area and its
 * tilt handle, a plane track's corners; then the areas' edges), if Blender's pick takes something
 * there.
 */
static bool clip_track_finger_reach(bContext &C,
                                    SpaceClip *sc,
                                    ARegion *region,
                                    const float2 touch_px,
                                    const float reach_px,
                                    float2 &r_region_px)
{
  MovieClip *clip = ED_space_clip_get_clip(sc);
  int width, height;
  ED_space_clip_get_size(sc, &width, &height);
  if (clip == nullptr || width == 0 || height == 0) {
    return false;
  }
  const TrackPickOptions options = ed_tracking_pick_options_defaults();
  auto blender_picks = [&](const float2 px) {
    const int mval[2] = {int(roundf(px.x)), int(roundf(px.y))};
    float co[2];
    ED_clip_mouse_pos(sc, region, mval, co);
    const TrackingPick pick = ed_tracking_pick_closest(&options, &C, co);
    return !ed_tracking_pick_empty(&pick);
  };
  if (blender_picks(touch_px)) {
    return false; /* An exact hit is Blender's. */
  }

  /* A place of the clip (0..1 over the frame) in region pixels. */
  auto region_px = [&](const float x, const float y) {
    const float co[2] = {x, y};
    float px[2];
    ED_clip_point_stable_pos__reverse(sc, region, co, px);
    return float2(px[0], px[1]);
  };
  const float reach_sq = reach_px * reach_px;
  float handle_sq = reach_sq, edge_sq = reach_sq;
  float2 handle_px = touch_px, edge_px = touch_px;
  bool handle_found = false, edge_found = false;
  auto handle = [&](const float x, const float y) {
    const float2 px = region_px(x, y);
    const float dist_sq = math::distance_squared(px, touch_px);
    if (dist_sq <= handle_sq) {
      handle_sq = dist_sq;
      handle_px = px;
      handle_found = true;
    }
  };
  /* The four edges of an area: `corners` about `origin`. */
  auto edges = [&](const float origin[2], const float corners[4][2]) {
    float2 prev = region_px(origin[0] + corners[3][0], origin[1] + corners[3][1]);
    for (int i = 0; i < 4; i++) {
      const float2 corner = region_px(origin[0] + corners[i][0], origin[1] + corners[i][1]);
      float closest[2];
      closest_to_line_segment_v2(closest, touch_px, prev, corner);
      const float2 px(closest[0], closest[1]);
      const float dist_sq = math::distance_squared(px, touch_px);
      if (dist_sq <= edge_sq) {
        edge_sq = dist_sq;
        edge_px = px;
        edge_found = true;
      }
      prev = corner;
    }
  };

  MovieTrackingObject *object = BKE_tracking_object_get_active(&clip->tracking);
  const int framenr = ED_space_clip_get_clip_frame_number(sc);
  for (MovieTrackingTrack &track : object->tracks) {
    if (track.flag & TRACK_HIDDEN) {
      continue;
    }
    const bool selected = TRACK_VIEW_SELECTED(sc, &track);
    MovieTrackingMarker *marker = BKE_tracking_marker_get(&track, framenr);
    /* (A disabled marker is in sight as Blender's pick has it: all of them, or the active
     * track's alone when they are hidden.) */
    if ((marker->flag & MARKER_DISABLED) && (sc->flag & SC_HIDE_DISABLED) &&
        &track != object->active_track)
    {
      continue;
    }
    handle(marker->pos[0] + track.offset[0], marker->pos[1] + track.offset[1]);
    if (selected && (sc->flag & SC_SHOW_MARKER_SEARCH)) {
      handle(marker->pos[0] + marker->search_max[0], marker->pos[1] + marker->search_min[1]);
      handle(marker->pos[0] + marker->search_min[0], marker->pos[1] + marker->search_max[1]);
      const float corners[4][2] = {
          {marker->search_min[0], marker->search_min[1]},
          {marker->search_max[0], marker->search_min[1]},
          {marker->search_max[0], marker->search_max[1]},
          {marker->search_min[0], marker->search_max[1]},
      };
      edges(marker->pos, corners);
    }
    if (sc->flag & SC_SHOW_MARKER_PATTERN) {
      for (int i = 0; i < 4; i++) {
        handle(marker->pos[0] + marker->pattern_corners[i][0],
               marker->pos[1] + marker->pattern_corners[i][1]);
      }
      if (selected) {
        /* The tilt handle (`slide_marker_tilt_slider`). */
        handle(marker->pos[0] + marker->pattern_corners[1][0] + marker->pattern_corners[2][0],
               marker->pos[1] + marker->pattern_corners[1][1] + marker->pattern_corners[2][1]);
      }
      edges(marker->pos, marker->pattern_corners);
    }
  }
  for (MovieTrackingPlaneTrack &plane_track : object->plane_tracks) {
    if (plane_track.flag & PLANE_TRACK_HIDDEN) {
      continue;
    }
    MovieTrackingPlaneMarker *plane_marker = BKE_tracking_plane_marker_get(&plane_track, framenr);
    for (int i = 0; i < 4; i++) {
      handle(plane_marker->corners[i][0], plane_marker->corners[i][1]);
    }
    const float origin[2] = {0.0f, 0.0f};
    edges(origin, plane_marker->corners);
  }

  /* Whole pixels, as the event will carry them; Blender's pick has the last word. */
  if (handle_found) {
    const float2 px(roundf(handle_px.x), roundf(handle_px.y));
    if (blender_picks(px)) {
      r_region_px = px;
      return true;
    }
  }
  if (edge_found) {
    const float2 px(roundf(edge_px.x), roundf(edge_px.y));
    if (blender_picks(px)) {
      r_region_px = px;
      return true;
    }
  }
  return false;
}

/** Blender's own tools take one-finger and Pencil gestures whole (select, slide a marker, add a
 * marker, the transforms, the mask tools); two fingers navigate natively. */
class ClipGestures : public GestureHandler {
 public:
  ScrArea *area = nullptr;

  const char *view_all_operator() const override
  {
    return "CLIP_OT_view_all";
  }

  const char *menu_name(const Touch & /*t*/) const override
  {
    return "CLIP_MT_tracking_context_menu";
  }

  bool forward_to_blender(const Touch & /*start*/) const override
  {
    return space_clip_of(area) != nullptr;
  }

  /**
   * What is under a touch, for the input table (F4 step 3; decision 32: on empty content a finger
   * moves the view, on an item it touches its drag is Blender's left drag, the Pencil's drag is
   * always Blender's). "An item" is asked of Blender's own pick at Blender's own distance:
   * - Tracking mode (`km_clip_editor`: `clip.select` on the press, then `clip.slide_marker`,
   *   `clip.slide_plane_marker` or `transform.translate` on the drag): the track or plane track
   *   `clip.select` would pick (`ed_tracking_pick_closest` with its default options).
   * - Mask mode (`km_mask_editing`: `mask.slide_point`, `mask.slide_spline_curvature` on the
   *   press): what those operators would take (`canvas::mask_item_at`).
   * What a finger's reach finds beside them (#finger_reach) the host counts as an item too.
   */
  Under under(bContext &C, const Touch &t) override
  {
    SpaceClip *sc = space_clip_of(area);
    ARegion *region = CTX_wm_region(&C);
    if (sc == nullptr || region == nullptr || sc->view != SC_VIEW_CLIP) {
      return Under::Unconverted;
    }
    if (sc->mode == SC_MODE_MASKEDIT) {
      return canvas::mask_item_at(C, t.region_px) ? Under::Item : Under::Empty;
    }
    if (sc->mode == SC_MODE_TRACKING) {
      int width, height;
      ED_space_clip_get_size(sc, &width, &height);
      if (ED_space_clip_get_clip(sc) == nullptr || width == 0 || height == 0) {
        return Under::Empty;
      }
      const int mval[2] = {int(roundf(t.region_px.x)), int(roundf(t.region_px.y))};
      float co[2];
      ED_clip_mouse_pos(sc, region, mval, co);
      const TrackPickOptions options = ed_tracking_pick_options_defaults();
      const TrackingPick pick = ed_tracking_pick_closest(&options, &C, co);
      return ed_tracking_pick_empty(&pick) ? Under::Empty : Under::Item;
    }
    return Under::Unconverted;
  }

  /** A finger reaches the markers, their handles and areas, plane tracks' corners (Tracking mode)
   * and a mask's points, handles and feather points (Mask mode): Blender's sizes for them are a
   * mouse's. */
  bool finger_reach(bContext &C,
                    const Touch &t,
                    const float reach_px,
                    float2 &r_region_px) override
  {
    SpaceClip *sc = space_clip_of(area);
    ARegion *region = CTX_wm_region(&C);
    if (sc == nullptr || region == nullptr || sc->view != SC_VIEW_CLIP) {
      return false;
    }
    if (sc->mode == SC_MODE_MASKEDIT) {
      return canvas::mask_finger_reach(
          C, CTX_data_edit_mask(&C), t.region_px, reach_px, r_region_px);
    }
    if (sc->mode == SC_MODE_TRACKING) {
      return clip_track_finger_reach(C, sc, region, t.region_px, reach_px, r_region_px);
    }
    return false;
  }
};

/**
 * Mask mode (C2), as `clip_main_region_draw` draws it after the frame:
 * - the mask's overlay ("Alpha Channel", "Combined") and the mask tools' own draw callbacks by
 *   Blender's `ED_mask_draw_region`, with the splines left out of it (the Clip editor's region is
 *   a plain target in Blender too, so its drawing comes out the same in the canvas);
 * - the splines by the canvas's own `canvas::mask_draw` (the port the Image Editor's Mask mode
 *   uses: Blender's colors and handle sizes, the lines the preferences' pixel size wide), in the
 *   same space: the mask's 0..1 over the frame's larger side, through the stabilization.
 */
static void draw_clip_mask(const bContext &C, SpaceClip *sc, ARegion *region)
{
  if (sc->mode != SC_MODE_MASKEDIT) {
    return;
  }
  Mask *mask = CTX_data_edit_mask(&C);
  ScrArea *area = CTX_wm_area(&C);
  if (mask == nullptr || area == nullptr || ED_space_clip_get_clip(sc) == nullptr) {
    return;
  }
  Depsgraph *depsgraph = CTX_data_expect_evaluated_depsgraph(&C);
  int mask_width, mask_height;
  ED_mask_get_size(area, &mask_width, &mask_height);
  float aspx, aspy;
  ED_space_clip_get_aspect(sc, &aspx, &aspy);
  const bool show_overlays = (sc->overlay.flag & SC_SHOW_OVERLAYS) != 0;
  ED_mask_draw_region(depsgraph,
                      mask,
                      region,
                      show_overlays,
                      MaskDrawFlag(sc->mask_info.draw_flag & ~MASK_DRAWFLAG_SPLINE),
                      MaskDrawType(sc->mask_info.draw_type),
                      MaskOverlayMode(sc->mask_info.overlay_mode),
                      sc->mask_info.blend_factor,
                      mask_width,
                      mask_height,
                      aspx,
                      aspy,
                      true,
                      true,
                      sc->stabmat,
                      &C);
  GPU_blend(GPU_BLEND_NONE);
  if (!show_overlays || (sc->mask_info.draw_flag & MASK_DRAWFLAG_SPLINE) == 0 ||
      mask_width <= 0 || mask_height <= 0)
  {
    return;
  }
  /* The splines' space, as `ED_mask_draw_region` sets it up for `draw_mask_layers`. */
  const View2D *v2d = &region->v2d;
  const float width = float(mask_width), height = float(mask_height) * (aspy / aspx);
  int x, y;
  ui::view2d_view_to_region(v2d, 0.0f, 0.0f, &x, &y);
  const float zoomx = float(BLI_rcti_size_x(&region->winrct) + 1) / BLI_rctf_size_x(&v2d->cur) /
                      width;
  const float zoomy = float(BLI_rcti_size_y(&region->winrct) + 1) / BLI_rctf_size_y(&v2d->cur) /
                      height;
  const float origin_x = float(x) + v2d->tot.xmin * zoomx;
  const float origin_y = float(y) + v2d->tot.ymin * zoomy;
  const float maxdim = math::max(width, height);
  const float xofs = (width < height) ? ((height - width) / -2.0f) * zoomx : 0.0f;
  const float yofs = (width > height) ? ((width - height) / -2.0f) * zoomy : 0.0f;
  float mat[4][4];
  GPU_matrix_push();
  GPU_matrix_identity_set();
  GPU_matrix_translate_2f(origin_x + xofs, origin_y + yofs);
  GPU_matrix_scale_2f(zoomx, zoomy);
  GPU_matrix_mul(sc->stabmat);
  GPU_matrix_scale_2f(maxdim, maxdim);
  GPU_matrix_model_view_get(mat);
  GPU_matrix_pop();
  canvas::MaskDrawParams params;
  params.mask_to_target = float3x3::identity();
  params.mask_to_target[0][0] = mat[0][0];
  params.mask_to_target[0][1] = mat[0][1];
  params.mask_to_target[1][0] = mat[1][0];
  params.mask_to_target[1][1] = mat[1][1];
  params.mask_to_target[2][0] = mat[3][0];
  params.mask_to_target[2][1] = mat[3][1];
  params.width = int(width);
  params.height = int(height);
  params.draw_type = int(sc->mask_info.draw_type);
  canvas::mask_draw(C, DEG_get_evaluated(depsgraph, mask), params);
  GPU_blend(GPU_BLEND_NONE);
}

/** The 2D cursor, as `clip_main_region_draw` shows it (Mask mode, or the pivot at the cursor), by
 * Blender's own `ED_image_draw_cursor` in the frame's space. */
static void draw_clip_cursor(SpaceClip *sc, ARegion *region)
{
  const bool show_cursor = sc->mode == SC_MODE_MASKEDIT || sc->around == V3D_AROUND_CURSOR;
  if (!show_cursor || (sc->overlay.flag & SC_SHOW_OVERLAYS) == 0 ||
      (sc->overlay.flag & SC_SHOW_CURSOR) == 0)
  {
    return;
  }
  float x, y, zoomx, zoomy;
  int width, height;
  ui::view2d_view_to_region_fl(&region->v2d, 0.0f, 0.0f, &x, &y);
  ED_space_clip_get_size(sc, &width, &height);
  ED_space_clip_get_zoom(sc, region, &zoomx, &zoomy);
  GPU_matrix_push();
  GPU_matrix_translate_2f(x, y);
  GPU_matrix_scale_2f(zoomx, zoomy);
  GPU_matrix_mul(sc->stabmat);
  GPU_matrix_scale_2f(width, height);
  ED_image_draw_cursor(region, sc->cursor);
  GPU_matrix_pop();
  GPU_blend(GPU_BLEND_NONE);
}

/**
 * The interface around the clip (the rule since 2026-11-24: content may be Blender's drawing,
 * interface is native): what `clip_draw_cache_and_notes` draws into the region, said to the host
 * instead (`frame_strip_set`, `status_text_set`):
 * - `draw_movieclip_cache`: the cached frames, the active track's (or plane track's) markers by
 *   frame (held from an earlier frame, the frame's own, a keyframe), the frames the solve failed
 *   on, the solve's two keyframes, a mask's shape keys in Mask mode, the clip's current frame;
 * - `draw_movieclip_notes`: a tracking job's message, or "Locked" with the view locked to the
 *   selection.
 */
static void clip_interface_set(const bContext &C, SpaceClip *sc, ARegion *region)
{
  MovieClip *clip = ED_space_clip_get_clip(sc);
  const Scene *scene = CTX_data_scene(&C);
  if (clip == nullptr || scene == nullptr) {
    canvas::frame_strip_set(*region, nullptr);
    canvas::status_text_set(*region, nullptr);
    return;
  }
  const MovieTracking *tracking = &clip->tracking;
  canvas::status_text_set(*region,
                          tracking->stats ? tracking->stats->message :
                                            ((sc->flag & SC_LOCK_SELECTION) ? "Locked" : nullptr));

  canvas::FrameStrip strip;
  strip.sfra = scene->r.sfra;
  strip.efra = scene->r.efra;
  strip.cfra = sc->user.framenr;
  strip.change_frame_operator = "CLIP_OT_change_frame";
  const int sfra = strip.sfra, efra = strip.efra;
  auto add = [&](const int frame, const canvas::FrameStripKind kind) {
    if (frame >= sfra && frame <= efra) {
      canvas::frame_strip_add(strip.ranges, frame, kind);
    }
  };

  int totseg = 0;
  int *points = nullptr;
  BKE_movieclip_get_cache_segments(clip, &sc->user, &totseg, &points);
  for (int a = 0; a < totseg; a++) {
    const int from = math::max(points[a * 2], sfra), to = math::min(points[a * 2 + 1], efra);
    if (from <= to) {
      strip.ranges.push_back({from, to, canvas::FrameStripKind::Cached});
    }
  }

  const MovieTrackingObject *object = BKE_tracking_object_get_active(tracking);
  const MovieTrackingTrack *track = object ? object->active_track : nullptr;
  const MovieTrackingPlaneTrack *plane = object ? object->active_plane_track : nullptr;
  const int markers_num = track ? track->markersnr : (plane ? plane->markersnr : 0);
  auto marker_frame = [&](const int a) {
    return track ? track->markers[a].framenr : plane->markers[a].framenr;
  };
  if (markers_num > 0) {
    /* `draw_movieclip_cache`'s walk: for each of the clip's frames in the scene's range, the
     * marker that stands for it. */
    int a = 0;
    for (int i = sfra - clip->start_frame + 1; i <= efra - clip->start_frame + 1; i++) {
      while (a < markers_num) {
        if (marker_frame(a) >= i) {
          break;
        }
        if (a < markers_num - 1 && marker_frame(a + 1) > i) {
          break;
        }
        a++;
      }
      a = math::min(a, markers_num - 1);
      const bool enabled = track ? (track->markers[a].flag & MARKER_DISABLED) == 0 : true;
      if (!enabled) {
        continue;
      }
      const bool keyframed = track ? (track->markers[a].flag & MARKER_TRACKED) == 0 :
                                     (plane->markers[a].flag & PLANE_MARKER_TRACKED) == 0;
      const int frame = i + clip->start_frame - 1;
      add(frame,
          marker_frame(a) != i ? canvas::FrameStripKind::TrackedHeld :
          keyframed            ? canvas::FrameStripKind::Keyframe :
                                 canvas::FrameStripKind::Tracked);
    }
  }
  if (object && (object->reconstruction.flag & TRACKING_RECONSTRUCTED)) {
    const MovieTrackingReconstruction &reconstruction = object->reconstruction;
    int a = 0;
    for (int i = sfra; i <= efra; i++) {
      bool ok = false;
      while (a < reconstruction.camnr) {
        if (reconstruction.cameras[a].framenr == i) {
          ok = true;
          break;
        }
        if (reconstruction.cameras[a].framenr > i) {
          break;
        }
        a++;
      }
      if (!ok) {
        add(i + clip->start_frame - 1, canvas::FrameStripKind::Failed);
      }
    }
  }
  if (object) {
    add(object->keyframe1 + clip->start_frame - 1, canvas::FrameStripKind::SolveKey);
    add(object->keyframe2 + clip->start_frame - 1, canvas::FrameStripKind::SolveKey);
  }
  if (sc->mode == SC_MODE_MASKEDIT && sc->mask_info.mask) {
    if (const MaskLayer *layer = BKE_mask_layer_active(sc->mask_info.mask)) {
      for (const MaskLayerShape &shape : layer->splines_shapes) {
        add(shape.frame, canvas::FrameStripKind::MaskKey);
      }
    }
  }
  canvas::frame_strip_set(*region, &strip);
}

class ClipDrawer : public ContentDrawer {
 public:
  /** (Its editor's region draw calls PRE_VIEW and POST_VIEW itself, or calls neither; the host's
   * POST_PIXEL is left out here until the Clip canvas's black frame with add-on handlers, land
   * 27280, is understood.) */
  bool own_callbacks() const override
  {
    return true;
  }

  /**
   * The Clip view, as `clip_main_region_draw` draws it. The editor's main region is a plain
   * target in Blender (not a viewport region: see the host's header), so Blender's own clip
   * drawing comes out the same when it draws into the canvas, in region pixels:
   * - `clip_draw_main`: the frame (stable or not, its checker, muted, the empty editor's grid),
   *   the view state it keeps for the operators (`sc->stabmat`, `sc->unistabmat`, `sc->loc`...),
   *   the stabilization border, the tracks with their markers, areas, paths and names, the plane
   *   tracks, the reconstruction's points, the distortion grid (C1 drew the frame with its own
   *   copy of that code; C3 calls the whole);
   * - Mask mode's mask and the 2D cursor (C2, above);
   * - the frame cache line, the tracks' keyframes and the notes are interface and native
 *   (`clip_interface_set`, the host's frame strip and status line), not Blender's
 *   `clip_draw_cache_and_notes`;
   * - annotations, in the frame's space and then in region pixels; the gizmos;
   * - the tools' own draw callbacks before and after, where Blender calls them.
   * Blender's sizes throughout (lines, marker handles): what a finger can pick is Blender's pick
   * distance.
   */
  void draw(const bContext &C, const ARegion &region_const, const DrawInfo & /*info*/) override
  {
    SpaceClip *sc = CTX_wm_space_clip(&C);
    ARegion *region = CTX_wm_region(&C);
    ScrArea *area = CTX_wm_area(&C);
    if (sc == nullptr || region == nullptr || region != &region_const) {
      return;
    }
    /* The background: the editor's theme color, as `clip_main_region_draw` clears to it. */
    float back[4];
    ui::theme::get_color_4fv(TH_BACK, back);
    GPU_framebuffer_clear_color(GPU_framebuffer_active_get(),
                                double4(back[0], back[1], back[2], 1.0));
    GPU_blend(GPU_BLEND_NONE);

    ED_region_draw_cb_draw(&C, region, REGION_DRAW_PRE_VIEW);
    clip_draw_main(&C, sc, region);
    GPU_blend(GPU_BLEND_NONE);

    draw_clip_mask(C, sc, region);
    draw_clip_cursor(sc, region);

    /* (Not `clip_draw_cache_and_notes`: the cache line and the notes are interface, native.) */
    clip_interface_set(C, sc, region);
    const bool annotations = (sc->overlay.flag & SC_SHOW_OVERLAYS) && (sc->flag & SC_SHOW_ANNOTATION);
    if (annotations) {
      clip_draw_grease_pencil(const_cast<bContext *>(&C), true);
    }
    ED_region_draw_cb_draw(&C, region, REGION_DRAW_POST_VIEW);
    /* (Blender resets the matrices to the region's pixels here; the canvas's are that already.) */
    if (annotations) {
      clip_draw_grease_pencil(const_cast<bContext *>(&C), false);
    }
    if ((sc->gizmo_flag & SCLIP_GIZMO_HIDE) == 0 && region->runtime->gizmo_map) {
      WM_gizmomap_draw(region->runtime->gizmo_map, &C, WM_GIZMOMAP_DRAWSTEP_2D);
    }
    GPU_blend(GPU_BLEND_NONE);
    if (area) {
      ED_area_hud_region_set_padding_flag(area, region, true);
    }
  }
};

/** VoiceOver in the Clip view (Tracking mode): one element a visible track of the active object,
 * over its marker on the current frame (its point and pattern), named after the track, its state
 * as the value; a double tap selects it (a tap at the marker, Blender's own select). */
struct ClipClient : public CanvasClient {
  void accessibility_list(const bContext &C,
                          const ARegion &region,
                          std::vector<AccessibilityItem> &r_items) override
  {
    SpaceClip *sc = CTX_wm_space_clip(&C);
    MovieClip *clip = sc ? ED_space_clip_get_clip(sc) : nullptr;
    if (clip == nullptr || sc->view != SC_VIEW_CLIP || sc->mode != SC_MODE_TRACKING ||
        region.regiontype != RGN_TYPE_WINDOW)
    {
      return;
    }
    MovieTrackingObject *object = BKE_tracking_object_get_active(&clip->tracking);
    const int framenr = ED_space_clip_get_clip_frame_number(sc);
    for (MovieTrackingTrack &track : object->tracks) {
      if (track.flag & TRACK_HIDDEN) {
        continue;
      }
      const MovieTrackingMarker *marker = BKE_tracking_marker_get(&track, framenr);
      float lo[2] = {FLT_MAX, FLT_MAX}, hi[2] = {-FLT_MAX, -FLT_MAX};
      auto grow = [&](const float u, const float v) {
        float px[2];
        const float co[2] = {u, v};
        ED_clip_point_stable_pos__reverse(sc, &region, co, px);
        lo[0] = std::min(lo[0], px[0]);
        lo[1] = std::min(lo[1], px[1]);
        hi[0] = std::max(hi[0], px[0]);
        hi[1] = std::max(hi[1], px[1]);
      };
      grow(marker->pos[0] + track.offset[0], marker->pos[1] + track.offset[1]);
      for (int i = 0; i < 4; i++) {
        grow(marker->pos[0] + marker->pattern_corners[i][0],
             marker->pos[1] + marker->pattern_corners[i][1]);
      }
      AccessibilityItem item;
      item.label = std::string("Track ") + track.name;
      std::string value;
      auto add = [&](const char *word) { value += (value.empty() ? "" : ", ") + std::string(word); };
      item.selected = TRACK_VIEW_SELECTED(sc, &track);
      if (item.selected) {
        add("selected");
      }
      if (track.flag & TRACK_LOCKED) {
        add("locked");
      }
      if (marker->flag & MARKER_DISABLED) {
        add("disabled on this frame");
      }
      item.value = value;
      item.hint = "Double tap to select.";
      /* The tap goes to the track's point (Blender's own select picks it there). */
      float point[2];
      const float co[2] = {marker->pos[0] + track.offset[0], marker->pos[1] + track.offset[1]};
      ED_clip_point_stable_pos__reverse(sc, &region, co, point);
      const float half_w = std::max(point[0] - lo[0], hi[0] - point[0]);
      const float half_h = std::max(point[1] - lo[1], hi[1] - point[1]);
      BLI_rctf_init(&item.region_px, point[0] - half_w, point[0] + half_w, point[1] - half_h, point[1] + half_h);
      r_items.push_back(std::move(item));
    }
  }
};

static std::unique_ptr<CanvasClient> make_client(ScrArea &area, ARegion & /*region*/)
{
  auto client = std::make_unique<ClipClient>();
  client->accessibility_name = "Movie Clip Editor";
  auto adapter = std::make_unique<ClipAdapter>();
  adapter->area = &area;
  auto gestures = std::make_unique<ClipGestures>();
  gestures->area = &area;
  client->adapter = std::move(adapter);
  client->gestures = std::move(gestures);
  client->drawer = std::make_unique<ClipDrawer>();
  return client;
}

/* -------------------------------------------------------------------- */
/** \name The Graph and Dopesheet views (C5): the editor's preview region
 *
 * With the editor's view on Graph or Dopesheet Blender hides the main region and shows the preview
 * region (`clip_preview_region_draw`): the tracks' curves or their keyframe rows over time. A
 * plain target in Blender too, so its own drawing comes out the same in the canvas.
 * \{ */

static bool clip_time_view(const SpaceClip *sc)
{
  return sc != nullptr && ELEM(sc->view, SC_VIEW_GRAPH, SC_VIEW_DOPESHEET);
}

/** The preview region's View2D (time across, values or rows up), read and written as Blender's
 * own pan and zoom write it (`v2d.cur`, its locks, then `view2d_curRect_validate`). The node
 * editors' adapter does the same in `node/sharit_node_canvas.mm`; one shared piece in the host
 * when the next View2D editor comes. */
class ClipTimeAdapter : public SpaceAdapter {
 public:
  float3x3 region_to_view(const ARegion &region) const override
  {
    const View2D &v2d = region.v2d;
    const float mask_x = BLI_rcti_size_x(&v2d.mask);
    const float mask_y = BLI_rcti_size_y(&v2d.mask);
    if (mask_x <= 0.0f || mask_y <= 0.0f) {
      return float3x3::identity();
    }
    const float scale_x = BLI_rctf_size_x(&v2d.cur) / mask_x;
    const float scale_y = BLI_rctf_size_y(&v2d.cur) / mask_y;
    float3x3 m = float3x3::identity();
    m[0][0] = scale_x;
    m[1][1] = scale_y;
    m[2][0] = v2d.cur.xmin - v2d.mask.xmin * scale_x;
    m[2][1] = v2d.cur.ymin - v2d.mask.ymin * scale_y;
    return m;
  }

  /** The editor's other time regions follow (the Dopesheet's channel list scrolls with its rows),
   * as after every pan and zoom of Blender's own View2D operators (`view2d_sync`). */
  static void sync(bContext &C, View2D &v2d)
  {
    ui::view2d_sync(CTX_wm_screen(&C), CTX_wm_area(&C), &v2d, V2D_LOCK_COPY);
  }

  void pan(bContext &C, ARegion &region, const float2 delta_px) override
  {
    View2D &v2d = region.v2d;
    const float3x3 r2v = this->region_to_view(region);
    /* Dragging right moves the content right: the view moves left. */
    const float dx = -delta_px.x * r2v[0][0];
    const float dy = -delta_px.y * r2v[1][1];
    if ((v2d.keepofs & V2D_LOCKOFS_X) == 0) {
      v2d.cur.xmin += dx;
      v2d.cur.xmax += dx;
    }
    if ((v2d.keepofs & V2D_LOCKOFS_Y) == 0) {
      v2d.cur.ymin += dy;
      v2d.cur.ymax += dy;
    }
    ui::view2d_curRect_validate(&v2d);
    sync(C, v2d);
    ED_region_tag_redraw(&region);
  }

  void zoom(bContext &C, ARegion &region, const float factor, const float2 about_px) override
  {
    if (!(factor > 0.0f)) {
      return;
    }
    View2D &v2d = region.v2d;
    /* The time and value under the fingers stay where they are. */
    const float3x3 r2v = this->region_to_view(region);
    const float about_x = r2v[0][0] * about_px.x + r2v[2][0];
    const float about_y = r2v[1][1] * about_px.y + r2v[2][1];
    if ((v2d.keepzoom & V2D_LOCKZOOM_X) == 0) {
      v2d.cur.xmin = about_x - (about_x - v2d.cur.xmin) / factor;
      v2d.cur.xmax = about_x + (v2d.cur.xmax - about_x) / factor;
    }
    if ((v2d.keepzoom & V2D_LOCKZOOM_Y) == 0) {
      v2d.cur.ymin = about_y - (about_y - v2d.cur.ymin) / factor;
      v2d.cur.ymax = about_y + (v2d.cur.ymax - about_y) / factor;
    }
    ui::view2d_curRect_validate(&v2d);
    sync(C, v2d);
    ED_region_tag_redraw(&region);
  }
};

/** Blender's own tools take one-finger and Pencil gestures whole (select a curve's knot, move the
 * selection); two fingers navigate natively. */
class ClipTimeGestures : public GestureHandler {
 public:
  ScrArea *area = nullptr;

  const char *view_all_operator() const override
  {
    const SpaceClip *sc = space_clip_of(area);
    return (sc && sc->view == SC_VIEW_DOPESHEET) ? "CLIP_OT_dopesheet_view_all" :
                                                   "CLIP_OT_graph_view_all";
  }

  /** Not from the band along the region's top where Blender has its time ruler: Blender's keymap
   * sets the frame from any press there, and the ruler is native and at the bottom now, so a
   * finger near the top would change the frame with nothing there to say so. A one-finger drag
   * begun there pans, as on empty space. */
  bool forward_to_blender(const Touch &start) const override
  {
    if (!clip_time_view(space_clip_of(area))) {
      return false;
    }
    const ARegion *region = BKE_area_find_region_type(area, RGN_TYPE_PREVIEW);
    return region == nullptr || start.region_px.y < float(region->winy) - UI_TIME_SCRUB_MARGIN_Y;
  }

  /**
   * What is under a touch, for the input table (F4 step 3; decision 32): in the Graph and
   * Dopesheet views no left drag of Blender's takes hold of anything, so all of their content is
   * empty to a finger, which moves the view.
   * - Graph view (`km_clip_graph_editor`): `clip.graph_select` on the press ends without passing
   *   the press on (`mouse_select`, clip_graph_ops.cc, returns `OPERATOR_FINISHED` alone), so
   *   the window manager never makes the drag event of it (`wm_handlers_do`: a drag is looked for
   *   only after a press nothing took, or one passed through) and the keymap's
   *   `transform.translate` on the drag is not reached. Knots move by Blender's Move (G).
   * - Dopesheet view (`km_clip_dopesheet_editor`): a press selects a channel; no drag.
   * The band along the top (#forward_to_blender) keeps the older rule: a drag begun there pans
   * and a tap does nothing.
   */
  Under under(bContext & /*C*/, const Touch &t) override
  {
    return this->forward_to_blender(t) ? Under::Empty : Under::Unconverted;
  }
};

/**
 * The current frame's line down the region: the "stalk" of Blender's playhead
 * (`time_scrub_ui.cc`, `get_playhead_dimensions` and `draw_playhead_stalk`: its rectangle, colors
 * and outline), which Blender draws with the frame's box in its ruler
 * (`ED_time_scrub_draw_current_frame`). The box and its tip are the ruler's and native now; the
 * line is the picture's, so it is drawn here, to the region's top since no ruler band is there.
 * (Not the second, fainter playhead Blender adds when the scene's time is remapped.)
 */
static void draw_playhead_line(const ARegion *region, const Scene *scene)
{
  const float region_x = ui::view2d_view_to_region_x(&region->v2d, BKE_scene_frame_get(scene));
  const float outline_width = std::max(1.0f, roundf(UI_SCALE_FAC));
  rctf rect;
  if (UI_SCALE_FAC < 0.91f) {
    rect.xmin = floorf(region_x) - 1;
    rect.xmax = rect.xmin + U.pixelsize + 2;
  }
  else {
    rect.xmin = floorf(region_x - U.pixelsize) - outline_width;
    rect.xmax = floorf(region_x + U.pixelsize + 1.0f) + outline_width;
  }
  rect.ymin = 0.0f;
  rect.ymax = float(region->winy);
  float line_color[4], outline_color[4];
  ui::theme::get_color_4fv(TH_CFRAME, line_color);
  ui::theme::get_color_shade_4fv(TH_BACK, -20, outline_color);
  ui::draw_roundbox_4fv_ex(&rect, line_color, nullptr, 1.0f, outline_color, outline_width, 0.0f);
  GPU_blend(GPU_BLEND_NONE);
}

class ClipTimeDrawer : public ContentDrawer {
 public:
  /** (Its editor's region draw calls PRE_VIEW and POST_VIEW itself, or calls neither; the host's
   * POST_PIXEL is left out here until the Clip canvas's black frame with add-on handlers, land
   * 27280, is understood.) */
  bool own_callbacks() const override
  {
    return true;
  }

  /**
   * As `graph_region_draw` and `dopesheet_region_draw` draw the region:
   * - the content by Blender's own functions, in the view's space: the Dopesheet's time grid, the
   *   tracks' curves (`clip_draw_graph`) or keyframe rows (`clip_draw_dopesheet_main`), the
   *   current frame's line (`ANIM_draw_cfra`, and over it the playhead's line down the region,
   *   #draw_playhead_line);
   * - the time ruler is interface and native (C5b): the host's frame strip in its ruler form at
   *   the canvas's bottom, the frame numbers where the view has them, a touch on it sets the frame
   *   (Blender's own change-frame operator); not Blender's `ED_time_scrub_draw` along the top;
   * - the Graph's value scale is Blender's drawing: it labels the curves' own axis (content);
   * - no scroll bars: two fingers pan and pinch (the bottom scroll bar's flag is still set as
   *   Blender sets it, since the view's mask and so every operator's coordinates follow it).
   */
  void draw(const bContext &C, const ARegion &region_const, const DrawInfo & /*info*/) override
  {
    SpaceClip *sc = CTX_wm_space_clip(&C);
    ARegion *region = CTX_wm_region(&C);
    Scene *scene = CTX_data_scene(&C);
    if (!clip_time_view(sc) || region == nullptr || region != &region_const || scene == nullptr) {
      return;
    }
    View2D *v2d = &region->v2d;
    const bool graph = sc->view == SC_VIEW_GRAPH;
    const bool seconds = (sc->flag & SC_SHOW_SECONDS) != 0;
    const bool minimized = (region->winy <= HEADERY * UI_SCALE_FAC * 1.1f);

    if (graph) {
      if (sc->flag & SC_LOCK_TIMECURSOR) {
        ED_clip_graph_center_current_frame(scene, region);
      }
    }
    else if (MovieClip *clip = ED_space_clip_get_clip(sc)) {
      BKE_tracking_dopesheet_update(&clip->tracking);
    }

    float back[4];
    ui::theme::get_color_4fv(minimized ? TH_TIME_SCRUB_BACKGROUND : TH_BACK, back);
    GPU_framebuffer_clear_color(GPU_framebuffer_active_get(),
                                double4(back[0], back[1], back[2], 1.0));
    GPU_blend(GPU_BLEND_NONE);

    /* The view's space, then back to the canvas's own (region pixels). */
    GPU_matrix_push_projection();
    GPU_matrix_push();
    ui::view2d_view_ortho(v2d);
    if (!graph && !minimized) {
      ui::view2d_draw_lines_x_frames(v2d, scene, seconds, false, true);
    }
    if (graph) {
      clip_draw_graph(sc, region, scene);
    }
    else {
      clip_draw_dopesheet_main(sc, region, scene);
    }
    ANIM_draw_cfra(&C, v2d, seconds ? DRAWCFRA_UNIT_SECONDS : 0);
    GPU_matrix_pop();
    GPU_matrix_pop_projection();
    GPU_blend(GPU_BLEND_NONE);

    if (!minimized) {
      draw_playhead_line(region, scene);
    }

    /* Around the content: the time ruler, native (the frame strip's ruler form: the frames at the
     * region's two sides, as the view has them). */
    {
      FrameStrip strip;
      strip.sfra = scene->r.sfra;
      strip.efra = scene->r.efra;
      strip.cfra = scene->r.cfra;
      strip.change_frame_operator = "CLIP_OT_change_frame";
      float y_unused;
      ui::view2d_region_to_view(v2d, 0.0f, 0.0f, &strip.view_from, &y_unused);
      ui::view2d_region_to_view(v2d, float(region->winx), 0.0f, &strip.view_to, &y_unused);
      strip.seconds = seconds;
      strip.fps = float(scene->frames_per_second());
      canvas::frame_strip_set(*region, strip.is_ruler() ? &strip : nullptr);
    }
    if (!minimized) {
      region->v2d.scroll |= V2D_SCROLL_BOTTOM;
    }
    else {
      region->v2d.scroll &= ~V2D_SCROLL_BOTTOM;
    }
    if (graph) {
      rcti rect;
      BLI_rcti_init(
          &rect, 0, 15 * UI_SCALE_FAC, 15 * UI_SCALE_FAC, region->winy - UI_TIME_SCRUB_MARGIN_Y);
      ui::view2d_draw_scale_y(region, v2d, &rect, TH_TEXT, 10);
    }
    GPU_blend(GPU_BLEND_NONE);
  }
};

static std::unique_ptr<CanvasClient> make_time_client(ScrArea &area, ARegion & /*region*/)
{
  auto client = std::make_unique<ClipClient>();
  client->adapter = std::make_unique<ClipTimeAdapter>();
  auto gestures = std::make_unique<ClipTimeGestures>();
  gestures->area = &area;
  client->gestures = std::move(gestures);
  client->drawer = std::make_unique<ClipTimeDrawer>();
  return client;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The Dopesheet's channel list (C6): the editor's channels region
 *
 * The canvas host on Blender's channels region, its picture the column's ground alone; the list is
 * the native column above it (the views at the top of this file).
 * \{ */

/** What the drawer and the gestures of one channels canvas share. */
struct ClipChannelsShared {
  __strong SHClipChannelsView *view = nil;
  float point_px = 2.0f; /* Pixels a point, as the host last said. */
};

/** The channel under a place of the region's view, as Blender's `clip.dopesheet_select_channel`
 * counts it (`dopesheet_select_channel_exec`); null when there is none. */
static MovieTrackingDopesheetChannel *clip_channel_at(MovieClip *clip, const float view_y)
{
  const float row = -(view_y - (CHANNEL_FIRST + CHANNEL_HEIGHT_HALF)) / CHANNEL_STEP;
  if (row < 0.0f) {
    return nullptr;
  }
  const int index = int(row);
  int current = 0;
  for (MovieTrackingDopesheetChannel &channel : clip->tracking.dopesheet.channels) {
    if (current == index) {
      return &channel;
    }
    current++;
  }
  return nullptr;
}

/** A tap selects the row's track (Blender's own operator, Shift extends); over the 44 points at
 * the row's right end it turns the track's lock (the track's "lock" property through RNA, as
 * Blender's own lock button there, with an undo step). A one-finger drag scrolls the list, as two fingers do: the Dopesheet's rows
 * follow (`view2d_sync` in the adapter). */
class ClipChannelsGestures : public GestureHandler {
 public:
  ScrArea *area = nullptr;
  std::shared_ptr<ClipChannelsShared> shared;

  bool tap(bContext &C, const Touch &t) override
  {
    SpaceClip *sc = space_clip_of(area);
    ARegion *region = CTX_wm_region(&C);
    MovieClip *clip = sc ? ED_space_clip_get_clip(sc) : nullptr;
    if (clip == nullptr || region == nullptr || sc->view != SC_VIEW_DOPESHEET) {
      return false;
    }
    float view_x, view_y;
    ui::view2d_region_to_view(&region->v2d, t.region_px.x, t.region_px.y, &view_x, &view_y);
    /* The lock's touch area: the width the column's view lays the toggle out in. */
    const float point_px = (shared && shared->point_px > 0.0f) ? shared->point_px : 2.0f;
    const float lock_px = float(sh_clip_channel_lock_width(CGFloat(region->winx) / point_px)) *
                          point_px;
    if (t.region_px.x >= float(region->winx) - lock_px) {
      MovieTrackingDopesheetChannel *channel = clip_channel_at(clip, view_y);
      if (channel != nullptr && channel->track != nullptr) {
        /* Through RNA, as Blender's own lock button in this list (`uiDefIconButR_prop` on the
         * track's "lock"): the property's update runs, then an undo step. */
        PointerRNA ptr = RNA_pointer_create_discrete(
            &clip->id, RNA_MovieTrackingTrack, channel->track);
        PropertyRNA *prop = RNA_struct_find_property(&ptr, "lock");
        if (prop != nullptr) {
          const bool lock = !RNA_property_boolean_get(&ptr, prop);
          RNA_property_boolean_set(&ptr, prop, lock);
          RNA_property_update(&C, &ptr, prop);
          ED_undo_push(&C, lock ? "Lock Track" : "Unlock Track");
          ED_area_tag_redraw(area);
        }
      }
      return true;
    }
    wmOperatorType *ot = WM_operatortype_find("CLIP_OT_dopesheet_select_channel", true);
    if (ot != nullptr) {
      PointerRNA ptr = WM_operator_properties_create_ptr(ot);
      const float location[2] = {view_x, view_y};
      RNA_float_set_array(&ptr, "location", location);
      RNA_boolean_set(&ptr, "extend", (t.modifiers & MOD_SHIFT) != 0);
      WM_operator_name_call_ptr(&C, ot, wm::OpCallContext::ExecDefault, &ptr, nullptr);
      WM_operator_properties_free(&ptr);
      ED_area_tag_redraw(area);
    }
    return true;
  }
};

class ClipChannelsDrawer : public ContentDrawer {
 public:
  /** (Its editor's region draw calls PRE_VIEW and POST_VIEW itself, or calls neither; the host's
   * POST_PIXEL is left out here until the Clip canvas's black frame with add-on handlers, land
   * 27280, is understood.) */
  bool own_callbacks() const override
  {
    return true;
  }

  std::shared_ptr<ClipChannelsShared> shared;

  ~ClipChannelsDrawer() override
  {
    /* (The host takes its overlay views away with itself; this is for a view not yet added.) */
    UIView *view = shared ? shared->view : nil;
    if (view != nil) {
      dispatch_async(dispatch_get_main_queue(), ^{
        [view removeFromSuperview];
      });
    }
  }

  /**
   * As `clip_channels_region_draw` and `clip_draw_dopesheet_channels`, without their drawing: the
   * dopesheet's channels brought up to date, the view's total height for a list longer than the
   * region and the sync that lets the Dopesheet's rows copy this region's scroll; then the rows
   * said to the native column, each at Blender's own place for it.
   */
  void draw(const bContext &C, const ARegion &region_const, const DrawInfo &info) override
  {
    SpaceClip *sc = CTX_wm_space_clip(&C);
    ARegion *region = CTX_wm_region(&C);
    ScrArea *area = CTX_wm_area(&C);
    float back[4];
    ui::theme::get_color_4fv(TH_BACK, back);
    GPU_framebuffer_clear_color(GPU_framebuffer_active_get(),
                                double4(back[0], back[1], back[2], 1.0));
    MovieClip *clip = sc ? ED_space_clip_get_clip(sc) : nullptr;
    if (region == nullptr || region != &region_const || !shared) {
      return;
    }
    shared->point_px = info.point_px;
    std::vector<ClipChannelRow> rows;
    if (clip != nullptr) {
      View2D *v2d = &region->v2d;
      BKE_tracking_dopesheet_update(&clip->tracking);
      MovieTrackingDopesheet *dopesheet = &clip->tracking.dopesheet;
      const int height = (dopesheet->tot_channel * CHANNEL_STEP) + CHANNEL_HEIGHT;
      if (height > BLI_rcti_size_y(&v2d->mask)) {
        v2d->tot.ymin = float(-height);
      }
      ui::view2d_sync(nullptr, area, v2d, V2D_LOCK_COPY);
      const float point_px = info.point_px > 0.0f ? info.point_px : 2.0f;
      float y = CHANNEL_FIRST;
      for (MovieTrackingDopesheetChannel &channel : dopesheet->channels) {
        const float top = ui::view2d_view_to_region_y(v2d, y + CHANNEL_HEIGHT_HALF);
        const float bottom = ui::view2d_view_to_region_y(v2d, y - CHANNEL_HEIGHT_HALF);
        y -= CHANNEL_STEP;
        if (top < 0.0f || bottom > float(region->winy)) {
          continue; /* Scrolled out of the region. */
        }
        ClipChannelRow row;
        row.name = channel.name;
        const MovieTrackingTrack *track = channel.track;
        row.selected = track && (track->flag & TRACK_DOPE_SEL);
        row.locked = track && (track->flag & TRACK_LOCKED);
        row.dim = track && (track->flag & TRACK_HIDDEN);
        row.top_pt = (float(region->winy) - top) / point_px;
        row.height_pt = (top - bottom) / point_px;
        rows.push_back(row);
      }
    }
    /* The column and its rows, on the next run-loop turn (never inside Blender's draw). */
    std::shared_ptr<ClipChannelsShared> keep = shared;
    ARegion *key = region;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (keep->view == nil) {
        keep->view = [[SHClipChannelsView alloc] initWithFrame:CGRectZero];
        canvas::overlay_view_add(*key, (__bridge void *)keep->view);
      }
      [keep->view setRows:rows];
    });
  }
};

static std::unique_ptr<CanvasClient> make_channels_client(ScrArea &area, ARegion & /*region*/)
{
  auto client = std::make_unique<ClipClient>();
  auto shared = std::make_shared<ClipChannelsShared>();
  client->adapter = std::make_unique<ClipTimeAdapter>();
  auto gestures = std::make_unique<ClipChannelsGestures>();
  gestures->area = &area;
  gestures->shared = shared;
  client->gestures = std::move(gestures);
  auto drawer = std::make_unique<ClipChannelsDrawer>();
  drawer->shared = shared;
  client->drawer = std::move(drawer);
  return client;
}

/** \} */

/**
 * The editor's three canvases go together (land 26950: with the native editor turned off, only the
 * region Blender redrew lost its canvas; the channel list's column stayed over Blender's own
 * drawing, and in the Graph view, where Blender hides the channels region and never draws it, it
 * stayed for good). When one of the editor's regions draws as not native, the canvases on the
 * area's other Clip regions are removed at once; the host's own "not native" path also runs its
 * validity pass, so a canvas on a hidden region goes too.
 */
static bool clip_region_draw(const bContext *C,
                             ARegion *region,
                             const bool native,
                             MakeClientFn make_client)
{
  if (!native) {
    if (ScrArea *area = CTX_wm_area(C)) {
      for (ARegion &other : area->regionbase) {
        if (&other != region &&
            ELEM(other.regiontype, RGN_TYPE_WINDOW, RGN_TYPE_PREVIEW, RGN_TYPE_CHANNELS))
        {
          canvas_host_remove(other);
        }
      }
    }
  }
  return region_draw(*C, *region, native, make_client);
}

bool clip_editor_region_draw(const bContext *C, ARegion *region)
{
  const SpaceClip *sc = CTX_wm_space_clip(C);
  /* On by default (see the top of the file); the host itself refuses outside Touch. */
  const bool native = sc != nullptr && sc->view == SC_VIEW_CLIP && frame_active();
  return clip_region_draw(C, region, native, make_client);
}

bool clip_editor_preview_region_draw(const bContext *C, ARegion *region)
{
  const SpaceClip *sc = CTX_wm_space_clip(C);
  const bool native = clip_time_view(sc) && frame_active();
  return clip_region_draw(C, region, native, make_time_client);
}

bool clip_editor_channels_region_draw(const bContext *C, ARegion *region)
{
  const SpaceClip *sc = CTX_wm_space_clip(C);
  const bool native = sc != nullptr && sc->view == SC_VIEW_DOPESHEET && frame_active();
  return clip_region_draw(C, region, native, make_channels_client);
}

}  // namespace blender::ed::sharit
