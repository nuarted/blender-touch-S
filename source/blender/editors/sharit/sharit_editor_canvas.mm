/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * The native canvas host for Touch (style 1) editors; see `sharit_editor_canvas.hh`.
 *
 * Compiled with ARC.
 */

#import "SKTextField.h"
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <UIKit/UIKit.h>
#import <UIKit/UIGestureRecognizerSubclass.h>

#include <algorithm>
#include <cmath>
#include <functional>
#include <map>
#include <string>
#include <utility>
#include <vector>

#include "BLI_listbase.hh"
#include "BLI_math_matrix.hh"
#include "BLI_math_vector.hh"

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_screen.hh"
#include "BKE_wm_runtime.hh"

#include "BLI_rect.hh"

#include "DNA_screen_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "ED_markers.hh"
#include "ED_screen.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_running_tool.hh"

#include "GPU_context.hh"
#include "GPU_framebuffer.hh"
#include "GPU_immediate.hh"
#include "GPU_immediate_util.hh"
#include "GPU_matrix.hh"
#include "GPU_sharit_frame.hh"
#include "GPU_state.hh"
#include "GPU_texture.hh"

#include "DNA_color_types.h"
#include "DNA_scene_types.h"
#include "IMB_colormanagement.hh"

#import "SKGlass.h"
#import "SKModifiers.h"

#include "GHOST_ISystem.hh"
#include "GHOST_Types.hh"

#include "RNA_access.hh"

#include "ED_space_api.hh"
#include "UI_view2d.hh"
#include "WM_api.hh"
#include "WM_ios_input_table.hh"
#include "wm_event_system.hh"

#include "BLI_sharit_dev_switch.hh"
#include "sharit_editor_canvas.hh"
#include "sharit_door.hh"
#include "sharit_internal.hh"


namespace blender::ed::sharit::canvas {

/* -------------------------------------------------------------------- */
/** \name Small helpers (copies of the panel hosts' own, kept here so this file stands alone)
 * \{ */

/* (The main context is the door's, `door::context()`: one copy for the native code.) */

/** The part of the region not covered by overlapping regions (sidebar, toolbar with region
 * overlap), in region pixels: the canvas covers only this, so Blender's overlapping regions under
 * the native window stay visible. */
static rcti canvas_visible_rect(ARegion *region)
{
  return *ED_region_visible_rect(region);
}

/** The region's visible rectangle in the UIKit window's points (the panel hosts' `region_frame`,
 * limited to #canvas_visible_rect). */
static CGRect canvas_region_frame(wmWindow *win, ARegion *region, UIView *container)
{
  const int win_w = WM_window_native_pixel_x(win);
  const int win_h = WM_window_native_pixel_y(win);
  const CGFloat s = (container.bounds.size.width > 0.0) ?
                        CGFloat(win_w) / container.bounds.size.width :
                        2.0;
  const rcti vis = canvas_visible_rect(region);
  const int xmin = region->winrct.xmin + vis.xmin, xmax = region->winrct.xmin + vis.xmax;
  const int ymin = region->winrct.ymin + vis.ymin, ymax = region->winrct.ymin + vis.ymax;
  return CGRectMake(xmin / s, (win_h - ymax - 1) / s, (xmax - xmin + 1) / s, (ymax - ymin + 1) / s);
}

static CGSize canvas_drawable_size(ARegion *region)
{
  const rcti vis = canvas_visible_rect(region);
  return CGSizeMake(BLI_rcti_size_x(&vis) + 1, BLI_rcti_size_y(&vis) + 1);
}

/** Why the region is no longer one a host can follow (nullptr while it is). */
static const char *region_invalid_reason(wmWindow *win_ptr,
                                         ScrArea *area_ptr,
                                         ARegion *region_ptr,
                                         const short spacetype)
{
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  if (wm == nullptr) {
    return "no window manager";
  }
  for (wmWindow &win : wm->windows) {
    if (&win != win_ptr) {
      continue;
    }
    bScreen *screen = WM_window_get_active_screen(&win);
    if (screen == nullptr) {
      return "no screen";
    }
    for (ScrArea &area : screen->areabase) {
      if (&area != area_ptr) {
        continue;
      }
      if (area.spacetype != spacetype) {
        return "area changed type";
      }
      for (ARegion &region : area.regionbase) {
        if (&region == region_ptr) {
          /* (A region Blender keeps but doesn't draw: hidden by the user or by a view change, too
           * small to draw, or with nothing of it visible. It never draws again to notice, so the
           * host goes here: brushes' Sequencer preview, 11-25.) */
          if (region.flag & (RGN_FLAG_HIDDEN | RGN_FLAG_TOO_SMALL)) {
            return "region hidden";
          }
          if (!region.runtime->visible || region.winx <= 1 || region.winy <= 1) {
            return "region not visible";
          }
          const rcti *vis = ED_region_visible_rect(&region);
          if (vis == nullptr || BLI_rcti_size_x(vis) < 1 || BLI_rcti_size_y(vis) < 1) {
            return "region not visible";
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

static float2 region_px_from_point(const CGPoint p, UIView *view, const ARegion &region)
{
  /* View points (top-left origin) -> region pixels (bottom-left origin); the view covers the
   * region's visible rectangle. */
  const rcti vis = canvas_visible_rect(const_cast<ARegion *>(&region));
  const CGFloat w = BLI_rcti_size_x(&vis) + 1, h = BLI_rcti_size_y(&vis) + 1;
  const CGFloat sx = view.bounds.size.width > 0.0 ? w / view.bounds.size.width : 1.0;
  const CGFloat sy = view.bounds.size.height > 0.0 ? h / view.bounds.size.height : 1.0;
  return float2(float(vis.xmin + p.x * sx), float(vis.ymin + (view.bounds.size.height - p.y) * sy));
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The host
 * \{ */

struct CanvasHost;

}  // namespace blender::ed::sharit::canvas

using namespace blender;
using namespace blender::ed::sharit;
using namespace blender::ed::sharit::canvas;

/** One line of status text in a glass capsule at the canvas's top (#status_text_set). */
@interface SHCanvasStatus : SKGlassView
@property(nonatomic, strong) UILabel *label;
@end

@interface SHCanvasView : UIView <UIGestureRecognizerDelegate>
@property(nonatomic, assign) CanvasHost *host;
/** Views that live in the editor's 2D space (#canvas_view_add), above the Metal layer. */
@property(nonatomic, strong) UIView *canvasContainer;
@end

namespace blender::ed::sharit::canvas {

struct CanvasViewEntry {
  __strong UIView *view;
  float2 anchor;
  float2 size_pt;
};

struct CanvasHost {
  /** This host's number (never reused): what work queued for later keeps of it, and finds it by
   * again (#HostMap::find), never its region's address (F2, `sharit_keys.hh`). */
  uint64_t id = 0;
  /** The window, editor and region it stands on, by name: resolved each time they are used. */
  keys::Place place;
  short spacetype = 0;
  /** The window, the editor and the region now (null: gone, or no context yet). Used at once,
   * never kept. */
  wmWindow *win() const;
  ScrArea *area() const;
  ARegion *region() const;
  std::unique_ptr<CanvasClient> client;
  __strong SHCanvasView *view = nil;
  std::vector<__strong UIView *> overlay_views;
  std::vector<CanvasViewEntry> canvas_views;
  /* Gesture state. */
  bool drag_claimed = false;
  bool drag_panning = false;
  /* A gesture handed to Blender whole (`forward_to_blender`): while true, the canvas does nothing
   * with it. `forward_modal`: an operator was already running (a G move from a menu): the drag
   * moves Blender's cursor from where it was and clicks once at the lift, as a mouse would. */
  bool forwarding = false;
  bool forward_modal = false;
  /* The modal operators running when the handed-over gesture began (`forward_lift_confirm`: an
   * operator that began during the gesture and is still running after the lift is confirmed). */
  std::vector<const void *> forward_ops_before;
  /* Development (the canvas info): what the last lift did about such an operator. */
  std::string forward_lift_trace;
  /* Development (`sharit_forward_trace_`): the last gesture's forwarded calls and what Blender did
   * for 1 s after its release (#forward_trace_after). */
  std::string forward_trace;
  double forward_trace_t0 = 0.0;
  /* The last one-finger (or Pencil) tap, for a second one close by in time and place (the
   * window's own rule, `handleTap`): when its lift was (0: none waiting), where (view points),
   * and whether Blender got it as its click. */
  double tap_last_time = 0.0;
  CGPoint tap_last_point = CGPointZero;
  bool tap_last_to_blender = false;
  /* Stepping aside for one of Blender's popups (Blender draws the region meanwhile).
   * `aside_tagged`: the state the region was last tagged for redraw for (`host_aside_check`). */
  bool stepped_aside = false;
  bool aside_tagged = false;
  /* The Pencil's or trackpad pointer's hover over the canvas (tool cursors follow it). */
  bool hover_inside = false;
  float2 hover_px = float2(0.0f);
  float2 forward_offset = float2(0.0f);
  /* The last finger's reach (`GestureHandler::finger_reach`): what it moved the hand-over by, in
   * region pixels; zero when the finger was taken where it touched. */
  float2 reach_last = float2(0.0f);
  /* A reach that is not carried (`GestureHandler::finger_reach_carries` false): the shift the drag
   * began with, where the finger went down, the farthest it has been from there, and the distance
   * over which the shift is eased out (0: no easing, the shift stays). */
  float2 reach_ease_from = float2(0.0f);
  float2 reach_ease_start = float2(0.0f);
  float reach_ease_far = 0.0f;
  float reach_ease_px = 0.0f;
  bool reach_last_eased = false;
  /* #canvas_interface_place asked for after a draw, not yet run. */
  bool place_scheduled = false;
  /* Development (#dev_canvas_info): this host's frames and its last drawable. */
  long frames_wrapped = 0, frames_presented = 0;
  const void *last_texture = nullptr;
  GPUSharitCanvasWrapInfo last_wrap;
  /* What the last release was moved by (`GestureHandler::finger_reach_end`). */
  float2 reach_end_last = float2(0.0f);
  Touch forward_last = {};
  CGPoint drag_last = CGPointZero;
  CGFloat pinch_last = 1.0;
  CGPoint pan2_last = CGPointZero;
  Touch last_touch = {};
  /* Blender's viewport structure for a client that asks for it (#ContentDrawer::wants_viewport):
   * the picture's and the overlay's textures, the size of the visible rectangle. */
  gpu::Texture *vp_color = nullptr;
  gpu::Texture *vp_overlay = nullptr;
  gpu::FrameBuffer *vp_color_fb = nullptr;
  /** The drawable as this host's render target (its own: one shared by every canvas, made on the
   * app run's first canvas draw, left every later canvas black, 11-25). */
  gpu::FrameBuffer *target_fb = nullptr;
  gpu::FrameBuffer *vp_overlay_fb = nullptr;
  /* The interface around the picture (#frame_strip_set, #status_text_set): what the client last
   * said, and the views (made and updated outside Blender's draw). */
  std::unique_ptr<FrameStrip> strip;
  __strong SHFrameStripView *strip_view = nil;
  std::string status;
  __strong SHCanvasStatus *status_view = nil;
};

/** GPU objects of hosts that are gone or no longer want them: freed in the next region draw,
 * where Blender's GPU context is the active one (a host can be destroyed outside any draw). */
struct ViewportGarbage {
  std::vector<gpu::Texture *> textures;
  std::vector<gpu::FrameBuffer *> framebuffers;
};
static ViewportGarbage &viewport_garbage()
{
  static ViewportGarbage garbage;
  return garbage;
}

static void viewport_targets_discard(CanvasHost &host)
{
  ViewportGarbage &garbage = viewport_garbage();
  for (gpu::Texture **texture : {&host.vp_color, &host.vp_overlay}) {
    if (*texture) {
      garbage.textures.push_back(*texture);
      *texture = nullptr;
    }
  }
  for (gpu::FrameBuffer **fb : {&host.vp_color_fb, &host.vp_overlay_fb}) {
    if (*fb) {
      garbage.framebuffers.push_back(*fb);
      *fb = nullptr;
    }
  }
}

static void viewport_garbage_free()
{
  ViewportGarbage &garbage = viewport_garbage();
  for (gpu::FrameBuffer *fb : garbage.framebuffers) {
    GPU_framebuffer_free(fb);
  }
  for (gpu::Texture *texture : garbage.textures) {
    GPU_texture_free(texture);
  }
  garbage.framebuffers.clear();
  garbage.textures.clear();
}

static std::optional<keys::PlaceFound> host_found(const CanvasHost &host)
{
  const bContext *C = door::context();
  if (C == nullptr || !host.place.is_set()) {
    return std::nullopt;
  }
  return host.place.resolve(C);
}

wmWindow *CanvasHost::win() const
{
  const std::optional<keys::PlaceFound> found = host_found(*this);
  return found ? found->win : nullptr;
}

ScrArea *CanvasHost::area() const
{
  const std::optional<keys::PlaceFound> found = host_found(*this);
  return found ? found->area : nullptr;
}

ARegion *CanvasHost::region() const
{
  const std::optional<keys::PlaceFound> found = host_found(*this);
  return found ? found->region : nullptr;
}

/**
 * The hosts, each by its number. A region's host is the one whose place is that region now
 * (#find with a region, from Blender's own callbacks, which hold the region); work queued for
 * later keeps the number (#find with a number). Until 12-04 the map was keyed by the region's
 * address, which Blender reuses at once for a new region (F2).
 */
class HostMap {
 public:
  using Entry = std::pair<uint64_t, std::unique_ptr<CanvasHost>>;
  using iterator = std::vector<Entry>::iterator;

  iterator begin()
  {
    return entries_.begin();
  }
  iterator end()
  {
    return entries_.end();
  }
  bool empty() const
  {
    return entries_.empty();
  }
  void clear()
  {
    entries_.clear();
  }
  iterator erase(iterator it)
  {
    return entries_.erase(it);
  }
  iterator find(const uint64_t id)
  {
    return std::find_if(begin(), end(), [&](const Entry &e) { return id != 0 && e.first == id; });
  }
  iterator find(const ARegion *region)
  {
    if (region == nullptr) {
      return end();
    }
    return std::find_if(
        begin(), end(), [&](const Entry &e) { return e.second->region() == region; });
  }
  /** Adds `host` with a new number. */
  iterator add(std::unique_ptr<CanvasHost> host)
  {
    host->id = ++last_id_;
    const uint64_t id = host->id;
    entries_.emplace_back(id, std::move(host));
    return entries_.end() - 1;
  }

 private:
  std::vector<Entry> entries_;
  uint64_t last_id_ = 0;
};

static HostMap &hosts()
{
  static HostMap map;
  return map;
}

/** The region of the host with this number now (null: gone). */
static ARegion *host_region_of(const uint64_t id)
{
  auto it = hosts().find(id);
  return it == hosts().end() ? nullptr : it->second->region();
}

/** The number of the region's host now (0: it has none). */
static uint64_t host_id_of(const ARegion &region)
{
  auto it = hosts().find(&region);
  return it == hosts().end() ? 0 : it->second->id;
}

static bool g_sync_scheduled = false;

static void host_destroy(CanvasHost &host, const bool region_alive)
{
  for (UIView *v : host.overlay_views) {
    [v removeFromSuperview];
  }
  for (CanvasViewEntry &e : host.canvas_views) {
    [e.view removeFromSuperview];
  }
  [host.strip_view removeFromSuperview];
  host.strip_view = nil;
  [host.status_view removeFromSuperview];
  host.status_view = nil;
  host.view.host = nullptr;
  [host.view removeFromSuperview];
  host.view = nil;
  host.client.reset();
  viewport_targets_discard(host);
  /* Its own target framebuffer goes with the host only (not with the viewport targets, which are
   * discarded mid-draw on a size change while it is bound: land 27761's black Mask shot). */
  if (host.target_fb) {
    viewport_garbage().framebuffers.push_back(host.target_fb);
    host.target_fb = nullptr;
  }
  if (region_alive) {
    frame_region_native_set(host.region(), false);
    ED_region_tag_redraw(host.region());
  }
}

/** Places the canvas views in the editor's 2D space (anchor and zoom), after a view change. */
/** The host's region can be read. The hosts go when their region does, but on the hosts' next
 * sync: work that reaches a host between Blender's turns (the Touch layout's frames changed, a
 * view attached a turn later, a lifted finger confirmed) may find it after a file was loaded or
 * its area closed, its region freed. That work asks here first, by address only. (A crash,
 * 11-28: a file loaded with the node editor full screen and its Add sheet open.) */
static bool host_region_alive(const CanvasHost &host)
{
  return region_invalid_reason(host.win(), host.area(), host.region(), host.spacetype) == nullptr;
}

static void canvas_views_place(CanvasHost &host)
{
  if (host.client == nullptr || host.client->adapter == nullptr || host.canvas_views.empty() ||
      !host_region_alive(host))
  {
    return;
  }
  const float3x3 r2v = host.client->adapter->region_to_view(*host.region());
  const float3x3 v2r = math::invert(r2v);
  UIView *view = host.view;
  const rcti vis = canvas_visible_rect(host.region());
  const CGSize vis_px = canvas_drawable_size(host.region());
  const CGFloat px_per_pt_x = view.bounds.size.width > 0.0 ? vis_px.width / view.bounds.size.width :
                                                             1.0;
  const CGFloat px_per_pt_y = view.bounds.size.height > 0.0 ?
                                  vis_px.height / view.bounds.size.height :
                                  1.0;
  /* The view space's units per region pixel along x: the zoom of the views (zoom 1: one unit is
   * one point at the view's 1:1). */
  const float units_per_px = math::length(float2(r2v[0][0], r2v[0][1]));
  for (CanvasViewEntry &e : host.canvas_views) {
    const float2 corner_px = math::transform_point(v2r, e.anchor) - float2(vis.xmin, vis.ymin);
    const CGFloat x = corner_px.x / px_per_pt_x;
    const CGFloat y = view.bounds.size.height - corner_px.y / px_per_pt_y;
    const CGFloat scale = units_per_px > 0.0f ? 1.0 / (units_per_px * px_per_pt_x) : 1.0;
    e.view.bounds = CGRectMake(0, 0, e.size_pt.x, e.size_pt.y);
    e.view.layer.anchorPoint = CGPointMake(0, 0);
    e.view.center = CGPointMake(x, y);
    e.view.transform = CGAffineTransformMakeScale(scale, scale);
  }
}

static void schedule_sync()
{
  if (g_sync_scheduled) {
    return;
  }
  g_sync_scheduled = true;
  dispatch_async(dispatch_get_main_queue(), ^{
    g_sync_scheduled = false;
    if (door::context()) {
      canvas_hosts_sync(*door::context());
    }
  });
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Touches
 * \{ */

static Pointer pointer_of(UITouch *touch)
{
  if (touch == nil) {
    return Pointer::Finger;
  }
  switch (touch.type) {
    case UITouchTypePencil:
      return Pointer::Pencil;
    case UITouchTypeIndirectPointer:
      return Pointer::Trackpad;
    default:
      return Pointer::Finger;
  }
}

static int modifiers_of(UIGestureRecognizer *gr)
{
  int mods = 0;
  const UIKeyModifierFlags flags = gr.modifierFlags;
  if (flags & UIKeyModifierShift) {
    mods |= MOD_SHIFT;
  }
  if (flags & UIKeyModifierControl) {
    mods |= MOD_CTRL;
  }
  if (flags & UIKeyModifierAlternate) {
    mods |= MOD_ALT;
  }
  return mods;
}

static Touch touch_make(CanvasHost &host, UIGestureRecognizer *gr, UITouch *touch, CGPoint p)
{
  Touch t = {};
  t.pointer = pointer_of(touch);
  t.modifiers = modifiers_of(gr);
  t.region_px = region_px_from_point(p, host.view, *host.region());
  if (host.client && host.client->adapter) {
    t.view = math::transform_point(host.client->adapter->region_to_view(*host.region()), t.region_px);
  }
  t.pressure = (touch && touch.type == UITouchTypePencil && touch.maximumPossibleForce > 0.0) ?
                   float(touch.force / touch.maximumPossibleForce) :
                   1.0f;
  if (touch && touch.type == UITouchTypePencil) {
    t.tilt = float2(float(touch.altitudeAngle), float([touch azimuthAngleInView:host.view]));
  }
  t.timestamp = touch ? touch.timestamp : CACurrentMediaTime();
  host.last_touch = t;
  return t;
}

/** Development (`Documents/canvas_act_ms_<n>` "on"): how long after its touch a client's tap or
 * drag acted, one line each in `run/canvas_act_ms.txt` ("tap 4.2"), for F1's before/after measure
 * (`notes/editors-F1-node-gestures-1204.md`). */
static void act_ms_note(const char *what, const double touch_time)
{
  if (!SHARIT_DEV_SWITCH("canvas_act_ms_") || touch_time <= 0.0) {
    return;
  }
  NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
                       .firstObject;
  NSString *path = [docs stringByAppendingPathComponent:@"run/canvas_act_ms.txt"];
  NSString *line = [NSString stringWithFormat:@"%s %.2f\n", what,
                                              (CACurrentMediaTime() - touch_time) * 1000.0];
  NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
  if (fh == nil) {
    [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return;
  }
  [fh seekToEndOfFile];
  [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
  [fh closeFile];
}

/** Runs `fn` at once with the host's region in the context (and only while the host is alive),
 * for reading: what is under a touch, whether the client claims a drag (its own state). What may
 * change Blender is an act (`host_act`). */
static void host_read(CanvasHost *host, const FunctionRef<void(bContext &C)> fn)
{
  if (host == nullptr || door::context() == nullptr || host->client == nullptr) {
    return;
  }
  if (region_invalid_reason(host->win(), host->area(), host->region(), host->spacetype) != nullptr) {
    schedule_sync();
    return;
  }
  door::read(door::Where::at(host->place), [&](bContext *C) { fn(*C); });
}

/** Runs `fn`, an act of the host's client (one that may change Blender: a selection, an operator,
 * the view), through the door (`sharit_door.hh`): at the next main-loop tick, the loop woken, with
 * the host's region in the context and inside the door, in the order the acts were given. Dropped
 * when the host, its client or its region is gone by then. `fn` gets the host as it is then, and
 * copies what it needs of the touch (F1 step 2, 12-04). */
static void host_act(CanvasHost *host, std::function<void(bContext &C, CanvasHost &h)> fn)
{
  if (host == nullptr || host->client == nullptr || host->region() == nullptr) {
    return;
  }
  const uint64_t id = host->id;
  const CanvasClient *client = host->client.get();
  door::run(door::Where::at(host->place),
            [id, client, fn = std::move(fn)](bContext *C) {
              auto it = hosts().find(id);
              if (C == nullptr || it == hosts().end() || it->second->client.get() != client) {
                return;
              }
              CanvasHost &h = *it->second;
              if (region_invalid_reason(h.win(), h.area(), h.region(), h.spacetype) != nullptr) {
                return;
              }
              fn(*C, h);
            });
}

/* -------------------------------------------------------------------- */
/** \name Gestures handed to Blender
 *
 * A gesture the client gives to Blender's own tools (`GestureHandler::forward_to_blender`) goes to
 * GHOST's own touch-to-event path (`GHOST_iosForwardPointer`, GHOST_WindowIOS.mm), whole: the
 * cursor and left-button events the window's own touches make, so Blender's tools, keymaps and
 * modal operators work as on Blender's own region. The canvas only draws meanwhile. Generic: any
 * canvas client (the Image Editor's UV tools, node link drags, strip drags) can use it.
 * \{ */

/** Phases of `GHOST_iosForwardPointer`. */
enum ForwardPhase {
  FORWARD_BEGIN = 0,
  FORWARD_MOVE,
  FORWARD_END,
  FORWARD_CANCEL,
  FORWARD_TAP,
  /** A two-finger and a three-finger tap, as the window's own (`handleTap2F`, `handleTap3F`). */
  FORWARD_TAP_TWO_FINGERS,
  FORWARD_TAP_THREE_FINGERS,
  /** The window's double tap (TOUCH_DOUBLE_TAP) at the touch: the editor's keymap frames. */
  FORWARD_DOUBLE_TAP,
};

}  // namespace blender::ed::sharit::canvas

extern "C" bool GHOST_iosForwardPointer(
    int phase, double x_px, double y_px, bool pencil, float pressure, float tilt_x, float tilt_y);

namespace blender::ed::sharit::canvas {

/** A long press, as the client wants it: its own `long_press`, else its menu by name at the finger.
 * An act, through the door (`host_act`): it runs at the next tick, so it says only "queued" (or
 * "no canvas"). */
static std::string long_press_route(CanvasHost &host, const Touch &t)
{
  if (host.client == nullptr) {
    return "no canvas";
  }
  host_act(&host, [t](bContext &C, CanvasHost &h) {
    GestureHandler *g = h.client->gestures.get();
    if (g == nullptr) {
      return;
    }
    if (g->long_press(C, t)) {
      return;
    }
    if (const char *menu = g->menu_name(t)) {
      /* The menu opens where the finger is (Blender's menus mirrored natively by the popups). */
      wmWindow *win = CTX_wm_window(&C);
      if (win && win->runtime->eventstate) {
        win->runtime->eventstate->xy[0] = h.region()->winrct.xmin + int(t.region_px.x);
        win->runtime->eventstate->xy[1] = h.region()->winrct.ymin + int(t.region_px.y);
      }
      WM_menu_name_call(&C, menu, wm::OpCallContext::InvokeRegionWin);
    }
  });
  return "queued";
}

/** The canvas's accessibility elements now (see `CanvasClient::accessibility_list`). */
static NSArray *canvas_accessibility_elements(CanvasHost &host, UIView *container);

/** Places the frame strip and the status line clear of the Touch layout's views (below). */
static void canvas_interface_place(CanvasHost &host);

/** An operator of Blender's is running modally in the window (a G move started from a menu). */
static bool window_modal_operator_running(wmWindow *win)
{
  if (win == nullptr) {
    return false;
  }
  for (wmEventHandler &handler_base : win->runtime->modalhandlers) {
    if (handler_base.type == WM_HANDLER_TYPE_OP &&
        reinterpret_cast<wmEventHandler_Op *>(&handler_base)->op != nullptr)
    {
      return true;
    }
  }
  return false;
}

/** The modal operators running in the window (their addresses). */
static std::vector<const void *> window_modal_operators(wmWindow *win)
{
  std::vector<const void *> ops;
  if (win == nullptr) {
    return ops;
  }
  for (wmEventHandler &handler_base : win->runtime->modalhandlers) {
    if (handler_base.type == WM_HANDLER_TYPE_OP) {
      if (const wmOperator *op = reinterpret_cast<wmEventHandler_Op *>(&handler_base)->op) {
        ops.push_back(op);
      }
    }
  }
  return ops;
}

/** The touch in Blender's window pixels (bottom-left origin), with the modal offset. */
static float2 forward_window_px(const CanvasHost &host, const Touch &t)
{
  return float2(float(host.region()->winrct.xmin), float(host.region()->winrct.ymin)) + t.region_px +
         host.forward_offset;
}

/** Development: a modal operator's name and its "value" where it has one ("TRANSFORM_OT_translate
 * (93.1, 0, 0)"). */
static std::string trace_op(const wmOperator *op)
{
  if (op == nullptr || op->type == nullptr) {
    return "-";
  }
  std::string s = op->type->idname;
  if (op->ptr) {
    if (PropertyRNA *prop = RNA_struct_find_property(op->ptr, "value")) {
      if (RNA_property_type(prop) == PROP_FLOAT) {
        const int n = RNA_property_array_check(prop) ? RNA_property_array_length(op->ptr, prop) : 0;
        char buf[96] = "";
        if (n > 0 && n <= 4) {
          float v[4] = {0, 0, 0, 0};
          RNA_property_float_get_array(op->ptr, prop, v);
          snprintf(buf, sizeof(buf), " (%.1f, %.1f, %.1f)", v[0], n > 1 ? v[1] : 0.0f, n > 2 ? v[2] : 0.0f);
        }
        else if (n == 0) {
          snprintf(buf, sizeof(buf), " (%.2f)", RNA_property_float_get(op->ptr, prop));
        }
        s += buf;
      }
    }
  }
  return s;
}

static const char *trace_phase(const int phase)
{
  switch (phase) {
    case 0:
      return "begin (move, press)";
    case 1:
      return "move";
    case 2:
      return "end (move, release)";
    case 3:
      return "cancel (move, release)";
    case 4:
      return "tap (move, press, release)";
    case 7:
      return "double tap (move, TOUCH_DOUBLE_TAP)";
    default:
      return "?";
  }
}

/** Development: what Blender does after a gesture's release, every 20 ms for 1 s (`tries` left):
 * the modal operators, the event state, the last registered operator, folded when unchanged; and
 * how each operator that was running at the release ended. */
static void forward_trace_after(uint64_t key, std::vector<std::string> running_names,
                                std::vector<const void *> running, std::string last_sample, int tries)
{
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.02 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    auto it = hosts().find(key);
    if (it == hosts().end() || it->second->win() == nullptr) {
      return;
    }
    CanvasHost &host = *it->second;
    wmWindow *win = host.win();
    wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
    const int ms = int((CACurrentMediaTime() - host.forward_trace_t0) * 1000.0);
    std::string sample = "modal [";
    std::vector<const void *> now;
    for (wmEventHandler &handler_base : win->runtime->modalhandlers) {
      if (handler_base.type == WM_HANDLER_TYPE_OP) {
        if (const wmOperator *op = reinterpret_cast<wmEventHandler_Op *>(&handler_base)->op) {
          now.push_back(op);
          sample += (now.size() > 1 ? ", " : "") + trace_op(op);
        }
      }
    }
    sample += "]";
    if (const wmEvent *e = win->runtime->eventstate) {
      char buf[96];
      snprintf(buf, sizeof(buf), "; event %d/%d, prev %d/%d at %d,%d", int(e->type), int(e->val),
               int(e->prev_type), int(e->prev_val), e->xy[0], e->xy[1]);
      sample += buf;
    }
    const wmOperator *last = (wm && wm->runtime) ? wm->runtime->operators.last() : nullptr;
    sample += "; last registered " + trace_op(last);
    if (sample != last_sample) {
      host.forward_trace += " | +" + std::to_string(ms) + " ms: " + sample;
    }
    /* How the operators running at the release ended. */
    std::vector<const void *> still = running;
    for (size_t i = 0; i < still.size(); i++) {
      if (still[i] != nullptr && std::find(now.begin(), now.end(), still[i]) == now.end()) {
        const bool registered = last != nullptr && last->type && running_names[i] == last->type->idname;
        host.forward_trace += " | +" + std::to_string(ms) + " ms: " + running_names[i] +
                              (registered ? " finished (registered, " + trace_op(last) + ")" :
                                            " ended, not registered (cancelled, or an operator that "
                                            "does not register)");
        still[i] = nullptr;
      }
    }
    if (host.forward_trace.size() > 6000) {
      host.forward_trace.resize(6000);
      return;
    }
    if (tries > 0) {
      forward_trace_after(key, running_names, still, sample, tries - 1);
    }
  });
}

static bool forward_send(CanvasHost &host, const ForwardPhase phase, const Touch &t)
{
  if (host.win() == nullptr || host.region() == nullptr) {
    return false;
  }
  if (host.reach_ease_px > 0.0f) {
    /* A reach that is not carried: its shift goes with the finger's travel (by the farthest the
     * finger has been from where it went down, so it never comes back). */
    host.reach_ease_far = std::max(host.reach_ease_far,
                                   math::distance(t.region_px, host.reach_ease_start));
    host.forward_offset = host.reach_ease_from *
                          std::max(0.0f, 1.0f - host.reach_ease_far / host.reach_ease_px);
  }
  const float2 w = forward_window_px(host, t);
  /* GHOST's coordinates: the view's pixels from the top (the inverse of the window manager's
   * `wm_cursor_position_from_ghost_client_coords`). */
  const double x = w.x, y = double(host.win()->sizey - 1) - w.y;
  const bool pencil = t.pointer == Pointer::Pencil;
  float tilt_x = 0.0f, tilt_y = 0.0f;
  if (pencil) {
    /* As GHOST's own Pencil path: altitude and azimuth to -1..1 tilts. */
    tilt_x = sinf(t.tilt.y) * cosf(t.tilt.x);
    tilt_y = -cosf(t.tilt.y) * cosf(t.tilt.x);
  }
  host.forward_last = t;
  if (SHARIT_DEV_SWITCH("sharit_forward_trace_")) {
    /* Development: each forwarded call (the gesture's start begins a new trace). */
    if (phase == FORWARD_BEGIN || (phase == FORWARD_TAP && !host.forwarding) || host.forward_trace.empty()) {
      host.forward_trace.clear();
      host.forward_trace_t0 = CACurrentMediaTime();
    }
    char buf[128];
    snprintf(buf, sizeof(buf), "%s+%d ms: %s at %.0f,%.0f", host.forward_trace.empty() ? "" : " | ",
             int((CACurrentMediaTime() - host.forward_trace_t0) * 1000.0), trace_phase(int(phase)), w.x, w.y);
    host.forward_trace += buf;
  }
  /* What Blender's tool draws meanwhile (a gesture, a transform's lines) is drawn by the canvas,
   * which only draws when its region does: redraw it with each step. */
  ED_region_tag_redraw(host.region());
  return GHOST_iosForwardPointer(int(phase), x, y, pencil, pencil ? t.pressure : 1.0f, tilt_x, tilt_y);
}

/** A tap handed to Blender with the tap's Shift, Ctrl and Alt held in GHOST for it (as the puck's
 * latched keys are, `setGamepadModifierKeys`), so Blender's Shift-click extends; then the puck's own
 * state put back. */
static bool forward_tap(CanvasHost &host, const Touch &t)
{
  const bool held = t.modifiers != 0;
  if (held) {
    GHOST_ISystem::setGamepadModifierKeys(
        (t.modifiers & MOD_SHIFT) != 0, (t.modifiers & MOD_CTRL) != 0, (t.modifiers & MOD_ALT) != 0);
  }
  const bool sent = forward_send(host, FORWARD_TAP, t);
  if (held) {
    const SKModifierFlags m = SKModifiers.shared.active;
    GHOST_ISystem::setGamepadModifierKeys(
        (m & SKModifierShift) != 0, (m & SKModifierCtrl) != 0, (m & SKModifierAlt) != 0);
  }
  return sent;
}

/** A finger's reach: half of Apple's 44-point target, SHARiT's finger zone on editor edges. */
static const float k_finger_reach_pt = 22.0f;

static float finger_reach_px(const CanvasHost &host)
{
  const rcti vis = canvas_visible_rect(host.region());
  const CGFloat width_pt = host.view != nil ? host.view.bounds.size.width : 0.0;
  const float px_per_pt = width_pt > 0.0 ? float(CGFloat(BLI_rcti_size_x(&vis) + 1) / width_pt) :
                                           2.0f;
  return k_finger_reach_pt * px_per_pt;
}

/**
 * What puts a finger's gesture on the thing it means to touch (`GestureHandler::finger_reach`): the
 * offset from the touch to that thing, for the whole gesture. Zero for the Pencil and a pointer
 * (they are exact), with Ctrl held (Blender's "add here"), and when the client names nothing.
 */
static float2 finger_reach_offset(CanvasHost &host, const Touch &t)
{
  host.reach_last = float2(0.0f);
  host.reach_last_eased = false;
  host.reach_end_last = float2(0.0f);
  if (t.pointer != Pointer::Finger || (t.modifiers & MOD_CTRL) || host.win() == nullptr) {
    return float2(0.0f);
  }
  if (host.win()->runtime->eventstate && (host.win()->runtime->eventstate->modifier & KM_CTRL)) {
    return float2(0.0f);
  }
  const float reach_px = finger_reach_px(host);
  float2 at = t.region_px;
  bool found = false;
  host_read(&host, [&](bContext &C) {
    found = host.client->gestures && host.client->gestures->finger_reach(C, t, reach_px, at);
  });
  if (!found || math::distance(at, t.region_px) > reach_px) {
    return float2(0.0f);
  }
  host.reach_last = at - t.region_px;
  return host.reach_last;
}

/**
 * The input table's answer (`wm_ios_input_table.cc`, F4 step 3) for a gesture that starts at
 * \a t: a #GHOST_TIOSInputAction, or -1 when the client has not learned to say what is under a
 * touch (`GestureHandler::under`; the host's older rule holds for it).
 */
static int table_action(CanvasHost &host, const Touch &t, const int gesture)
{
  Under under = Under::Unconverted;
  host_read(&host, [&](bContext &C) {
    if (host.client->gestures) {
      under = host.client->gestures->under(C, t);
    }
  });
  eWM_IOSRegionKind kind = WM_IOS_REGION_OTHER;
  switch (under) {
    case Under::Unconverted:
      return -1;
    case Under::List:
      kind = WM_IOS_REGION_CANVAS_LIST;
      break;
    case Under::Empty:
      /* What a finger's reach finds (`GestureHandler::finger_reach`) is an item it touches. */
      kind = (t.pointer == Pointer::Finger && finger_reach_offset(host, t) != float2(0.0f)) ?
                 WM_IOS_REGION_CANVAS_ITEM :
                 WM_IOS_REGION_CANVAS_EMPTY;
      break;
    case Under::Item:
      kind = WM_IOS_REGION_CANVAS_ITEM;
      break;
    case Under::Paint:
      kind = WM_IOS_REGION_CANVAS_PAINT;
      break;
  }
  const int tool = ED_sharit_running_tool_kind(host.win());
  if (tool == 0 && (kind == WM_IOS_REGION_CANVAS_EMPTY || kind == WM_IOS_REGION_CANVAS_ITEM ||
                    kind == WM_IOS_REGION_CANVAS_PAINT) &&
      window_modal_operator_running(host.win()))
  {
    /* A modal operator the running-tool list does not know (an add-on's, a script's): what is
     * under the touch says nothing about what the operator wants, so the older rule holds (the
     * drag goes to Blender, the cursor moving on from where it is: `forward_begin`). */
    return -1;
  }
  const eWM_IOSInputState state = (tool == 0) ? WM_IOS_INPUT_IDLE :
                                  (tool == 2) ? WM_IOS_INPUT_TOOL_POINT :
                                                WM_IOS_INPUT_TOOL_VALUE;
  /* The Pencil's rows are the mouse's: a pointer's click and drag are read by them too. */
  const int pointer = (t.pointer == Pointer::Finger) ? GHOST_kIOSPointerFinger :
                                                       GHOST_kIOSPointerPencil;
  return WM_ios_input_action(pointer, gesture, kind, state, false);
}

/** Starts handing a one-finger or Pencil drag to Blender: when the client wants it, or
 * (\a decided) when the input table said so. */
static bool forward_begin(CanvasHost &host,
                          const Touch &start,
                          const Touch &now,
                          const bool decided = false)
{
  bool want = decided;
  if (!want) {
    host_read(&host, [&](bContext & /*C*/) {
      want = host.client->gestures && host.client->gestures->forward_to_blender(start);
    });
  }
  if (!want) {
    return false;
  }
  host.forward_offset = float2(0.0f);
  host.reach_ease_px = 0.0f;
  host.reach_last_eased = false;
  host.reach_end_last = float2(0.0f);
  host.forward_modal = window_modal_operator_running(host.win());
  host.forward_ops_before = window_modal_operators(host.win());
  if (host.forward_modal) {
    /* The cursor goes on from where Blender has it, as a mouse would (no jump to the finger). */
    if (host.win()->runtime->eventstate) {
      const float2 cursor(float(host.win()->runtime->eventstate->xy[0]),
                          float(host.win()->runtime->eventstate->xy[1]));
      host.forward_offset = cursor - forward_window_px(host, start);
    }
    host.forwarding = forward_send(host, FORWARD_MOVE, start);
  }
  else {
    /* A finger starts on what it means to touch, and the gesture keeps that offset. */
    host.forward_offset = finger_reach_offset(host, start);
    if (host.forward_offset != float2(0.0f)) {
      bool carries = true;
      host_read(&host, [&](bContext &C) {
        carries = host.client->gestures->finger_reach_carries(C, start);
      });
      if (!carries) {
        host.reach_ease_from = host.forward_offset;
        host.reach_ease_start = start.region_px;
        host.reach_ease_far = 0.0f;
        host.reach_ease_px = finger_reach_px(host);
        host.reach_last_eased = true;
      }
    }
    host.forwarding = forward_send(host, FORWARD_BEGIN, start);
  }
  if (host.forwarding) {
    forward_send(host, FORWARD_MOVE, now);
  }
  return host.forwarding;
}

/**
 * After a finger's handed-over drag ended: an operator of Blender's that began during the gesture
 * and is still running once Blender has taken the release (a translate, which confirms on release
 * only with the preference USER_RELEASECONFIRM, off by default: transform_generics.cc) gets the
 * click a mouse user gives to confirm it, at the release's place, as for an operator that was
 * running before the touch. An operator that was running before the gesture is left as it is.
 * Looks every 50 ms (Blender takes GHOST's events in its own loop) until the release is taken,
 * for at most 1 s; nothing when a new gesture began meanwhile or the canvas is gone.
 */
static void forward_lift_confirm(uint64_t key,
                                 const Touch t,
                                 const float2 offset,
                                 const std::vector<const void *> before,
                                 const int tries)
{
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    auto it = hosts().find(key);
    if (it == hosts().end() || it->second->forwarding || it->second->win() == nullptr ||
        !host_region_alive(*it->second))
    {
      return;
    }
    CanvasHost &host = *it->second;
    wmWindow *win = host.win();
    /* The release taken: Blender's queue empty and its cursor at the release's place. */
    const float2 w = float2(float(host.region()->winrct.xmin), float(host.region()->winrct.ymin)) +
                     t.region_px + offset;
    const bool taken = BLI_listbase_is_empty(&win->runtime->event_queue) && win->runtime->eventstate &&
                       std::abs(win->runtime->eventstate->xy[0] - int(w.x)) <= 1 &&
                       std::abs(win->runtime->eventstate->xy[1] - int(w.y)) <= 1;
    if (!taken) {
      if (tries > 0) {
        forward_lift_confirm(key, t, offset, before, tries - 1);
      }
      else {
        host.forward_lift_trace = "lift: release not taken in 1 s";
      }
      return;
    }
    const wmOperator *began = nullptr;
    for (wmEventHandler &handler_base : win->runtime->modalhandlers) {
      if (handler_base.type == WM_HANDLER_TYPE_OP) {
        const wmOperator *op = reinterpret_cast<wmEventHandler_Op *>(&handler_base)->op;
        if (op && std::find(before.begin(), before.end(), op) == before.end()) {
          began = op;
          break;
        }
      }
    }
    if (began == nullptr) {
      host.forward_lift_trace = "lift: no operator left running";
      return;
    }
    host.forward_lift_trace = std::string("lift: confirmed ") + (began->type ? began->type->idname : "?");
    host.forward_offset = offset;
    forward_send(host, FORWARD_TAP, t);
    host.forward_offset = float2(0.0f);
  });
}

/** Ends a handed-over drag: the release (a click when an operator was already running), for an
 * end and a cancel alike, so no operator of Blender's is left waiting for it. */
static void forward_end(CanvasHost &host, const Touch &t, const bool cancelled)
{
  if (!host.forwarding) {
    return;
  }
  host.reach_end_last = float2(0.0f);
  if (!cancelled && !host.forward_modal && t.pointer == Pointer::Finger) {
    /* A reach for the drop: one more move to the place the client names, the release there. */
    const float reach_px = finger_reach_px(host);
    float2 at = t.region_px;
    bool found = false;
    host_read(&host, [&](bContext &C) {
      found = host.client->gestures && host.client->gestures->finger_reach_end(C, t, reach_px, at);
    });
    if (found && math::distance(at, t.region_px) <= reach_px) {
      host.reach_ease_px = 0.0f;
      host.forward_offset = at - t.region_px;
      host.reach_end_last = host.forward_offset;
      forward_send(host, FORWARD_MOVE, t);
    }
  }
  std::vector<std::string> trace_names;
  std::vector<const void *> trace_running;
  if (SHARIT_DEV_SWITCH("sharit_forward_trace_") && host.win()) {
    /* Development: the operators running at the release, before it is taken. */
    for (wmEventHandler &handler_base : host.win()->runtime->modalhandlers) {
      if (handler_base.type == WM_HANDLER_TYPE_OP) {
        if (const wmOperator *op = reinterpret_cast<wmEventHandler_Op *>(&handler_base)->op) {
          trace_running.push_back(op);
          trace_names.push_back(op->type ? op->type->idname : "?");
          host.forward_trace += " | at the release: " + trace_op(op);
        }
      }
    }
  }
  forward_send(host,
               host.forward_modal ? FORWARD_TAP : (cancelled ? FORWARD_CANCEL : FORWARD_END),
               t);
  if (SHARIT_DEV_SWITCH("sharit_forward_trace_") && host.region() != nullptr) {
    forward_trace_after(host.id, trace_names, trace_running, std::string(), 50);
  }
  if (!cancelled && !host.forward_modal && t.pointer == Pointer::Finger && host.region() != nullptr) {
    /* "Lift finishes it" (the user's choice): an operator the gesture started is confirmed. */
    host.forward_lift_trace.clear();
    forward_lift_confirm(host.id, t, host.forward_offset, host.forward_ops_before, 20);
  }
  host.forward_ops_before.clear();
  host.forwarding = false;
  host.forward_modal = false;
  host.forward_offset = float2(0.0f);
  host.reach_ease_px = 0.0f;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Stepping aside for Blender's popups
 * \{ */

/** The canvas view is out of sight for one of Blender's popups: the overlay's give-way set the
 * view's alpha to 0 (a popup over it in the main window) or hid the whole overlay window. */
static bool view_aside(SHCanvasView *view)
{
  return view != nil && (view.alpha < 0.01 || view.window == nil || view.window.hidden);
}

/**
 * The give-way hides and shows the canvas view outside any region draw, and the host only learns
 * of it when its region draws (`region_draw` then returns false and Blender draws the editor
 * itself, or draws the canvas again). Nothing else asks for that draw: until 11-23 the editor
 * under a popup stayed empty until something happened to redraw it (found by the node canvas on
 * the device: its first key typed). So when the view's state differs from the one the region was
 * last tagged for, tag the region and wake Blender's loop. Called from the view when its alpha
 * crosses over (at once), and from a 0.2 s watch (the whole overlay hidden, and a safety net).
 */
static void host_aside_check(CanvasHost *host)
{
  if (host == nullptr || host->view == nil || host->region() == nullptr) {
    return;
  }
  const bool aside = view_aside(host->view);
  if (aside == host->aside_tagged) {
    return;
  }
  if (region_invalid_reason(host->win(), host->area(), host->region(), host->spacetype) != nullptr) {
    schedule_sync();
    return;
  }
  host->aside_tagged = aside;
  /* While the canvas is out of sight the region is Blender's to show: the window's drawing
   * leaves a region marked native alone (the dock glass skips it: the native view covers it), so
   * with the mark kept, Blender's drawing of the editor never reached the screen under a popup
   * (found by the Image popup check on the device, 11-23). The mark comes back with the canvas. */
  frame_region_native_set(host->region(), !aside);
  ED_region_tag_redraw(host->region());
  WM_main_add_notifier(NC_WINDOW, nullptr);
}

static bool g_aside_watch = false;

/** Looks at every canvas each 0.2 s while there is one: the validity pass, then `host_aside_check`. */
static void aside_watch_start()
{
  if (g_aside_watch) {
    return;
  }
  g_aside_watch = true;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.2 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{
                   g_aside_watch = false;
                   /* Canvases whose region is gone or changed go first (an area turned into
                    * another editor: nothing of the canvas draws again to notice it). */
                   if (door::context() != nullptr) {
                     canvas_hosts_sync(*door::context());
                   }
                   bool any = false;
                   for (auto &item : hosts()) {
                     if (item.second->view != nil) {
                       any = true;
                       host_aside_check(item.second.get());
                     }
                   }
                   if (any) {
                     aside_watch_start();
                   }
                 });
}

/** \} */

}  // namespace blender::ed::sharit::canvas

/**
 * The one-finger drag recognizer. It also keeps the Apple Pencil's samples between two actions:
 * the Pencil reports at 240 Hz and UIKit coalesces the samples between two display frames, so a
 * stroke handed to Blender (a paint stroke, S3) gets every one of them, as GHOST's own recognizer
 * gives them to Blender's tools elsewhere (`GHOSTUIPanGestureRecognizer`).
 */
@interface SHCanvasDragRecognizer : UIPanGestureRecognizer
/** The Pencil samples since the last call, oldest first (nil when there are none). */
- (NSArray<UITouch *> *)takePencilSamples;
@end

@implementation SHCanvasDragRecognizer {
  NSMutableArray<UITouch *> *_pencilSamples;
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  /* Before the action runs (from super): the samples of this very event. */
  for (UITouch *touch in touches) {
    if (touch.type != UITouchTypePencil) {
      continue;
    }
    NSArray<UITouch *> *coalesced = [event coalescedTouchesForTouch:touch];
    if (coalesced.count > 0) {
      if (_pencilSamples == nil) {
        _pencilSamples = [NSMutableArray array];
      }
      [_pencilSamples addObjectsFromArray:coalesced];
    }
  }
  [super touchesMoved:touches withEvent:event];
}

- (NSArray<UITouch *> *)takePencilSamples
{
  NSArray<UITouch *> *samples = _pencilSamples;
  _pencilSamples = nil;
  return samples;
}

- (void)reset
{
  _pencilSamples = nil;
  [super reset];
}

@end

@implementation SHCanvasStatus
- (instancetype)init
{
  self = [super initWithStyle:SKGlassStyleRegular shape:SKGlassShapeCapsule];
  if (self) {
    _label = [[UILabel alloc] init];
    _label.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
    _label.textColor = UIColor.labelColor;
    _label.lineBreakMode = NSLineBreakByTruncatingTail;
    _label.translatesAutoresizingMaskIntoConstraints = NO;
    [self.contentView addSubview:_label];
    [NSLayoutConstraint activateConstraints:@[
      [_label.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
      [_label.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
      [_label.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:8],
      [_label.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8],
    ]];
    self.userInteractionEnabled = NO;
    self.hidden = YES;
  }
  return self;
}
@end

/** One accessibility element of a canvas: VoiceOver's double tap taps its middle (region px). */
@interface SHCanvasA11yElement : UIAccessibilityElement
@property(nonatomic) float tapX;
@property(nonatomic) float tapY;
/** Its canvas's host by number (F2: never the region's address). */
@property(nonatomic) uint64_t hostId;
@end

@implementation SHCanvasA11yElement
- (BOOL)accessibilityActivate
{
  ARegion *region = blender::ed::sharit::canvas::host_region_of(self.hostId);
  if (region == nullptr) {
    return NO;
  }
  /* (dev_tap is the routing a real tap takes: the client's tap first, else Blender's click.) */
  blender::ed::sharit::canvas::dev_tap(*region, blender::float2(self.tapX, self.tapY), 0);
  return YES;
}
@end

@implementation SHCanvasView {
  SHCanvasDragRecognizer *_drag;
  UIPanGestureRecognizer *_pan2;
  UIPinchGestureRecognizer *_pinch;
  UITapGestureRecognizer *_tap;
  UITapGestureRecognizer *_tap2;
  UITapGestureRecognizer *_tap3;
  UITapGestureRecognizer *_doubleTap2;
  UILongPressGestureRecognizer *_longPress;
  UIHoverGestureRecognizer *_hover;
  UITouch *_lastTouch;
  /** Each recognizer's own touch and where it landed: a second touch arriving in the middle of
   * a gesture (a finger while the Pencil draws) must not change whose gesture it is. */
  NSMapTable<UIGestureRecognizer *, UITouch *> *_touchOf;
  NSMapTable<UIGestureRecognizer *, NSValue *> *_downOf;
}

- (BOOL)isAccessibilityElement
{
  return NO;
}

/** The host, only while its region is there now. A host finds its region by name each time (F2,
 * `keys::Place`), and goes on the validity pass's next turn when the name finds nothing (the
 * window shows another screen, the editor is gone): a touch, a hover or VoiceOver reaching the
 * view meanwhile gets no host, and the pass is asked for at once. (Batch F, 12-04: a tap read
 * the null region in `touch_make`, a crash.) */
- (CanvasHost *)liveHost
{
  CanvasHost *host = self.host;
  if (host == nullptr) {
    return nullptr;
  }
  if (host->region() == nullptr) {
    schedule_sync();
    return nullptr;
  }
  return host;
}

/** A canvas without its region takes no touch: it goes to what is under it (Blender's window),
 * as if the canvas were already gone. */
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  if ([self liveHost] == nullptr) {
    return NO;
  }
  return [super pointInside:point withEvent:event];
}

/** VoiceOver: the client's things on the canvas (`CanvasClient::accessibility_list`), asked each
 * time VoiceOver looks; else the canvas as one element named after its editor. The host's own
 * native views (the strip, the status line, overlay views) are subviews and speak for
 * themselves after these. */
- (NSArray *)accessibilityElements
{
  CanvasHost *host = [self liveHost];
  NSMutableArray *elements = [NSMutableArray array];
  if (host != nullptr) {
    [elements addObjectsFromArray:canvas_accessibility_elements(*host, self)];
  }
  for (UIView *sub in self.subviews) {
    if (!sub.hidden && sub.alpha >= 0.01) {
      [elements addObject:sub];
    }
  }
  return elements;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  /* The canvas changed size: its strip and status line take their places again. */
  if (self.host != nullptr) {
    canvas_interface_place(*self.host);
  }
}

+ (Class)layerClass
{
  return [CAMetalLayer class];
}

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.multipleTouchEnabled = YES;
    CAMetalLayer *layer = (CAMetalLayer *)self.layer;
    /* As the main window's layer (GHOST_ContextIOS.mm): extended sRGB, half floats. */
    layer.pixelFormat = MTLPixelFormatRGBA16Float;
    layer.wantsExtendedDynamicRangeContent = YES;
    CGColorSpaceRef colorspace = CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB);
    layer.colorspace = colorspace;
    CGColorSpaceRelease(colorspace);
    layer.framebufferOnly = NO;
    layer.opaque = YES;
    layer.device = MTLCreateSystemDefaultDevice();

    _canvasContainer = [[UIView alloc] initWithFrame:self.bounds];
    _canvasContainer.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                        UIViewAutoresizingFlexibleHeight;
    _canvasContainer.backgroundColor = UIColor.clearColor;
    /* Views in the editor's 2D space never draw outside the region's visible rectangle (a tall
     * node body ran on below the node editor, over what lies under the region; 2026-11-23). */
    _canvasContainer.clipsToBounds = YES;
    [self addSubview:_canvasContainer];

    _drag = [[SHCanvasDragRecognizer alloc] initWithTarget:self action:@selector(onDrag:)];
    _drag.minimumNumberOfTouches = 1;
    _drag.maximumNumberOfTouches = 1;
    _drag.delegate = self;
    [self addGestureRecognizer:_drag];

    _pan2 = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPan2:)];
    _pan2.minimumNumberOfTouches = 2;
    _pan2.maximumNumberOfTouches = 2;
    _pan2.allowedScrollTypesMask = UIScrollTypeMaskAll;
    _pan2.delegate = self;
    [self addGestureRecognizer:_pan2];

    _pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(onPinch:)];
    _pinch.delegate = self;
    [self addGestureRecognizer:_pinch];

    _tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onTap:)];
    _tap.delegate = self;
    [self addGestureRecognizer:_tap];

    _doubleTap2 = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                          action:@selector(onDoubleTap2:)];
    _doubleTap2.numberOfTouchesRequired = 2;
    _doubleTap2.numberOfTapsRequired = 2;
    [self addGestureRecognizer:_doubleTap2];

    _tap2 = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onTap2:)];
    _tap2.numberOfTouchesRequired = 2;
    [_tap2 requireGestureRecognizerToFail:_doubleTap2];
    [self addGestureRecognizer:_tap2];

    _tap3 = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onTap3:)];
    _tap3.numberOfTouchesRequired = 3;
    [self addGestureRecognizer:_tap3];

    _longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                               action:@selector(onLongPress:)];
    _longPress.delegate = self;
    [self addGestureRecognizer:_longPress];
    [_tap requireGestureRecognizerToFail:_longPress];

    _hover = [[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(onHover:)];
    [self addGestureRecognizer:_hover];
  }
  return self;
}

/** The overlay's give-way hides the canvas under one of Blender's popups by its alpha, and brings
 * it back the same way: the region must draw now (Blender's own drawing, or the canvas again). */
- (void)setAlpha:(CGFloat)alpha
{
  const BOOL was_aside = self.alpha < 0.01;
  [super setAlpha:alpha];
  if (was_aside != (alpha < 0.01)) {
    host_aside_check(self.host);
  }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr shouldReceiveTouch:(UITouch *)touch
{
  _lastTouch = touch;
  if (_touchOf == nil) {
    _touchOf = [NSMapTable weakToStrongObjectsMapTable];
    _downOf = [NSMapTable weakToStrongObjectsMapTable];
  }
  /* The first touch of a gesture is the recognizer's (asked again for each further touch
   * while that one is still down). */
  {
    UITouch *own = [_touchOf objectForKey:gr];
    const bool own_is_down = own != nil && own != touch &&
                             ELEM(own.phase, UITouchPhaseBegan, UITouchPhaseMoved,
                                  UITouchPhaseStationary);
    if (!own_is_down) {
      [_touchOf setObject:touch forKey:gr];
      [_downOf setObject:[NSValue valueWithCGPoint:[touch locationInView:self]] forKey:gr];
    }
  }
  /* A touch on the frame strip is the strip's (only the strip: clients' own overlay views keep
   * behaving as they did). */
  if (self.host != nullptr) {
    UIView *strip = self.host->strip_view;
    if (strip != nil && !strip.hidden &&
        [strip pointInside:[touch locationInView:strip] withEvent:nil])
    {
      return NO;
    }
    /* A control among the client's overlay views (the node editor's tool strip) takes its own
     * touches: a canvas recognizer would otherwise end the tap as the canvas's (a tap on empty
     * canvas) and cancel the control's tracking, so its choice never changed (12-04). UIKit spares
     * its own controls so; the kit's are custom controls. */
    for (UIView *v = touch.view; v != nil && v != self; v = v.superview) {
      if (![v isKindOfClass:UIControl.class]) {
        continue;
      }
      for (UIView *overlay : self.host->overlay_views) {
        if (v == overlay || [v isDescendantOfView:overlay]) {
          return NO;
        }
      }
      break;
    }
  }
  /* Canvas views first: a touch on one of them (that it claims) isn't the canvas's. */
  UIView *hit = [_canvasContainer hitTest:[touch locationInView:_canvasContainer] withEvent:nil];
  if (hit != nil && hit != _canvasContainer) {
    if ([hit conformsToProtocol:@protocol(SKCanvasHitPolicy)]) {
      id<SKCanvasHitPolicy> policy = (id<SKCanvasHitPolicy>)hit;
      return ![policy sk_canvasClaimsTouchAt:[touch locationInView:hit]];
    }
    return NO;
  }
  return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b
{
  /* Two-finger pan and pinch together (pan while zooming). */
  return (a == _pan2 && b == _pinch) || (a == _pinch && b == _pan2);
}

/** The touch a recognizer's gesture is made with (the last one seen when it is not known). */
- (UITouch *)touchOf:(UIGestureRecognizer *)gr
{
  UITouch *touch = [_touchOf objectForKey:gr];
  return touch != nil ? touch : _lastTouch;
}

- (void)onDrag:(UIPanGestureRecognizer *)gr
{
  CanvasHost *host = [self liveHost];
  if (host == nullptr) {
    return;
  }
  const CGPoint p = [gr locationInView:self];
  /* The Pencil's samples since the last action (taken every time, so none is sent late). */
  NSArray<UITouch *> *samples = [_drag takePencilSamples];
  const Touch t = touch_make(*host, gr, [self touchOf:gr], p);
  switch (gr.state) {
    case UIGestureRecognizerStateBegan: {
      host->drag_claimed = false;
      host->drag_panning = false;
      /* Claimed at the touch's start point, not where the drag was recognized. */
      /* UIKit counts its translation from where it knew the drag, about 10 points on: the
       * landing point noted when the touch arrived is the start (UIKit's when it is not this
       * gesture's). */
      CGPoint start = CGPointMake(p.x - [gr translationInView:self].x,
                                  p.y - [gr translationInView:self].y);
      if (NSValue *down = [_downOf objectForKey:gr]) {
        const CGPoint d = down.CGPointValue;
        if (hypot(d.x - start.x, d.y - start.y) < 40.0) {
          start = d;
        }
      }
      const Touch ts = touch_make(*host, gr, [self touchOf:gr], start);
      /* The input table decides, where the client says what is under the touch. */
      const int action = table_action(*host, ts, GHOST_kIOSGestureDrag);
      if (action >= 0) {
        switch (action) {
          case GHOST_kIOSInputLeftDrag:
          case GHOST_kIOSInputLeftDragAndPan:
          case GHOST_kIOSInputRelativeMove:
          case GHOST_kIOSInputCursorDrag:
            /* Blender's events (while a tool runs the cursor goes on from where it is). */
            forward_begin(*host, ts, t, true);
            break;
          case GHOST_kIOSInputPanOneFinger:
          case GHOST_kIOSInputPanTwoFingers:
            host->drag_panning = true;
            break;
          default:
            break;
        }
        host->drag_last = p;
        break;
      }
      /* Blender's own tools first, when the client hands the gesture over. */
      if (forward_begin(*host, ts, t)) {
        host->drag_last = p;
        break;
      }
      /* Whether the client claims the drag: its own state, read at once (the touch's routing
       * hangs on it); the drag's steps are acts, through the door. */
      host_read(host, [&](bContext &C) {
        host->drag_claimed = host->client->gestures &&
                             host->client->gestures->drag_claim(C, ts);
      });
      if (host->drag_claimed) {
        host_act(host, [ts, t](bContext &C, CanvasHost &h) {
          if (h.client->gestures) {
            act_ms_note("drag", t.timestamp);
            h.client->gestures->drag(C, DragPhase::Began, ts);
            h.client->gestures->drag(C, DragPhase::Moved, t);
          }
        });
      }
      host->drag_panning = !host->drag_claimed && host->client &&
                           (host->client->gestures == nullptr ||
                            host->client->gestures->drag_empty_pans);
      host->drag_last = p;
      break;
    }
    case UIGestureRecognizerStateChanged:
      if (host->forwarding) {
        /* Every Pencil sample of this frame, in order (the last one is this action's own point);
         * a finger has one point per frame. */
        if (samples.count > 1) {
          for (UITouch *sample in samples) {
            forward_send(*host,
                         FORWARD_MOVE,
                         touch_make(*host, gr, sample, [sample preciseLocationInView:self]));
          }
        }
        else {
          forward_send(*host, FORWARD_MOVE, t);
        }
      }
      else if (host->drag_claimed) {
        /* Every move its own act, none merged: a stroke keeps every point. */
        host_act(host, [t](bContext &C, CanvasHost &h) {
          if (h.client->gestures) {
            act_ms_note("drag", t.timestamp);
            h.client->gestures->drag(C, DragPhase::Moved, t);
          }
        });
      }
      else if (host->drag_panning) {
        const float2 a = region_px_from_point(host->drag_last, self, *host->region());
        const float2 b = region_px_from_point(p, self, *host->region());
        const float2 delta = b - a;
        host_act(host, [delta](bContext &C, CanvasHost &h) {
          if (h.client->adapter) {
            h.client->adapter->pan(C, *h.region(), delta);
          }
          canvas_views_place(h);
        });
      }
      host->drag_last = p;
      break;
    case UIGestureRecognizerStateEnded:
    case UIGestureRecognizerStateCancelled:
    case UIGestureRecognizerStateFailed:
      if (host->forwarding) {
        forward_end(*host, t, gr.state != UIGestureRecognizerStateEnded);
      }
      else if (host->drag_claimed) {
        const DragPhase phase = gr.state == UIGestureRecognizerStateEnded ? DragPhase::Ended :
                                                                            DragPhase::Cancelled;
        host_act(host, [t, phase](bContext &C, CanvasHost &h) {
          if (h.client->gestures) {
            act_ms_note("drag_end", t.timestamp);
            h.client->gestures->drag(C, phase, t);
          }
        });
      }
      host->drag_claimed = false;
      host->drag_panning = false;
      break;
    default:
      break;
  }
}

- (void)onPan2:(UIPanGestureRecognizer *)gr
{
  CanvasHost *host = [self liveHost];
  if (host == nullptr) {
    return;
  }
  const CGPoint p = [gr translationInView:self];
  if (gr.state == UIGestureRecognizerStateBegan) {
    host->pan2_last = CGPointZero;
    /* A second finger ends a handed-over gesture (its release, so nothing is left waiting). */
    forward_end(*host, host->forward_last, true);
  }
  if (ELEM(gr.state, UIGestureRecognizerStateBegan, UIGestureRecognizerStateChanged)) {
    const CGSize vis_px = canvas_drawable_size(host->region());
    const CGFloat sx = self.bounds.size.width > 0 ? vis_px.width / self.bounds.size.width : 1.0;
    const CGFloat sy = self.bounds.size.height > 0 ? vis_px.height / self.bounds.size.height : 1.0;
    const float2 d = float2(float((p.x - host->pan2_last.x) * sx),
                            float(-(p.y - host->pan2_last.y) * sy));
    host->pan2_last = p;
    host_act(host, [d](bContext &C, CanvasHost &h) {
      if (h.client->adapter) {
        h.client->adapter->pan(C, *h.region(), d);
      }
      canvas_views_place(h);
    });
  }
}

- (void)onPinch:(UIPinchGestureRecognizer *)gr
{
  CanvasHost *host = [self liveHost];
  if (host == nullptr) {
    return;
  }
  if (gr.state == UIGestureRecognizerStateBegan) {
    host->pinch_last = 1.0;
    forward_end(*host, host->forward_last, true);
  }
  if (ELEM(gr.state, UIGestureRecognizerStateBegan, UIGestureRecognizerStateChanged)) {
    const CGFloat factor = gr.scale / MAX(host->pinch_last, 1e-6);
    host->pinch_last = gr.scale;
    const float2 about = region_px_from_point([gr locationInView:self], self, *host->region());
    const float zoom = float(factor);
    host_act(host, [zoom, about](bContext &C, CanvasHost &h) {
      if (h.client->adapter) {
        h.client->adapter->zoom(C, *h.region(), zoom, about);
      }
      canvas_views_place(h);
    });
  }
}

- (void)onTap:(UITapGestureRecognizer *)gr
{
  CanvasHost *host = [self liveHost];
  if (host == nullptr || gr.state != UIGestureRecognizerStateEnded) {
    return;
  }
  UITouch *touch = [self touchOf:gr];
  const CGPoint at = [gr locationInView:self];
  const Touch t = touch_make(*host, gr, touch, at);
  /* A second tap close by in time and place, as the window times it (`handleTap`: 0.35 s,
   * 40 points; by when the finger lifted, so Blender held for a moment by the first tap does not
   * turn a double tap into two taps). The table says what it is where the client says what is
   * under it (the master's decision 12-03): on empty content the window's double tap, which the
   * editor's keymap answers with its View All; on an item or a list row Blender's double click.
   * With no row it is a tap. */
  const double now = (touch != nil && touch.timestamp > 0.0) ? touch.timestamp :
                                                              CACurrentMediaTime();
  const bool second = host->tap_last_time > 0.0 && now - host->tap_last_time < 0.35 &&
                      hypot(at.x - host->tap_last_point.x, at.y - host->tap_last_point.y) < 40.0;
  if (second) {
    host->tap_last_time = 0.0;
    const int twice = table_action(*host, t, GHOST_kIOSGestureDoubleTap);
    if (twice == GHOST_kIOSInputDoubleTap) {
      forward_send(*host, FORWARD_DOUBLE_TAP, t);
      return;
    }
    if (twice == GHOST_kIOSInputLeftClick && host->tap_last_to_blender) {
      /* On an item whose first tap was Blender's click: one more click, which Blender reads as
       * its double click (`wm_event_is_double_click`). Where the client took the first tap
       * itself (a node's arrow, a panel's header) it stays a tap. */
      host->tap_last_to_blender = false;
      host->forward_offset = finger_reach_offset(*host, t);
      forward_tap(*host, t);
      host->forward_offset = float2(0.0f);
      return;
    }
  }
  else {
    host->tap_last_time = now;
    host->tap_last_point = at;
  }
  host->tap_last_to_blender = false;
  /* The input table, where the client says what is under the touch: a tap that is nothing there
   * (while a tool runs) is nothing to the client either. */
  const int action = table_action(*host, t, GHOST_kIOSGestureTap);
  if (action == GHOST_kIOSInputNone) {
    return;
  }
  /* The tap is an act, through the door; what follows from it (Blender's click when the client
   * did not take it) goes with it, in the same act. */
  host_act(host, [t, action](bContext &C, CanvasHost &h) {
    bool forward = false;
    bool taken = false;
    if (h.client->gestures) {
      /* The client's own tap first, for every tap; Blender's tools only when it did not take it. */
      act_ms_note("tap", t.timestamp);
      taken = h.client->gestures->tap(C, t);
      forward = !taken && ((action >= 0) ? (action == GHOST_kIOSInputLeftClick) :
                                           h.client->gestures->forward_to_blender(t));
    }
    if (!taken && action == GHOST_kIOSInputCursorMove) {
      /* Only the cursor goes there (where a click paints, a finger's tap paints nothing). */
      forward_send(h, FORWARD_MOVE, t);
      return;
    }
    if (forward) {
      /* A click of Blender's own tools (select, or confirm a running operator). */
      /* (A finger's tap lands on what it means to touch; a tap that confirms a running operator
       * goes where it is.) */
      h.forward_offset = window_modal_operator_running(h.win()) ? float2(0.0f) :
                                                                finger_reach_offset(h, t);
      h.tap_last_to_blender = forward_tap(h, t);
      h.forward_offset = float2(0.0f);
    }
  });
}

/* A two-finger and a three-finger tap are Blender's events, as over Blender's own regions (the
 * window's `handleTap2F`, `handleTap3F`): the keymap says what they do (`ed.undo`, `ed.redo`),
 * and the input table what they are while a tool runs (Esc). The canvas calls no operator. */
- (void)onTap2:(UITapGestureRecognizer *)gr
{
  [self forwardTapOf:gr phase:FORWARD_TAP_TWO_FINGERS];
}

- (void)onTap3:(UITapGestureRecognizer *)gr
{
  [self forwardTapOf:gr phase:FORWARD_TAP_THREE_FINGERS];
}

- (void)forwardTapOf:(UITapGestureRecognizer *)gr phase:(ForwardPhase)phase
{
  CanvasHost *host = [self liveHost];
  if (host == nullptr || gr.state != UIGestureRecognizerStateEnded || host->win() == nullptr ||
      host->region() == nullptr)
  {
    return;
  }
  const float2 px = region_px_from_point([gr locationInView:self], self, *host->region());
  const double x = double(host->region()->winrct.xmin) + double(px.x);
  const double y = double(host->win()->sizey - 1) - (double(host->region()->winrct.ymin) + double(px.y));
  GHOST_iosForwardPointer(int(phase), x, y, false, 1.0f, 0.0f, 0.0f);
}

- (void)onDoubleTap2:(UITapGestureRecognizer *)gr
{
  CanvasHost *host = [self liveHost];
  if (host == nullptr || gr.state != UIGestureRecognizerStateEnded) {
    return;
  }
  host_act(host, [](bContext &C, CanvasHost &h) {
    const char *op = h.client->gestures ? h.client->gestures->view_all_operator() : nullptr;
    if (wmOperatorType *ot = op ? WM_operatortype_find(op, true) : nullptr) {
      door::operator_call(&C, ot, true);
    }
    canvas_views_place(h);
  });
}

- (void)onLongPress:(UILongPressGestureRecognizer *)gr
{
  CanvasHost *host = [self liveHost];
  if (host == nullptr || gr.state != UIGestureRecognizerStateBegan) {
    return;
  }
  const Touch t = touch_make(*host, gr, [self touchOf:gr], [gr locationInView:self]);
  long_press_route(*host, t);
}

- (void)onHover:(UIHoverGestureRecognizer *)gr
{
  CanvasHost *host = [self liveHost];
  if (host == nullptr) {
    return;
  }
  const Touch t = touch_make(*host, gr, nil, [gr locationInView:self]);
  const bool inside = ELEM(gr.state, UIGestureRecognizerStateBegan, UIGestureRecognizerStateChanged);
  host->hover_inside = inside;
  host->hover_px = t.region_px;
  if (host->region()) {
    ED_region_tag_redraw(host->region()); /* Tool cursors follow the pointer. */
  }
  host_read(host, [&](bContext &C) {
    if (host->client->gestures) {
      host->client->gestures->hover(C, t, inside);
    }
  });
}

@end

namespace blender::ed::sharit {
/* The sculpt rail's panels of the editors worker (`sharit_sculpt_brush.mm`,
 * `sharit_sculpt_objects.mm`): nothing, called so the linker keeps their classes. */
void sculpt_brush_panel_keep();
void sculpt_objects_panel_keep();

}  // namespace blender::ed::sharit

namespace blender::ed::sharit::canvas {

/** \} */

/* -------------------------------------------------------------------- */
/** \name Public functions
 * \{ */

/** Development (`sharit_canvas_count_` "on"): the canvases' frame count, written to
 * `Documents/run/sharit_canvas_frames.txt` every 10 frames, for device checks that must know the
 * native canvas really drew (a picture equal to Blender's proves nothing by itself). */
static void canvas_frame_counted()
{
  static int frames = 0;
  frames++;
  if (frames % 10 != 0 || !SHARIT_DEV_SWITCH("sharit_canvas_count_")) {
    return;
  }
  NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
                       .firstObject;
  NSString *path = [docs stringByAppendingPathComponent:@"run/sharit_canvas_frames.txt"];
  [[NSString stringWithFormat:@"%d\n", frames] writeToFile:path
                                                atomically:YES
                                                  encoding:NSUTF8StringEncoding
                                                     error:nil];
}

/** Creates or places the host's view on the next run-loop turn (never inside Blender's draw). */
static void host_ensure_view_later(const uint64_t region)
{
  dispatch_async(dispatch_get_main_queue(), ^{
    auto it = hosts().find(region);
    if (it == hosts().end()) {
      return;
    }
    CanvasHost &host = *it->second;
    if (region_invalid_reason(host.win(), host.area(), host.region(), host.spacetype) != nullptr) {
      schedule_sync();
      return;
    }
    UIView *container = native_container();
    if (container == nil) {
      return;
    }
    if (host.view == nil) {
      host.view = [[SHCanvasView alloc] initWithFrame:CGRectZero];
      host.view.host = &host;
      [container addSubview:host.view];
      touch_layout_raise();
      frame_region_native_set(host.region(), true);
    }
    const CGRect frame = canvas_region_frame(host.win(), host.region(), container);
    if (!CGRectEqualToRect(frame, host.view.frame)) {
      host.view.frame = frame;
      CAMetalLayer *layer = (CAMetalLayer *)host.view.layer;
      layer.drawableSize = canvas_drawable_size(host.region());
      canvas_views_place(host);
    }
    /* Draw again now that the view exists or moved. */
    ED_region_tag_redraw(host.region());
  });
}

/** Development (`sharit_canvas_count_` "on"): how often canvases stepped aside for one of
 * Blender's popups and came back, in `Documents/run/sharit_canvas_popup.txt` ("hidden N shown M"),
 * for device checks (a canvas that never steps aside hides the popup while it holds input). */
static void canvas_popup_counted(const bool hidden)
{
  static int hidden_n = 0, shown_n = 0;
  (hidden ? hidden_n : shown_n)++;
  NSLog(@"SHARiT canvas %s", hidden ? "hidden for popup" : "shown");
  if (!SHARIT_DEV_SWITCH("sharit_canvas_count_")) {
    return;
  }
  NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
                       .firstObject;
  NSString *path = [docs stringByAppendingPathComponent:@"run/sharit_canvas_popup.txt"];
  [[NSString stringWithFormat:@"hidden %d shown %d\n", hidden_n, shown_n]
      writeToFile:path
       atomically:YES
         encoding:NSUTF8StringEncoding
            error:nil];
}

/**
 * Blender's gestures over this region (box, circle and lasso select, the line tools), from the
 * window's running gestures (`win->runtime->gesture`, as `wm_gesture_draw` reads them): Blender
 * draws them at window level, under the canvas, so the canvas draws them in their place, in
 * Touch's own style (the system tint, a light fill, a point-and-a-half line). Every canvas editor
 * gets them; a handed-over drag tags the region for redraw, so they follow the finger.
 */
static void draw_wm_gestures(const CanvasHost &host, const ARegion &region, const DrawInfo &info)
{
  if (host.win() == nullptr || host.win()->runtime->gesture.first() == nullptr) {
    return;
  }
  const float4 tint(0.0f, 122.0f / 255.0f, 1.0f, 1.0f); /* systemBlue. */
  const float4 fill(tint.x, tint.y, tint.z, 0.12f);
  const float line_px = 1.5f * info.point_px;
  float viewport[4];
  GPU_viewport_size_get_f(viewport);
  GPU_blend(GPU_BLEND_ALPHA);
  for (wmGesture &gt : host.win()->runtime->gesture) {
    if (gt.winrct.xmin != region.winrct.xmin || gt.winrct.ymin != region.winrct.ymin ||
        gt.customdata == nullptr)
    {
      continue; /* Another region's (its coordinates are relative to its own rectangle). */
    }
    const bool rect = gt.type == WM_GESTURE_RECT ||
                      (gt.type == WM_GESTURE_CROSS_RECT && gt.is_active);
    const bool circle = gt.type == WM_GESTURE_CIRCLE;
    const bool lasso = ELEM(gt.type, WM_GESTURE_LASSO, WM_GESTURE_LINES);
    if (!(rect || circle || lasso)) {
      continue;
    }
    GPUVertFormat *format = immVertexFormat();
    const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32);
    if (rect || circle) {
      const rcti *r = static_cast<const rcti *>(gt.customdata);
      immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
      immUniformColor4fv(fill);
      if (rect) {
        immRectf(pos, r->xmin, r->ymin, r->xmax, r->ymax);
      }
      else {
        imm_draw_circle_fill_2d(pos, float(r->xmin), float(r->ymin), float(r->xmax), 48);
      }
      immUnbindProgram();
    }
    immBindBuiltinProgram(GPU_SHADER_3D_POLYLINE_UNIFORM_COLOR);
    immUniform2fv("viewportSize", &viewport[2]);
    immUniform1f("lineWidth", line_px);
    immUniformColor4fv(tint);
    if (rect) {
      const rcti *r = static_cast<const rcti *>(gt.customdata);
      imm_draw_box_wire_2d(pos, float(r->xmin), float(r->ymin), float(r->xmax), float(r->ymax));
    }
    else if (circle) {
      const rcti *r = static_cast<const rcti *>(gt.customdata);
      imm_draw_circle_wire_2d(pos, float(r->xmin), float(r->ymin), float(r->xmax), 48);
    }
    else if (gt.points >= 2) {
      const float *points = static_cast<const float *>(gt.customdata);
      immBegin(gt.type == WM_GESTURE_LASSO ? GPU_PRIM_LINE_LOOP : GPU_PRIM_LINE_STRIP, gt.points);
      for (int i = 0; i < gt.points; i++) {
        immVertex2f(pos, points[i * 2], points[i * 2 + 1]);
      }
      immEnd();
    }
    immUnbindProgram();
  }
  GPU_blend(GPU_BLEND_NONE);
}


/**
 * The layer a client draws through Blender's viewport structure (#ContentDrawer::draw_viewport):
 * its two targets made and cleared, the client's drawing into them (region pixels, rows bottom to
 * top), then both onto `target_fb` as `gpu_viewport_draw_colormanaged` puts a viewport on
 * screen: Blender's display shader with its overlay merge, the picture at slot 0 and the overlay
 * at slot 1. True when the layer is on the target.
 */
/** The region's draw-callback list `type` (`ED_region_draw_cb_draw`), in the View2D's space over the
 * canvas's visible rectangle (PRE_VIEW, POST_VIEW) or in region pixels (POST_PIXEL), onto what is
 * bound, the matrices kept; with `flip_y` for the canvas's own drawable (rows top to bottom). */
/** Blender's pixel-space offset for a region's own drawing (`wmOrtho2_region_pixelspace`: -0.01),
 * so a line on a whole pixel and an edge on a half one land in the same column as in Blender's
 * region (the plain target; land 27600's probe: column 799 against Blender's 800). */
static constexpr float k_region_pixel_ofs = -0.01f;

static void region_callbacks_draw(const bContext &C,
                                  ARegion &region,
                                  const int type,
                                  const rcti &vis,
                                  const bool flip_y)
{
  GPU_matrix_push_projection();
  GPU_matrix_push();
  if (type == REGION_DRAW_POST_PIXEL) {
    /* (Blender's own offset on both kinds of target, as a region gets it whatever it draws into.) */
    const float ofs = k_region_pixel_ofs;
    wmOrtho2(float(vis.xmin) + ofs, float(vis.xmax + 1) + ofs, float(vis.ymin) + ofs, float(vis.ymax + 1) + ofs);
  }
  else {
    float x0, y0, x1, y1;
    ui::view2d_region_to_view(&region.v2d, float(vis.xmin), float(vis.ymin), &x0, &y0);
    ui::view2d_region_to_view(&region.v2d, float(vis.xmax + 1), float(vis.ymax + 1), &x1, &y1);
    wmOrtho2(x0, x1, y0, y1);
  }
  GPU_matrix_identity_set();
  const bool flip_was = GPU_matrix_sharit_flip_y_get();
  GPU_matrix_sharit_flip_y_set(flip_y);
  GPU_depth_test(GPU_DEPTH_NONE);
  ED_region_draw_cb_draw(&C, &region, type);
  /* (Callbacks can leave any state: Blender's draw manager resets it after them too.) */
  GPU_blend(GPU_BLEND_NONE);
  GPU_depth_test(GPU_DEPTH_NONE);
  GPU_line_width(1.0f);
  GPU_point_size(1.0f);
  GPU_color_mask(true, true, true, true);
  GPU_matrix_sharit_flip_y_set(flip_was);
  GPU_matrix_pop();
  GPU_matrix_pop_projection();
}

static bool viewport_layer_draw(CanvasHost &host,
                                const bContext &C,
                                ARegion &region,
                                DrawInfo &info,
                                gpu::FrameBuffer *target_fb,
                                const rcti &vis,
                                const int vis_w,
                                const int vis_h)
{
  if (host.vp_color == nullptr || GPU_texture_width(host.vp_color) != vis_w ||
      GPU_texture_height(host.vp_color) != vis_h)
  {
    viewport_targets_discard(host);
    viewport_garbage_free();
    const eGPUTextureUsage usage = GPU_TEXTURE_USAGE_SHADER_READ | GPU_TEXTURE_USAGE_ATTACHMENT;
    host.vp_color = GPU_texture_create_2d("sharit_canvas_color",
                                          vis_w,
                                          vis_h,
                                          1,
                                          gpu::TextureFormat::SFLOAT_16_16_16_16,
                                          usage,
                                          nullptr);
    host.vp_overlay = GPU_texture_create_2d("sharit_canvas_overlay",
                                            vis_w,
                                            vis_h,
                                            1,
                                            gpu::TextureFormat::SRGBA_8_8_8_8,
                                            usage,
                                            nullptr);
    if (host.vp_color == nullptr || host.vp_overlay == nullptr) {
      viewport_targets_discard(host);
      return false;
    }
  }
  GPU_framebuffer_ensure_config(&host.vp_color_fb,
                                {GPU_ATTACHMENT_NONE, GPU_ATTACHMENT_TEXTURE(host.vp_color)});
  GPU_framebuffer_ensure_config(&host.vp_overlay_fb,
                                {GPU_ATTACHMENT_NONE, GPU_ATTACHMENT_TEXTURE(host.vp_overlay)});
  for (gpu::FrameBuffer *fb : {host.vp_color_fb, host.vp_overlay_fb}) {
    GPU_framebuffer_bind(fb);
    GPU_viewport(0, 0, vis_w, vis_h);
    GPU_scissor_test(false);
    GPU_framebuffer_clear_color(fb, double4(0.0, 0.0, 0.0, 0.0));
  }
  info.color_fb = host.vp_color_fb;
  info.overlay_fb = host.vp_overlay_fb;
  info.color_tx = host.vp_color;
  info.overlay_tx = host.vp_overlay;
  info.view_callbacks_drawn = false;
  GPU_matrix_push_projection();
  GPU_matrix_push();
  /* Region pixels with Blender's own pixel-space offset (`wmOrtho2_region_pixelspace`), as on the
   * plain target. */
  wmOrtho2(float(vis.xmin) + k_region_pixel_ofs,
           float(vis.xmin + vis_w) + k_region_pixel_ofs,
           float(vis.ymin) + k_region_pixel_ofs,
           float(vis.ymin + vis_h) + k_region_pixel_ofs);
  GPU_matrix_identity_set();
  GPU_matrix_sharit_flip_y_set(false);
  const bool own_callbacks = host.client->drawer->own_callbacks();
  /* (No PRE_VIEW here: Blender's draw manager draws it into the color target before the engines,
   * and the image engine then covers all of it, so it never shows in a viewport region; land 27280
   * drew it and it showed.) */
  ColorSource color;
  const bool drawn = host.client->drawer->draw_viewport(C, region, info, color);
  GPU_blend(GPU_BLEND_NONE);
  GPU_color_mask(true, true, true, true);
  if (drawn && !own_callbacks) {
    /* POST_VIEW and POST_PIXEL on the overlay, as Blender draws them in a viewport region. */
    GPU_framebuffer_bind(host.vp_overlay_fb);
    GPU_viewport(0, 0, vis_w, vis_h);
    if (!info.view_callbacks_drawn) {
      region_callbacks_draw(C, region, REGION_DRAW_POST_VIEW, vis, false);
    }
    region_callbacks_draw(C, region, REGION_DRAW_POST_PIXEL, vis, false);
  }
  info.color_fb = nullptr;
  info.overlay_fb = nullptr;
  info.color_tx = nullptr;
  info.overlay_tx = nullptr;

  /* Onto the target: the whole of it, rows top to bottom. */
  GPU_framebuffer_bind(target_fb);
  GPU_viewport(0, 0, vis_w, vis_h);
  bool merged = false;
  if (drawn && !color.managed) {
    /* A viewport without color management: Blender's plain merge (`gpu_viewport_draw_colormanaged`
     * without OCIO), display values out. */
    wmOrtho2(0.0f, 1.0f, 0.0f, 1.0f);
    GPU_matrix_identity_set();
    GPU_matrix_sharit_flip_y_set(true);
    GPUVertFormat *format = immVertexFormat();
    const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32);
    const uint texco = GPU_vertformat_attr_add(
        format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
    immBindBuiltinProgram(GPU_SHADER_2D_IMAGE_OVERLAYS_MERGE);
    immUniform1i("overlay", true);
    immUniform1i("display_transform", true);
    immUniform1i("use_hdr_display", false);
    GPU_texture_bind(host.vp_color, 0);
    GPU_texture_bind(host.vp_overlay, 1);
    immBegin(GPU_PRIM_TRI_FAN, 4);
    immAttr2f(texco, 0.0f, 0.0f);
    immVertex2f(pos, 0.0f, 0.0f);
    immAttr2f(texco, 1.0f, 0.0f);
    immVertex2f(pos, 1.0f, 0.0f);
    immAttr2f(texco, 1.0f, 1.0f);
    immVertex2f(pos, 1.0f, 1.0f);
    immAttr2f(texco, 0.0f, 1.0f);
    immVertex2f(pos, 0.0f, 1.0f);
    immEnd();
    GPU_texture_unbind(host.vp_color);
    GPU_texture_unbind(host.vp_overlay);
    immUnbindProgram();
    merged = true;
    GPU_matrix_sharit_flip_y_set(false);
  }
  else if (drawn && color.scene != nullptr) {
    wmOrtho2(0.0f, 1.0f, 0.0f, 1.0f);
    GPU_matrix_identity_set();
    GPU_matrix_sharit_flip_y_set(true);
    ColorManagedViewSettings view_settings;
    const ColorManagedDisplaySettings *display = color_settings(color, view_settings);
    const float dither = color.use_default_view ? 0.0f : color.scene->r.dither_intensity;
    GPUVertFormat *format = immVertexFormat();
    const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32);
    const uint texco = GPU_vertformat_attr_add(
        format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
    if (IMB_colormanagement_setup_glsl_draw_from_space(
            &view_settings, display, nullptr, dither, false, true))
    {
      GPU_texture_bind(host.vp_color, 0);
      GPU_texture_bind(host.vp_overlay, 1);
      immBegin(GPU_PRIM_TRI_FAN, 4);
      immAttr2f(texco, 0.0f, 0.0f);
      immVertex2f(pos, 0.0f, 0.0f);
      immAttr2f(texco, 1.0f, 0.0f);
      immVertex2f(pos, 1.0f, 0.0f);
      immAttr2f(texco, 1.0f, 1.0f);
      immVertex2f(pos, 1.0f, 1.0f);
      immAttr2f(texco, 0.0f, 1.0f);
      immVertex2f(pos, 0.0f, 1.0f);
      immEnd();
      GPU_texture_unbind(host.vp_color);
      GPU_texture_unbind(host.vp_overlay);
      IMB_colormanagement_finish_glsl_draw();
      merged = true;
    }
    GPU_matrix_sharit_flip_y_set(false);
  }
  GPU_matrix_pop();
  GPU_matrix_pop_projection();
  return merged;
}

bool region_draw(const bContext &C, ARegion &region, const bool native_wanted, MakeClientFn make_client)
{
  /* Touch only (style 1): the host refuses anywhere else, whatever the client asks, so Classic
   * Desktop stays Blender's own drawing and the SHARiT interface (style 2) gets no canvas until it
   * is given one on purpose. */
  const bool native = native_wanted && U.interface_style.style == USER_INTERFACE_STYLE_TOUCH;
  auto it = hosts().find(&region);
  if (!native) {
    if (it != hosts().end()) {
      host_destroy(*it->second, true);
      hosts().erase(it);
    }
    /* The validity pass, so a canvas on a region Blender no longer draws (hidden with this one's
     * change) goes too, even when no other canvas is left to start it (land 26950). */
    if (!hosts().empty()) {
      door::context_set(const_cast<bContext *>(&C));
      schedule_sync();
    }
    return false;
  }
  door::context_set(const_cast<bContext *>(&C));
  ScrArea *area = CTX_wm_area(&C);
  wmWindow *win = CTX_wm_window(&C);
  if (area == nullptr || win == nullptr) {
    return false;
  }
  if (it == hosts().end()) {
    auto host = std::make_unique<CanvasHost>();
    host->place = keys::Place::of(win, area, &region);
    host->spacetype = area->spacetype;
    host->client = make_client(*area, region);
    if (host->client == nullptr) {
      return false;
    }
    it = hosts().add(std::move(host));
  }
  CanvasHost &host = *it->second;
  /* (Its place now: the same region in the same window and editor; a new place makes a new host
   * above, since the old one no longer finds it.) */
  /* Stepping aside for one of Blender's own popups (the overlay's give-way: the canvas under the
   * popup at alpha 0, or the whole overlay hidden): Blender draws the region meanwhile, so the
   * popup has the editor under it. The canvas draws again once the popup has closed. */
  const bool aside = view_aside(host.view);
  if (aside != host.stepped_aside) {
    host.stepped_aside = aside;
    canvas_popup_counted(aside);
  }
  /* This draw is for that state; the watch tags the region again when the view's state changes
   * (the popup closed: the canvas draws at once; a popup opened: Blender draws the editor). */
  host.aside_tagged = aside;
  if (host.view != nil) {
    /* The region is Blender's to show while the canvas is out of sight (`host_aside_check`). */
    frame_region_native_set(&region, !aside);
    aside_watch_start();
  }
  if (aside) {
    return false;
  }
  /* Placement (and the view's creation) on the next turn. */
  if (host.view == nil || !CGSizeEqualToSize(((CAMetalLayer *)host.view.layer).drawableSize,
                                             canvas_drawable_size(&region)))
  {
    host_ensure_view_later(it->second->id);
    schedule_sync();
    return true;
  }
  schedule_sync();

  /* Draw into the view's layer now: Blender's GPU context is active in its region draw. */
  CAMetalLayer *layer = (CAMetalLayer *)host.view.layer;
  id<CAMetalDrawable> drawable = [layer nextDrawable];
  if (drawable == nil || host.client->drawer == nullptr) {
    return true;
  }
  gpu::Texture *target = GPU_sharit_canvas_wrap_drawable((__bridge void *)drawable.texture);
  if (target == nullptr) {
    return true;
  }
  host.frames_wrapped++;
  host.last_texture = (__bridge const void *)drawable.texture;
  host.last_wrap = GPU_sharit_canvas_wrap_info();
  GPU_framebuffer_ensure_config(&host.target_fb,
                                {GPU_ATTACHMENT_NONE, GPU_ATTACHMENT_TEXTURE(target)});
  gpu::FrameBuffer *fb = host.target_fb;
  GPU_framebuffer_bind(fb);
  const rcti vis = canvas_visible_rect(&region);
  const int vis_w = BLI_rcti_size_x(&vis) + 1, vis_h = BLI_rcti_size_y(&vis) + 1;
  GPU_viewport(0, 0, vis_w, vis_h);
  GPU_scissor(0, 0, vis_w, vis_h);
  GPU_framebuffer_clear_color(fb, double4(0.0, 0.0, 0.0, 1.0));

  viewport_garbage_free();
  DrawInfo info;
  info.target = target;
  info.size_px = int2(region.winx, region.winy);
  const float3x3 r2v = host.client->adapter ? host.client->adapter->region_to_view(region) :
                                              float3x3::identity();
  info.view_to_region = math::invert(r2v);
  info.point_px = host.view.bounds.size.width > 0.0 ? float(vis_w / host.view.bounds.size.width) :
                                                      2.0f;
  const float2 a = math::transform_point(r2v, float2(vis.xmin, vis.ymin));
  const float2 b = math::transform_point(r2v, float2(vis.xmax + 1, vis.ymax + 1));
  info.visible_view = {std::min(a.x, b.x), std::max(a.x, b.x), std::min(a.y, b.y), std::max(a.y, b.y)};
  /* Blender's viewport structure first, for a client that asks for it. */
  if (host.client->drawer->wants_viewport(C)) {
    info.viewport_merged = viewport_layer_draw(host, C, region, info, fb, vis, vis_w, vis_h);
  }
  else {
    viewport_targets_discard(host);
  }
  /* The client draws in region pixels; the drawable's rows run top to bottom. */
  GPU_matrix_push_projection();
  GPU_matrix_push();
  /* Region pixels, the visible rectangle's part of them, with Blender's own pixel-space offset (as
   * `ED_region_do_draw` sets before a region's draw: `wmOrtho2_region_pixelspace`). */
  wmOrtho2(float(vis.xmin) + k_region_pixel_ofs,
           float(vis.xmin + vis_w) + k_region_pixel_ofs,
           float(vis.ymin) + k_region_pixel_ofs,
           float(vis.ymin + vis_h) + k_region_pixel_ofs);
  GPU_matrix_identity_set();
  GPU_matrix_sharit_flip_y_set(true);
  host.client->drawer->draw(C, region, info);
  if (!info.viewport_merged && !host.client->drawer->own_callbacks()) {
    /* The plain target: POST_VIEW after the content (unless the client's call of Blender's own
     * region draw called it: #DrawInfo::view_callbacks_drawn), then POST_PIXEL in region pixels,
     * as `ED_region_do_draw` after the region's own draw. */
    if (!info.view_callbacks_drawn) {
      region_callbacks_draw(C, region, REGION_DRAW_POST_VIEW, vis, true);
    }
    region_callbacks_draw(C, region, REGION_DRAW_POST_PIXEL, vis, true);
  }
  draw_wm_gestures(host, region, info);
  GPU_matrix_sharit_flip_y_set(false);
  GPU_matrix_pop();
  GPU_matrix_pop_projection();

  GPU_framebuffer_restore();
  GPU_sharit_canvas_present((__bridge void *)drawable);
  host.frames_presented++;
  canvas_frame_counted();
  if ((host.status_view != nil && !host.status_view.hidden && !host.overlay_views.empty()) &&
      !host.place_scheduled)
  {
    /* The status line against the client's own views, which may have moved or shown since. */
    host.place_scheduled = true;
    const uint64_t key = host_id_of(region);
    dispatch_async(dispatch_get_main_queue(), ^{
      auto found = hosts().find(key);
      if (found != hosts().end()) {
        found->second->place_scheduled = false;
        canvas_interface_place(*found->second);
      }
    });
  }
  return true;
}

void call_in_region(ARegion &region, std::function<void(bContext &C)> fn)
{
  auto it = hosts().find(&region);
  if (it != hosts().end()) {
    host_read(it->second.get(), fn);
  }
}

void canvas_host_remove(ARegion &region)
{
  auto it = hosts().find(&region);
  if (it != hosts().end()) {
    host_destroy(*it->second, true);
    hosts().erase(it);
  }
}

void canvas_hosts_remove_all()
{
  for (auto &[region, host] : hosts()) {
    const bool alive = region_invalid_reason(host->win(), host->area(), host->region(),
                                             host->spacetype) == nullptr;
    host_destroy(*host, alive);
  }
  hosts().clear();
}

void canvas_hosts_sync(bContext & /*C*/)
{
  /* Development (`Documents/canvas_sync_hold_<n>` "on"): no validity pass, so a test can reach a
   * canvas whose region has gone and whose pass has not come yet (`test_canvas_gone_tap.py`). */
  if (SHARIT_DEV_SWITCH("canvas_sync_hold_")) {
    return;
  }
  /* The SHARiT style's sculpt rail finds its Brush and Objects panels by their class names, and
   * the app is not linked with -ObjC: a call into each panel's file keeps its class in the
   * binary (the master's decision, 12-03). */
  static bool panels_kept = false;
  if (!panels_kept) {
    panels_kept = true;
    sculpt_brush_panel_keep();
    sculpt_objects_panel_keep();
  }
  UIView *container = native_container();
  for (auto it = hosts().begin(); it != hosts().end();) {
    CanvasHost &host = *it->second;
    const char *reason = region_invalid_reason(host.win(), host.area(), host.region(), host.spacetype);
    if (reason != nullptr || container == nil) {
      /* The region is gone or changed: its pointer may be freed, so it isn't touched unless the
       * reason says it still exists (hidden, not visible). */
      const bool alive = reason && (STREQ(reason, "region hidden") ||
                                    STREQ(reason, "region not visible"));
      host_destroy(host, alive);
      it = hosts().erase(it);
      continue;
    }
    if (host.view) {
      const CGRect frame = canvas_region_frame(host.win(), host.region(), container);
      if (!CGRectEqualToRect(frame, host.view.frame)) {
        host.view.frame = frame;
        ((CAMetalLayer *)host.view.layer).drawableSize = canvas_drawable_size(host.region());
        canvas_views_place(host);
        ED_region_tag_redraw(host.region());
      }
    }
    ++it;
  }
}

/* -------------------------------------------------------------------- */
/** \name Clear of the Touch layout's views
 *
 * The user's first rule for Touch: no interface element lies over another. The canvas's own
 * native views (the frame strip, the status line) share the main editor's room with the Touch
 * layout's (the puck where the user left it, the Adjust Last Operation capsule, a modal
 * operator's header text). They are placed clear of every one of those that shows
 * (`touch_layout_native_rects`: the frames those views rest in), the layout's standard gap
 * between, and placed again when the layout says its frames changed
 * (`SHTouchLayoutFramesChanged`), when the canvas changes size, and when the client says a new
 * strip or status line. Nothing of the layout's moves.
 * \{ */

/** Under this width the strip has no room for its track: it hides. */
static const CGFloat k_strip_min_width = 120.0;

struct LayoutRect {
  std::string name;
  CGRect rect; /* The canvas view's points. */
};

/** The Touch layout's showing views that reach into the canvas, in the canvas view's points. */
static std::vector<LayoutRect> layout_rects_in_canvas(const CanvasHost &host, int *r_showing)
{
  std::vector<LayoutRect> out;
  if (r_showing) {
    *r_showing = 0;
  }
  if (host.win() == nullptr || host.region() == nullptr || host.view == nil) {
    return out;
  }
  const CGRect bounds = host.view.bounds;
  if (bounds.size.width <= 0.0 || bounds.size.height <= 0.0) {
    return out;
  }
  const rcti vis = canvas_visible_rect(host.region());
  const CGFloat px_per_pt = CGFloat(BLI_rcti_size_x(&vis) + 1) / bounds.size.width;
  /* The view's top left corner in window pixels (the row above its top row of pixels). */
  const int x0 = host.region()->winrct.xmin + vis.xmin;
  const int y_top = host.region()->winrct.ymin + vis.ymax + 1;
  for (const NativeRect &native : touch_layout_native_rects(host.win())) {
    if (r_showing) {
      (*r_showing)++;
    }
    const CGRect rect = CGRectMake((native.rect.xmin - x0) / px_per_pt,
                                   (y_top - (native.rect.ymax + 1)) / px_per_pt,
                                   (BLI_rcti_size_x(&native.rect) + 1) / px_per_pt,
                                   (BLI_rcti_size_y(&native.rect) + 1) / px_per_pt);
    const CGRect inside = CGRectIntersection(rect, bounds);
    if (CGRectIsNull(inside) || inside.size.width < 0.5 || inside.size.height < 0.5) {
      continue;
    }
    out.push_back({native.name, rect});
  }
  return out;
}

/** The client's own overlay views that show (#overlay_view_add: a tool control, a readout), in the
 * canvas view's points. */
static std::vector<LayoutRect> client_rects_in_canvas(const CanvasHost &host)
{
  std::vector<LayoutRect> out;
  if (host.view == nil) {
    return out;
  }
  for (UIView *v : host.overlay_views) {
    if (!v.hidden && v.alpha >= 0.01 && v.superview != nil && !CGRectIsEmpty(v.frame)) {
      out.push_back({"client view", [host.view convertRect:v.bounds fromView:v]});
    }
  }
  return out;
}

/** Places the frame strip and the status line clear of the Touch layout's views. */
static void canvas_interface_place(CanvasHost &host)
{
  if (host.view == nil || (host.strip_view == nil && host.status_view == nil) ||
      !host_region_alive(host))
  {
    return;
  }
  const CGSize size = host.view.bounds.size;
  const CGFloat gap = k_touch_layout_gap_pt;
  const std::vector<LayoutRect> layout = layout_rects_in_canvas(host, nullptr);

  if (host.strip_view != nil) {
    /* The strip's row at the canvas's bottom: the widest stretch of it that no view of the
     * layout's reaches into (right of the puck while the puck sits in the row; the whole row
     * when nothing does). */
    const CGFloat height = [SHFrameStripView touchHeight];
    const CGRect row = CGRectMake(0.0, size.height - height, size.width, height);
    std::vector<std::pair<CGFloat, CGFloat>> taken;
    for (const LayoutRect &l : layout) {
      const CGRect r = CGRectInset(l.rect, -gap, -gap);
      if (CGRectIntersectsRect(r, row)) {
        taken.push_back({CGRectGetMinX(r), CGRectGetMaxX(r)});
      }
    }
    std::sort(taken.begin(), taken.end());
    CGFloat best_x = 0.0, best_width = 0.0, x = 0.0;
    for (const std::pair<CGFloat, CGFloat> &t : taken) {
      if (t.first - x > best_width) {
        best_x = x;
        best_width = t.first - x;
      }
      x = std::max(x, t.second);
    }
    if (size.width - x > best_width) {
      best_x = x;
      best_width = size.width - x;
    }
    const bool room = best_width >= k_strip_min_width;
    const CGRect frame = CGRectMake(best_x, row.origin.y, best_width, height);
    if (host.strip_view.hidden != !room) {
      host.strip_view.hidden = !room;
    }
    if (room && !CGRectEqualToRect(host.strip_view.frame, frame)) {
      host.strip_view.frame = frame;
    }
  }

  if (host.status_view != nil && !host.status_view.hidden) {
    /* The status line along the canvas's top: clear of the layout's views and of the client's own
     * (a tool control at the top left). In its row, the free stretch nearest the canvas's middle
     * that it fits in; when none does, below what it would cross. */
    std::vector<LayoutRect> others = layout;
    for (const LayoutRect &c : client_rects_in_canvas(host)) {
      others.push_back(c);
    }
    CGSize fit = [host.status_view systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
    fit.width = MIN(fit.width, MAX(size.width - 32.0, 80.0));
    CGRect frame = CGRectMake((size.width - fit.width) * 0.5, 12.0, fit.width, fit.height);
    {
      const CGRect row = CGRectMake(0.0, frame.origin.y, size.width, frame.size.height);
      std::vector<std::pair<CGFloat, CGFloat>> taken;
      for (const LayoutRect &o : others) {
        const CGRect r = CGRectInset(o.rect, -gap, -gap);
        if (CGRectIntersectsRect(r, row)) {
          taken.push_back({CGRectGetMinX(r), CGRectGetMaxX(r)});
        }
      }
      std::sort(taken.begin(), taken.end());
      taken.push_back({size.width - 16.0, size.width}); /* (The row's right end closes the last stretch.) */
      const CGFloat middle = size.width * 0.5;
      CGFloat best_x = -1.0, best_off = 1.0e9, x = 16.0;
      for (const std::pair<CGFloat, CGFloat> &t : taken) {
        if (t.first - x >= frame.size.width) {
          const CGFloat place = MIN(MAX(middle - frame.size.width * 0.5, x), t.first - frame.size.width);
          const CGFloat off = fabs(place + frame.size.width * 0.5 - middle);
          if (off < best_off) {
            best_off = off;
            best_x = place;
          }
        }
        x = std::max(x, t.second);
      }
      if (best_x >= 0.0) {
        frame.origin.x = best_x;
      }
    }
    for (int pass = 0; pass < 4; pass++) {
      CGFloat below = -1.0;
      for (const LayoutRect &o : others) {
        const CGRect r = CGRectInset(o.rect, -gap, -gap);
        if (CGRectIntersectsRect(r, frame)) {
          below = MAX(below, CGRectGetMaxY(r));
        }
      }
      if (below < 0.0) {
        break;
      }
      frame.origin.y = below;
    }
    if (!CGRectEqualToRect(host.status_view.frame, frame)) {
      host.status_view.frame = frame;
    }
  }
}

/** The layout's word that its frames changed: every canvas places its views again. */
static void layout_frames_observe()
{
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    [NSNotificationCenter.defaultCenter addObserverForName:@"SHTouchLayoutFramesChanged"
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *) {
                                                  for (auto &item : hosts()) {
                                                    canvas_interface_place(*item.second);
                                                  }
                                                }];
  });
}

/** \} */

/**
 * What a touch on one of the strip's marks does, in Blender (an action of the door's, in the
 * region's context). The marker is the one the strip drew: by its place in Blender's list and
 * still on that frame (else the list changed meanwhile and nothing is done). Blender's own
 * operators of its "Markers" keymap, called with what its mouse would give them:
 * - Select: `marker.select` at the marker's place (the click on it: it alone selected).
 * - Move: `marker.select` there when it was not selected (the press of Blender's left drag), then
 *   `marker.move` by the frames the finger went (its "tweak" move, let go there).
 * - Rename: Blender's double click on a marker, the panel `TOPBAR_PT_name_marker` by name (the
 *   first tap was the click).
 * - Menu: the editor's marker menu by name at the marker, the marker selected first when it was
 *   not (as the click under a held finger is, `finger_hold`).
 * Undo is Blender's: each operator's own step (`OPTYPE_UNDO`).
 */
static void frame_strip_marker_action(bContext &C,
                                      const SHFrameStripMarkerAction action,
                                      const int index,
                                      const int frame,
                                      const int frames,
                                      const std::string &menu)
{
  ARegion *region = CTX_wm_region(&C);
  wmWindow *win = CTX_wm_window(&C);
  ListBaseT<TimeMarker> *markers = ED_context_get_markers(&C);
  if (region == nullptr || markers == nullptr) {
    return;
  }
  TimeMarker *marker = static_cast<TimeMarker *>(BLI_findlink(markers, index));
  if (marker == nullptr || marker->frame != frame) {
    return;
  }
  const int x = int(lroundf(ui::view2d_view_to_region_x(&region->v2d, float(frame))));
  const int y = int(UI_MARKER_MARGIN_Y * 0.5f);
  const bool selected = (marker->flag & SELECT) != 0;
  auto call = [&](const char *idname, const bool invoke, const door::OpSettings &settings) {
    if (wmOperatorType *ot = WM_operatortype_find(idname, true)) {
      door::operator_call(&C, ot, invoke, settings);
    }
  };
  auto select = [&]() {
    call("MARKER_OT_select",
         false,
         {{"mouse_x", std::to_string(x)}, {"mouse_y", std::to_string(y)}});
  };
  /* (A panel or menu opens where Blender's cursor is: at the marker.) */
  auto cursor_at_marker = [&]() {
    if (win != nullptr && win->runtime->eventstate != nullptr) {
      win->runtime->eventstate->xy[0] = region->winrct.xmin + x;
      win->runtime->eventstate->xy[1] = region->winrct.ymin + y;
    }
  };
  switch (action) {
    case SHFrameStripMarkerSelect:
      select();
      break;
    case SHFrameStripMarkerMove:
      if (!selected) {
        select();
      }
      call("MARKER_OT_move", false, {{"frames", std::to_string(frames)}});
      break;
    case SHFrameStripMarkerRename:
      /* (As the keymap calls it, not kept open.) */
      cursor_at_marker();
      call("WM_OT_call_panel",
           true,
           {{"name", "'TOPBAR_PT_name_marker'"}, {"keep_open", "False"}});
      break;
    case SHFrameStripMarkerMenu:
      if (!selected) {
        select();
      }
      cursor_at_marker();
      WM_menu_name_call(&C, menu.c_str(), wm::OpCallContext::InvokeRegionWin);
      break;
  }
}

/** The strip's view made, updated or removed to match what the client last said (main thread,
 * outside Blender's draw). */
static void frame_strip_apply(const uint64_t region)
{
  auto it = hosts().find(region);
  if (it == hosts().end() || it->second->view == nil) {
    return;
  }
  CanvasHost &host = *it->second;
  if (host.strip == nullptr) {
    [host.strip_view removeFromSuperview];
    host.strip_view = nil;
    return;
  }
  if (host.strip_view == nil) {
    const CGSize size = host.view.bounds.size;
    const CGFloat height = [SHFrameStripView touchHeight];
    SHFrameStripView *view = [[SHFrameStripView alloc]
        initWithFrame:CGRectMake(0.0, size.height - height, size.width, height)];
    /* (Its frame is #canvas_interface_place's: clear of the Touch layout's views.) */
    view.onScrub = ^(int frame) {
      /* Blender's own change-frame operator of this editor, in the region's context. */
      auto found = hosts().find(region);
      if (found == hosts().end() || found->second->strip == nullptr) {
        return;
      }
      CanvasHost &h = *found->second;
      const std::string op = h.strip->change_frame_operator;
      /* Through the door, in the region's context; a scrub's frames coalesce (the last one waiting
       * is replaced). The frame as a number literal: the door fills `ANIM_OT_change_frame`'s float
       * "frame" (subframes) and the Clip and Image editors' int alike. (Until 11-30 an int was set
       * on the float, which Blender's float read ignores: every tap and scrub on the Timeline,
       * Dope Sheet, Graph and NLA strips set frame 0; `test_frame_strip.py`.) */
      door::run(
          door::Where::region_of(h.win(), h.area(), h.region()),
          [op, frame](bContext *C) {
            if (wmOperatorType *ot = WM_operatortype_find(op.c_str(), true)) {
              door::operator_call(C, ot, false, {{"frame", std::to_string(frame)}});
            }
          },
          (__bridge const void *)h.strip_view);
    };
    view.onMarker = ^(SHFrameStripMarkerAction action, int index, int frame, int frames) {
      auto found = hosts().find(region);
      if (found == hosts().end() || found->second->strip == nullptr) {
        return;
      }
      CanvasHost &h = *found->second;
      const std::string menu = h.strip->marker_menu;
      door::run(door::Where::region_of(h.win(), h.area(), h.region()),
                [action, index, frame, frames, menu](bContext *C) {
                  frame_strip_marker_action(*C, action, index, frame, frames, menu);
                });
    };
    [host.view addSubview:view];
    host.strip_view = view;
    layout_frames_observe();
  }
  [host.strip_view setStrip:*host.strip];
  canvas_interface_place(host);
}

void frame_strip_set(ARegion &region, const FrameStrip *strip)
{
  auto it = hosts().find(&region);
  if (it == hosts().end()) {
    return;
  }
  CanvasHost &host = *it->second;
  if ((strip == nullptr && host.strip == nullptr) ||
      (strip != nullptr && host.strip != nullptr && *strip == *host.strip))
  {
    return;
  }
  host.strip = strip ? std::make_unique<FrameStrip>(*strip) : nullptr;
  const uint64_t key = host_id_of(region);
  dispatch_async(dispatch_get_main_queue(), ^{
    frame_strip_apply(key);
  });
}

static void status_text_apply(const uint64_t region)
{
  auto it = hosts().find(region);
  if (it == hosts().end() || it->second->view == nil) {
    return;
  }
  CanvasHost &host = *it->second;
  NSString *text = host.status.empty() ? nil : [NSString stringWithUTF8String:host.status.c_str()];
  if (text == nil) {
    host.status_view.hidden = YES;
    return;
  }
  if (host.status_view == nil) {
    host.status_view = [[SHCanvasStatus alloc] init];
    [host.view addSubview:host.status_view];
  }
  host.status_view.label.text = text;
  host.status_view.hidden = NO;
  layout_frames_observe();
  canvas_interface_place(host);
}

void status_text_set(ARegion &region, const char *text)
{
  auto it = hosts().find(&region);
  if (it == hosts().end()) {
    return;
  }
  const std::string now = text ? text : "";
  if (now == it->second->status) {
    return;
  }
  it->second->status = now;
  const uint64_t key = host_id_of(region);
  dispatch_async(dispatch_get_main_queue(), ^{
    status_text_apply(key);
  });
}

float px_per_pt(const ARegion &region)
{
  auto it = hosts().find(const_cast<ARegion *>(&region));
  if (it == hosts().end() || it->second->view == nil) {
    return 2.0f;
  }
  const rcti vis = canvas_visible_rect(const_cast<ARegion *>(&region));
  const CGFloat width_pt = it->second->view.bounds.size.width;
  return width_pt > 0.0 ? float(CGFloat(BLI_rcti_size_x(&vis) + 1) / width_pt) : 2.0f;
}

void overlay_view_add(ARegion &region, void *uiview)
{
  UIView *v = (__bridge UIView *)uiview;
  /* Registered now (it belongs to the host from here on); attached on the next turn. */
  auto it = hosts().find(&region);
  if (it == hosts().end()) {
    return;
  }
  it->second->overlay_views.push_back(v);
  const uint64_t key = host_id_of(region);
  dispatch_async(dispatch_get_main_queue(), ^{
    auto it2 = hosts().find(key);
    if (it2 == hosts().end() || it2->second->view == nil) {
      return;
    }
    [it2->second->view addSubview:v];
    canvas_interface_place(*it2->second);
  });
}

bool overlay_view_held(const ARegion &region, const void *uiview)
{
  auto it = hosts().find(const_cast<ARegion *>(&region));
  if (it == hosts().end()) {
    return false;
  }
  for (UIView *v : it->second->overlay_views) {
    if ((__bridge const void *)v == uiview) {
      return true;
    }
  }
  return false;
}

void overlay_view_remove(ARegion &region, void *uiview)
{
  UIView *v = (__bridge UIView *)uiview;
  const uint64_t key = host_id_of(region);
  dispatch_async(dispatch_get_main_queue(), ^{
    [v removeFromSuperview];
    auto it = hosts().find(key);
    if (it == hosts().end()) {
      return;
    }
    auto &list = it->second->overlay_views;
    list.erase(std::remove(list.begin(), list.end(), v), list.end());
    canvas_interface_place(*it->second);
  });
}

void canvas_view_add(ARegion &region, void *uiview, const float2 anchor, const float2 size_pt)
{
  UIView *v = (__bridge UIView *)uiview;
  const uint64_t key = host_id_of(region);
  dispatch_async(dispatch_get_main_queue(), ^{
    auto it = hosts().find(key);
    if (it == hosts().end() || it->second->view == nil) {
      return;
    }
    it->second->canvas_views.push_back({v, anchor, size_pt});
    [it->second->view.canvasContainer addSubview:v];
    canvas_views_place(*it->second);
  });
}

void canvas_view_move(ARegion &region, void *uiview, const float2 anchor, const float2 size_pt)
{
  UIView *v = (__bridge UIView *)uiview;
  const uint64_t key = host_id_of(region);
  dispatch_async(dispatch_get_main_queue(), ^{
    auto it = hosts().find(key);
    if (it == hosts().end()) {
      return;
    }
    for (CanvasViewEntry &e : it->second->canvas_views) {
      if (e.view == v) {
        e.anchor = anchor;
        e.size_pt = size_pt;
      }
    }
    canvas_views_place(*it->second);
  });
}

void canvas_view_remove(ARegion &region, void *uiview)
{
  UIView *v = (__bridge UIView *)uiview;
  const uint64_t key = host_id_of(region);
  dispatch_async(dispatch_get_main_queue(), ^{
    [v removeFromSuperview];
    auto it = hosts().find(key);
    if (it == hosts().end()) {
      return;
    }
    auto &list = it->second->canvas_views;
    list.erase(std::remove_if(list.begin(), list.end(),
                              [&](const CanvasViewEntry &e) { return e.view == v; }),
               list.end());
  });
}

bool dev_drag(ARegion &region, const float2 a_px, const float2 b_px, const int steps, const bool keep_held)
{
  auto it = hosts().find(&region);
  if (it == hosts().end() || door::context() == nullptr || it->second->client == nullptr) {
    return false;
  }
  CanvasHost *host = it->second.get();
  auto touch_at = [&](const float2 px) {
    Touch t = {};
    t.pointer = Pointer::Finger;
    t.region_px = px;
    t.view = host->client->adapter ?
                 math::transform_point(host->client->adapter->region_to_view(region), px) :
                 px;
    t.pressure = 1.0f;
    t.timestamp = CACurrentMediaTime();
    return t;
  };
  /* Handed to Blender as a real drag would be (the client's `forward_to_blender`). */
  if (forward_begin(*host, touch_at(a_px), touch_at(a_px))) {
    for (int i = 1; i <= std::max(steps, 1); i++) {
      forward_send(*host,
                   FORWARD_MOVE,
                   touch_at(a_px + (b_px - a_px) * (float(i) / float(std::max(steps, 1)))));
    }
    if (!keep_held) {
      forward_end(*host, touch_at(b_px), false);
    }
    return true;
  }
  bool claimed = false;
  host_read(host, [&](bContext &C) {
    GestureHandler *g = host->client->gestures.get();
    claimed = g && g->drag_claim(C, touch_at(a_px));
  });
  /* The drag's steps are acts, through the door, in order (as a real drag's). */
  if (claimed) {
    host_act(host, [t = touch_at(a_px)](bContext &C, CanvasHost &h) {
      if (h.client->gestures) {
        h.client->gestures->drag(C, DragPhase::Began, t);
      }
    });
  }
  float2 last = a_px;
  for (int i = 1; i <= std::max(steps, 1); i++) {
    const float2 p = a_px + (b_px - a_px) * (float(i) / float(std::max(steps, 1)));
    host_act(host, [claimed, t = touch_at(p), delta = p - last](bContext &C, CanvasHost &h) {
      if (claimed && h.client->gestures) {
        h.client->gestures->drag(C, DragPhase::Moved, t);
      }
      else if (!claimed && h.client->adapter &&
               (h.client->gestures == nullptr || h.client->gestures->drag_empty_pans))
      {
        h.client->adapter->pan(C, *h.region(), delta);
      }
    });
    last = p;
  }
  host_act(host, [claimed, keep_held, t = touch_at(b_px)](bContext &C, CanvasHost &h) {
    if (claimed && !keep_held && h.client->gestures) {
      h.client->gestures->drag(C, DragPhase::Ended, t);
    }
    canvas_views_place(h);
  });
  return true;
}

bool pointer_px(const ARegion &region, float2 &r_px)
{
  auto it = hosts().find(const_cast<ARegion *>(&region));
  if (it == hosts().end()) {
    return false;
  }
  const CanvasHost &host = *it->second;
  if (host.forwarding) {
    r_px = host.forward_last.region_px;
    return true;
  }
  if (host.hover_inside) {
    r_px = host.hover_px;
    return true;
  }
  return false;
}

bool dev_type(ARegion &region, const char *ident, const char *text)
{
  auto it = hosts().find(&region);
  if (it == hosts().end()) {
    return false;
  }
  NSString *want = [NSString stringWithUTF8String:ident];
  SKTextField *found = nil;
  std::function<void(UIView *)> walk = [&](UIView *v) {
    if (found == nil && [v isKindOfClass:[SKTextField class]] &&
        [v.accessibilityIdentifier isEqualToString:want])
    {
      found = (SKTextField *)v;
    }
    for (UIView *sub in v.subviews) {
      walk(sub);
    }
  };
  for (UIView *v : it->second->overlay_views) {
    walk(v);
  }
  if (found == nil) {
    return false;
  }
  found.text = [NSString stringWithUTF8String:text];
  [found sendActionsForControlEvents:UIControlEventEditingChanged];
  return true;
}

std::string dev_canvas_state(ARegion &region)
{
  auto it = hosts().find(&region);
  if (it == hosts().end() || it->second->view == nil) {
    return "none";
  }
  SHCanvasView *view = it->second->view;
  const bool aside = view.alpha < 0.01 || view.window == nil || view.window.hidden;
  return aside ? "aside" : "shown";
}

std::string dev_canvas_info(ARegion &region)
{
  auto it = hosts().find(&region);
  if (it == hosts().end() || it->second->view == nil) {
    return "none";
  }
  const CanvasHost &host = *it->second;
  CAMetalLayer *layer = (CAMetalLayer *)host.view.layer;
  const GPUSharitCanvasWrapInfo now = GPU_sharit_canvas_wrap_info();
  char text[512];
  snprintf(text,
           sizeof(text),
           "drawable %.0f x %.0f; bounds %.1f x %.1f, scale %.2f, layer scale %.2f; wrapped %ld, "
           "presented %ld; last texture %p, %s, same texture %s, cache %d; present status %ld, "
           "error %ld, completed %ld; alpha %.2f, hidden %d, in a window %d",
           layer.drawableSize.width,
           layer.drawableSize.height,
           host.view.bounds.size.width,
           host.view.bounds.size.height,
           host.view.contentScaleFactor,
           layer.contentsScale,
           host.frames_wrapped,
           host.frames_presented,
           host.last_texture,
           host.last_wrap.made ? "made" : "found",
           host.last_wrap.same_texture ? "yes" : "NO",
           host.last_wrap.cache_size,
           now.present_status,
           now.present_error,
           now.presents_completed,
           host.view.alpha,
           int(host.view.hidden),
           int(host.view.window != nil));
  return std::string(text) + "; " +
         (host.forward_trace.empty() ? std::string() : "trace: " + host.forward_trace + "; ") +
         (host.forward_lift_trace.empty() ? std::string("lift: -") : host.forward_lift_trace);
}

bool dev_forward_release(ARegion &region, const bool cancel)
{
  auto it = hosts().find(&region);
  if (it == hosts().end() || !it->second->forwarding) {
    return false;
  }
  forward_end(*it->second, it->second->forward_last, cancel);
  return true;
}

bool dev_tap(ARegion &region, const float2 px, const int modifiers)
{
  auto it = hosts().find(&region);
  if (it == hosts().end() || door::context() == nullptr || it->second->client == nullptr) {
    return false;
  }
  CanvasHost *host = it->second.get();
  /* On the frame strip: as a touch there, it scrubs (true: it was the strip's). */
  if (host->strip_view != nil && !host->strip_view.hidden && host->view != nil) {
    const rcti vis = canvas_visible_rect(&region);
    const CGFloat px_per_pt = host->view.bounds.size.width > 0.0 ?
                                  CGFloat(BLI_rcti_size_x(&vis) + 1) / host->view.bounds.size.width :
                                  2.0;
    const CGPoint in_view = CGPointMake((px.x - vis.xmin) / px_per_pt,
                                        host->view.bounds.size.height -
                                            (px.y - vis.ymin) / px_per_pt);
    const CGPoint in_strip = [host->view convertPoint:in_view toView:host->strip_view];
    if ([host->strip_view pointInside:in_strip withEvent:nil]) {
      [host->strip_view scrubToX:in_strip.x];
      return true;
    }
  }
  Touch t = {};
  t.pointer = Pointer::Finger;
  t.modifiers = modifiers;
  t.region_px = px;
  t.view = host->client->adapter ?
               math::transform_point(host->client->adapter->region_to_view(region), px) :
               px;
  t.pressure = 1.0f;
  t.timestamp = CACurrentMediaTime();
  /* An act, through the door, as a real tap's (`onTap:`): true, it is queued. */
  host_act(host, [t](bContext &C, CanvasHost &h) {
    bool forward = false;
    if (h.client->gestures) {
      /* The client's own tap first, for every tap; Blender's tools only when it did not take it. */
      const bool taken = h.client->gestures->tap(C, t);
      forward = !taken && h.client->gestures->forward_to_blender(t);
    }
    if (forward) {
      /* (A finger's tap lands on what it means to touch; a tap that confirms a running operator
       * goes where it is.) */
      h.forward_offset = window_modal_operator_running(h.win()) ? float2(0.0f) :
                                                                finger_reach_offset(h, t);
      forward_tap(h, t);
      h.forward_offset = float2(0.0f);
    }
  });
  return true;
}

static NSArray *canvas_accessibility_elements(CanvasHost &host, UIView *container)
{
  NSMutableArray *elements = [NSMutableArray array];
  if (host.client == nullptr || host.region() == nullptr || container == nil) {
    return elements;
  }
  std::vector<AccessibilityItem> items;
  host_read(&host, [&](bContext &C) { host.client->accessibility_list(C, *host.region(), items); });
  const rcti vis = canvas_visible_rect(host.region());
  const CGSize size = container.bounds.size;
  const CGFloat w_px = BLI_rcti_size_x(&vis) + 1, h_px = BLI_rcti_size_y(&vis) + 1;
  const CGFloat sx = size.width > 0.0 ? w_px / size.width : 2.0;
  const CGFloat sy = size.height > 0.0 ? h_px / size.height : 2.0;
  for (const AccessibilityItem &item : items) {
    /* Region pixels to the view's points (top-left origin), at least 44 points about its middle. */
    const CGFloat x0 = (item.region_px.xmin - vis.xmin) / sx, x1 = (item.region_px.xmax - vis.xmin) / sx;
    const CGFloat y0 = size.height - (item.region_px.ymax - vis.ymin) / sy;
    const CGFloat y1 = size.height - (item.region_px.ymin - vis.ymin) / sy;
    CGRect frame = CGRectMake(MIN(x0, x1), MIN(y0, y1), fabs(x1 - x0), fabs(y1 - y0));
    frame = CGRectInset(frame, -MAX(0.0, (44.0 - frame.size.width) / 2.0), -MAX(0.0, (44.0 - frame.size.height) / 2.0));
    if (!CGRectIntersectsRect(frame, container.bounds)) {
      continue; /* Out of sight. */
    }
    SHCanvasA11yElement *element = [[SHCanvasA11yElement alloc] initWithAccessibilityContainer:container];
    element.accessibilityLabel = [NSString stringWithUTF8String:item.label.c_str()];
    element.accessibilityValue = item.value.empty() ? nil : [NSString stringWithUTF8String:item.value.c_str()];
    element.accessibilityHint = item.hint.empty() ? nil : [NSString stringWithUTF8String:item.hint.c_str()];
    element.accessibilityFrameInContainerSpace = frame;
    element.accessibilityTraits = (item.button ? UIAccessibilityTraitButton : UIAccessibilityTraitNone) |
                                  (item.selected ? UIAccessibilityTraitSelected : UIAccessibilityTraitNone);
    element.hostId = host.id;
    element.tapX = 0.5f * (item.region_px.xmin + item.region_px.xmax);
    element.tapY = 0.5f * (item.region_px.ymin + item.region_px.ymax);
    [elements addObject:element];
  }
  if (elements.count == 0) {
    UIAccessibilityElement *element = [[UIAccessibilityElement alloc] initWithAccessibilityContainer:container];
    element.accessibilityLabel = host.client->accessibility_name.empty() ?
                                     @"Editor" :
                                     [NSString stringWithUTF8String:host.client->accessibility_name.c_str()];
    element.accessibilityFrameInContainerSpace = container.bounds;
    [elements addObject:element];
  }
  return elements;
}

std::string dev_accessibility_text(ARegion &region)
{
  auto it = hosts().find(&region);
  if (it == hosts().end() || it->second->view == nil) {
    return "";
  }
  std::string text;
  for (UIAccessibilityElement *e in canvas_accessibility_elements(*it->second, it->second->view)) {
    const CGRect f = e.accessibilityFrameInContainerSpace;
    char line[64];
    snprintf(line, sizeof(line), " | %.0f %.0f %.0f %.0f\n", f.origin.x, f.origin.y, f.size.width, f.size.height);
    text += std::string(e.accessibilityLabel.UTF8String ?: "") + " | " +
            std::string(e.accessibilityValue.UTF8String ?: "") + line;
  }
  return text;
}

std::string dev_long_press(ARegion &region, const float2 px)
{
  auto it = hosts().find(&region);
  if (it == hosts().end() || door::context() == nullptr || it->second->client == nullptr) {
    return "no canvas";
  }
  CanvasHost *host = it->second.get();
  Touch t = {};
  t.pointer = Pointer::Finger;
  t.region_px = px;
  t.view = host->client->adapter ?
               math::transform_point(host->client->adapter->region_to_view(region), px) :
               px;
  t.pressure = 1.0f;
  t.timestamp = CACurrentMediaTime();
  return long_press_route(*host, t);
}

std::string dev_overlay_text(ARegion &region)
{
  auto it = hosts().find(&region);
  if (it == hosts().end()) {
    return "";
  }
  std::string text;
  std::function<void(UIView *)> walk = [&](UIView *v) {
    if ([v isKindOfClass:[UILabel class]] && !v.hidden && v.superview && !v.superview.hidden) {
      NSString *t = ((UILabel *)v).text;
      if (t.length) {
        text += std::string(t.UTF8String) + "\n";
      }
    }
    for (UIView *sub in v.subviews) {
      walk(sub);
    }
  };
  for (UIView *v : it->second->overlay_views) {
    if (!v.hidden) {
      walk(v);
      /* (A client's view that is not made of labels may say its own state: `-devState`.) */
      if ([v respondsToSelector:@selector(devState)]) {
        NSString *state = [v performSelector:@selector(devState)];
        if ([state isKindOfClass:NSString.class] && state.length) {
          text += std::string(state.UTF8String) + "\n";
        }
      }
    }
  }
  /* The status line, then the frame strip as "strip: frames 1-3 at 2, 4 ranges". */
  if (it->second->status_view != nil && !it->second->status_view.hidden) {
    walk(it->second->status_view);
  }
  if (it->second->strip_view != nil && !it->second->strip_view.hidden) {
    text += std::string("strip: ") + [it->second->strip_view devState].UTF8String + "\n";
  }
  /* The finger's reach in region pixels and what the last hand-over was moved by ("reach: 44 px,
   * last 12,-30", with " eased" when that shift was not carried, and "; end 5,-8" when the release
   * was moved); no line when the last finger was taken where it touched and let go. */
  if (it->second->reach_last != float2(0.0f) || it->second->reach_end_last != float2(0.0f)) {
    char line[160];
    snprintf(line,
             sizeof(line),
             "reach: %.0f px, last %.0f,%.0f%s",
             finger_reach_px(*it->second),
             it->second->reach_last.x,
             it->second->reach_last.y,
             it->second->reach_last_eased ? " eased" : "");
    text += line;
    if (it->second->reach_end_last != float2(0.0f)) {
      snprintf(line,
               sizeof(line),
               "; end %.0f,%.0f",
               it->second->reach_end_last.x,
               it->second->reach_end_last.y);
      text += line;
    }
    text += "\n";
  }
  return text;
}

std::string dev_layout_text(ARegion &region)
{
  auto it = hosts().find(&region);
  if (it == hosts().end() || it->second->view == nil) {
    return "";
  }
  CanvasHost &host = *it->second;
  int showing = 0;
  const std::vector<LayoutRect> layout = layout_rects_in_canvas(host, &showing);
  std::vector<LayoutRect> mine;
  if (host.strip_view != nil && !host.strip_view.hidden) {
    mine.push_back({"strip", host.strip_view.frame});
  }
  if (host.status_view != nil && !host.status_view.hidden) {
    mine.push_back({"status", host.status_view.frame});
  }
  for (UIView *v : host.overlay_views) {
    if (!v.hidden && v.alpha >= 0.01 && v.superview != nil && !CGRectIsEmpty(v.frame)) {
      mine.push_back({"overlay", [host.view convertRect:v.bounds fromView:v]});
    }
  }
  int overlaps = 0;
  double nearest = 1.0e9;
  std::string pairs, nearest_pair = "none";
  for (const LayoutRect &m : mine) {
    for (const LayoutRect &l : layout) {
      const CGRect both = CGRectIntersection(m.rect, l.rect);
      if (!CGRectIsNull(both) && both.size.width > 0.01 && both.size.height > 0.01) {
        overlaps++;
        pairs += " " + m.name + " over " + l.name + ";";
      }
      /* How far apart the two are (0 when they touch or cross). */
      const double dx = std::max({0.0,
                                  double(CGRectGetMinX(l.rect) - CGRectGetMaxX(m.rect)),
                                  double(CGRectGetMinX(m.rect) - CGRectGetMaxX(l.rect))});
      const double dy = std::max({0.0,
                                  double(CGRectGetMinY(l.rect) - CGRectGetMaxY(m.rect)),
                                  double(CGRectGetMinY(m.rect) - CGRectGetMaxY(l.rect))});
      const double apart = std::sqrt(dx * dx + dy * dy);
      if (apart < nearest) {
        nearest = apart;
        nearest_pair = m.name + " to " + l.name;
      }
    }
  }
  char line[256];
  std::string text;
  snprintf(line,
           sizeof(line),
           "overlaps: %d (%d of the canvas's views against %d of the layout's that reach into the "
           "canvas, %d showing)%s\n",
           overlaps,
           int(mine.size()),
           int(layout.size()),
           showing,
           pairs.c_str());
  text += line;
  if (!mine.empty() && !layout.empty()) {
    snprintf(line, sizeof(line), "nearest: %.1f pt (%s)\n", nearest, nearest_pair.c_str());
    text += line;
  }
  {
    /* The host's own views (the strip, the status line) against the client's own overlay views. */
    const std::vector<LayoutRect> client = client_rects_in_canvas(host);
    int inside = 0;
    std::string inside_pairs;
    for (const LayoutRect &m : mine) {
      if (m.name == "overlay") {
        continue;
      }
      for (const LayoutRect &c : client) {
        const CGRect both = CGRectIntersection(m.rect, c.rect);
        if (!CGRectIsNull(both) && both.size.width > 0.01 && both.size.height > 0.01) {
          inside++;
          inside_pairs += " " + m.name + " over a client view;";
        }
      }
    }
    snprintf(line,
             sizeof(line),
             "inside: %d (the canvas host's views against %d of the client's own)%s\n",
             inside,
             int(client.size()),
             inside_pairs.c_str());
    text += line;
  }
  for (const std::vector<LayoutRect> *list :
       std::initializer_list<const std::vector<LayoutRect> *>{&mine, &layout})
  {
    for (const LayoutRect &r : *list) {
      snprintf(line,
               sizeof(line),
               "%s: %s %.1f %.1f %.1f x %.1f\n",
               list == &mine ? "canvas" : "layout",
               r.name.c_str(),
               r.rect.origin.x,
               r.rect.origin.y,
               r.rect.size.width,
               r.rect.size.height);
      text += line;
    }
  }
  if (host.strip_view != nil && !host.strip_view.hidden) {
    /* Where a touch scrubs, in region pixels: the track's two ends and the row's middle. */
    const CGRect track = [host.view convertRect:[host.strip_view trackFrame]
                                       fromView:host.strip_view];
    const rcti vis = canvas_visible_rect(host.region());
    const CGSize size = host.view.bounds.size;
    const CGFloat px_per_pt = size.width > 0.0 ? CGFloat(BLI_rcti_size_x(&vis) + 1) / size.width :
                                                 2.0;
    snprintf(line,
             sizeof(line),
             "track: %.1f %.1f %.1f\n",
             vis.xmin + CGRectGetMinX(track) * px_per_pt,
             vis.xmin + CGRectGetMaxX(track) * px_per_pt,
             vis.ymin + (size.height - CGRectGetMidY(track)) * px_per_pt);
    text += line;
  }
  else if (host.strip != nullptr) {
    text += "track: none (no room for the strip)\n";
  }
  return text;
}

/** \} */

}  // namespace blender::ed::sharit::canvas
