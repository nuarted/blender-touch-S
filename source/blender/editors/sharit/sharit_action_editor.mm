/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * The native Dope Sheet for Touch (style 1): the Timeline and the Dope Sheet's other modes
 * (A1, 2026-11-25), a client of the canvas host (`sharit_editor_canvas`).
 *
 * The main region's content is Blender's own drawing, by Blender's own functions in
 * `action_main_region_draw`'s order (the time grid, the frame ranges, the keys, the markers, the
 * preview and scene strip ranges, the region's view callbacks, gizmos; then its overlay's caches
 * and the current frame's line). Around it, native: Blender's time scrub along the region's top
 * becomes the host's frame strip in its ruler form (a touch sets the frame through Blender's own
 * `anim.change_frame`), and there are no scroll bars (two fingers pan and pinch). The header is
 * the redesign's (the agreed seam, 11-25: its native header bar; nothing of it inside this
 * region). The channels region is a native list (A1b, below).
 *
 * The Graph Editor's part is at the end.
 */

#import <UIKit/UIKit.h>

#include <memory>
#include <string>
#include <vector>

#import "SKButton.h"
#import "SKLabel.h"
#import "SKTextField.h"
#import "SKTheme.h"

#include "BLI_listbase.hh"
#include "BLI_rect.hh"

#include "BKE_context.hh"
#include "BKE_undo_system.hh"
#include "BKE_scene.hh"
#include "BKE_screen.hh"

#include "DNA_action_types.h"
#include "DNA_anim_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"

#include "ED_anim_api.hh"
#include "ED_markers.hh"
#include "ED_screen.hh"
#include "ED_sharit_action.hh"
#include "ED_sharit_frame.hh"
#include "ED_space_api.hh"
#include "ED_time_scrub_ui.hh"
#include "ED_undo.hh"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "GPU_framebuffer.hh"
#include "GPU_matrix.hh"
#include "GPU_state.hh"

#include "UI_interface_c.hh"
#include "UI_resources.hh"
#include "UI_view2d.hh"

#include "../space_action/action_intern.hh"
#include "../space_graph/graph_intern.hh"
#include "../space_nla/nla_intern.hh"

#include "interface_intern.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "sharit_door.hh"
#include "sharit_editor_canvas.hh"
#include "sharit_panel_bind.hh"


namespace blender::ed::sharit {

using namespace canvas;

static SpaceAction *space_action_of(ScrArea *area)
{
  if (area == nullptr || area->spacetype != SPACE_ACTION) {
    return nullptr;
  }
  return reinterpret_cast<SpaceAction *>(area->spacedata.first());
}

/** The current frame's line down the region, as the Clip editor's time views draw it (Blender's
 * own is part of the scrub it draws along the top, which is native here). */
static void action_playhead_line(const ARegion *region, const Scene *scene)
{
  const float region_x = ui::view2d_view_to_region_x(&region->v2d, BKE_scene_frame_get(scene));
  const float outline_width = std::max(1.0f, roundf(UI_SCALE_FAC));
  rctf rect;
  rect.xmin = floorf(region_x - U.pixelsize) - outline_width;
  rect.xmax = floorf(region_x + U.pixelsize + 1.0f) + outline_width;
  rect.ymin = 0.0f;
  rect.ymax = float(region->winy);
  float line_color[4], outline_color[4];
  ui::theme::get_color_4fv(TH_CFRAME, line_color);
  ui::theme::get_color_shade_4fv(TH_BACK, -20, outline_color);
  ui::draw_roundbox_4fv_ex(&rect, line_color, nullptr, 1.0f, outline_color, outline_width, 0.0f);
  GPU_blend(GPU_BLEND_NONE);
}

class ActionAdapter : public SpaceAdapter {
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

  /** The area's other time regions follow (the channels scroll with the rows), as after Blender's
   * own View2D operators (`view2d_sync`). */
  static void sync(bContext &C, View2D &v2d)
  {
    ui::view2d_sync(CTX_wm_screen(&C), CTX_wm_area(&C), &v2d, V2D_LOCK_COPY);
  }

  void pan(bContext &C, ARegion &region, const float2 delta_px) override
  {
    View2D &v2d = region.v2d;
    const float3x3 r2v = this->region_to_view(region);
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
    /* The time under the fingers stays where it is; the Dope Sheet's rows keep their pitch (its
     * View2D locks the vertical zoom, as Blender's own zoom does). */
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

/** True in the marker row along the main region's bottom, where Blender's "Markers" keymap takes
 * the press and the editor's own keymap does not (`WM_event_handler_region_marker_poll`). */
static bool in_marker_row(bContext &C, const ScrArea &area, const ARegion &region, const float y)
{
  if (!ED_markers_region_visible(&area, &region)) {
    return false;
  }
  const ListBaseT<TimeMarker> *markers = ED_scene_markers_get_from_area(
      *CTX_data_main(&C), CTX_data_scene(&C), CTX_data_view_layer(&C), &area);
  return markers != nullptr && !markers->is_empty() && y < float(UI_MARKER_MARGIN_Y);
}

/** The ruler's marks: Blender's markers where this editor shows them (`ED_markers_region_visible`,
 * the list `ED_context_get_markers` gives Blender's marker operators here), and the editor's marker
 * menu for a long press on one. */
static void anim_strip_markers(const bContext &C, FrameStrip &strip, const char *menu)
{
  const ScrArea *area = CTX_wm_area(&C);
  const ARegion *region = CTX_wm_region(&C);
  const Scene *scene = CTX_data_scene(&C);
  if (area == nullptr || region == nullptr || scene == nullptr ||
      !ED_markers_region_visible(area, region))
  {
    return;
  }
  if (const ListBaseT<TimeMarker> *markers = ED_context_get_markers(&C)) {
    for (const TimeMarker &marker : *markers) {
      strip.markers.push_back({marker.frame, (marker.flag & SELECT) != 0, marker.name});
    }
  }
  strip.markers_locked = scene->toolsettings != nullptr && scene->toolsettings->lock_markers;
  strip.marker_menu = menu;
}

/** The animation editors' answer to `GestureHandler::under` (the Dope Sheet and Timeline, the
 * Graph Editor, the NLA): `Client::item_at` is the editor's own pick. */
template<typename Client>
static Under anim_main_under(bContext &C, const ScrArea *area, const Touch &t, const Client &client)
{
  const ARegion *region = CTX_wm_region(&C);
  if (area == nullptr || region == nullptr || !client.forward_to_blender(t) ||
      in_marker_row(C, *area, *region, t.region_px.y))
  {
    return Under::Unconverted;
  }
  const int mval[2] = {int(t.region_px.x), int(t.region_px.y)};
  return client.item_at(C, mval) ? Under::Item : Under::Empty;
}

/**
 * A long press on an animation canvas (F4 conflict 4, "canvases open Blender's context menu by
 * name"; until 12-04 these three named none and a long press did nothing): the editor's context
 * menu at the finger, Blender's right click there. On a key or a strip it is about that one, as a
 * long press is on iOS and as the node canvas does: Blender's click on it first (`click_operator`,
 * its own undo step), which selects it alone; on empty space the menu acts on the selection as it
 * is. Both through the door, in this region. Outside the content (the top band, the marker row:
 * Blender's own rows there) nothing.
 */
template<typename Client>
static bool anim_long_press(bContext &C,
                            const ScrArea *area,
                            const Touch &t,
                            const Client &client,
                            const char *click_operator,
                            const char *menu)
{
  const ARegion *region = CTX_wm_region(&C);
  if (area == nullptr || region == nullptr || !client.forward_to_blender(t) ||
      in_marker_row(C, *area, *region, t.region_px.y))
  {
    return true;
  }
  const int mval[2] = {int(t.region_px.x), int(t.region_px.y)};
  const bool on_item = client.item_at(C, mval);
  const std::string click = on_item ? click_operator : "";
  const std::string menu_s = menu;
  const int x = mval[0], y = mval[1];
  door::run(door::Where::region_of(CTX_wm_window(&C), CTX_wm_area(&C), CTX_wm_region(&C)),
            [click, menu_s, x, y](bContext *C) {
              if (!click.empty()) {
                if (wmOperatorType *ot = WM_operatortype_find(click.c_str(), true)) {
                  door::operator_call(C,
                                      ot,
                                      false,
                                      {{"mouse_x", std::to_string(x)},
                                       {"mouse_y", std::to_string(y)},
                                       {"deselect_all", "True"}});
                }
              }
              /* (The menu opens where Blender's cursor is: at the finger.) */
              wmWindow *win = CTX_wm_window(C);
              const ARegion *r = CTX_wm_region(C);
              if (win != nullptr && r != nullptr && win->runtime->eventstate != nullptr) {
                win->runtime->eventstate->xy[0] = r->winrct.xmin + x;
                win->runtime->eventstate->xy[1] = r->winrct.ymin + y;
              }
              WM_menu_name_call(C, menu_s.c_str(), wm::OpCallContext::InvokeRegionWin);
            });
  return true;
}

class ActionGestures : public GestureHandler {
 public:
  ScrArea *area = nullptr;

  const char *view_all_operator() const override
  {
    return "ACTION_OT_view_all";
  }

  virtual const char *click_operator() const
  {
    return "ACTION_OT_clickselect";
  }

  virtual const char *context_menu() const
  {
    return "DOPESHEET_MT_context_menu";
  }

  bool long_press(bContext &C, const Touch &t) override
  {
    return anim_long_press(C, area, t, *this, this->click_operator(), this->context_menu());
  }

  /** Not from the band along the region's top where Blender has its time scrub (Blender's keymap
   * sets the frame from any press there; the ruler is native, at the canvas's bottom). */
  bool forward_to_blender(const Touch &start) const override
  {
    const ARegion *region = BKE_area_find_region_type(area, RGN_TYPE_WINDOW);
    return region == nullptr || start.region_px.y < float(region->winy) - UI_TIME_SCRUB_MARGIN_Y;
  }

  /** Blender's own pick of what its left drag takes hold of here (a key; the NLA: a strip). */
  virtual bool item_at(bContext &C, const int mval[2]) const
  {
    return action_key_at(&C, mval);
  }

  /**
   * What Blender's left drag does here (keymap "Dopesheet": `action.select_box` with "tweak"
   * passes a drag from a key on to `transform.transform`, and draws a box anywhere else): a key
   * is an item, the rest is empty. The band of Blender's time scrub and the marker row (its own
   * keymap, "Markers"; the native frame strip lies over it and takes its touches) keep the older
   * rule.
   */
  Under under(bContext &C, const Touch &t) override
  {
    return anim_main_under(C, area, t, *this);
  }
};

class ActionDrawer : public ContentDrawer {
 public:
  /**
   * Blender's own region draw (`action_main_region_draw_sharit`, beside it in `space_action.cc`: its
   * main and overlay draws as they are, the scrub area, the current frame's scrub box and the
   * scrollers left out), into the host's target (bound when this is called), then the current
   * frame's line down the region (part of the scrub drawing left out) and the native ruler.
   */
  void draw(const bContext &C, const ARegion &region_const, const DrawInfo &info) override
  {
    SpaceAction *saction = CTX_wm_space_action(&C);
    ARegion *region = CTX_wm_region(&C);
    Scene *scene = CTX_data_scene(&C);
    if (saction == nullptr || region == nullptr || region != &region_const || scene == nullptr) {
      return;
    }
    View2D *v2d = &region->v2d;
    const bool seconds = (saction->flag & SACTION_DRAWTIME) != 0;
    GPU_matrix_push_projection();
    GPU_matrix_push();
    action_main_region_draw_sharit(&C, region);
    GPU_matrix_pop();
    GPU_matrix_pop_projection();
    GPU_blend(GPU_BLEND_NONE);
    /* (It called the region's PRE_VIEW and POST_VIEW lists itself: the host calls POST_PIXEL.) */
    info.view_callbacks_drawn = true;
    if (region->winy > UI_ANIM_MINY) {
      action_playhead_line(region, scene);
    }

    /* Around the content: the time ruler, native. */
    FrameStrip strip;
    const bool preview_range = (scene->r.flag & SCER_PRV_RANGE) != 0;
    strip.sfra = preview_range ? scene->r.psfra : scene->r.sfra;
    strip.efra = preview_range ? scene->r.pefra : scene->r.efra;
    strip.cfra = scene->r.cfra;
    strip.change_frame_operator = "ANIM_OT_change_frame";
    float y_unused;
    ui::view2d_region_to_view(v2d, 0.0f, 0.0f, &strip.view_from, &y_unused);
    ui::view2d_region_to_view(v2d, float(region->winx), 0.0f, &strip.view_to, &y_unused);
    strip.seconds = seconds;
    strip.fps = float(scene->frames_per_second());
    anim_strip_markers(C, strip, "DOPESHEET_MT_marker");
    canvas::frame_strip_set(*region, strip.is_ruler() ? &strip : nullptr);
  }
};

struct ActionClient : public CanvasClient {};

static std::unique_ptr<CanvasClient> make_client(ScrArea &area, ARegion & /*region*/)
{
  auto client = std::make_unique<ActionClient>();
  client->adapter = std::make_unique<ActionAdapter>();
  auto gestures = std::make_unique<ActionGestures>();
  gestures->area = &area;
  client->gestures = std::move(gestures);
  client->drawer = std::make_unique<ActionDrawer>();
  return client;
}

static bool action_native(const bContext *C)
{
  return CTX_wm_space_action(C) != nullptr && frame_active();
}

bool action_region_draw(const bContext *C, ARegion *region)
{
  const bool native = action_native(C);
  if (!native) {
    /* The area's canvases go together (the channels' column too, once it is native). */
    if (ScrArea *area = CTX_wm_area(C)) {
      for (ARegion &other : area->regionbase) {
        if (&other != region && ELEM(other.regiontype, RGN_TYPE_CHANNELS)) {
          canvas_host_remove(other);
        }
      }
    }
  }
  return region_draw(*C, *region, native, make_client);
}

bool action_region_overlay_covered(const bContext *C, ARegion *region)
{
  /* The canvas draws the overlay's content itself; Blender's overlay draws over its own region
   * pixels under the canvas otherwise (and its scrollers, which the canvas leaves out). */
  return action_native(C) && dev_canvas_state(*region) == "shown";
}

/* -------------------------------------------------------------------- */
/** \name The Graph Editor and Drivers editor (A3, 2026-11-25)
 *
 * The main region by Blender's own `graph_main_region_draw` and its overlay draw, run whole into
 * the canvas through `graph_main_region_draw_sharit` beside them in `space_graph.cc`, only the
 * interface left out under a static flag there (the time scrub, the current frame's scrub box, the
 * scrollers); the overlay's value scale is Blender's (the curves' own axis: content). Around it,
 * in the Graph Editor (time along x): the native ruler strip and the current frame's line; in the
 * Drivers editor (x is the driver's variable): neither. Two fingers pan and pinch both axes.
 * \{ */

class GraphGestures : public GestureHandler {
 public:
  ScrArea *area = nullptr;

  const char *view_all_operator() const override
  {
    return "GRAPH_OT_view_all";
  }

  /** Not from the band along the region's top where Blender has its time scrub, in the Graph
   * Editor (the ruler is native, at the canvas's bottom). */
  bool forward_to_blender(const Touch &start) const override
  {
    const SpaceGraph *sipo = area ? reinterpret_cast<const SpaceGraph *>(area->spacedata.first()) :
                                    nullptr;
    const ARegion *region = BKE_area_find_region_type(area, RGN_TYPE_WINDOW);
    if (sipo == nullptr || region == nullptr || sipo->mode == SIPO_MODE_DRIVERS) {
      return true;
    }
    return start.region_px.y < float(region->winy) - UI_TIME_SCRUB_MARGIN_Y;
  }

  bool item_at(bContext &C, const int mval[2]) const
  {
    return graph_key_at(&C, mval);
  }

  bool long_press(bContext &C, const Touch &t) override
  {
    return anim_long_press(C, area, t, *this, "GRAPH_OT_clickselect", "GRAPH_MT_context_menu");
  }

  /** Keymap "Graph Editor": `graph.select_box` with "tweak" passes a drag from a key or a handle
   * on to `transform.translate`, and draws a box anywhere else (also on a curve between keys). */
  Under under(bContext &C, const Touch &t) override
  {
    return anim_main_under(C, area, t, *this);
  }
};

class GraphDrawer : public ContentDrawer {
 public:
  void draw(const bContext &C, const ARegion &region_const, const DrawInfo &info) override
  {
    SpaceGraph *sipo = CTX_wm_space_graph(&C);
    ARegion *region = CTX_wm_region(&C);
    Scene *scene = CTX_data_scene(&C);
    if (sipo == nullptr || region == nullptr || region != &region_const || scene == nullptr) {
      return;
    }
    View2D *v2d = &region->v2d;
    const bool time_axis = sipo->mode != SIPO_MODE_DRIVERS;
    GPU_matrix_push_projection();
    GPU_matrix_push();
    graph_main_region_draw_sharit(&C, region);
    GPU_matrix_pop();
    GPU_matrix_pop_projection();
    GPU_blend(GPU_BLEND_NONE);
    /* (It called the region's PRE_VIEW and POST_VIEW lists itself: the host calls POST_PIXEL.) */
    info.view_callbacks_drawn = true;
    if (!time_axis) {
      canvas::frame_strip_set(*region, nullptr);
      return;
    }
    if (region->winy >= UI_ANIM_MINY) {
      action_playhead_line(region, scene);
    }
    FrameStrip strip;
    const bool preview_range = (scene->r.flag & SCER_PRV_RANGE) != 0;
    strip.sfra = preview_range ? scene->r.psfra : scene->r.sfra;
    strip.efra = preview_range ? scene->r.pefra : scene->r.efra;
    strip.cfra = scene->r.cfra;
    strip.change_frame_operator = "ANIM_OT_change_frame";
    float y_unused;
    ui::view2d_region_to_view(v2d, 0.0f, 0.0f, &strip.view_from, &y_unused);
    ui::view2d_region_to_view(v2d, float(region->winx), 0.0f, &strip.view_to, &y_unused);
    strip.seconds = (sipo->flag & SIPO_DRAWTIME) != 0;
    strip.fps = float(scene->frames_per_second());
    anim_strip_markers(C, strip, "GRAPH_MT_marker");
    canvas::frame_strip_set(*region, strip.is_ruler() ? &strip : nullptr);
  }
};

struct GraphClient : public CanvasClient {};

static std::unique_ptr<CanvasClient> make_graph_client(ScrArea &area, ARegion & /*region*/)
{
  auto client = std::make_unique<GraphClient>();
  client->adapter = std::make_unique<ActionAdapter>(); /* (The same View2D pan and pinch.) */
  auto gestures = std::make_unique<GraphGestures>();
  gestures->area = &area;
  client->gestures = std::move(gestures);
  client->drawer = std::make_unique<GraphDrawer>();
  return client;
}

static bool graph_native(const bContext *C)
{
  return CTX_wm_space_graph(C) != nullptr && frame_active();
}

bool graph_region_draw(const bContext *C, ARegion *region)
{
  const bool native = graph_native(C);
  if (!native) {
    if (ScrArea *area = CTX_wm_area(C)) {
      for (ARegion &other : area->regionbase) {
        if (&other != region && ELEM(other.regiontype, RGN_TYPE_CHANNELS)) {
          canvas_host_remove(other);
        }
      }
    }
  }
  return region_draw(*C, *region, native, make_graph_client);
}

bool graph_region_overlay_covered(const bContext *C, ARegion *region)
{
  return graph_native(C) && dev_canvas_state(*region) == "shown";
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The NLA editor (A4a, 2026-11-25)
 *
 * The main region by Blender's own `nla_main_region_draw`, run whole into the canvas through
 * `nla_main_region_draw_sharit` beside it in `space_nla.cc`, the time scrub left out under a static
 * flag there; its overlay (the current frame's scrub box, the scrollers: interface) isn't drawn
 * while the canvas covers the region. Around it: the native ruler strip, the current frame's line.
 * The track list stays Blender's until A4b.
 * \{ */

class NlaGestures : public ActionGestures {
 public:
  const char *view_all_operator() const override
  {
    return "NLA_OT_view_all";
  }

  /** Keymap "NLA Editor": `nla.select_box` with "tweak" passes a drag from a strip on to
   * `transform.transform`, and draws a box anywhere else. */
  bool item_at(bContext &C, const int mval[2]) const override
  {
    return nla_strip_at(&C, mval);
  }

  const char *click_operator() const override
  {
    return "NLA_OT_click_select";
  }

  const char *context_menu() const override
  {
    return "NLA_MT_context_menu";
  }
};

class NlaDrawer : public ContentDrawer {
 public:
  void draw(const bContext &C, const ARegion &region_const, const DrawInfo &info) override
  {
    SpaceNla *snla = CTX_wm_space_nla(&C);
    ARegion *region = CTX_wm_region(&C);
    Scene *scene = CTX_data_scene(&C);
    if (snla == nullptr || region == nullptr || region != &region_const || scene == nullptr) {
      return;
    }
    View2D *v2d = &region->v2d;
    GPU_matrix_push_projection();
    GPU_matrix_push();
    nla_main_region_draw_sharit(&C, region);
    GPU_matrix_pop();
    GPU_matrix_pop_projection();
    GPU_blend(GPU_BLEND_NONE);
    info.view_callbacks_drawn = true;
    if (region->winy > UI_ANIM_MINY) {
      action_playhead_line(region, scene);
    }
    FrameStrip strip;
    const bool preview_range = (scene->r.flag & SCER_PRV_RANGE) != 0;
    strip.sfra = preview_range ? scene->r.psfra : scene->r.sfra;
    strip.efra = preview_range ? scene->r.pefra : scene->r.efra;
    strip.cfra = scene->r.cfra;
    strip.change_frame_operator = "ANIM_OT_change_frame";
    float y_unused;
    ui::view2d_region_to_view(v2d, 0.0f, 0.0f, &strip.view_from, &y_unused);
    ui::view2d_region_to_view(v2d, float(region->winx), 0.0f, &strip.view_to, &y_unused);
    strip.seconds = (snla->flag & SNLA_DRAWTIME) != 0;
    strip.fps = float(scene->frames_per_second());
    anim_strip_markers(C, strip, "NLA_MT_marker");
    canvas::frame_strip_set(*region, strip.is_ruler() ? &strip : nullptr);
  }
};

static std::unique_ptr<CanvasClient> make_nla_client(ScrArea &area, ARegion & /*region*/)
{
  auto client = std::make_unique<ActionClient>();
  client->adapter = std::make_unique<ActionAdapter>();
  auto gestures = std::make_unique<NlaGestures>();
  gestures->area = &area;
  client->gestures = std::move(gestures);
  client->drawer = std::make_unique<NlaDrawer>();
  return client;
}

static bool nla_native(const bContext *C)
{
  return CTX_wm_space_nla(C) != nullptr && frame_active();
}

bool nla_region_draw(const bContext *C, ARegion *region)
{
  const bool native = nla_native(C);
  if (!native) {
    if (ScrArea *area = CTX_wm_area(C)) {
      for (ARegion &other : area->regionbase) {
        if (&other != region && ELEM(other.regiontype, RGN_TYPE_CHANNELS)) {
          canvas_host_remove(other);
        }
      }
    }
  }
  return region_draw(*C, *region, native, make_nla_client);
}

bool nla_region_overlay_covered(const bContext *C, ARegion *region)
{
  return nla_native(C) && dev_canvas_state(*region) == "shown";
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The channels (A1b, 2026-11-25): a native list over the channels region
 *
 * The Clip editor's track list's pattern (C6): the canvas host on Blender's channels region, its
 * picture the column's ground; the list is a native column above it. One row a channel of Blender's
 * own filtered list (`ANIM_animdata_filter`, `draw_channel_names`'s filter), at Blender's own place
 * and pitch for it (`ANIM_UI_get_first_channel_top`, `ANIM_UI_get_channel_step`), with its name and
 * indent from the channel's type (`acf->name`, `acf->get_offset`), the expand triangle and the mute
 * and lock toggles where the channel has them. A tap on a row is Blender's (`anim.channels_click`
 * from the region's keymap, through the host's hand-over: Shift and Ctrl as there); the triangle and
 * the toggles are set by `ANIM_channel_setting_set`, Blender's notifier and an undo step (they are
 * buttons in Blender's own drawing, which doesn't run under the column).
 * \{ */

struct AnimChannelRow {
  std::string name;
  float indent_pt = 0.0f;
  bool expandable = false, expanded = false;
  bool selected = false;
  bool has_mute = false, muted = false;
  bool has_lock = false, locked = false;
  bool has_solo = false, soloed = false; /* (The NLA's tracks.) */
  bool has_pushdown = false;             /* (The NLA's action line: Push Down.) */
  bool has_color = false;                /* (Blender's channel colour, as its list shows it.) */
  uint8_t color[3] = {0, 0, 0};
  /* The toggles left of the name (pin, eye) and right of lock and mute (from the third slot), each a
   * setting (or #k_toggle_pushdown) and its value, as #anim_row_toggles lists them. */
  std::vector<std::pair<int, bool>> left, extras;
  bool lock_drawn = true;              /* (A baked F-Curve's lock keeps its place, undrawn, as Blender's.) */
  /* Each toggle's icon as Blender's own button draws it for its state (#anim_row_button_icons):
   * lock, mute, then the left and the extra toggles in their lists' order. */
  std::string lock_icon, mute_icon;
  std::vector<std::string> left_icons, extra_icons;
  bool has_band = false;               /* (The Graph Editor's F-Curve colour band.) */
  float band[4] = {0.0f, 0.0f, 0.0f, 0.0f};
  float top_pt = 0.0f, height_pt = 0.0f; /* In the column, from its top. */
  int index = -1;        /* Blender's own index of the row in its filtered list. */
  bool renaming = false; /* Blender's rename (`renameIndex`, set by `anim.channels_rename`). */
};

/** Development (the canvas's text): the last tap on a native toggle, as Blender's button ran it. */
static std::string g_anim_tap_trace;

/** An extra toggle that is Push Down (the NLA's action line), not a setting. */
static constexpr int k_toggle_pushdown = -1;

/** The toggles Blender's list draws for a row besides the triangle, lock and mute, in Blender's own
 * order and on its own conditions (`ANIM_channel_draw_widgets`): \a left, after the triangle: the pin
 * and the eye in the Dope Sheet and Graph Editor (not for Grease Pencil layers); \a extras, from the
 * third slot leftwards: solo (NLA) or Push Down, a Grease Pencil layer's visibility, the modifiers'
 * switch, the NLA action's pin. */
static void anim_row_toggles(bAnimContext &ac,
                             bAnimListElem &ale,
                             const bAnimChannelType &acf,
                             std::vector<int> &left,
                             std::vector<int> &extras)
{
  const bool gp_layer = ELEM(ale.type,
                             ANIMTYPE_GPLAYER,
                             ANIMTYPE_DSGPENCIL,
                             ANIMTYPE_GREASE_PENCIL_LAYER,
                             ANIMTYPE_GREASE_PENCIL_LAYER_GROUP);
  if (ac.sl && ELEM(ac.spacetype, SPACE_ACTION, SPACE_GRAPH) && !gp_layer) {
    if (acf.has_setting(&ac, &ale, ACHANNEL_SETTING_ALWAYS_VISIBLE)) {
      left.push_back(ACHANNEL_SETTING_ALWAYS_VISIBLE);
    }
    if (acf.has_setting(&ac, &ale, ACHANNEL_SETTING_VISIBLE)) {
      left.push_back(ACHANNEL_SETTING_VISIBLE);
    }
  }
  if (ac.spacetype == SPACE_NLA && acf.has_setting(&ac, &ale, ACHANNEL_SETTING_SOLO)) {
    extras.push_back(ACHANNEL_SETTING_SOLO);
  }
  if (ale.type == ANIMTYPE_NLAACTION && ale.adt && ale.adt->action &&
      !(ale.adt->flag & ADT_NLA_EDIT_ON))
  {
    extras.push_back(k_toggle_pushdown);
  }
  if (ELEM(ale.type, ANIMTYPE_GPLAYER, ANIMTYPE_GREASE_PENCIL_LAYER, ANIMTYPE_GREASE_PENCIL_LAYER_GROUP)) {
    extras.push_back(ACHANNEL_SETTING_VISIBLE);
  }
  if (acf.has_setting(&ac, &ale, ACHANNEL_SETTING_MOD_OFF)) {
    extras.push_back(ACHANNEL_SETTING_MOD_OFF);
  }
  if (acf.has_setting(&ac, &ale, ACHANNEL_SETTING_PINNED)) {
    extras.push_back(ACHANNEL_SETTING_PINNED);
  }
}

/** The Graph Editor's colour band's width before the eye (Blender's GRAPH_COLOR_BAND_WIDTH, in points). */
static constexpr float k_anim_band_pt = 5.0f;

}  // namespace blender::ed::sharit

static const CGFloat k_anim_toggle_pt = 34.0;   /* A toggle's touch width. */
static const CGFloat k_anim_triangle_pt = 26.0; /* The expand triangle's touch width. */

@interface SHAnimChannelRowView : UIView
@property(nonatomic, strong) UIView *fill;
@property(nonatomic, strong) SKLabel *triangle;
@property(nonatomic, strong) SKLabel *name;
@property(nonatomic, strong) SKToggleButton *mute;
@property(nonatomic, strong) SKToggleButton *lock;
@property(nonatomic, strong) SKToggleButton *solo;
@property(nonatomic, strong) SKButton *pushdown;
@property(nonatomic, strong) UIView *colorBar;
@property(nonatomic, strong) UIView *band;
@property(nonatomic, strong) NSMutableArray<SKToggleButton *> *leftToggles;
@property(nonatomic, strong) NSMutableArray<UIView *> *extraViews;
@property(nonatomic) CGFloat indent;
@end

/** A setting's icons as Blender's channel list draws them (`draw_setting_widget`: the icon when off,
 * the next one when on). */
static void anim_toggle_icons(const int setting, NSString **r_off, NSString **r_on)
{
  switch (setting) {
    case blender::ACHANNEL_SETTING_VISIBLE:
      *r_off = @"HIDE_ON";
      *r_on = @"HIDE_OFF";
      return;
    case blender::ACHANNEL_SETTING_ALWAYS_VISIBLE:
    case blender::ACHANNEL_SETTING_PINNED:
      *r_off = @"UNPINNED";
      *r_on = @"PINNED";
      return;
    case blender::ACHANNEL_SETTING_MOD_OFF:
      /* (Blender's setting is inverted, `*r_neg = true`: its value is 1 while the modifiers are on.) */
      *r_off = @"MODIFIER_OFF";
      *r_on = @"MODIFIER_ON";
      return;
    case blender::ACHANNEL_SETTING_SOLO:
      *r_off = @"SOLO_OFF";
      *r_on = @"SOLO_ON";
      return;
    default:
      *r_off = @"BLANK1";
      *r_on = @"BLANK1";
      return;
  }
}

static NSString *anim_toggle_label(const int setting)
{
  switch (setting) {
    case blender::ACHANNEL_SETTING_VISIBLE:
      return @"Visible";
    case blender::ACHANNEL_SETTING_ALWAYS_VISIBLE:
      return @"Always Visible";
    case blender::ACHANNEL_SETTING_PINNED:
      return @"Pinned";
    case blender::ACHANNEL_SETTING_MOD_OFF:
      return @"Modifiers";
    case blender::ACHANNEL_SETTING_SOLO:
      return @"Solo";
    default:
      return @"";
  }
}

static SKToggleButton *anim_toggle_make(const int setting)
{
  NSString *off = nil, *on = nil;
  anim_toggle_icons(setting, &off, &on);
  SKToggleButton *b = [SKToggleButton buttonWithTitle:nil icon:off style:SKButtonStyleBareIcon];
  b.onIcon = on;
  b.tintsWhenOn = NO;
  b.dragToggleEnabled = NO;
  b.accessibilityLabel = anim_toggle_label(setting);
  b.tag = setting;
  return b;
}

@implementation SHAnimChannelRowView

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    self.userInteractionEnabled = NO; /* (The canvas's own tap takes the touches.) */
    _fill = [[UIView alloc] initWithFrame:CGRectZero];
    _fill.backgroundColor = SKTheme.accentFill;
    _fill.layer.cornerRadius = 6.0;
    _fill.layer.cornerCurve = kCACornerCurveContinuous;
    _fill.hidden = YES;
    [self addSubview:_fill];
    _triangle = [SKLabel labelWithText:@"" icon:@"DISCLOSURE_TRI_RIGHT"];
    [self addSubview:_triangle];
    _name = [SKLabel labelWithText:@"" icon:nil];
    _name.style = SKLabelStyleBody;
    [self addSubview:_name];
    _mute = [SKToggleButton buttonWithTitle:nil icon:@"CHECKBOX_HLT" style:SKButtonStyleBareIcon];
    _mute.onIcon = @"CHECKBOX_DEHLT";
    _mute.tintsWhenOn = NO;
    _mute.dragToggleEnabled = NO;
    [self addSubview:_mute];
    _lock = [SKToggleButton buttonWithTitle:nil icon:@"UNLOCKED" style:SKButtonStyleBareIcon];
    _lock.onIcon = @"LOCKED";
    _lock.tintsWhenOn = NO;
    _lock.dragToggleEnabled = NO;
    [self addSubview:_lock];
    _solo = [SKToggleButton buttonWithTitle:nil icon:@"SOLO_OFF" style:SKButtonStyleBareIcon];
    _solo.onIcon = @"SOLO_ON";
    _solo.tintsWhenOn = NO;
    _solo.dragToggleEnabled = NO;
    _solo.hidden = YES;
    [self addSubview:_solo];
    _pushdown = [SKButton buttonWithTitle:nil icon:@"NLA_PUSHDOWN" style:SKButtonStyleBareIcon];
    _pushdown.hidden = YES;
    _pushdown.accessibilityLabel = @"Push Down";
    [self addSubview:_pushdown];
    _colorBar = [[UIView alloc] initWithFrame:CGRectZero];
    _colorBar.layer.cornerRadius = 1.5;
    _colorBar.hidden = YES;
    [self addSubview:_colorBar];
    _band = [[UIView alloc] initWithFrame:CGRectZero];
    _band.hidden = YES;
    [self addSubview:_band];
    _leftToggles = [NSMutableArray array];
    _extraViews = [NSMutableArray array];
    self.isAccessibilityElement = YES;
  }
  return self;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGSize size = self.bounds.size;
  _fill.frame = CGRectInset(self.bounds, 4.0, 1.0);
  _colorBar.frame = CGRectMake(1.0, 3.0, 3.0, MAX(size.height - 6.0, 0.0));
  const CGFloat x0 = 6.0 + _indent;
  _triangle.frame = CGRectMake(x0, 0.0, k_anim_triangle_pt, size.height);
  /* Left of the name, after the triangle: the curve's colour band, then the pin and the eye
   * (#anim_row_toggles; the gestures count the same). */
  CGFloat x = x0 + k_anim_triangle_pt;
  if (!_band.hidden) {
    _band.frame = CGRectMake(x, 4.0, blender::ed::sharit::k_anim_band_pt - 1.0, MAX(size.height - 8.0, 0.0));
    x += blender::ed::sharit::k_anim_band_pt;
  }
  for (SKToggleButton *b in _leftToggles) {
    b.frame = CGRectMake(x, 0.0, k_anim_toggle_pt, size.height);
    x += k_anim_toggle_pt;
  }
  /* Right to left: lock, mute, then the extras (solo or Push Down, a layer's visibility, the
   * modifiers' switch, the pin). */
  const CGFloat right = size.width - CGFloat(2 + _extraViews.count) * k_anim_toggle_pt;
  _name.frame = CGRectMake(x, 0.0, MAX(right - x, 0.0), size.height);
  _lock.frame = CGRectMake(size.width - k_anim_toggle_pt, 0.0, k_anim_toggle_pt, size.height);
  _mute.frame = CGRectMake(size.width - 2.0 * k_anim_toggle_pt, 0.0, k_anim_toggle_pt, size.height);
  for (NSUInteger i = 0; i < _extraViews.count; i++) {
    _extraViews[i].frame = CGRectMake(size.width - CGFloat(3 + i) * k_anim_toggle_pt, 0.0, k_anim_toggle_pt, size.height);
  }
}

/** The row's left and extra toggles, made or reused (by setting), with their values. */
- (void)setLeft:(const std::vector<std::pair<int, bool>> &)left
         extras:(const std::vector<std::pair<int, bool>> &)extras
{
  auto rebuild = [&](NSMutableArray *views, const std::vector<std::pair<int, bool>> &list, const bool allow_pushdown) {
    bool same = views.count == list.size();
    for (NSUInteger i = 0; same && i < views.count; i++) {
      same = ((UIView *)views[i]).tag == list[i].first;
    }
    if (!same) {
      for (UIView *v in views) {
        if (v != _pushdown) {
          [v removeFromSuperview];
        }
      }
      [views removeAllObjects];
      for (const std::pair<int, bool> &item : list) {
        if (allow_pushdown && item.first == blender::ed::sharit::k_toggle_pushdown) {
          _pushdown.tag = item.first;
          [views addObject:_pushdown];
        }
        else {
          SKToggleButton *b = anim_toggle_make(item.first);
          [self addSubview:b];
          [views addObject:b];
        }
      }
    }
    for (NSUInteger i = 0; i < views.count; i++) {
      if ([views[i] isKindOfClass:SKToggleButton.class]) {
        SKToggleButton *b = (SKToggleButton *)views[i];
        if (b.value != list[i].second) {
          b.value = list[i].second;
        }
      }
    }
  };
  rebuild(_leftToggles, left, false);
  rebuild(_extraViews, extras, true);
  _pushdown.hidden = ![_extraViews containsObject:_pushdown];
  _solo.hidden = YES; /* (Solo is one of the extras now.) */
  [self setNeedsLayout];
}

@end

/** The column. The host owns it once it is added (#canvas::overlay_view_add). */
@interface SHAnimChannelsView : UIView
- (void)setRows:(const std::vector<blender::ed::sharit::AnimChannelRow> &)rows;
/** The name filter over the column's top band (\a band_pt high): Blender's value, shown unless the
 * field is being edited; \a on_change gets every keystroke (A1c). */
- (void)setFilter:(NSString *)text band:(CGFloat)band_pt onChange:(void (^)(NSString *text))on_change;
/** Blender's rename of a row (`anim.channels_rename`, the list's double click) is a text field over
 * the row's name, as Blender's own field sits there. Its end (Done, or a tap elsewhere, as a click
 * outside Blender's field applies it) gives \a on_rename the row's index, its name when the edit
 * began and the text. */
- (void)setOnRename:(void (^)(NSInteger index, NSString *name, NSString *text))on_rename;
/** Development (the canvas's text, for the checks): "anim channels 2: Cube|sel|open|-|unlock|@12.0+24.0|in 0.0;
 * ..." (each row's name, selection, expand state, mute, lock, top and height in points, indent). */
- (NSString *)devState;
@end

@interface SHAnimChannelsView () <UITextFieldDelegate, UIGestureRecognizerDelegate>
@end

@implementation SHAnimChannelsView {
  NSMutableArray<SHAnimChannelRowView *> *_rowViews;
  UIView *_hairline;
  SKTextField *_filter;
  CGFloat _band;
  void (^_onFilter)(NSString *text);
  std::vector<blender::ed::sharit::AnimChannelRow> _rows;
  UITextField *_rename;
  NSInteger _renameIndex;
  NSString *_renameName;
  BOOL _renameDropped; /* (Blender ended the rename itself: the field goes without applying.) */
  NSInteger _renameEnded; /* (Applied, until Blender's next rows say the rename is over.) */
  void (^_onRename)(NSInteger index, NSString *name, NSString *text);
  /* While the field is open, one on each of the scene's windows: a tap elsewhere ends it. */
  NSMutableArray<UITapGestureRecognizer *> *_renameOutside;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    self.backgroundColor = SKTheme.contentCard;
    self.clipsToBounds = YES;
    /* (Touches reach only the filter field: #hitTest:withEvent: passes the rest to the canvas.) */
    self.userInteractionEnabled = YES;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.accessibilityIdentifier = @"anim channels";
    _filter = [[SKTextField alloc] init];
    _filter.placeholder = @"Search";
    _filter.icon = @"VIEWZOOM";
    _filter.continuous = YES;
    _filter.accessibilityIdentifier = @"anim channels filter";
    __weak SHAnimChannelsView *weak_self = self;
    [_filter addAction:[UIAction actionWithHandler:^(UIAction *) {
               SHAnimChannelsView *strong = weak_self;
               if (strong && strong->_onFilter) {
                 strong->_onFilter(strong->_filter.text ?: @"");
               }
             }]
       forControlEvents:UIControlEventValueChanged | UIControlEventEditingChanged];
    _filter.hidden = YES;
    [self addSubview:_filter];
    _rowViews = [NSMutableArray array];
    _renameEnded = -1;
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
  _filter.frame = CGRectMake(6.0, MAX((_band - 32.0) / 2.0, 0.0), MAX(self.bounds.size.width - 12.0, 0.0), MIN(_band, 32.0));
  [self placeRows];
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
  if (!_filter.hidden && CGRectContainsPoint(_filter.frame, point)) {
    return [super hitTest:point withEvent:event];
  }
  if (_rename != nil && CGRectContainsPoint(_rename.frame, point)) {
    return _rename;
  }
  return nil;
}

/** The field goes without applying (Blender ended the rename, or another row's begins). */
- (void)dropRename
{
  if (_rename == nil) {
    return;
  }
  _renameDropped = YES;
  [_rename resignFirstResponder];
  [_rename removeFromSuperview];
  _rename = nil;
  _renameDropped = NO;
  [self removeRenameOutside];
}

- (void)removeRenameOutside
{
  for (UITapGestureRecognizer *tap in _renameOutside) {
    [tap.view removeGestureRecognizer:tap];
  }
  _renameOutside = nil;
}

/** A tap anywhere but the field applies the rename, as a click outside Blender's field does. The
 * tap goes on to what is under it (the recognizer cancels no touches and recognizes beside every
 * other). (Not in #hitTest:withEvent:, which UIKit and the bench's view list call without a
 * touch: the field ended as soon as anything asked what was under a point.) */
- (void)addRenameOutside
{
  [self removeRenameOutside];
  _renameOutside = [NSMutableArray array];
  for (UIWindow *window in self.window.windowScene.windows) {
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(renameOutsideTap:)];
    tap.cancelsTouchesInView = NO;
    tap.delaysTouchesBegan = NO;
    tap.delaysTouchesEnded = NO;
    tap.delegate = self;
    [window addGestureRecognizer:tap];
    [_renameOutside addObject:tap];
  }
}

- (void)renameOutsideTap:(UITapGestureRecognizer *)tap
{
  if (_rename != nil && tap.state == UIGestureRecognizerStateEnded &&
      !CGRectContainsPoint(_rename.bounds, [tap locationInView:_rename]))
  {
    [_rename resignFirstResponder];
  }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other
{
  return YES;
}

- (void)setOnRename:(void (^)(NSInteger index, NSString *name, NSString *text))on_rename
{
  _onRename = [on_rename copy];
}

/** The field over the renamed row's name, or none: Blender's own state (`renameIndex`) decides. */
- (void)placeRename
{
  NSInteger renaming = -1;
  for (NSUInteger i = 0; i < _rows.size() && i < _rowViews.count; i++) {
    if (_rows[i].renaming) {
      renaming = NSInteger(i);
      break;
    }
  }
  if (renaming < 0) {
    _renameEnded = -1;
    [self dropRename];
    return;
  }
  const blender::ed::sharit::AnimChannelRow &row = _rows[size_t(renaming)];
  if (_rename == nil && _renameEnded == row.index) {
    return;
  }
  SHAnimChannelRowView *view = _rowViews[NSUInteger(renaming)];
  [view layoutIfNeeded];
  CGRect frame = [self convertRect:view.name.frame fromView:view];
  frame.size.width = MAX(self.bounds.size.width - frame.origin.x - 6.0, 60.0);
  /* (editors, 12-09: the Grease Pencil keyframing audit) 44 pt, Apple's least touch target,
   * centred on the row's name (it was the name's height and 2 pt: 28 pt); over the rows next to it
   * while it is open, as an iPad's inline rename is. */
  frame = CGRectInset(frame, 0.0, -MAX((44.0 - frame.size.height) / 2.0, 2.0));
  if (_rename != nil && _renameIndex == row.index) {
    _rename.frame = frame;
    return;
  }
  [self dropRename];
  _renameIndex = row.index;
  _renameName = [NSString stringWithUTF8String:row.name.c_str()] ?: @"";
  _rename = [[UITextField alloc] initWithFrame:frame];
  _rename.text = _renameName;
  _rename.font = [SKTheme bodyFontForTraits:self.traitCollection];
  _rename.textColor = UIColor.whiteColor;
  _rename.backgroundColor = SKTheme.fieldFillActive;
  _rename.layer.cornerRadius = 6.0;
  _rename.returnKeyType = UIReturnKeyDone;
  _rename.autocorrectionType = UITextAutocorrectionTypeNo;
  _rename.autocapitalizationType = UITextAutocapitalizationTypeNone;
  _rename.accessibilityIdentifier = @"anim channels rename";
  _rename.delegate = self;
  [self insertSubview:_rename belowSubview:_hairline];
  [_rename becomeFirstResponder];
  [_rename selectAll:nil];
  [self addRenameOutside];
}

- (BOOL)textFieldShouldReturn:(UITextField *)field
{
  [field resignFirstResponder];
  return YES;
}

- (void)textFieldDidEndEditing:(UITextField *)field
{
  if (field != _rename || _renameDropped) {
    return;
  }
  NSString *text = field.text ?: @"";
  [field removeFromSuperview];
  _rename = nil;
  [self removeRenameOutside];
  _renameEnded = _renameIndex;
  if (_onRename) {
    _onRename(_renameIndex, _renameName ?: @"", text);
  }
}

- (void)setFilter:(NSString *)text band:(CGFloat)band_pt onChange:(void (^)(NSString *text))on_change
{
  _onFilter = [on_change copy];
  _band = band_pt;
  _filter.hidden = band_pt < 20.0;
  if (!_filter.textField.isEditing && ![(_filter.text ?: @"") isEqualToString:(text ?: @"")]) {
    _filter.text = text;
  }
  [self setNeedsLayout];
}

- (void)placeRows
{
  const CGFloat width = self.bounds.size.width;
  for (NSUInteger i = 0; i < _rowViews.count; i++) {
    const blender::ed::sharit::AnimChannelRow &row = _rows[i];
    _rowViews[i].frame = CGRectMake(0.0, row.top_pt, width, row.height_pt);
  }
  [self placeRename];
}

- (void)setRows:(const std::vector<blender::ed::sharit::AnimChannelRow> &)rows
{
  _rows = rows;
  while (_rowViews.count < rows.size()) {
    SHAnimChannelRowView *view = [[SHAnimChannelRowView alloc] initWithFrame:CGRectZero];
    [self insertSubview:view belowSubview:_hairline];
    [_rowViews addObject:view];
  }
  while (_rowViews.count > rows.size()) {
    [_rowViews.lastObject removeFromSuperview];
    [_rowViews removeLastObject];
  }
  for (NSUInteger i = 0; i < _rowViews.count; i++) {
    const blender::ed::sharit::AnimChannelRow &row = rows[i];
    SHAnimChannelRowView *view = _rowViews[i];
    NSString *name = [NSString stringWithUTF8String:row.name.c_str()] ?: @"";
    if (![view.name.text isEqualToString:name]) {
      view.name.text = name;
    }
    view.indent = row.indent_pt;
    view.name.textColor = row.selected ? UIColor.whiteColor : nil;
    view.fill.hidden = !row.selected;
    view.triangle.hidden = !row.expandable;
    view.triangle.icon = row.expanded ? @"DISCLOSURE_TRI_DOWN" : @"DISCLOSURE_TRI_RIGHT";
    view.mute.hidden = !row.has_mute;
    if (view.mute.value != row.muted) {
      view.mute.value = row.muted;
    }
    [view setLeft:row.left extras:row.extras];
    auto icon_set = [](SKToggleButton *b, const std::string &icon) {
      if (b != nil && !icon.empty()) {
        NSString *n = [NSString stringWithUTF8String:icon.c_str()];
        if (![b.icon isEqualToString:n]) {
          b.icon = n;
        }
        if (![b.onIcon isEqualToString:n]) {
          b.onIcon = n;
        }
      }
    };
    icon_set(view.lock, row.lock_icon);
    icon_set(view.mute, row.mute_icon);
    for (NSUInteger k = 0; k < view.leftToggles.count && k < row.left_icons.size(); k++) {
      icon_set(view.leftToggles[k], row.left_icons[k]);
    }
    for (NSUInteger k = 0; k < view.extraViews.count && k < row.extra_icons.size(); k++) {
      if ([view.extraViews[k] isKindOfClass:SKToggleButton.class]) {
        icon_set((SKToggleButton *)view.extraViews[k], row.extra_icons[k]);
      }
    }
    view.band.hidden = !row.has_band;
    if (row.has_band) {
      view.band.backgroundColor = [UIColor colorWithRed:row.band[0] green:row.band[1] blue:row.band[2] alpha:row.band[3]];
    }
    view.colorBar.hidden = !row.has_color;
    if (row.has_color) {
      view.colorBar.backgroundColor = [UIColor colorWithRed:row.color[0] / 255.0
                                                      green:row.color[1] / 255.0
                                                       blue:row.color[2] / 255.0
                                                      alpha:1.0];
    }
    view.lock.hidden = !row.has_lock || !row.lock_drawn;
    if (view.lock.value != row.locked) {
      view.lock.value = row.locked;
    }
    [view setNeedsLayout];
    view.accessibilityLabel = name;
    NSMutableArray *values = [NSMutableArray array];
    if (row.expandable) {
      [values addObject:row.expanded ? @"Expanded" : @"Collapsed"];
    }
    if (row.has_mute && row.muted) {
      [values addObject:@"Muted"];
    }
    if (row.has_solo && row.soloed) {
      [values addObject:@"Solo"];
    }
    if (row.has_pushdown) {
      [values addObject:@"Push Down available"];
    }
    if (row.has_lock && row.locked) {
      [values addObject:@"Locked"];
    }
    for (const auto &item : row.left) {
      if (item.first == blender::ACHANNEL_SETTING_VISIBLE) {
        [values addObject:item.second ? @"Visible" : @"Hidden"];
      }
      else if (item.second) {
        [values addObject:anim_toggle_label(item.first)];
      }
    }
    for (const auto &item : row.extras) {
      if (item.first == blender::ACHANNEL_SETTING_MOD_OFF && !item.second) {
        [values addObject:@"Modifiers Off"];
      }
      else if (item.first == blender::ACHANNEL_SETTING_VISIBLE) {
        [values addObject:item.second ? @"Visible" : @"Hidden"];
      }
      else if (item.first == blender::ACHANNEL_SETTING_PINNED && item.second) {
        [values addObject:@"Pinned"];
      }
    }
    view.accessibilityValue = [values componentsJoinedByString:@", "];
    view.accessibilityTraits = row.selected ? UIAccessibilityTraitSelected : UIAccessibilityTraitNone;
  }
  [self placeRows];
}

- (NSString *)devState
{
  NSMutableString *state = [NSMutableString
      stringWithFormat:@"anim filter '%@' %s\nanim rename %d field %s ended %d view %p window %d\nanim channels %d:",
                       _filter.text ?: @"",
                       _filter.hidden ? "hidden" : "shown",
                       [&]() {
                         for (const blender::ed::sharit::AnimChannelRow &row : _rows) {
                           if (row.renaming) {
                             return row.index;
                           }
                         }
                         return -1;
                       }(),
                       _rename == nil ? "none" :
                       [NSString stringWithFormat:@"open(%s %@ %s)",
                                                  _rename.superview == self ? "in" : "out",
                                                  NSStringFromCGRect(_rename.frame),
                                                  _rename.isFirstResponder ? "first" : "-"].UTF8String,
                       int(_renameEnded),
                       self,
                       self.window != nil ? 1 : 0,
                       int(_rows.size())];
  NSUInteger row_i = 0;
  for (const blender::ed::sharit::AnimChannelRow &row : _rows) {
    SHAnimChannelRowView *rv = row_i < _rowViews.count ? _rowViews[row_i] : nil;
    row_i++;
    char color[16] = "-";
    if (row.has_color) {
      snprintf(color, sizeof(color), "#%02x%02x%02x", row.color[0], row.color[1], row.color[2]);
    }
    std::string toggles = "t:";
    for (const auto *list : {&row.left, &row.extras}) {
      for (const auto &item : *list) {
        const char *n = item.first == blender::ed::sharit::k_toggle_pushdown ? "push" :
                        item.first == blender::ACHANNEL_SETTING_VISIBLE              ? "eye" :
                        item.first == blender::ACHANNEL_SETTING_ALWAYS_VISIBLE       ? "pin" :
                        item.first == blender::ACHANNEL_SETTING_MOD_OFF              ? "mods" :
                        item.first == blender::ACHANNEL_SETTING_PINNED               ? "pinned" :
                        item.first == blender::ACHANNEL_SETTING_SOLO                 ? "solo" :
                                                                              "?";
        toggles += std::string(toggles.size() > 2 ? "," : "") + (list == &row.left ? "<" : ">") + n + "=" +
                   (item.second ? "1" : "0");
        /* The icon the native button shows (Blender's for the state). */
        NSArray *views = list == &row.left ? (NSArray *)rv.leftToggles : (NSArray *)rv.extraViews;
        const size_t k = size_t(&item - list->data());
        if (k < views.count && [views[k] isKindOfClass:SKToggleButton.class]) {
          NSString *ic = ((SKToggleButton *)views[k]).icon;
          toggles += std::string(":") + (ic ? ic.UTF8String : "");
        }
      }
    }
    if (rv != nil) {
      toggles += std::string(toggles.size() > 2 ? "," : "") + ">lock=" + (row.locked ? "1" : "0") + ":" +
                 (row.has_lock && rv.lock.icon ? rv.lock.icon.UTF8String : "") + ",>mute=" +
                 (row.muted ? "1" : "0") + ":" + (row.has_mute && rv.mute.icon ? rv.mute.icon.UTF8String : "");
    }
    if (row.has_band) {
      char band[24];
      snprintf(band, sizeof(band), "%sband#%02x%02x%02x", toggles.size() > 2 ? "," : "", int(row.band[0] * 255.0f + 0.5f),
               int(row.band[1] * 255.0f + 0.5f), int(row.band[2] * 255.0f + 0.5f));
      toggles += band;
    }
    [state appendFormat:@" %s|%s|%s|%s|%s|%s|%s|%s|%s|@%.1f+%.1f|in %.1f;",
                        row.name.c_str(),
                        row.selected ? "sel" : "-",
                        row.expandable ? (row.expanded ? "open" : "shut") : "-",
                        row.has_mute ? (row.muted ? "muted" : "unmuted") : "-",
                        row.has_lock ? (row.locked ? "lock" : "unlock") : "-",
                        row.has_solo ? (row.soloed ? "solo" : "unsolo") : "-",
                        row.has_pushdown ? "push" : "-",
                        color,
                        toggles.c_str(),
                        row.top_pt,
                        row.height_pt,
                        row.indent_pt];
  }
  if (!blender::ed::sharit::g_anim_tap_trace.empty()) {
    [state appendFormat:@"\nanim tap %s", blender::ed::sharit::g_anim_tap_trace.c_str()];
  }
  return state;
}

@end

namespace blender::ed::sharit {


static bool nla_native(const bContext *C);

/** What differs between the editors' channel lists (A4b): Blender's own filter, row places and
 * height for each. */
struct ChannelSpec {
  virtual ~ChannelSpec() = default;
  virtual eAnimFilter_Flags filter() const = 0;
  virtual float first_top(bAnimContext &ac, View2D *v2d) const = 0;
  virtual float step(bAnimContext &ac) const = 0;
  virtual float height(bAnimContext &ac) const = 0;
  /** The View2D's height for the list, by Blender's own code. */
  virtual void set_height(const bContext &C, ARegion *region, bAnimContext &ac, size_t count) const = 0;
};

/** The Dope Sheet's (`draw_channel_names`, `set_v2d_height`). */
struct ActionChannelSpec : public ChannelSpec {
  eAnimFilter_Flags filter() const override
  {
    return eAnimFilter_Flags(ANIMFILTER_DATA_VISIBLE | ANIMFILTER_LIST_VISIBLE |
                             ANIMFILTER_LIST_CHANNELS);
  }
  float first_top(bAnimContext & /*ac*/, View2D *v2d) const override
  {
    return ANIM_UI_get_first_channel_top(v2d);
  }
  float step(bAnimContext & /*ac*/) const override
  {
    return ANIM_UI_get_channel_step();
  }
  float height(bAnimContext & /*ac*/) const override
  {
    return ANIM_UI_get_channel_height();
  }
  void set_height(const bContext & /*C*/, ARegion *region, bAnimContext &ac, size_t count) const override
  {
    action_channel_region_v2d_height_sharit(&region->v2d, count, !ac.markers->is_empty());
  }
};

/** The NLA's (`nla_track_region_draw`: its filter, NLATRACK_FIRST_TOP and NLATRACK_STEP). */
struct NlaChannelSpec : public ChannelSpec {
  eAnimFilter_Flags filter() const override
  {
    return eAnimFilter_Flags(ANIMFILTER_DATA_VISIBLE | ANIMFILTER_LIST_VISIBLE |
                             ANIMFILTER_LIST_CHANNELS | ANIMFILTER_FCURVESONLY);
  }
  float first_top(bAnimContext &ac, View2D * /*v2d*/) const override
  {
    return NLATRACK_FIRST_TOP(&ac);
  }
  float step(bAnimContext &ac) const override
  {
    return NLATRACK_STEP(reinterpret_cast<SpaceNla *>(ac.sl));
  }
  float height(bAnimContext &ac) const override
  {
    return NLATRACK_HEIGHT(reinterpret_cast<SpaceNla *>(ac.sl));
  }
  void set_height(const bContext &C, ARegion *region, bAnimContext & /*ac*/, size_t /*count*/) const override
  {
    nla_track_region_height_sharit(&C, region);
  }
};

/** The Graph Editor's and Drivers' (`graph_channel_region_draw`: its filter, Blender's channel pitch,
 * the View2D height by its own `set_v2d_height`). */
struct GraphChannelSpec : public ChannelSpec {
  eAnimFilter_Flags filter() const override
  {
    return eAnimFilter_Flags(ANIMFILTER_DATA_VISIBLE | ANIMFILTER_LIST_VISIBLE |
                             ANIMFILTER_LIST_CHANNELS | ANIMFILTER_FCURVESONLY);
  }
  float first_top(bAnimContext & /*ac*/, View2D *v2d) const override
  {
    return ANIM_UI_get_first_channel_top(v2d);
  }
  float step(bAnimContext & /*ac*/) const override
  {
    return ANIM_UI_get_channel_step();
  }
  float height(bAnimContext & /*ac*/) const override
  {
    return ANIM_UI_get_channel_height();
  }
  void set_height(const bContext & /*C*/, ARegion *region, bAnimContext & /*ac*/, size_t count) const override
  {
    graph_channel_region_v2d_height_sharit(&region->v2d, count);
  }
};

/** What the drawer and the gestures of one channels canvas share. */
struct AnimChannelsShared {
  __strong SHAnimChannelsView *view = nil;
  float point_px = 2.0f;
  std::unique_ptr<ChannelSpec> spec;
};

/** The row under a place of the region's view (Blender's own count: the first row's top, the
 * step), or -1. */
static int anim_channel_index_at(const ChannelSpec &spec,
                                 bAnimContext &ac,
                                 View2D *v2d,
                                 const float view_y,
                                 const int count)
{
  const float top = spec.first_top(ac, v2d);
  const float step = spec.step(ac);
  if (step <= 0.0f || view_y > top) {
    return -1;
  }
  const int index = int((top - view_y) / step);
  return (index >= 0 && index < count) ? index : -1;
}

/** A setting's name, for the development trace. */
static const char *anim_setting_name(const eAnimChannel_Settings setting)
{
  switch (setting) {
    case ACHANNEL_SETTING_PROTECT:
      return "lock";
    case ACHANNEL_SETTING_MUTE:
      return "mute";
    case ACHANNEL_SETTING_EXPAND:
      return "expand";
    case ACHANNEL_SETTING_SOLO:
      return "solo";
    case ACHANNEL_SETTING_VISIBLE:
      return "visible";
    case ACHANNEL_SETTING_ALWAYS_VISIBLE:
      return "always visible";
    case ACHANNEL_SETTING_MOD_OFF:
      return "modifiers off";
    case ACHANNEL_SETTING_PINNED:
      return "pinned";
    default:
      return "other";
  }
}

/** `ANIM_channel_draw_widgets` for a block no region shows: Blender's rename index hidden for its
 * time, so the row being renamed makes no text field there (it would be activated in that block,
 * `button_active_only`, and the rename ended at once: the native column shows the field). */
static void anim_channel_draw_widgets_hidden(
    const bContext &C, bAnimContext &ac, bAnimListElem *ale, ui::Block *block, rctf &rect, const int index)
{
  const int rename0 = ac.ads ? ac.ads->renameIndex : 0;
  if (ac.ads) {
    ac.ads->renameIndex = 0;
  }
  ANIM_channel_draw_widgets(&C, &ac, ale, block, &rect, size_t(index));
  if (ac.ads) {
    ac.ads->renameIndex = rename0;
  }
}

/** The end of a rename in the native column: what Blender's own rename field does when its edit
 * is applied (`ANIM_channel_draw_widgets`' text button on the channel's `name_prop`: the string
 * set, Blender's undo step named as the field's text names it, its update and its notifier), then
 * the rename index cleared, as Blender's draw clears it once the field is no longer active. Only
 * when the row at \a index is still the one named \a name (the list may have changed). */
static void anim_channel_rename_apply(bContext &C,
                                      const eAnimFilter_Flags filter,
                                      const int index,
                                      const std::string &name,
                                      const std::string &text)
{
  bAnimContext ac;
  ARegion *region = CTX_wm_region(&C);
  if (region == nullptr || !ANIM_animdata_get_context(&C, &ac) || ac.ads == nullptr) {
    return;
  }
  ac.ads->renameIndex = 0;
  ListBaseT<bAnimListElem> anim_data = {nullptr, nullptr};
  ANIM_animdata_filter(&ac, &anim_data, filter, ac.data, eAnimCont_Types(ac.datatype));
  bAnimListElem *ale = index >= 0 ? static_cast<bAnimListElem *>(
                                        BLI_findlink(reinterpret_cast<ListBase *>(&anim_data), index)) :
                                    nullptr;
  const bAnimChannelType *acf = ale ? ANIM_channel_get_typeinfo(ale) : nullptr;
  char current[256] = "";
  if (acf && acf->name) {
    acf->name(ale, current);
  }
  PointerRNA ptr = {};
  PropertyRNA *prop = nullptr;
  if (acf && acf->name_prop && name == current && acf->name_prop(ale, &ptr, &prop)) {
    ui::Block *block = ui::block_begin(
        &C, CTX_data_scene(&C), CTX_wm_window(&C), nullptr, "sharit_anim_channel_rename", ui::EmbossType::Emboss);
    block->flag &= ~ui::BLOCK_LOOP;
    block->auto_open = false;
    ui::Button *but = uiDefButR(block,
                                ui::ButtonType::Text,
                                "",
                                0,
                                0,
                                200,
                                20,
                                &ptr,
                                RNA_property_identifier(prop),
                                -1,
                                0,
                                0,
                                std::nullopt);
    if (but != nullptr && ui::button_string_set(&C, but, text.c_str())) {
      ui::button_update_edited(but);
      ui::button_undo_queue(but);
      RNA_property_update(&C, &ptr, prop);
      ui::button_funcs_after_apply(&C);
    }
    ui::block_free(&C, block);
  }
  ANIM_animdata_freelist(&anim_data);
  WM_event_add_notifier(&C, NC_ANIMATION | ND_ANIMCHAN | NA_RENAME, nullptr);
  ED_region_tag_redraw(region);
}

/** The icon Blender's own list draws for each of \a settings on this row: the row's widgets as
 * `draw_channel_names` makes them (`ANIM_channel_draw_widgets`, the row's rect as Blender computes
 * it) in a block no region shows, each setting's button found by the setting's own pointer and
 * bit, its icon as Blender's widget draws it (`icon + iconadd` after `button_update`). Empty for a
 * setting without a button. */
static std::vector<std::string> anim_row_button_icons(const bContext &C,
                                                      bAnimContext &ac,
                                                      ARegion &region,
                                                      bAnimListElem *ale,
                                                      const int index,
                                                      const std::vector<int> &settings)
{
  std::vector<std::string> icons(settings.size());
  const bAnimChannelType *acf = ANIM_channel_get_typeinfo(ale);
  if (acf == nullptr) {
    return icons;
  }
  ui::Block *block = ui::block_begin(
      &C, CTX_data_scene(&C), CTX_wm_window(&C), nullptr, "sharit_anim_channel_icons", ui::EmbossType::Emboss);
  block->flag &= ~ui::BLOCK_LOOP;
  block->auto_open = false;
  const float ymax = ANIM_UI_get_first_channel_top(&region.v2d) - float(index) * ANIM_UI_get_channel_step();
  rctf rect;
  BLI_rctf_init(&rect, 0, region.v2d.cur.xmax, ymax - ANIM_UI_get_channel_height(), ymax);
  anim_channel_draw_widgets_hidden(C, ac, ale, block, rect, index);
  for (int64_t b = 0; b < block->buttons_ptrs.size(); b++) {
    ui::button_update(block->buttons_ptrs[b].get());
  }
  for (size_t i = 0; i < settings.size(); i++) {
    if (settings[i] == k_toggle_pushdown) {
      continue;
    }
    bool negflag = false;
    const int flag = acf->setting_flag(&ac, eAnimChannel_Settings(settings[i]), &negflag);
    short ptrsize = 0;
    void *ptr = acf->setting_ptr(ale, eAnimChannel_Settings(settings[i]), &ptrsize);
    if (ptr == nullptr || flag == 0) {
      continue;
    }
    for (int64_t b = 0; b < block->buttons_ptrs.size(); b++) {
      const ui::Button *bt = block->buttons_ptrs[b].get();
      if (bt->poin == static_cast<char *>(ptr) && bt->bit && (int64_t(1) << bt->bitnr) == int64_t(flag)) {
        icons[i] = icon_name(int(bt->icon) + int(bt->iconadd));
        break;
      }
    }
  }
  ui::block_free(&C, block);
  return icons;
}

/** A native toggle runs Blender's own button for its setting (A1b's fourth try, the master's word):
 * the row's widgets as `draw_channel_names` makes them (`ANIM_channel_draw_widgets`, the row's rect
 * as Blender computes it) in a block no region shows; the button is the one pointing at the
 * setting's own flag (its pointer and bit, never its place); it runs as a click would
 * (`button_execute`, then its postponed functions: Blender's callback, notifier and undo push), with
 * the tap's Shift and Ctrl in the window's event state for its time. True when a button ran. */
static bool anim_channel_run_setting_button(bContext &C,
                                            bAnimContext &ac,
                                            ARegion &region,
                                            bAnimListElem *ale,
                                            const int index,
                                            const eAnimChannel_Settings setting,
                                            const int modifiers)
{
  const bAnimChannelType *acf = ANIM_channel_get_typeinfo(ale);
  bool negflag = false;
  const int flag = acf ? acf->setting_flag(&ac, setting, &negflag) : 0;
  short ptrsize = 0;
  void *ptr = acf ? acf->setting_ptr(ale, setting, &ptrsize) : nullptr;
  const int before = ANIM_channel_setting_get(&ac, ale, setting);
  const char *found = "none";
  bool ran = false;
  /* (Development, for the trace: Blender's undo stack around the button's run.) */
  wmWindowManager *wm = CTX_wm_manager(&C);
  UndoStack *ustack = (wm && wm->runtime) ? wm->runtime->undo_stack : nullptr;
  const int steps0 = ustack ? BLI_listbase_count(&ustack->steps) : -1;
  UndoStep *active0 = ustack ? ustack->step_active : nullptr;
  const std::string active0_name = active0 ? active0->name : "-";
  if (ptr != nullptr && flag != 0) {
    ui::Block *block = ui::block_begin(
        &C, CTX_data_scene(&C), CTX_wm_window(&C), nullptr, "sharit_anim_channel_buttons",
        ui::EmbossType::Emboss);
    /* (A block made without a region is tagged as a menu; cleared, its buttons are made as in
     * Blender's region blocks.) */
    block->flag &= ~ui::BLOCK_LOOP;
    block->auto_open = false;
    const float ymax = ANIM_UI_get_first_channel_top(&region.v2d) -
                       float(index) * ANIM_UI_get_channel_step();
    rctf rect;
    BLI_rctf_init(&rect, 0, region.v2d.cur.xmax, ymax - ANIM_UI_get_channel_height(), ymax);
    anim_channel_draw_widgets_hidden(C, ac, ale, block, rect, index);
    ui::Button *but = nullptr;
    for (int64_t b = 0; b < block->buttons_ptrs.size(); b++) {
      ui::Button *bt = block->buttons_ptrs[b].get();
      ui::button_update(bt);
      if (but == nullptr && bt->poin == static_cast<char *>(ptr) && bt->bit &&
          (int64_t(1) << bt->bitnr) == int64_t(flag))
      {
        but = bt;
      }
    }
    if (but != nullptr && (but->flag & ui::BUT_DISABLED)) {
      found = "disabled";
    }
    else if (but != nullptr) {
      found = "found";
      wmWindow *win = CTX_wm_window(&C);
      wmEvent *state = (win && win->runtime) ? win->runtime->eventstate : nullptr;
      const wmEventModifierFlag mod0 = state ? state->modifier : wmEventModifierFlag(0);
      if (state) {
        state->modifier = wmEventModifierFlag(((modifiers & MOD_SHIFT) ? KM_SHIFT : 0) |
                                              ((modifiers & MOD_CTRL) ? KM_CTRL : 0));
      }
      /* (Blender's execute wants the block in the region's list, for its time.) */
      BLI_addtail(&region.runtime->uiblocks, block);
      ui::button_execute(&C, &region, but);
      /* The undo step a click would queue (button_execute's exit leaves it to its caller: land
       * 28320's diagnostic). */
      ui::button_undo_queue(but);
      BLI_remlink(&region.runtime->uiblocks, block);
      /* Its postponed functions now, as after an event: the callback, the notifier and Blender's
       * undo push. */
      ui::button_funcs_after_apply(&C);
      if (state) {
        state->modifier = mod0;
      }
      ran = true;
    }
    ui::block_free(&C, block);
  }
  const int after = ANIM_channel_setting_get(&ac, ale, setting);
  char name[256] = "";
  if (acf && acf->name) {
    acf->name(ale, name);
  }
  g_anim_tap_trace = std::string("row ") + std::to_string(index) + " " + name + " " +
                     anim_setting_name(setting) + ": button " + found +
                     ", " + std::to_string(before) + " -> " + std::to_string(after) +
                     "; undo steps " + std::to_string(steps0) + " -> " +
                     std::to_string(ustack ? BLI_listbase_count(&ustack->steps) : -1) + ", active '" +
                     active0_name + "' -> '" +
                     ((ustack && ustack->step_active) ? ustack->step_active->name : "-") + "';";
  return ran;
}

class AnimChannelsGestures : public GestureHandler {
 public:
  ScrArea *area = nullptr;
  std::shared_ptr<AnimChannelsShared> shared;

  /** A list: the input table says what a touch is here (a finger scrolls; a tap this list
   * doesn't take itself, on a row's name or empty space, and the Pencil's drag are Blender's:
   * `anim.channels_click`, `anim.channels_select_box` from the region's keymap). */
  Under under(bContext & /*C*/, const Touch & /*t*/) override
  {
    return Under::List;
  }

  /** The triangle and the toggles here (Blender's are buttons, not drawn under the column); a tap
   * elsewhere on a row is Blender's own `anim.channels_click` (false: the host hands it over). */
  bool tap(bContext &C, const Touch &t) override
  {
    ARegion *region = CTX_wm_region(&C);
    bAnimContext ac;
    if (region == nullptr || !ANIM_animdata_get_context(&C, &ac)) {
      return false;
    }
    ListBaseT<bAnimListElem> anim_data = {nullptr, nullptr};
    const ChannelSpec &spec = *shared->spec;
    const size_t count = ANIM_animdata_filter(
        &ac, &anim_data, spec.filter(), ac.data, eAnimCont_Types(ac.datatype));
    float view_x, view_y;
    ui::view2d_region_to_view(&region->v2d, t.region_px.x, t.region_px.y, &view_x, &view_y);
    const int index = anim_channel_index_at(spec, ac, &region->v2d, view_y, int(count));
    bAnimListElem *ale = index >= 0 ? static_cast<bAnimListElem *>(BLI_findlink(
                                          reinterpret_cast<ListBase *>(&anim_data), index)) :
                                      nullptr;
    const bAnimChannelType *acf = ale ? ANIM_channel_get_typeinfo(ale) : nullptr;
    bool handled = false;
    if (acf != nullptr) {
      const float point_px = (shared && shared->point_px > 0.0f) ? shared->point_px : 2.0f;
      const float x_pt = t.region_px.x / point_px;
      const float width_pt = float(region->winx) / point_px;
      const float indent_pt = (acf->get_offset ? acf->get_offset(&ac, ale) : 0) / point_px;
      eAnimChannel_Settings setting = ACHANNEL_SETTING_SELECT;
      const char *undo = nullptr;
      std::vector<int> left, extras;
      anim_row_toggles(ac, *ale, *acf, left, extras);
      const int right_slot = int((width_pt - x_pt) / k_anim_toggle_pt);
      bool has_band = false;
      if (ELEM(ac.spacetype, SPACE_ACTION, SPACE_GRAPH) && !left.empty() &&
          ELEM(ale->type, ANIMTYPE_FCURVE, ANIMTYPE_NLACURVE))
      {
        has_band = true;
      }
      const float left_x = 6.0f + indent_pt + k_anim_triangle_pt + (has_band ? k_anim_band_pt : 0.0f);
      const int left_slot = x_pt >= left_x ? int((x_pt - left_x) / k_anim_toggle_pt) : -1;
      if (right_slot >= 2 && right_slot - 2 < int(extras.size()) &&
          extras[right_slot - 2] != k_toggle_pushdown)
      {
        /* An extra toggle (solo, a layer's visibility, the modifiers' switch, the pin). */
        setting = eAnimChannel_Settings(extras[right_slot - 2]);
        undo = "Channel Setting";
      }
      else if (left_slot >= 0 && left_slot < int(left.size())) {
        /* The pin or the eye. */
        setting = eAnimChannel_Settings(left[left_slot]);
        undo = "Channel Setting";
      }
      else if (x_pt >= width_pt - k_anim_toggle_pt && acf->has_setting(&ac, ale, ACHANNEL_SETTING_PROTECT)) {
        setting = ACHANNEL_SETTING_PROTECT;
        undo = "Lock Channel";
      }
      else if (x_pt >= width_pt - 2.0f * k_anim_toggle_pt && x_pt < width_pt - k_anim_toggle_pt &&
               acf->has_setting(&ac, ale, ACHANNEL_SETTING_MUTE))
      {
        setting = ACHANNEL_SETTING_MUTE;
        undo = "Mute Channel";
      }
      else if (right_slot >= 2 && right_slot - 2 < int(extras.size()) &&
               extras[right_slot - 2] == k_toggle_pushdown)
      {
        /* Blender's own button: NLA_OT_action_pushdown with this row's index (its own undo). */
        wmOperatorType *ot = WM_operatortype_find("NLA_OT_action_pushdown", true);
        if (ot != nullptr) {
          PointerRNA ptr = WM_operator_properties_create_ptr(ot);
          RNA_int_set(&ptr, "track_index", index);
          WM_operator_name_call_ptr(&C, ot, wm::OpCallContext::ExecDefault, &ptr, nullptr);
          WM_operator_properties_free(&ptr);
          ED_area_tag_redraw(area);
        }
        ANIM_animdata_freelist(&anim_data);
        return true;
      }
      else if (x_pt >= 6.0f + indent_pt && x_pt < 6.0f + indent_pt + k_anim_triangle_pt &&
               acf->has_setting(&ac, ale, ACHANNEL_SETTING_EXPAND))
      {
        setting = ACHANNEL_SETTING_EXPAND;
        undo = "Expand Channel";
      }
      if (undo != nullptr) {
        /* (A tap on a native toggle is the toggle's, whether or not Blender's button ran; the
         * trace says which.) */
        anim_channel_run_setting_button(C, ac, *region, ale, index, setting, t.modifiers);
        ED_area_tag_redraw(area);
        handled = true;
      }
    }
    ANIM_animdata_freelist(&anim_data);
    return handled;
  }

  /** (editors, 12-09: decision 40, the Grease Pencil keyframing audit) A long press on the list:
   * the channels' context menu at the finger, Blender's right click there (the region's keymap:
   * `DOPESHEET_MT_channel_context_menu` in the Dope Sheet and the Graph Editor,
   * `NLA_MT_channel_context_menu` in the NLA). On a row that isn't selected, Blender's click on it
   * first (`anim.channels_click`, the NLA's `nla.channels_click`; its own undo step: the row alone
   * selected), as a long press acts on what it is on, and as the canvas's long press on a key
   * does; on a selected row or below the rows the menu acts on the selection as it is. Until now
   * a long press here did nothing. */
  bool long_press(bContext &C, const Touch &t) override
  {
    ARegion *region = CTX_wm_region(&C);
    ScrArea *sa = CTX_wm_area(&C);
    bAnimContext ac;
    if (region == nullptr || sa == nullptr || !ANIM_animdata_get_context(&C, &ac)) {
      return true;
    }
    ListBaseT<bAnimListElem> anim_data = {nullptr, nullptr};
    const ChannelSpec &spec = *shared->spec;
    const size_t count = ANIM_animdata_filter(
        &ac, &anim_data, spec.filter(), ac.data, eAnimCont_Types(ac.datatype));
    float view_x, view_y;
    ui::view2d_region_to_view(&region->v2d, t.region_px.x, t.region_px.y, &view_x, &view_y);
    const int index = anim_channel_index_at(spec, ac, &region->v2d, view_y, int(count));
    bAnimListElem *ale = index >= 0 ? static_cast<bAnimListElem *>(BLI_findlink(
                                          reinterpret_cast<ListBase *>(&anim_data), index)) :
                                      nullptr;
    const bAnimChannelType *acf = ale ? ANIM_channel_get_typeinfo(ale) : nullptr;
    const bool click = acf != nullptr && acf->has_setting(&ac, ale, ACHANNEL_SETTING_SELECT) &&
                       !ANIM_channel_setting_get(&ac, ale, ACHANNEL_SETTING_SELECT);
    ANIM_animdata_freelist(&anim_data);
    const bool nla = sa->spacetype == SPACE_NLA;
    const std::string menu = nla ? "NLA_MT_channel_context_menu" :
                                   "DOPESHEET_MT_channel_context_menu";
    /* (The NLA's own click, as its "NLA Channels" keymap has it.) */
    const std::string click_op = nla ? "NLA_OT_channels_click" : "ANIM_OT_channels_click";
    const int x = int(t.region_px.x), y = int(t.region_px.y);
    door::run(door::Where::region_of(CTX_wm_window(&C), sa, region),
              [click, click_op, menu, x, y](bContext *C) {
                /* (The click and the menu are where Blender's cursor is: at the finger.) */
                wmWindow *win = CTX_wm_window(C);
                const ARegion *r = CTX_wm_region(C);
                if (win == nullptr || r == nullptr || win->runtime->eventstate == nullptr) {
                  return;
                }
                win->runtime->eventstate->xy[0] = r->winrct.xmin + x;
                win->runtime->eventstate->xy[1] = r->winrct.ymin + y;
                if (click) {
                  if (wmOperatorType *ot = WM_operatortype_find(click_op.c_str(), true)) {
                    door::operator_call(C, ot, true);
                  }
                }
                WM_menu_name_call(C, menu.c_str(), wm::OpCallContext::InvokeRegionWin);
              });
    return true;
  }
};

class AnimChannelsDrawer : public ContentDrawer {
 public:
  std::shared_ptr<AnimChannelsShared> shared;

  bool own_callbacks() const override
  {
    return true; /* (Blender's channels region draws no callbacks.) */
  }

  ~AnimChannelsDrawer() override
  {
    UIView *view = shared ? shared->view : nil;
    if (view != nil) {
      dispatch_async(dispatch_get_main_queue(), ^{
        [view removeFromSuperview];
      });
    }
  }

  /** As `action_channel_region_draw` without its drawing: the view's total height for the
   * channels (Blender's own function: `action_channel_region_v2d_height_sharit`), then the rows
   * said to the native column, each at Blender's own place for it. */
  void draw(const bContext &C, const ARegion &region_const, const DrawInfo &info) override
  {
    ARegion *region = CTX_wm_region(&C);
    if (region == nullptr || region != &region_const) {
      return;
    }
    float back[4];
    ui::theme::get_color_4fv(TH_BACK, back);
    GPU_framebuffer_clear_color(GPU_framebuffer_active_get(),
                                double4(back[0], back[1], back[2], 1.0));
    shared->point_px = info.point_px;
    std::vector<AnimChannelRow> rows;
    std::string filter;
    /* (editors, 12-09: F5) The search is the editor's native header's (a 44 pt field,
     * `sharit_header_builtin.cc`) where that header stands in for Blender's: in the drawer's bar
     * and as the main editor. No field in the band then (it could not be 44 pt there without
     * covering the first channel). */
    const float band_pt = frame_area_header_native(CTX_wm_screen(&C), CTX_wm_area(&C)) ?
                              0.0f :
                              UI_TIME_SCRUB_MARGIN_Y /
                                  (info.point_px > 0.0f ? info.point_px : 2.0f);
    bAnimContext ac;
    if (ANIM_animdata_get_context(&C, &ac)) {
      if (ac.ads) {
        filter = ac.ads->searchstr;
      }
      View2D *v2d = &region->v2d;
      ListBaseT<bAnimListElem> anim_data = {nullptr, nullptr};
      const ChannelSpec &spec = *shared->spec;
      const size_t count = ANIM_animdata_filter(
          &ac, &anim_data, spec.filter(), ac.data, eAnimCont_Types(ac.datatype));
      spec.set_height(C, region, ac, count);
      const float point_px = info.point_px > 0.0f ? info.point_px : 2.0f;
      const float height = spec.height(ac);
      float ymax = spec.first_top(ac, v2d);
      int row_index = -1;
      for (bAnimListElem &ale : anim_data) {
        row_index++;
        const float ymin = ymax - height;
        const bAnimChannelType *acf = ANIM_channel_get_typeinfo(&ale);
        if (acf != nullptr) {
          AnimChannelRow row;
          char name[256] = "";
          if (acf->name) {
            acf->name(&ale, name);
          }
          row.name = name;
          row.index = row_index;
          if (ac.ads && ac.ads->renameIndex == row_index + 1) {
            /* Blender's rename of this row (`achannel_is_being_renamed`); where the channel gives
             * no name property Blender's draw clears the index (#47492), as here. */
            PointerRNA name_ptr = {};
            PropertyRNA *name_prop = nullptr;
            row.renaming = acf->name_prop && acf->name_prop(&ale, &name_ptr, &name_prop);
            if (!row.renaming) {
              ac.ads->renameIndex = 0;
            }
          }
          row.indent_pt = (acf->get_offset ? acf->get_offset(&ac, &ale) : 0) / point_px;
          row.expandable = acf->has_setting(&ac, &ale, ACHANNEL_SETTING_EXPAND);
          row.expanded = row.expandable && ANIM_channel_setting_get(&ac, &ale, ACHANNEL_SETTING_EXPAND);
          row.selected = acf->has_setting(&ac, &ale, ACHANNEL_SETTING_SELECT) &&
                         ANIM_channel_setting_get(&ac, &ale, ACHANNEL_SETTING_SELECT);
          row.has_mute = acf->has_setting(&ac, &ale, ACHANNEL_SETTING_MUTE);
          row.muted = row.has_mute && ANIM_channel_setting_get(&ac, &ale, ACHANNEL_SETTING_MUTE);
          row.has_lock = acf->has_setting(&ac, &ale, ACHANNEL_SETTING_PROTECT);
          row.locked = row.has_lock && ANIM_channel_setting_get(&ac, &ale, ACHANNEL_SETTING_PROTECT);
          /* Blender's own colour, under its own preference (`acf_show_channel_colors`). */
          row.has_color = (U.animation_flag & USER_ANIM_SHOW_CHANNEL_GROUP_COLORS) &&
                          acf->get_channel_color && acf->get_channel_color(&ale, row.color);
          row.has_pushdown = ale.type == ANIMTYPE_NLAACTION && ale.adt && ale.adt->action &&
                             !(ale.adt->flag & ADT_NLA_EDIT_ON);
          row.has_solo = acf->has_setting(&ac, &ale, ACHANNEL_SETTING_SOLO);
          row.soloed = row.has_solo && ANIM_channel_setting_get(&ac, &ale, ACHANNEL_SETTING_SOLO);
          {
            std::vector<int> left, extras;
            anim_row_toggles(ac, ale, *acf, left, extras);
            for (const int s : left) {
              row.left.emplace_back(s, ANIM_channel_setting_get(&ac, &ale, eAnimChannel_Settings(s)) == 1);
            }
            for (const int s : extras) {
              row.extras.emplace_back(s, s != k_toggle_pushdown &&
                                             ANIM_channel_setting_get(&ac, &ale, eAnimChannel_Settings(s)) == 1);
            }
          }
          {
            /* Every toggle's icon as Blender's own button draws it for its state. */
            std::vector<int> settings = {ACHANNEL_SETTING_PROTECT, ACHANNEL_SETTING_MUTE};
            for (const auto &item : row.left) {
              settings.push_back(item.first);
            }
            for (const auto &item : row.extras) {
              settings.push_back(item.first);
            }
            const std::vector<std::string> icons = anim_row_button_icons(
                C, ac, *region, &ale, row_index, settings);
            row.lock_icon = icons[0];
            row.mute_icon = icons[1];
            row.left_icons.assign(icons.begin() + 2, icons.begin() + 2 + row.left.size());
            row.extra_icons.assign(icons.begin() + 2 + row.left.size(), icons.end());
          }
          if (ale.type == ANIMTYPE_FCURVE && ale.data) {
            /* (Blender draws a baked curve's lock not at all, keeping its place.) */
            row.lock_drawn = static_cast<FCurve *>(ale.data)->bezt != nullptr;
          }
          if (ELEM(ac.spacetype, SPACE_ACTION, SPACE_GRAPH) && !row.left.empty() &&
              ELEM(ale.type, ANIMTYPE_FCURVE, ANIMTYPE_NLACURVE) && ale.data)
          {
            /* The curve's colour band, as Blender's list draws it left of the eye (alpha 0.3 when
             * the curve is hidden). */
            const FCurve *fcu = static_cast<const FCurve *>(ale.data);
            row.has_band = true;
            row.band[0] = fcu->color[0];
            row.band[1] = fcu->color[1];
            row.band[2] = fcu->color[2];
            row.band[3] = (fcu->flag & FCURVE_VISIBLE) ? 1.0f : 0.3f;
          }
          const float top_px = ui::view2d_view_to_region_y(v2d, ymax);
          const float bottom_px = ui::view2d_view_to_region_y(v2d, ymin);
          row.top_pt = (float(region->winy) - top_px) / point_px;
          row.height_pt = (top_px - bottom_px) / point_px;
          rows.push_back(row);
        }
        ymax -= spec.step(ac);
      }
      ANIM_animdata_freelist(&anim_data);
    }
    std::shared_ptr<AnimChannelsShared> keep = shared;
    ARegion *key = region;
    NSString *filter_text = [NSString stringWithUTF8String:filter.c_str()] ?: @"";
    dispatch_async(dispatch_get_main_queue(), ^{
      if (keep->view == nil) {
        keep->view = [[SHAnimChannelsView alloc] initWithFrame:CGRectZero];
        canvas::overlay_view_add(*key, (__bridge void *)keep->view);
      }
      [keep->view setRows:rows];
      [keep->view setOnRename:^(NSInteger index, NSString *name, NSString *text) {
        const std::string name_s = name.UTF8String ?: "";
        const std::string text_s = text.UTF8String ?: "";
        const eAnimFilter_Flags filter = keep->spec->filter();
        canvas::call_in_region(*key, [filter, index, name_s, text_s](bContext &C) {
          anim_channel_rename_apply(C, filter, int(index), name_s, text_s);
        });
      }];
      [keep->view setFilter:filter_text
                       band:band_pt
                   onChange:^(NSString *text) {
                     const std::string value = text.UTF8String ?: "";
                     canvas::call_in_region(*key, [value](bContext &C) {
                       /* Blender's own property, as its field in this band sets it. */
                       bAnimContext ac2;
                       if (!ANIM_animdata_get_context(&C, &ac2) || ac2.ads == nullptr) {
                         return;
                       }
                       PointerRNA ptr = RNA_pointer_create_discrete(nullptr, RNA_DopeSheet, ac2.ads);
                       PropertyRNA *prop = RNA_struct_find_property(&ptr, "filter_text");
                       if (prop != nullptr) {
                         RNA_property_string_set(&ptr, prop, value.c_str());
                         RNA_property_update(&C, &ptr, prop);
                         ED_area_tag_redraw(CTX_wm_area(&C));
                       }
                     });
                   }];
    });
  }
};

class AnimChannelsAdapter : public ActionAdapter {
 public:
  /** The list scrolls up and down only (its View2D locks the rest), the main region following. */
  void zoom(bContext & /*C*/, ARegion & /*region*/, float /*factor*/, float2 /*about_px*/) override {}
};

static std::unique_ptr<CanvasClient> make_channels_client_for(ScrArea &area,
                                                              std::unique_ptr<ChannelSpec> spec)
{
  auto client = std::make_unique<ActionClient>();
  auto shared = std::make_shared<AnimChannelsShared>();
  shared->spec = std::move(spec);
  client->adapter = std::make_unique<AnimChannelsAdapter>();
  auto gestures = std::make_unique<AnimChannelsGestures>();
  gestures->area = &area;
  gestures->shared = shared;
  client->gestures = std::move(gestures);
  auto drawer = std::make_unique<AnimChannelsDrawer>();
  drawer->shared = shared;
  client->drawer = std::move(drawer);
  return client;
}

static std::unique_ptr<CanvasClient> make_channels_client(ScrArea &area, ARegion & /*region*/)
{
  return make_channels_client_for(area, std::make_unique<ActionChannelSpec>());
}

bool action_channels_region_draw(const bContext *C, ARegion *region)
{
  return region_draw(*C, *region, action_native(C), make_channels_client);
}

static std::unique_ptr<CanvasClient> make_nla_tracks_client(ScrArea &area, ARegion & /*region*/)
{
  return make_channels_client_for(area, std::make_unique<NlaChannelSpec>());
}

bool nla_tracks_region_draw(const bContext *C, ARegion *region)
{
  return region_draw(*C, *region, nla_native(C), make_nla_tracks_client);
}

static std::unique_ptr<CanvasClient> make_graph_channels_client(ScrArea &area, ARegion & /*region*/)
{
  return make_channels_client_for(area, std::make_unique<GraphChannelSpec>());
}

bool graph_channels_region_draw(const bContext *C, ARegion *region)
{
  return region_draw(*C, *region, graph_native(C), make_graph_channels_client);
}

/** \} */

}  // namespace blender::ed::sharit
