/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * The native canvas host for Touch (style 1) editors. API v1 since 2026-11-23, extended since
 * without breaking it (v1.1 viewport targets, v1.2 frame strip and status line, v1.3 and v1.4 the
 * finger's reach, v1.5 VoiceOver lists, v1.6 add-ons' draw callbacks, v1.7 the draw manager's
 * content and a framebuffer per host, v1.8 `call_in_region`, modifiers on handed-over taps and the
 * plain target's pixel-space offset). Clients: the Image and UV Editor (`sharit_image_editor.mm`),
 * the Movie Clip editor (`sharit_clip_editor.mm`), the Dope Sheet, Timeline, Graph Editor, Drivers
 * and NLA with their channel lists (`sharit_action_editor.mm`), the node editors
 * (`node/sharit_node_canvas.mm`). Overview: docs/sharit/canvas_host_and_editors.md.
 *
 * One host per native editor region. It places a native view over the region (in the overlay
 * window, so Blender's window never sees the canvas's touches), draws the editor's content into
 * that view's Metal layer through Blender's GPU module (as SHARiT's sculpt frame draws its
 * drawable), routes touches to the editor's client, and keeps Blender's own view state (View2D,
 * SpaceImage zoom/offset) the single source of truth. Blender keeps all logic: data, operators,
 * modal operators, keymaps, undo, notifier listeners.
 *
 * Rules (as the native panel hosts in `sharit_panels.mm` follow them):
 * - UIKit work never runs inside Blender's draw: hosts record what changed; views are created,
 *   placed, resized and removed on the next run-loop turn. (Encoding Metal work into the view's
 *   layer is not UIKit view work: it happens in Blender's draw of the region, as SHARiT's sculpt
 *   frame draws into its drawable.)
 * - Every tick each host checks it is still valid; when not, it is removed on the next turn and
 *   `frame_region_native_set(region, false)` hands the region back to Blender.
 * - Drawing is coalesced: at most one draw per display frame, none while the app is in the
 *   background.
 *
 * Two kinds of target, as Blender has two kinds of region (v1.1, 2026-11-24, additive):
 * - **The plain target** (every client unless it asks otherwise): the layer itself, display
 *   values, blended as display values. That is how Blender draws a region that is not a viewport
 *   region: the Movie Clip editor, the Graph Editor, the Dope Sheet, the timeline (an 8 bit
 *   target, `wm_draw_region_buffer_create`). The Clip editor's client stays on it.
 * - **Blender's viewport structure** (opt-in: #ContentDrawer::wants_viewport and
 *   #ContentDrawer::draw_viewport): for an editor whose main region is a viewport region in
 *   Blender (`wm_region_use_viewport_by_type`: the 3D view, the Image Editor, the node editors,
 *   the sequencer's preview). There Blender draws the picture into a float color texture in
 *   scene linear and everything else into an 8 bit sRGB overlay texture, where its shaders
 *   write linear and blending is in linear light. Blender then merges the two in one of two
 *   ways (`gpu_viewport_draw_colormanaged`), and the host has both (#ColorSource::managed):
 *   with color management set on the viewport (the 3D view, the Image Editor, the sequencer's
 *   preview) `(picture_displayed^2.2 * (1 - overlay.a) + overlay)^(1/2.2)`; without it (the node
 *   editors) `sRGB(picture * (1 - overlay.a) + overlay)`, the sRGB curve itself. The host gives
 *   such a client the same two targets and the same merge. A client that does not ask is not
 *   touched by it.
 */

#pragma once

#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "BLI_math_matrix_types.hh"
#include "BLI_math_vector_types.hh"
#include "BLI_rect.hh"

#include "sharit_frame_strip.hh"

namespace blender {
struct ARegion;
struct ColorManagedDisplaySettings;
struct ColorManagedViewSettings;
struct Image;
struct ImageUser;
struct Mask;
struct Scene;
struct ScrArea;
struct bContext;
struct wmWindow;
namespace gpu {
class FrameBuffer;
class Texture;
}
}  // namespace blender

namespace blender::ed::sharit::canvas {

/* -------------------------------------------------------------------- */
/** \name Space adapters
 *
 * The editor's 2D space <-> region pixels, read and written through Blender, so Blender's
 * operators (View All, zoom ratios, select) always agree with what the canvas shows.
 * \{ */

class SpaceAdapter {
 public:
  virtual ~SpaceAdapter() = default;
  /** Region px (Blender's, origin bottom-left) -> the editor's 2D space, for the region now. */
  virtual float3x3 region_to_view(const ARegion &region) const = 0;
  /** Pan by a region-px delta / zoom by a factor about a region-px point: writes Blender's state,
   * validates it as Blender's own pan/zoom operators do, tags the region for redraw. */
  virtual void pan(bContext &C, ARegion &region, float2 delta_px) = 0;
  virtual void zoom(bContext &C, ARegion &region, float factor, float2 about_px) = 0;
};

/* Each client brings its own adapter: the Image Editor's is in `sharit_image_editor.mm`
 * (`SpaceImage.zoom/xof/yof` with Blender's zoom limits, then `region->v2d` rebuilt from them, as
 * `image_main_region_set_view2d`, since operators read the v2d); the node editors' View2D one is
 * in `node/sharit_node_canvas.mm` (`region->v2d.cur`, then `UI_view2d_curRect_validate` and
 * `ED_region_tag_redraw`). The two factories declared here until 11-23 (`space_adapter_view2d`,
 * `space_adapter_image`) were never defined and are gone; a shared View2D adapter comes here when
 * a second View2D editor needs one. */

/** \} */

/* -------------------------------------------------------------------- */
/** \name Touches and gestures
 *
 * The host recognizes; the client claims. Unclaimed one-finger drags on empty space pan (if
 * `drag_empty_pans`), pinch zooms about the pinch, two-finger pan pans, two-finger tap undoes,
 * three-finger tap redoes (design language G3).
 * \{ */

enum class Pointer { Finger, Pencil, Trackpad };
enum Modifiers { MOD_SHIFT = 1, MOD_CTRL = 2, MOD_ALT = 4 }; /* Keyboard or the puck's latched keys. */

struct Touch {
  Pointer pointer;
  int modifiers;
  float2 region_px; /* Blender's region pixels (bottom-left origin). */
  float2 view;      /* The editor's 2D space (through the adapter). */
  float pressure;   /* Pencil; 1 for a finger. */
  float2 tilt;      /* Pencil altitude, azimuth. */
  double timestamp;
};

enum class DragPhase { Began, Moved, Ended, Cancelled };

/** What a client says is under a touch, for the input table (`wm_ios_input_table.cc`, F4 step
 * 3). The client names the place; the table says what the gesture becomes there. */
enum class Under {
  /** The client has not learned to say: the host keeps its older rule (`forward_to_blender`,
   * `drag_claim`, `drag_empty_pans`). */
  Unconverted,
  /** A list (a channel list). */
  List,
  /** Content with nothing under the touch that Blender's left drag there would take hold of. */
  Empty,
  /** An item Blender's left drag takes hold of, by Blender's own pick at Blender's own distance
   * (a UV under the Tweak tool, a mask point, a gizmo's handle). */
  Item,
  /** Content where a click paints. */
  Paint,
};

class GestureHandler {
 public:
  virtual ~GestureHandler() = default;
  /** Tap (one finger, Pencil or trackpad click): asked first for every tap on the canvas. True:
   * the client took it. False: the tap goes to Blender's own tools when `forward_to_blender` says
   * so for it (a click there), else nowhere. */
  virtual bool tap(bContext & /*C*/, const Touch & /*t*/)
  {
    return false;
  }
  /** What is under the touch (asked when a drag or a tap begins). */
  virtual Under under(bContext & /*C*/, const Touch & /*t*/)
  {
    return Under::Unconverted;
  }
  /** A one-finger/Pencil drag starts: claim it (a node, socket, UV vertex, gizmo handle, or a
   * Pencil box select on empty space) or not (then it pans when `drag_empty_pans`). */
  virtual bool drag_claim(bContext & /*C*/, const Touch & /*start*/)
  {
    return false;
  }
  /** A redraw tag made here draws on the next display frame (the host requests it directly). */
  virtual void drag(bContext & /*C*/, DragPhase /*phase*/, const Touch & /*t*/) {}
  /** Long press (finger; Pencil hold): by default the menu `menu_name()` opens there. */
  virtual bool long_press(bContext & /*C*/, const Touch & /*t*/)
  {
    return false;
  }
  virtual const char *menu_name(const Touch & /*t*/) const
  {
    return nullptr;
  }
  /** Two-finger double tap: by default this operator (View All). */
  virtual const char *view_all_operator() const
  {
    return nullptr;
  }
  /** Pencil hover and trackpad pointer (tool cursors, highlights); `inside` false when it leaves. */
  virtual void hover(bContext & /*C*/, const Touch & /*t*/, bool /*inside*/) {}
  /** Blender's own modal operators (paint strokes, transform from a key, stitch): when true for a
   * touch, the host feeds that touch to Blender as events through GHOST's own touch-to-event path
   * (an exported GHOST function, as the number pad and keyboard bar use; no second copy of the
   * rules), with the region as the event's region, and only draws. */
  virtual bool forward_to_blender(const Touch & /*start*/) const
  {
    return false;
  }
  /** A finger's reach (v1.3, 2026-11-24, additive). Blender's pick distances are a mouse's (a mask
   * point: 19 pixels, under 10 points). Before a finger's tap or drag is handed to Blender, the
   * host asks what the finger means to touch: the nearest thing of the editor's that Blender's own tool would pick (a marker,
   * one of its handles, a mask point, a node's socket) within `reach_px` of the touch, when
   * Blender's pick finds nothing at the touch itself. True with that thing's place in region
   * pixels in `r_region_px`: the host then hands the gesture over as if it had started there (the
   * whole gesture moved by the difference, so a drag moves the thing by the finger's travel and
   * Blender's own pick, at its own distance, decides what is taken). `reach_px` is 22 points (half
   * of Apple's 44-point target, SHARiT's finger zone on editor edges) in the region's pixels.
   * Not asked for the Pencil or a pointer (they are exact), with Ctrl held (Blender's "add
   * here"), nor while an operator of Blender's runs modally (the cursor goes on from where it
   * is). Optional: without it a finger picks at Blender's distances. */
  virtual bool finger_reach(bContext & /*C*/,
                            const Touch & /*t*/,
                            float /*reach_px*/,
                            float2 & /*r_region_px*/)
  {
    return false;
  }
  /** Whether a reach's shift stays with the drag (v1.4, 2026-11-24, additive): asked once when a
   * finger's drag begins with a reach. True (the default): the whole drag is moved by it, right
   * for a drag that moves the thing it took (a mask point, a marker, a node), which then goes by
   * the finger's travel. False, for a drag that ends on a target (a link drawn from one socket to
   * another): the host eases the shift out over the first 22 points of the finger's travel from
   * where it went down, so from there on, the release included, Blender's cursor is where the
   * finger is. */
  virtual bool finger_reach_carries(bContext & /*C*/, const Touch & /*start*/)
  {
    return true;
  }
  /** A reach for the drop (v1.4, additive): asked once when a finger's handed-over drag is let go
   * (not when it is cancelled, not for the Pencil or a pointer, not when the drag joined an
   * operator that was already running). True with a place in region pixels within `reach_px` of
   * the release: the host sends one more move to that place and releases there (a link let go
   * beside a socket lands on it). The client decides when: it knows which of Blender's operators
   * runs and whether Blender's own pick finds something at the release already.
   * The host asks before the release is sent, and the gesture's events are still in Blender's
   * queue then: after a quick drag Blender may not have handled even the press, so no operator of
   * Blender's can be read yet (a development drag, sent in one batch, is always like that).
   * Remember at the gesture's start, in `finger_reach`, what the drop will look for, and read
   * Blender's running operator only when there is one (the node canvas, 11-24). */
  virtual bool finger_reach_end(bContext & /*C*/,
                                const Touch & /*t*/,
                                float /*reach_px*/,
                                float2 & /*r_region_px*/)
  {
    return false;
  }
  /** Drag and drop onto the canvas (UIDropInteraction): `drop_over` while a drag is over the
   * canvas (show where it lands; false refuses), `drop` on release. `type` names the payload
   * ("node_type", "asset", "image", ...); the payload is the source's data. */
  virtual bool drop_over(bContext & /*C*/,
                         const Touch & /*t*/,
                         const char * /*type*/,
                         const void * /*payload*/)
  {
    return false;
  }
  virtual bool drop(bContext & /*C*/,
                    const Touch & /*t*/,
                    const char * /*type*/,
                    const void * /*payload*/)
  {
    return false;
  }
  bool drag_empty_pans = true;
};

/* Touch routing:
 * - The canvas body is a real native view in the overlay window covering the region: Blender's
 *   window never sees its touches (no pass-through), so GHOST's recognizers never act alongside
 *   the host's. Pencil hover and trackpad scroll are handled by the host the same way.
 * - Hardware keyboard: while a canvas has focus (the last touch or hover was in it), key events go
 *   to Blender's keymaps for that region with the event cursor at the last touch or hover, so
 *   Shift+A, G, Ctrl+G act where the user is. */

/** \} */

/* -------------------------------------------------------------------- */
/** \name Drawing
 * \{ */

/**
 * The client draws in Blender's usual region pixel space (origin bottom left, `wmOrtho2` 0..w,
 * 0..h): the host has the drawable's Y flip on (`GPU_matrix_sharit_flip_y_set`, the drawable's rows
 * run top to bottom) for everything that takes Blender's matrices (immediate mode, batches with
 * builtin shaders). A client's own shader that doesn't read Blender's matrices flips Y itself.
 */
struct ColorSource;

struct DrawInfo {
  gpu::Texture *target = nullptr; /* The view's drawable this frame (display values, sRGB). */
  /* In #ContentDrawer::draw_viewport only: the two targets of Blender's viewport structure, the
   * size of the visible rectangle, cleared to nothing. `color_fb`: the picture, scene linear,
   * 16 bit float. `overlay_fb`: everything else, 8 bit sRGB (Blender's shaders write linear into
   * it and the hardware blends in linear); it is the one bound when the call starts. */
  gpu::FrameBuffer *color_fb = nullptr;
  gpu::FrameBuffer *overlay_fb = nullptr;
  /** The two targets' textures (v1.7, 2026-11-25), for a client that draws them elsewhere and
   * copies them in (`GPU_texture_copy`: the same size and formats as Blender's GPUViewport). */
  gpu::Texture *color_tx = nullptr;
  gpu::Texture *overlay_tx = nullptr;
  /** Set by #ContentDrawer::draw_viewport when Blender's draw manager drew the content (v1.7): it
   * called the region's PRE_VIEW and POST_VIEW callbacks itself, so the host calls only
   * POST_PIXEL. */
  mutable bool view_callbacks_drawn = false;
  /* In #ContentDrawer::draw: the viewport layer is already on the target (draw_viewport returned
   * true), so the target isn't to be cleared. */
  bool viewport_merged = false;
  int2 size_px = int2(0);         /* Region size in pixels. */
  float3x3 view_to_region = float3x3::identity(); /* 2D space -> region pixels (bottom left). */
  float point_px = 1.0f;          /* Pixels per point (touch-sized handles). */
  rctf visible_view = {};         /* The part of the editor's 2D space on screen (culling). */
};

class ContentDrawer {
 public:
  virtual ~ContentDrawer() = default;
  /** Draw the content into `info.target` through Blender's GPU module. Called at most once per
   * display frame, when the region was tagged for redraw (Blender's listeners stay in charge). */
  virtual void draw(const bContext &C, const ARegion &region, const DrawInfo &info) = 0;
  /** Whether #draw_viewport is to be called this frame (the host keeps its two targets only
   * while this says so: they are the size of the canvas, 12 bytes a pixel). */
  virtual bool wants_viewport(const bContext & /*C*/)
  {
    return false;
  }
  /**
   * Optional (see #wants_viewport): the layer that Blender draws
   * through its viewport structure for this kind of region (`wm_region_use_viewport_by_type`:
   * the Image Editor, the node editors). Blender draws the picture into a float color texture in
   * scene linear and everything else into an 8 bit sRGB overlay texture, where blending is in
   * linear light, and shows `(picture_displayed^2.2 * (1 - overlay.a) + overlay)^(1/2.2)`
   * (`gpu_viewport_draw_colormanaged`). Called before #draw with `info.color_fb` and
   * `info.overlay_fb`, in region pixels, rows bottom to top. Return true with `r_color` set (the
   * view and display settings of the merge): the host then puts the two onto the target with
   * Blender's own display shader and its overlay merge, and calls #draw for what the client
   * still draws in display values on top. False: nothing was drawn, #draw does it all.
   */
  virtual bool draw_viewport(const bContext & /*C*/,
                             const ARegion & /*region*/,
                             const DrawInfo & /*info*/,
                             ColorSource & /*r_color*/)
  {
    return false;
  }
  /** Add-ons' and tools' draw callbacks (`ED_region_draw_cb_draw`, v1.6, 2026-11-25): after the
   * content the host calls the region's POST_VIEW list in the View2D's space and then its
   * POST_PIXEL list in region pixels (as `ED_region_do_draw` does after every region's draw): in a
   * viewport region into the overlay target after #draw_viewport (as the draw manager does), on
   * the plain target after #draw. PRE_VIEW is the client's: in a viewport region Blender's image
   * engine covers it, and on the plain target only the client knows the place under its picture
   * (Blender's node_draw calls it after the background). True: the client takes care of the
   * callbacks itself and the host calls none (the Movie Clip editor's regions, for now). */
  virtual bool own_callbacks() const
  {
    return false;
  }
};

/** \} */

/* -------------------------------------------------------------------- */
/** \name The client and the host's lifetime
 * \{ */

/** One thing on a canvas for VoiceOver (v1.5, 2026-11-24, additive). */
struct AccessibilityItem {
  std::string label;    /* What it is: "Track SHT_a", "Node Principled BSDF". */
  std::string value;    /* Its state, said after the label: "selected, locked". */
  std::string hint;     /* What activating it does, when that is not plain. */
  rctf region_px = {};  /* Where it is, region pixels (bottom-left origin); the host makes it at
                         * least 44 points square about its middle. */
  bool button = true;   /* Activating it does something (a tap at its middle). */
  bool selected = false;
};

/** What an editor gives its host. Owned by the host, destroyed with it. */
struct CanvasClient {
  std::unique_ptr<SpaceAdapter> adapter;
  std::unique_ptr<GestureHandler> gestures;
  std::unique_ptr<ContentDrawer> drawer;
  /** VoiceOver (v1.5): the things on the canvas a finger can take (nodes, sockets, markers, mask
   * points), in the order VoiceOver should read them. The host asks when VoiceOver looks at the
   * canvas (with the client's area and region in the context), turns them into accessibility
   * elements of the canvas view, and makes VoiceOver's double tap on one a tap at its middle,
   * routed as a real tap (the client's own tap first, else Blender's click). Empty (the default):
   * the canvas is one element named after its editor. (Replaces the `accessibility_items` declared
   * with a void pointer until 11-24, which no client had filled.) */
  virtual void accessibility_list(const bContext & /*C*/,
                                  const ARegion & /*region*/,
                                  std::vector<AccessibilityItem> & /*r_items*/)
  {
  }
  /** The canvas's own name for VoiceOver when it lists nothing ("Movie Clip Editor"). */
  std::string accessibility_name;
  virtual ~CanvasClient() = default;
};

using MakeClientFn = std::unique_ptr<CanvasClient> (*)(ScrArea &area, ARegion &region);

/**
 * Called from the editor's main-region draw callback, first thing (for editors whose layout is
 * part of their draw, after their layout-only pass). When the editor is native for `region`
 * (`native`: style 1 with the editor's switch on): ensures the host (its view is created and
 * placed on the next run-loop turn, never inside Blender's draw), and once the view exists, draws
 * the content into the view's Metal layer now (Blender's GPU context is active here, and Blender's
 * redraw tags decide when a region draws: at most once per pass of its loop, none while the app is
 * in the background), and returns true: the callback returns without Blender's drawing.
 * `frame_region_native_set(region, true)` routes touches to the view. Returns false (Blender draws)
 * when `native` is false; a host left from before is then removed.
 *
 * Touch only: outside interface style 1 the host refuses (as if `native` were false), whatever the
 * client passes, so a client needn't test the style itself (it still decides its own switches and
 * what it covers). Classic Desktop never gets a canvas; the SHARiT interface (style 2) gets none
 * until the host is opened to it on purpose.
 *
 * Blender's own popups: while the overlay's give-way has the canvas view out of sight (a search,
 * popover or dialog over it), this returns false and the editor must draw itself as it does
 * without a canvas. The host tags the region for redraw when the canvas is hidden and when it
 * comes back, and takes the region's native mark off meanwhile (the window's drawing skips a
 * native region), so the editor under the popup is never left empty and the canvas returns at once.
 */
bool region_draw(const bContext &C, ARegion &region, bool native, MakeClientFn make_client);

/**
 * Validity, every tick (the pattern of the panel hosts' `sync_hosts` / `region_invalid_reason`): a host is
 * removed on the next turn, with its overlay and canvas views and its client, and the region handed
 * back to Blender (`frame_region_native_set(region, false)`), when its region is gone or changed:
 * area freed or its type changed, screen or workspace switched, region hidden, placed off the
 * window by the frame, Touch switched off, the editor's switch off, file load. Editors may also
 * remove their hosts at once (their switch turned off): */
void canvas_host_remove(ARegion &region);

/**
 * Runs \a fn in \a region's own context (window, area, region), for a client's native views that
 * set Blender's data from their own events (v1.8, 2026-11-25: the Dope Sheet's filter field). Does
 * nothing without a canvas on the region or when the region is gone.
 */
void call_in_region(ARegion &region, std::function<void(bContext &C)> fn);
void canvas_hosts_remove_all();
/** The validity pass: run on the next turn after any host's draw, and on the panels' sync. */
void canvas_hosts_sync(bContext &C);

/** \} */

/* -------------------------------------------------------------------- */
/** \name Native views over and in the canvas
 * \{ */

/** Views that stay put on screen over the canvas (readout bars, labels). Removed with the host. */
void overlay_view_add(ARegion &region, void *uiview /* UIView* */);
/** The canvas's pixels per point (the region's pixels over its view's points; 2 before the region
 * has a view). */
float px_per_pt(const ARegion &region);
void overlay_view_remove(ARegion &region, void *uiview);
/** Whether the region's host holds this overlay view now (false with no host: a host made anew,
 * when the region was not native for a while, starts with none). */
bool overlay_view_held(const ARegion &region, const void *uiview);

/**
 * The interface around the picture that Blender draws into the region and Touch shows natively
 * (v1.2, 2026-11-24, additive). A client says what there is each time it draws; the host makes,
 * updates and removes the views on the next run-loop turn.
 * - The frame strip at the canvas's bottom (`sharit_frame_strip.hh`): null for none. A touch or
 *   drag on it calls `strip->change_frame_operator` with its "frame" property, in the region's
 *   context.
 * - One line of status text in a capsule at the canvas's top (a render's status, the clip
 *   editor's notes): null or empty for none. Touches pass through it.
 */
void frame_strip_set(ARegion &region, const FrameStrip *strip);
void status_text_set(ARegion &region, const char *text);

/** Views that live in the editor's 2D space (node bodies and their rows): kept at `anchor` (top
 * left, in the editor's 2D space) and scaled with the zoom by a container above the Metal layer;
 * re-laid out at the new scale when a pinch ends, so rows stay crisp. `size_pt` is the size at
 * zoom 1. Removed with the host. Touches reach these views first, unless a view declines a touch
 * outside its controls (its hit-test returns nil there, or it adopts `SKCanvasHitPolicy` below and
 * returns NO from `-sk_canvasClaimsTouchAt:`); declined touches reach the client's gestures. */
void canvas_view_add(ARegion &region, void *uiview /* UIView* */, float2 anchor, float2 size_pt);
void canvas_view_move(ARegion &region, void *uiview, float2 anchor, float2 size_pt);
void canvas_view_remove(ARegion &region, void *uiview);

/* `SKCanvasHitPolicy`: in the Objective-C part at the end of this header (not the kit; moved to
 * the kit only if kit controls adopt it). */

/** Development (device checks; scripts can't make UIKit gestures): a one-finger drag from `a` to
 * `b` (region pixels) in `steps` moves, routed exactly as a real one (claim, else pan), and the
 * text of the host's overlay labels (readouts) joined by newlines. False / empty without a host. */
bool dev_drag(ARegion &region, float2 a_px, float2 b_px, int steps, bool keep_held);
/** Where the pointer is over the canvas, in region pixels: the finger or Pencil of a gesture handed
 * to Blender, else the hovering Pencil or trackpad pointer. False when none (tool cursors hide). */
bool pointer_px(const ARegion &region, float2 &r_px);

/** A drag handed to Blender and held (`dev_drag` with `keep_held`): its release, or a cancel
 * (a system gesture, a second finger), which releases all the same. */
bool dev_forward_release(ARegion &region, bool cancel);
/** "none" (no canvas on the region), "shown", or "aside" (stepping aside for one of Blender's
 * popups: Blender draws the region meanwhile). */
std::string dev_canvas_state(ARegion &region);
/** Development (checks): sets the text of the SKTextField with accessibility identifier \a ident
 * among the canvas's overlay views and sends its change events, as typing would; false without
 * one (v1.8). */
bool dev_type(ARegion &region, const char *ident, const char *text);
/** The canvas's drawable, its frames and the wrapper cache, for checks of a black canvas
 * (2026-11-25); "none" without a canvas. */
std::string dev_canvas_info(ARegion &region);
/** A tap at `px` (region pixels), handed to Blender when the client wants it (true then), with
 * `modifiers` held (#Modifiers bits: MOD_SHIFT 1, MOD_CTRL 2, MOD_ALT 4), as the client's tap sees
 * them (a tap handed to Blender carries only the keys Blender itself knows to be held). */
bool dev_tap(ARegion &region, float2 px, int modifiers = 0);
/** A one-finger long press at `px` (region pixels), routed as a real one; says what it did ("client",
 * "menu <name>", "none", "no canvas"). */
std::string dev_long_press(ARegion &region, float2 px);
/** VoiceOver's view of a canvas, for the checks: one line an element, "label | value | x y w h"
 * (the view's points), as the host would give them now. */
std::string dev_accessibility_text(ARegion &region);
std::string dev_overlay_text(ARegion &region);
/** The canvas's own native views (the frame strip, the status line, readouts) against the Touch
 * layout's that show (`touch_layout_native_rects`), for the overlap line of the checks:
 * "overlaps: 0 (2 of the canvas's views against 1 of the layout's that reach into the canvas, 14
 * showing)", "nearest: 10.0 pt (strip to puck)", "inside: 0 (the canvas host's views against 1 of
 * the client's own)" (the strip and the status line against the views the client added with
 * #overlay_view_add), one line for each view ("canvas: strip x y w x
 * h", "layout: puck ...", the canvas view's points), and "track: x0 x1 y" (region pixels: the
 * strip's track from end to end and the middle of its row, where a touch scrubs). */
std::string dev_layout_text(ARegion &region);


/** \} */

/* -------------------------------------------------------------------- */
/** \name Shared image drawing
 *
 * The Image Editor's canvas and the compositor backdrop under the node canvas.
 * \{ */

struct ImageDrawParams {
  float3x3 image_to_target = float3x3::identity(); /* Placement: zoom, pan, aspect, half pixel. */
  int channels = 0; /* SpaceImage's display-channel flags (color+alpha, color, alpha, R, G, B, Z). */
  /* Show `channels` as Blender's image engine does: Color opaque with the colour times its alpha,
   * Alpha, Red, Green and Blue as that channel in gray (Z is not drawn here). False: the colour
   * over what is there by its alpha, whatever `channels` says (as before). */
  bool channels_as_blender = false;
  bool alpha_checker = false;
  bool repeat = false; /* SI_DRAW_TILE */
  /* Opacity over what is already drawn (1: as before). Below 1 the image is mixed in by display
   * values (for a see-through guide such as Paint mode's clone source), and the alpha checker
   * isn't drawn. */
  float alpha = 1.0f;
};

/** Which color management applies, named explicitly (the Image Editor and the backdrop can
 * differ: viewer node, render slots, "View as Render"). */
struct ColorSource {
  const Scene *scene = nullptr; /* Whose view and display settings, when these are null. */
  const ColorManagedViewSettings *view = nullptr;       /* Null: the scene's or the default. */
  const ColorManagedDisplaySettings *display = nullptr; /* Null: the scene's. */
  bool use_default_view = false; /* As Blender's image space without "View as Render". */
  /* #ContentDrawer::draw_viewport only. False: the region's viewport has no color management in
   * Blender (nothing sets it with `GPU_viewport_colorspace_set`: the node editors), and its two
   * targets are merged by Blender's plain merge (`GPU_SHADER_2D_IMAGE_OVERLAYS_MERGE`): the color
   * target times one minus the overlay's alpha, plus the overlay, then the sRGB curve itself. A
   * theme color written into the overlay then shows as the theme has it (28 stays 28), and the
   * color target is taken as linear Rec.709 with no view transform (a picture that needs one, a
   * compositor backdrop, is drawn display-ready into the overlay there, as Blender's node editor
   * does). `scene` is not needed then. True (the default): Blender's color-managed merge, the
   * OCIO display shader with its 2.2 powers around the overlay (the 3D view, the Image Editor,
   * the sequencer's preview): a theme color in the overlay shows a little lighter there (28 as
   * 34), in Blender's own drawing too. */
  bool managed = true;
};

/**
 * A mask's splines (S4), for the Image Editor's Mask mode and the Movie Clip editor: the curves
 * with their feather, the control points, the handles and each selected spline's middle mark, as
 * Blender's `mask_draw.cc` shows them (its colors, the theme's handle colors and sizes, the four
 * draw types), drawn from BKE's own spline evaluation. `mask_to_target` takes the mask's space
 * (0..1 over the frame's larger side, as BKE keeps it) to region pixels; `width` and `height` are
 * the frame's size for the curves' resolution.
 */
struct MaskDrawParams {
  float3x3 mask_to_target = float3x3::identity();
  int width = 0;
  int height = 0;
  int draw_type = 0; /* MaskDrawType. */
};
void mask_draw(const bContext &C, Mask *mask_eval, const MaskDrawParams &params);

/** A finger's reach in a mask (`GestureHandler::finger_reach` of the editors that edit one: the
 * Image Editor's Mask mode, the Movie Clip editor's): the nearest control point, handle or feather
 * point of the mask within `reach_px` of `touch_px` (region pixels), when Blender's own pick
 * (`ED_mask_point_find_nearest`, `ED_mask_feather_find_nearest`, at the 19 pixels its operators
 * use) finds nothing at the touch but does find something there. Called with the editor's area and
 * region in the context. */
bool mask_finger_reach(const bContext &C,
                       Mask *mask,
                       float2 touch_px,
                       float reach_px,
                       float2 &r_region_px);

/** True when Blender's left press at `region_px` would take hold of the mask (`mask.slide_point`,
 * `mask.slide_spline_curvature`: a point, handle, feather point or a spline's segment, at their
 * 19 pixels). Read only; for `GestureHandler::under` of the editors that edit a mask. Called with
 * the editor's area and region in the context. */
bool mask_item_at(bContext &C, float2 region_px);

/** A theme color as Blender's image space displays it: the Overlay engine's linear theme color
 * after the display shader's overlay merge (a plain 2.2 gamma; no view transform). `color` is
 * unused. */
float4 theme_as_displayed(int colorid, const ColorSource &color);

/** The view and display settings `color` names (see #ColorSource); returns the display. */
const ColorManagedDisplaySettings *color_settings(const ColorSource &color,
                                                  ColorManagedViewSettings &r_view);

/** Draws `image` (with `iuser`: frame, render slot, layer, pass, view, UDIM tile) into `target`
 * through Blender's GPU texture of it and Blender's OCIO display processor for `color`. */
void image_draw(const bContext &C,
                gpu::Texture *target,
                Image *image,
                ImageUser *iuser,
                const ImageDrawParams &params,
                const ColorSource &color);

/**
 * The image as Blender's viewport structure takes it, for a client that draws through the host's
 * color and overlay targets (#ContentDrawer::draw_viewport, `DrawInfo::color_fb` and
 * `overlay_fb`): the Image Editor's picture, the compositor's backdrop under the node canvas.
 * - Into `color_fb`, scene linear, what Blender's image engine writes: with "Color and Alpha" in
 *   `sima_channels` (SpaceImage's display-channel flags, as #ImageDrawParams::channels) the color
 *   times its alpha and the alpha; with the other channels that channel, alpha 1.
 * - Into `overlay_fb`, over the picture's rectangle, what shows under the picture: with "Color
 *   and Alpha" the transparency checker (the Image Editor, as the Overlay engine's background
 *   pass), or `under_color` when given (a theme color as the theme has it, not linear: the node
 *   editor's background under the compositor's backdrop, which Blender blends over its background
 *   without a checker), times one minus the picture's alpha, with alpha 0; nothing under an
 *   opaque picture. So the overlay is transparent where the picture shows (whatever was there is
 *   replaced), and what the client draws into the overlay afterwards lies over the picture.
 * `image_to_target`: the image's 0..1 to the targets' pixels (the placement: zoom, pan, aspect).
 * `iuser`: frame, render slot, layer, pass, view, UDIM tile. Nothing is drawn when the image has
 * no GPU texture. Leaves `overlay_fb` bound.
 */
void image_draw_viewport(Image *image,
                         ImageUser *iuser,
                         const float3x3 &image_to_target,
                         int sima_channels,
                         gpu::FrameBuffer *color_fb,
                         gpu::FrameBuffer *overlay_fb,
                         const float4 *under_color = nullptr);

/** \} */

}  // namespace blender::ed::sharit::canvas

/* Uses `native_container`, `touch_layout_raise` (sharit_internal.hh) and `frame_region_native_set`
 * (ED_sharit_frame.hh); keeps its own small copies of the region-frame and context helpers. */

#ifdef __OBJC__
#  import <UIKit/UIKit.h>
/** A canvas view (#canvas_view_add) that claims only touches on its own controls: NO for a point
 * (in the view's own coordinates) lets the touch reach the canvas's gestures. */
@protocol SKCanvasHitPolicy <NSObject>
- (BOOL)sk_canvasClaimsTouchAt:(CGPoint)point;
@end
#endif
