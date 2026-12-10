/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Android: the native frame strip of Touch (the iPad's `sharit_frame_strip.mm` and its canvas
 * host's part of it, `sharit_editor_canvas.mm`). Blender draws the editors' content as always;
 * what Blender draws as interface around it is native instead:
 * - the Timeline, Dope Sheet, Graph Editor and NLA: Blender's time scrub along the region's top
 *   and its scrollers are left out (their draw callbacks ask #action_region_draw and its kin),
 *   the current frame's line is drawn here (#anim_playhead_draw), and a native time ruler lies
 *   along the region's bottom, over Blender's marker row: the view's frames, Blender's markers, the
 *   current frame; a touch scrubs, a touch on a marker is Blender's on it;
 * - the Image Editor (an image sequence or a movie, Mask mode) and the Movie Clip editor: the
 *   cache line along the region's bottom is a native strip of the scene's range: the cached
 *   frames, the track's markers and keyframes, the failed frames, the solve's keyframes, the
 *   mask's shape keys.
 *
 * Each tick the main editor's and the drawer's strips are described to Java (`strip\t...`) when
 * they changed; Java's answers (`strip\t<slot>\t<verb>...`) go through the door in the region's
 * context, with Blender's own operators.
 */

#include <cmath>
#include <cstdio>
#include <mutex>
#include <sstream>
#include <string>

#include "DNA_mask_types.h"
#include "DNA_movieclip_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_tracking_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "BLI_listbase.hh"
#include "BLI_math_base.hh"
#include "BLI_rect.hh"

#include "BKE_context.hh"
#include "BKE_image.hh"
#include "BKE_mask.hh"
#include "BKE_movieclip.hh"
#include "BKE_scene.hh"
#include "BKE_screen.hh"
#include "BKE_tracking.hh"

#include "ED_anim_api.hh"
#include "ED_clip.hh"
#include "ED_image.hh"
#include "ED_markers.hh"
#include "ED_sharit_action.hh"
#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"

#include "GPU_state.hh"

#include "IMB_cache.hh"
#include "IMB_imbuf.hh"

#include "UI_interface_c.hh"
#include "UI_resources.hh"
#include "UI_view2d.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "sharit_door.hh"
#include "sharit_frame_strip.hh"

extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit {

using canvas::FrameStrip;
using canvas::FrameStripKind;

/* -------------------------------------------------------------------- */
/** \name The animation editors' draw: Blender's, without the scrub and the scrollers
 * \{ */

bool action_region_draw(const bContext * /*C*/, ARegion * /*region*/)
{
  return frame_active();
}

bool action_region_overlay_covered(const bContext * /*C*/, ARegion * /*region*/)
{
  return frame_active();
}

bool graph_region_draw(const bContext * /*C*/, ARegion * /*region*/)
{
  return frame_active();
}

bool graph_region_overlay_covered(const bContext * /*C*/, ARegion * /*region*/)
{
  return frame_active();
}

bool nla_region_draw(const bContext * /*C*/, ARegion * /*region*/)
{
  return frame_active();
}

/** The NLA's overlay is the scrub box and the scrollers alone: the current frame's line in their
 * place. */
bool nla_region_overlay_covered(const bContext *C, ARegion *region)
{
  if (!frame_active()) {
    return false;
  }
  if (const Scene *scene = CTX_data_scene(C)) {
    if (region->winy > UI_ANIM_MINY) {
      anim_playhead_draw(region, scene);
    }
  }
  return true;
}

/** The current frame's line down the region, as the iPad's canvas draws it (Blender's own is part
 * of the scrub, which is native here). */
void anim_playhead_draw(const ARegion *region, const Scene *scene)
{
  wmOrtho2_region_pixelspace(region);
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

/** \} */

namespace android {

namespace {

std::string clean(std::string s)
{
  for (char &c : s) {
    if (c == '\t' || c == '\n' || c == '\x1e' || c == ',') {
      c = ' ';
    }
  }
  return s;
}

/** A strip's place: the main editor ("m") or the drawer's ("d"). */
struct Slot {
  wmWindow *win = nullptr;
  ScrArea *area = nullptr;
  ARegion *region = nullptr;
};

Slot slot_of(bContext *C, const char slot)
{
  Slot s;
  wmWindowManager *wm = CTX_wm_manager(C);
  s.win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
  bScreen *screen = s.win ? WM_window_get_active_screen(s.win) : nullptr;
  if (screen == nullptr || !frame_active()) {
    return s;
  }
  if (slot == 'm') {
    s.area = frame_main_area(screen);
  }
  else {
    rcti rect;
    ScrArea *drawer = frame_drawer_area(screen, nullptr);
    if (drawer && frame_drawer_rect(&rect) && !frame_shelf_shown()) {
      s.area = drawer;
    }
  }
  s.region = s.area ? BKE_area_find_region_type(s.area, RGN_TYPE_WINDOW) : nullptr;
  if (s.area && s.area->spacetype == SPACE_CLIP &&
      reinterpret_cast<const SpaceClip *>(s.area->spacedata.first())->view != SC_VIEW_CLIP)
  {
    /* (The Graph and Dopesheet views are the preview region's.) */
    s.region = BKE_area_find_region_type(s.area, RGN_TYPE_PREVIEW);
  }
  if (s.region && BLI_rcti_size_x(&s.region->winrct) < 2) {
    s.region = nullptr;
  }
  return s;
}

void anim_strip_markers(bContext &C, FrameStrip &strip, const char *menu)
{
  const ScrArea *area = CTX_wm_area(&C);
  const ARegion *region = CTX_wm_region(&C);
  const Scene *scene = CTX_wm_space_seq(&C) ? CTX_data_sequencer_scene(&C) : CTX_data_scene(&C);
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

/** The time ruler of an animation editor (its view's frames across the region). */
void anim_ruler(bContext &C, const ARegion *region, FrameStrip &strip, const bool seconds,
                const char *menu)
{
  /* (The Video Sequencer's time is its own scene's.) */
  const Scene *scene = CTX_wm_space_seq(&C) ? CTX_data_sequencer_scene(&C) : CTX_data_scene(&C);
  if (scene == nullptr) {
    return;
  }
  const bool preview_range = (scene->r.flag & SCER_PRV_RANGE) != 0;
  strip.sfra = preview_range ? scene->r.psfra : scene->r.sfra;
  strip.efra = preview_range ? scene->r.pefra : scene->r.efra;
  strip.cfra = scene->r.cfra;
  strip.change_frame_operator = "ANIM_OT_change_frame";
  float y_unused;
  ui::view2d_region_to_view(&region->v2d, 0.0f, 0.0f, &strip.view_from, &y_unused);
  ui::view2d_region_to_view(
      &region->v2d, float(region->winx), 0.0f, &strip.view_to, &y_unused);
  strip.seconds = seconds;
  strip.fps = float(scene->frames_per_second());
  anim_strip_markers(C, strip, menu);
}

/** The Image Editor's strip (`draw_image_cache`'s): none for a still image outside Mask mode. */
bool image_strip(bContext &C, SpaceImage *sima, FrameStrip &strip)
{
  const Scene *scene = CTX_data_scene(&C);
  if (scene == nullptr || !ED_space_image_show_cache(sima)) {
    return false;
  }
  strip.sfra = scene->r.sfra;
  strip.efra = scene->r.efra;
  strip.cfra = scene->r.cfra;
  strip.change_frame_operator = "IMAGE_OT_change_frame";
  Image *image = ED_space_image(sima);
  if (image != nullptr && image->runtime->cache != nullptr &&
      ELEM(image->source, IMA_SRC_SEQUENCE, IMA_SRC_MOVIE))
  {
    int num_segments = 0;
    int *points = nullptr;
    std::scoped_lock lock(image->runtime->cache_mutex);
    IMB_cache_get_cache_segments(image->runtime->cache, IMB_PROXY_NONE, 0, &num_segments, &points);
    const int offset = sima->iuser.offset;
    for (int a = 0; a < num_segments; a++) {
      const int from = math::max(points[a * 2] - offset, strip.sfra);
      const int to = math::min(points[a * 2 + 1] - offset, strip.efra);
      if (from <= to) {
        strip.ranges.push_back({from, to, FrameStripKind::Cached});
      }
    }
  }
  if (sima->mode == SI_MODE_MASK) {
    if (Mask *mask = ED_space_image_get_mask(sima)) {
      if (const MaskLayer *layer = BKE_mask_layer_active(mask)) {
        for (const MaskLayerShape &shape : layer->splines_shapes) {
          if (shape.frame >= strip.sfra && shape.frame <= strip.efra) {
            canvas::frame_strip_add(strip.ranges, shape.frame, FrameStripKind::MaskKey);
          }
        }
      }
    }
  }
  return true;
}

/** The time ruler of the Movie Clip editor's Graph and Dopesheet views (in place of
 * `ED_time_scrub_draw` along the region's top; no markers there in Blender either). */
bool clip_time_ruler(bContext &C, SpaceClip *sc, FrameStrip &strip)
{
  const Scene *scene = CTX_data_scene(&C);
  const ARegion *region = CTX_wm_region(&C);
  if (region == nullptr || region->regiontype != RGN_TYPE_PREVIEW ||
      region->winy <= HEADERY * UI_SCALE_FAC * 1.1f)
  {
    return false;
  }
  strip.sfra = scene->r.sfra;
  strip.efra = scene->r.efra;
  strip.cfra = scene->r.cfra;
  strip.change_frame_operator = "CLIP_OT_change_frame";
  float y_unused;
  ui::view2d_region_to_view(&region->v2d, 0.0f, 0.0f, &strip.view_from, &y_unused);
  ui::view2d_region_to_view(
      &region->v2d, float(region->winx), 0.0f, &strip.view_to, &y_unused);
  strip.seconds = (sc->flag & SC_SHOW_SECONDS) != 0;
  strip.fps = float(scene->frames_per_second());
  return strip.is_ruler();
}

/** The Movie Clip editor's strip (`draw_movieclip_cache`'s). */
bool clip_strip(bContext &C, SpaceClip *sc, FrameStrip &strip)
{
  if (ELEM(sc->view, SC_VIEW_GRAPH, SC_VIEW_DOPESHEET)) {
    return clip_time_ruler(C, sc, strip);
  }
  MovieClip *clip = ED_space_clip_get_clip(sc);
  const Scene *scene = CTX_data_scene(&C);
  if (clip == nullptr || scene == nullptr || sc->view != SC_VIEW_CLIP) {
    return false;
  }
  const MovieTracking *tracking = &clip->tracking;
  strip.sfra = scene->r.sfra;
  strip.efra = scene->r.efra;
  strip.cfra = sc->user.framenr;
  strip.change_frame_operator = "CLIP_OT_change_frame";
  const int sfra = strip.sfra, efra = strip.efra;
  auto add = [&](const int frame, const FrameStripKind kind) {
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
      strip.ranges.push_back({from, to, FrameStripKind::Cached});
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
          marker_frame(a) != i ? FrameStripKind::TrackedHeld :
          keyframed            ? FrameStripKind::Keyframe :
                                 FrameStripKind::Tracked);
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
        add(i + clip->start_frame - 1, FrameStripKind::Failed);
      }
    }
  }
  if (object) {
    add(object->keyframe1 + clip->start_frame - 1, FrameStripKind::SolveKey);
    add(object->keyframe2 + clip->start_frame - 1, FrameStripKind::SolveKey);
  }
  if (sc->mode == SC_MODE_MASKEDIT && sc->mask_info.mask) {
    if (const MaskLayer *layer = BKE_mask_layer_active(sc->mask_info.mask)) {
      for (const MaskLayerShape &shape : layer->splines_shapes) {
        add(shape.frame, FrameStripKind::MaskKey);
      }
    }
  }
  return true;
}

/** The strip of the editor in context (its main region), false for none. */
bool strip_of(bContext &C, FrameStrip &strip)
{
  ScrArea *area = CTX_wm_area(&C);
  ARegion *region = CTX_wm_region(&C);
  if (area == nullptr || region == nullptr || CTX_data_scene(&C) == nullptr) {
    return false;
  }
  switch (area->spacetype) {
    case SPACE_ACTION: {
      const SpaceAction *saction = reinterpret_cast<const SpaceAction *>(area->spacedata.first());
      anim_ruler(C, region, strip, (saction->flag & SACTION_DRAWTIME) != 0, "DOPESHEET_MT_marker");
      return strip.is_ruler();
    }
    case SPACE_GRAPH: {
      const SpaceGraph *sipo = reinterpret_cast<const SpaceGraph *>(area->spacedata.first());
      if (sipo->mode == SIPO_MODE_DRIVERS) {
        return false; /* (Its X axis is not time.) */
      }
      anim_ruler(C, region, strip, (sipo->flag & SIPO_DRAWTIME) != 0, "GRAPH_MT_marker");
      return strip.is_ruler();
    }
    case SPACE_NLA: {
      const SpaceNla *snla = reinterpret_cast<const SpaceNla *>(area->spacedata.first());
      anim_ruler(C, region, strip, (snla->flag & SNLA_DRAWTIME) != 0, "NLA_MT_marker");
      return strip.is_ruler();
    }
    case SPACE_IMAGE:
      return image_strip(C, reinterpret_cast<SpaceImage *>(area->spacedata.first()), strip);
    case SPACE_CLIP:
      return clip_strip(C, reinterpret_cast<SpaceClip *>(area->spacedata.first()), strip);
    default:
      return false;
  }
}

std::string message_of(const char slot, const Slot &s, const FrameStrip &strip)
{
  const int win_h = WM_window_native_pixel_y(s.win);
  const rcti &r = s.region->winrct;
  char view[96];
  snprintf(view, sizeof(view), "%.4f\t%.4f", strip.view_from, strip.view_to);
  std::ostringstream o;
  o << "strip\t" << slot << "\t1\t" << r.xmin << '\t' << (win_h - r.ymax - 1) << '\t'
    << (BLI_rcti_size_x(&r) + 1) << '\t' << (BLI_rcti_size_y(&r) + 1) << '\t' << strip.sfra
    << '\t' << strip.efra << '\t' << strip.cfra << '\t' << view << '\t'
    << (strip.seconds ? 1 : 0) << '\t' << strip.fps << '\t' << (strip.markers_locked ? 1 : 0)
    << '\t' << (strip.marker_menu.empty() ? 0 : 1) << '\t';
  for (size_t i = 0; i < strip.ranges.size(); i++) {
    o << (i ? ";" : "") << strip.ranges[i].from << ',' << strip.ranges[i].to << ','
      << int(strip.ranges[i].kind);
  }
  o << '\t';
  for (size_t i = 0; i < strip.markers.size(); i++) {
    o << (i ? "\x1e" : "") << strip.markers[i].frame << ',' << (strip.markers[i].selected ? 1 : 0)
      << ',' << clean(strip.markers[i].name);
  }
  return o.str();
}

/** What a touch on one of the ruler's marks does, Blender's operators of its "Markers" keymap
 * (the iPad's `frame_strip_marker_action`): the marker by its place in Blender's list, still on
 * that frame. */
void marker_action(bContext &C, const std::string &verb, const int index, const int frame,
                   const int frames, const std::string &menu)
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
  auto cursor_at_marker = [&]() {
    if (win != nullptr && win->runtime->eventstate != nullptr) {
      win->runtime->eventstate->xy[0] = region->winrct.xmin + x;
      win->runtime->eventstate->xy[1] = region->winrct.ymin + y;
    }
  };
  if (verb == "msel") {
    select();
  }
  else if (verb == "mmove") {
    if (!selected) {
      select();
    }
    call("MARKER_OT_move", false, {{"frames", std::to_string(frames)}});
  }
  else if (verb == "mname") {
    cursor_at_marker();
    call("WM_OT_call_panel", true, {{"name", "'TOPBAR_PT_name_marker'"}, {"keep_open", "False"}});
  }
  else if (verb == "mmenu") {
    if (!selected) {
      select();
    }
    cursor_at_marker();
    if (!menu.empty()) {
      WM_menu_name_call(&C, menu.c_str(), wm::OpCallContext::InvokeRegionWin);
    }
  }
}

std::string g_sent[2];
int g_scrub_key = 0;

}  // namespace

void strip_tick(bContext *C)
{
  static std::string stat_sent[2];
  for (int i = 0; i < 2; i++) {
    const char slot = i == 0 ? 'm' : 'd';
    const Slot s = slot_of(C, slot);
    std::string msg = std::string("strip\t") + slot + "\t0";
    std::string stat = std::string("cstat\t") + slot + "\t0";
    if (s.region != nullptr) {
      door::read(door::Where::region_of(s.win, s.area, s.region), [&](bContext *C2) {
        FrameStrip strip;
        if (strip_of(*C2, strip)) {
          msg = message_of(slot, s, strip);
        }
        /* The Clip view's status line (`draw_movieclip_notes`'s): the tracking job's message,
         * or "Locked" while the view follows the selection. */
        SpaceClip *sc = CTX_wm_space_clip(C2);
        MovieClip *clip = sc ? ED_space_clip_get_clip(sc) : nullptr;
        if (clip && sc->view == SC_VIEW_CLIP) {
          const char *text = clip->tracking.stats ? clip->tracking.stats->message :
                             (sc->flag & SC_LOCK_SELECTION) ? "Locked" :
                                                               nullptr;
          if (text && text[0]) {
            const int win_h = WM_window_native_pixel_y(s.win);
            const rcti &r = s.region->winrct;
            stat = std::string("cstat\t") + slot + "\t1\t" + std::to_string(r.xmin) + '\t' +
                   std::to_string(win_h - r.ymax - 1) + '\t' +
                   std::to_string(BLI_rcti_size_x(&r) + 1) + '\t' + clean(text);
          }
        }
      });
    }
    if (msg != g_sent[i]) {
      g_sent[i] = msg;
      GHOST_android_sharit_ui(msg.c_str());
    }
    if (stat != stat_sent[i]) {
      stat_sent[i] = stat;
      GHOST_android_sharit_ui(stat.c_str());
    }
  }
}

bool strip_command(bContext *C, const std::string &command)
{
  /* `strip\t<m|d>\t<verb>\t<frame>[\t<index>\t<frames>]` */
  if (command.compare(0, 6, "strip\t") != 0) {
    return false;
  }
  std::vector<std::string> f;
  size_t start = 0;
  while (start <= command.size()) {
    const size_t tab = std::min(command.find('\t', start), command.size());
    f.push_back(command.substr(start, tab - start));
    start = tab + 1;
  }
  if (f.size() < 4 || f[1].empty()) {
    return true;
  }
  const Slot s = slot_of(C, f[1][0]);
  if (s.region == nullptr) {
    return true;
  }
  const std::string verb = f[2];
  const int frame = std::atoi(f[3].c_str());
  const int index = f.size() > 4 ? std::atoi(f[4].c_str()) : -1;
  const int frames = f.size() > 5 ? std::atoi(f[5].c_str()) : 0;
  const door::Where where = door::Where::region_of(s.win, s.area, s.region);
  if (verb == "frame") {
    /* Blender's own change-frame operator of the editor, in the region's context; a scrub's
     * frames coalesce (the last one waiting is replaced). */
    door::run(
        where,
        [frame](bContext *C2) {
          FrameStrip strip;
          if (!strip_of(*C2, strip)) {
            return;
          }
          if (wmOperatorType *ot = WM_operatortype_find(strip.change_frame_operator.c_str(), true))
          {
            door::operator_call(C2, ot, false, {{"frame", std::to_string(frame)}});
          }
        },
        &g_scrub_key);
    return true;
  }
  door::run(where, [verb, index, frame, frames](bContext *C2) {
    FrameStrip strip;
    strip_of(*C2, strip);
    marker_action(*C2, verb, index, frame, frames, strip.marker_menu);
  });
  return true;
}

}  // namespace android

}  // namespace blender::ed::sharit
