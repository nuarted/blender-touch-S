/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * The native frame strip of a canvas (Touch, style 1): what Blender draws along the bottom of the
 * Image Editor's and the Movie Clip editor's main region (`draw_image_cache`,
 * `draw_movieclip_cache`: the cached frames, the active track's markers and keyframes, the frames
 * the solve failed on, a mask's shape keys, the current frame with its number), as a native view:
 * interface around the picture, not content (decided 2026-11-24). One piece for both editors.
 *
 * The editor's client describes the strip each time it draws (#canvas::frame_strip_set in
 * `sharit_editor_canvas.hh`); the host keeps the view at the canvas's bottom and updates it on the
 * next run-loop turn. A touch or drag on the strip scrubs: the host calls the editor's own
 * change-frame operator (Blender's, by name) with the frame under the finger. The strip is drawn
 * thin; its touch area is 44 points high.
 *
 * The ruler form (2026-11-24, the Movie Clip editor's Graph and Dopesheet views; meant for the
 * Graph and Dope Sheet editors too): an editor whose picture has time across it says which frames
 * lie at its canvas's left and right edges (`view_from`, `view_to`). The strip is then a time
 * ruler: a frame is drawn where the view has it across the canvas, whatever stretch of the row
 * the strip itself takes (the host keeps it clear of the Touch layout's views: the part of the
 * axis under one of them is not shown, and a two-finger pan brings any frame out from under it),
 * with the frame numbers as ticks in place of the track. A touch still scrubs to the frame under
 * the finger.
 *
 * Markers (12-04, F1 step 2; the master's rule of 12-02): the ruler of the animation editors lies
 * over Blender's marker row and draws Blender's markers itself (`FrameStrip::markers`). A touch
 * that begins on a mark (within a finger's reach, 22 points) is Blender's on that marker, through
 * the door with Blender's own operators: a tap selects it (`marker.select`), a drag moves it
 * (`marker.move`, the selected ones together), a second tap opens its name
 * (`TOPBAR_PT_name_marker`), a long press opens the editor's Marker menu. Any other touch scrubs;
 * with Lock Markers a drag from a mark scrubs too.
 */

#pragma once

#include <string>
#include <vector>

namespace blender::ed::sharit::canvas {

enum class FrameStripKind {
  Cached = 0,  /* In the editor's frame cache. */
  Tracked,     /* The active track has a marker on this frame. */
  TrackedHeld, /* The active track's marker of an earlier frame stands for this one. */
  Keyframe,    /* The active track's marker here is a keyframe. */
  Failed,      /* The camera solve has no camera for this frame. */
  SolveKey,    /* One of the camera solve's two keyframes. */
  MaskKey,     /* The active mask layer has a shape key here. */
};

/** Frames `from`..`to` (scene frames, both included) of one kind. */
struct FrameStripRange {
  int from = 0;
  int to = 0;
  FrameStripKind kind = FrameStripKind::Cached;
  bool operator==(const FrameStripRange &other) const
  {
    return from == other.from && to == other.to && kind == other.kind;
  }
};

/** One of Blender's time markers, as the editor shows it. */
struct FrameStripMarker {
  int frame = 0;
  bool selected = false;
  std::string name;
  bool operator==(const FrameStripMarker &other) const
  {
    return frame == other.frame && selected == other.selected && name == other.name;
  }
};

struct FrameStrip {
  int sfra = 1; /* The scene's range. */
  int efra = 1;
  int cfra = 1; /* The current frame. */
  std::vector<FrameStripRange> ranges;
  /* Blender's operator that sets the frame from this editor ("CLIP_OT_change_frame",
   * "IMAGE_OT_change_frame"): called with its "frame" property when the strip is scrubbed. */
  std::string change_frame_operator;
  /* The ruler form: the frames at the canvas's left and right edges (the editor's view). Both 0:
   * the strip form, the scene's range from end to end. */
  float view_from = 0.0f;
  float view_to = 0.0f;
  /* The ruler's numbers in seconds (`fps` frames each) instead of frames. */
  bool seconds = false;
  float fps = 24.0f;
  /* The ruler form: Blender's markers where the editor shows them (`ED_markers_region_visible`;
   * the editor's list, `ED_context_get_markers`), in Blender's list order. */
  std::vector<FrameStripMarker> markers;
  /* The scene's Lock Markers: a drag from a mark scrubs, as anywhere else. */
  bool markers_locked = false;
  /* Blender's marker menu of this editor ("DOPESHEET_MT_marker"): a long press on a mark. */
  std::string marker_menu;
  bool operator==(const FrameStrip &other) const
  {
    return sfra == other.sfra && efra == other.efra && cfra == other.cfra &&
           ranges == other.ranges && change_frame_operator == other.change_frame_operator &&
           view_from == other.view_from && view_to == other.view_to &&
           seconds == other.seconds && fps == other.fps && markers == other.markers &&
           markers_locked == other.markers_locked && marker_menu == other.marker_menu;
  }
  bool is_ruler() const
  {
    return view_to > view_from;
  }
};

/** Adds frame `frame` of `kind` to `ranges`, joining it to the last range when it continues it
 * (frames are added in rising order per kind). */
inline void frame_strip_add(std::vector<FrameStripRange> &ranges,
                            const int frame,
                            const FrameStripKind kind)
{
  if (!ranges.empty() && ranges.back().kind == kind && ranges.back().to + 1 == frame) {
    ranges.back().to = frame;
    return;
  }
  ranges.push_back({frame, frame, kind});
}

}  // namespace blender::ed::sharit::canvas

#ifdef __OBJC__
#  import <UIKit/UIKit.h>

/** What a touch on one of the strip's marks asks of Blender (#SHFrameStripView.onMarker). */
typedef NS_ENUM(NSInteger, SHFrameStripMarkerAction) {
  /** A tap: Blender's click on the marker (`marker.select`). */
  SHFrameStripMarkerSelect,
  /** A drag let go: Blender's left drag from the marker, `frames` along (`marker.select` when it
   * was not selected, then `marker.move`). */
  SHFrameStripMarkerMove,
  /** A second tap on it: Blender's double click there (the marker's name, `TOPBAR_PT_name_marker`). */
  SHFrameStripMarkerRename,
  /** A long press: the editor's marker menu (`FrameStrip::marker_menu`), the marker selected. */
  SHFrameStripMarkerMenu,
};

/** The strip's view. The host owns one per canvas that has a strip. */
@interface SHFrameStripView : UIView
/** The view's height: the touch area (44 points); the strip itself is drawn thinner inside it. */
+ (CGFloat)touchHeight;
- (void)setStrip:(const blender::ed::sharit::canvas::FrameStrip &)strip;
/** Called with the frame under the finger while it scrubs (only when the frame changes). */
@property(nonatomic, copy) void (^onScrub)(int frame);
/** Called when a touch that began on a mark (the ruler form, within a finger's reach of it) ends
 * as `action`; `index` is the marker's in `FrameStrip::markers`, `frame` its frame. */
@property(nonatomic, copy) void (^onMarker)
    (SHFrameStripMarkerAction action, int index, int frame, int frames);
/** The mark a touch at `x` (the view's own coordinates) takes: the nearest within a finger's
 * reach (22 points), its index in `FrameStrip::markers`; -1 for none. */
- (int)markerAtX:(CGFloat)x;
/** Where the mark `index` is drawn, along x in the view's own coordinates. */
- (CGFloat)xOfMarker:(int)index;
/** The frame a touch at `x` (the view's own coordinates) scrubs to. */
- (int)frameAtX:(CGFloat)x;
/** Scrubs to the frame at `x`, as a touch there does (the development hooks' way in). */
- (void)scrubToX:(CGFloat)x;
/** The track in the view's own coordinates: its two ends along x, across the view's whole
 * height (a touch anywhere in the height scrubs). The ruler form: the stretch of the ruler that
 * shows (the frames along it are the view's, not the scene's range from end to end). */
- (CGRect)trackFrame;
/** Development: "frames 1-3 at 2, 4 ranges"; the ruler form adds ", ruler 0.0-250.0". */
- (NSString *)devState;
@end
#endif
