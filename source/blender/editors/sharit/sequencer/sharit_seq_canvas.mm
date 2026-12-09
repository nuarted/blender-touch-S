/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Video Sequencer timeline, The timeline region is drawn by the
 * shared canvas host: Blender's own timeline drawing (channels' grounds, the grid,
 * the frame range, the strips with Blender's strip shader, thumbnails, waveforms, curves, retiming,
 * the preview range) into the host's viewport targets, merged as Blender merges the region; what a
 * person reads is native: the strips' names, sources and durations, which Blender caches as 2D view
 * text (`view2d_text_cache_draw`), are taken by a text sink and drawn from system text textures.
 * Selecting, moving and trimming strips are Blender's own tools, a touch handed to them (S2, see
 * TimelineGestures). Pan and pinch are the host's; the 2D views of the channels
 * and the ruler follow the timeline's as Blender's own pan keeps them.
 * Touch only. On for everyone since 12-05 (the user: "Keep it on"; it was the development
 * switch `sharit_seq_`).
 */

#import <UIKit/UIKit.h>

#include <memory>
#include <string>

#include "BLI_fileops.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_math_matrix_types.hh"
#include "BLI_rect.hh"
#include "BLI_set.hh"
#include "BLI_string.hh"
#include "BLI_vector.hh"

#include "BKE_context.hh"

#include "DNA_scene_types.h"
#include "DNA_sequence_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_view2d_types.h"

#include "ED_screen.hh"
#include "ED_time_scrub_ui.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_sequencer.hh"

#include "GPU_framebuffer.hh"
#include "GPU_immediate.hh"
#include "GPU_matrix.hh"
#include "GPU_state.hh"

#include "UI_interface.hh"
#include "UI_interface_layout.hh"
#include "UI_resources.hh"
#include "UI_view2d.hh"

#include "RNA_access.hh"

#include "SEQ_sequencer.hh"

#include "WM_api.hh"
#include "WM_toolsystem.hh"

#include "BLI_sharit_dev_switch.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh" /* documents_dir. */
#include "../node/sharit_node_intern.hh" /* text_texture, text_frame_end. */
#include "sequencer_intern.hh"
#include "sharit_seq_intern.hh"


namespace blender::ed::sharit {

namespace {

/** The timeline's View2D (frames by channels): pan and pinch write `v2d.cur`, Blender validates
 * it, and the channels' and the ruler's regions follow it as Blender's own view operators keep
 * them (`view2d_sync`). */
class TimelineAdapter : public canvas::SpaceAdapter {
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
    this->changed(C, region);
  }

  void zoom(bContext &C, ARegion &region, const float factor, const float2 about_px) override
  {
    if (!(factor > 0.0f)) {
      return;
    }
    View2D &v2d = region.v2d;
    const float3x3 r2v = this->region_to_view(region);
    const float ax = about_px.x * r2v[0][0] + r2v[2][0];
    const float ay = about_px.y * r2v[1][1] + r2v[2][1];
    /* (S1: frames and channels alike; the direction of the pinch decides in S2.) */
    if ((v2d.keepzoom & V2D_LOCKZOOM_X) == 0) {
      v2d.cur.xmin = ax + (v2d.cur.xmin - ax) / factor;
      v2d.cur.xmax = ax + (v2d.cur.xmax - ax) / factor;
    }
    if ((v2d.keepzoom & V2D_LOCKZOOM_Y) == 0) {
      v2d.cur.ymin = ay + (v2d.cur.ymin - ay) / factor;
      v2d.cur.ymax = ay + (v2d.cur.ymax - ay) / factor;
    }
    this->changed(C, region);
  }

 private:
  void changed(bContext &C, ARegion &region)
  {
    ui::view2d_curRect_validate(&region.v2d);
    if (bScreen *screen = CTX_wm_screen(&C)) {
      if (ScrArea *area = CTX_wm_area(&C)) {
        ui::view2d_sync(screen, area, &region.v2d, V2D_LOCK_COPY);
      }
    }
    ED_region_tag_redraw_no_rebuild(&region);
  }
};

/** Pixels per point at the last draw (for touch-sized zones). */
static float g_point_px = 2.0f;

/** The ruler's band at the region's top (Blender's scrub area), in region pixels. */
static float ruler_height_px()
{
  return UI_TIME_SCRUB_MARGIN_Y;
}

/** Sets the scene's frame by Blender's own operator (sound scrubbing, the depsgraph, the
 * notifiers are its), the frame under `region_x`. */
static void change_frame(bContext &C, ARegion &region, const float region_x)
{
  const float frame = ui::view2d_region_to_view_x(&region.v2d, region_x);
  wmOperatorType *ot = WM_operatortype_find("ANIM_OT_change_frame", false);
  if (ot == nullptr) {
    return;
  }
  PointerRNA ptr = WM_operator_properties_create_ptr(ot);
  RNA_float_set(&ptr, "frame", frame);
  WM_operator_name_call_ptr(&C, ot, wm::OpCallContext::ExecDefault, &ptr, nullptr);
  WM_operator_properties_free(&ptr);
}

/** The timeline the gestures last saw (the host asks `forward_to_blender` without a context):
 * set on every draw, tap and claim, read only there. */
static const Scene *g_scene = nullptr;
static const ARegion *g_region = nullptr;

static void remember(const bContext &C)
{
  g_scene = CTX_data_sequencer_scene(&C);
  g_region = CTX_wm_region(&C);
  if (g_region != nullptr) {
    seq_tool_note(C, *g_region);
  }
}

/** A tap or a drag in the ruler sets the frame (as Blender's scrub area). A tap elsewhere is
 * Blender's click there (select a strip or a handle; on empty space deselect all; Shift toggles,
 * Ctrl the strips at the same time). A drag that starts on a strip or a handle goes to Blender's
 * own tools: its tweak moves the strips, or trims them from a handle (`transform.seq_slide`, with
 * its snapping and overlap rules); a finger beside a strip's end reaches for its handle. A drag on
 * empty space pans; two fingers double-tapped frame everything, as Home; a long press opens the
 * timeline's context menu. */
class TimelineGestures : public canvas::GestureHandler {
 public:
  const char *view_all_operator() const override
  {
    return "SEQUENCER_OT_view_all";
  }

  const char *menu_name(const canvas::Touch & /*t*/) const override
  {
    return "SEQUENCER_MT_context_menu";
  }

  bool tap(bContext &C, const canvas::Touch &t) override
  {
    remember(C);
    ARegion *region = CTX_wm_region(&C);
    if (region == nullptr) {
      return false;
    }
    if (in_ruler(*region, t)) {
      change_frame(C, *region, t.region_px.x);
      return true;
    }
    if (seq_blender_operator_running() || seq_tool() != SeqTool::Select) {
      /* A click confirms Blender's running operator; with Blade or Slip it is the tool's. */
      return false;
    }
    const Scene *scene = CTX_data_sequencer_scene(&C);
    if (scene != nullptr && seq_strip_at(*scene, region->v2d, t.view)) {
      /* On a strip: Blender's own click there (`sequencer.select`, with the tap's keys), so a
       * second tap is its double click. F1 step 2's first part. */
      return false;
    }
    seq_select_at(C, t.region_px, t.modifiers);
    return true;
  }

  /**
   * What is under a touch, for the input table (F4 step 3, piece f), from Blender's timeline tools
   * (`space_toolsystem_toolbar.py`, 'SEQUENCER') and their keymaps (`blender_default.py`):
   * - Select Box (`km_sequencer_tool_generic_select_box`, 8861): its tweak takes a strip or a
   *   handle under the press and moves or trims it (`transform.seq_slide`); elsewhere the drag
   *   draws a box. So a strip is an item (a handle: what a finger's reach finds), else empty.
   * - Select Circle and Lasso: the shape starts wherever the drag starts: empty.
   * - Blade (8987) and Slip (9029): a click cuts, a press slips, anywhere in the strips: paint
   *   (the master, 12-03, decision 32: a finger moves the view and its tap does nothing; the
   *   Pencil's drag and tap are the tool's).
   * The ruler keeps the canvas' own scrub, and a running operator of Blender's the older rule.
   */
  canvas::Under under(bContext &C, const canvas::Touch &t) override
  {
    remember(C);
    const Scene *scene = CTX_data_sequencer_scene(&C);
    const ARegion *region = CTX_wm_region(&C);
    if (scene == nullptr || region == nullptr || in_ruler(*region, t) ||
        seq_blender_operator_running())
    {
      return canvas::Under::Unconverted;
    }
    if (seq_tool() != SeqTool::Select) {
      return canvas::Under::Paint;
    }
    const bToolRef *tref = WM_toolsystem_ref_from_context(&C);
    const char *tool = tref ? tref->idname : "";
    if (STREQ(tool, "sequencer.select_lasso") || STREQ(tool, "sequencer.select_circle")) {
      return canvas::Under::Empty;
    }
    return seq_strip_at(*scene, region->v2d, t.view) ? canvas::Under::Item :
                                                       canvas::Under::Empty;
  }

  bool forward_to_blender(const canvas::Touch &start) const override
  {
    if (seq_blender_operator_running()) {
      return true;
    }
    if (g_scene == nullptr || g_region == nullptr || in_ruler(*g_region, start)) {
      return false;
    }
    if (seq_tool() != SeqTool::Select) {
      /* Blade and Slip: every touch is the tool's (its keymap: a cut, a slip, its box select). */
      return true;
    }
    if (seq_strip_at(*g_scene, g_region->v2d, start.view)) {
      return true;
    }
    float2 at;
    return seq_handle_reach(
        *g_scene, *g_region, start.region_px, 22.0f * g_point_px, at);
  }

  bool finger_reach(bContext &C,
                    const canvas::Touch &t,
                    const float reach_px,
                    float2 &r_region_px) override
  {
    remember(C);
    const Scene *scene = CTX_data_sequencer_scene(&C);
    const ARegion *region = CTX_wm_region(&C);
    if (scene == nullptr || region == nullptr || in_ruler(*region, t)) {
      return false;
    }
    return seq_handle_reach(*scene, *region, t.region_px, reach_px, r_region_px);
  }

  bool drag_claim(bContext &C, const canvas::Touch &start) override
  {
    remember(C);
    ARegion *region = CTX_wm_region(&C);
    scrubbing_ = region != nullptr && in_ruler(*region, start);
    if (scrubbing_) {
      change_frame(C, *region, start.region_px.x);
    }
    return scrubbing_;
  }

  void drag(bContext &C, const canvas::DragPhase phase, const canvas::Touch &t) override
  {
    ARegion *region = CTX_wm_region(&C);
    if (!scrubbing_ || region == nullptr) {
      return;
    }
    if (phase == canvas::DragPhase::Moved || phase == canvas::DragPhase::Ended) {
      change_frame(C, *region, t.region_px.x);
    }
    if (ELEM(phase, canvas::DragPhase::Ended, canvas::DragPhase::Cancelled)) {
      scrubbing_ = false;
    }
  }

 private:
  bool scrubbing_ = false;

  /* The ruler's band, made 44 pt high at least for a finger (downward into the strips: a
   * touch there scrubs rather than pans). */
  static bool in_ruler(const ARegion &region, const canvas::Touch &t)
  {
    const float touch_px = 44.0f * g_point_px;
    const float band = std::max(ruler_height_px(), touch_px);
    return t.region_px.y >= float(region.winy) - band;
  }
};

/** One string Blender cached for the timeline, in region pixels. */
struct TimelineText {
  rcti rect;
  int2 at;
  uchar4 color;
  std::string text;
};

class TimelineDrawer final : public canvas::ContentDrawer {
 public:
  bool wants_viewport(const bContext & /*C*/) override
  {
    return true;
  }

  bool draw_viewport(const bContext &C,
                     const ARegion &region,
                     const canvas::DrawInfo &info,
                     canvas::ColorSource &r_color) override
  {
    if (info.overlay_fb == nullptr) {
      return false;
    }
    g_point_px = info.point_px;
    g_scene = CTX_data_sequencer_scene(&C);
    g_region = &region;
    seq_tool_note(C, region);
    seq_tools_ensure(const_cast<ARegion &>(region));
    /* Blender merges the timeline region without color management (only its preview has it). */
    r_color.managed = false;
    texts_.clear();
    const ui::View2DTextSink sink =
        [&](const rcti &rect, const int mval[2], const unsigned char color[4], const char *text) {
          texts_.append(
              {rect, int2(mval[0], mval[1]), uchar4(color[0], color[1], color[2], color[3]), text});
        };
    {
      /* The sink only around this draw, cleared whatever happens in it. */
      struct SinkGuard {
        explicit SinkGuard(const ui::View2DTextSink *s)
        {
          ui::view2d_text_cache_sink_set(s);
        }
        ~SinkGuard()
        {
          ui::view2d_text_cache_sink_set(nullptr);
        }
      } guard(&sink);
      vse::draw_timeline_seq_sharit(&C, &region, info.overlay_fb);
    }
    /* The texts, native, in region pixels over everything (Blender draws them last too), in the
     * Sequencer's theme. */
    ui::theme::theme_set(SPACE_SEQ, RGN_TYPE_WINDOW);
    GPU_framebuffer_bind_no_srgb(info.overlay_fb);
    /* In region pixels: Blender's timeline drawing ends in the timeline's own view space (its
     * scrub area, which would set pixels again, is not drawn here). (S1's second picture: the
     * playhead three frames wide, the texts and the ruler off the region.) */
    GPU_matrix_push_projection();
    GPU_matrix_push();
    wmOrtho2_region_pixelspace(&region);
    GPU_matrix_identity_set();
    GPU_blend(GPU_BLEND_ALPHA);
    this->draw_texts();
    this->draw_markers(C, region);
    this->draw_ruler(C, region);
    GPU_blend(GPU_BLEND_NONE);
    GPU_matrix_pop();
    GPU_matrix_pop_projection();
    node::text_frame_end();
    if (SHARIT_DEV_SWITCH("sharit_seq_log_")) {
      /* Development: the texts drawn natively, when they change (Documents/run/sharit_seq.txt). */
      std::string line = "texts " + std::to_string(texts_.size()) + ":";
      for (const TimelineText &t : texts_) {
        line += " " + t.text + ";";
      }
      line += "\nruler:";
      for (const std::string &l : ruler_labels_) {
        line += " " + l + ";";
      }
      static std::string last;
      if (line != last) {
        last = line;
        const std::string path = documents_dir() + "/run/sharit_seq.txt";
        if (FILE *f = BLI_fopen(path.c_str(), "w")) {
          fprintf(f, "%s\n", line.c_str());
          fclose(f);
        }
      }
    }
    return true;
  }

  void draw(const bContext & /*C*/, const ARegion & /*region*/, const canvas::DrawInfo &info) override
  {
    /* Everything is in the viewport's targets. */
    UNUSED_VARS(info);
  }

 private:
  /** The ruler's labels at the last draw (development log). */
  Vector<std::string> ruler_labels_;

  Vector<TimelineText> texts_;

  void rect(const float x0, const float y0, const float x1, const float y1, const float4 &color)
  {
    const uint pos = GPU_vertformat_attr_add(
        immVertexFormat(), "pos", gpu::VertAttrType::SFLOAT_32_32);
    immBindBuiltinProgram(GPU_SHADER_3D_UNIFORM_COLOR);
    immUniformColor4fv(color);
    immRectf(pos, x0, y0, x1, y1);
    immUnbindProgram();
  }

  /** A label in region pixels: left edge `x` (or centered on it), vertically centered on `y`. */
  void label(const std::string &text, const float x, const float y, const float4 &color, const bool centered)
  {
    const uiStyle *style = ui::style_get();
    const int px = std::max(8, int(std::round(float(style->widget.points) * UI_SCALE_FAC)));
    int2 size;
    gpu::Texture *texture = node::text_texture(text, px, false, size);
    if (texture == nullptr) {
      return;
    }
    const float w = float(size.x), h = float(size.y);
    const float x0 = centered ? x - w / 2.0f : x, y0 = y - h / 2.0f;
    GPUVertFormat *format = immVertexFormat();
    const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
    const uint uv = GPU_vertformat_attr_add(format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
    immBindBuiltinProgram(GPU_SHADER_3D_IMAGE_COLOR);
    immUniformColor4fv(color);
    immBindTexture("image", texture);
    immBegin(GPU_PRIM_TRI_STRIP, 4);
    immAttr2f(uv, 0.0f, 1.0f);
    immVertex3f(pos, x0, y0, 0.0f);
    immAttr2f(uv, 1.0f, 1.0f);
    immVertex3f(pos, x0 + w, y0, 0.0f);
    immAttr2f(uv, 0.0f, 0.0f);
    immVertex3f(pos, x0, y0 + h, 0.0f);
    immAttr2f(uv, 1.0f, 0.0f);
    immVertex3f(pos, x0 + w, y0 + h, 0.0f);
    immEnd();
    immUnbindProgram();
  }

  static float4 theme(const int id)
  {
    float4 c;
    ui::theme::get_color_4fv(id, c);
    return c;
  }

  /**
   * The ruler and the playhead (Blender's `ED_time_scrub_draw` and its current frame): a band at
   * the region's top with the frame numbers at a step that keeps them apart, the playhead as a
   * line down the timeline and a box with the frame's number in the band. Native, so the numbers
   * are read at the system's sizes.
   */
  void draw_ruler(const bContext &C, const ARegion &region)
  {
    const Scene *scene = CTX_data_sequencer_scene(&C);
    const View2D &v2d = region.v2d;
    const float top = float(region.winy), band = ruler_height_px();
    this->rect(0.0f, top - band, float(region.winx), top, theme(TH_TIME_SCRUB_BACKGROUND));
    const float frames_per_px = BLI_rctf_size_x(&v2d.cur) / std::max(1.0f, float(BLI_rcti_size_x(&v2d.mask)));
    /* Seconds (timecodes) unless the editor shows frames, as Blender's ruler (`SEQ_DRAWFRAMES`). */
    const SpaceSeq *sseq = CTX_wm_space_seq(&C);
    const bool seconds = scene != nullptr && sseq != nullptr && (sseq->flag & SEQ_DRAWFRAMES) == 0;
    const auto label_of = [&](const float frame) {
      char str[64];
      if (scene != nullptr) {
        ED_time_scrub_frame_str_get(scene, seconds, frame, str, sizeof(str));
      }
      else {
        SNPRINTF(str, "%d", int(std::lround(frame)));
      }
      return std::string(str);
    };
    /* A step of 1, 2 or 5 times a power of ten frames, at least 70 px apart; for seconds, whole
     * seconds and their usual multiples (a timecode is wider: 110 px), frames below a second. */
    float step = 1.0f;
    const float gap_px = seconds ? 110.0f : 70.0f;
    bool stepped = false;
    if (seconds) {
      const float fps = float(scene->frames_per_second());
      const float choices[] = {1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 18000, 36000};
      if (fps / frames_per_px >= gap_px) {
        /* Under a second: frames, as Blender's timecodes' frame part. */
        for (const float c : {1.0f, 2.0f, 5.0f, 10.0f}) {
          if (c < fps && c / frames_per_px >= gap_px) {
            step = c;
            stepped = true;
            break;
          }
        }
      }
      for (int i = 0; !stepped && i < int(std::size(choices)); i++) {
        if (choices[i] * fps / frames_per_px >= gap_px) {
          step = choices[i] * fps;
          stepped = true;
        }
      }
    }
    for (float base = 1.0f; !stepped && base < 1.0e7f; base *= 10.0f) {
      const float choices[3] = {base, base * 2.0f, base * 5.0f};
      bool found = false;
      for (const float c : choices) {
        if (c / frames_per_px >= 70.0f) {
          step = c;
          found = true;
          break;
        }
      }
      if (found) {
        break;
      }
    }
    const float4 text = theme(TH_TIME_SCRUB_TEXT);
    const float first = std::ceil(v2d.cur.xmin / step) * step;
    ruler_labels_.clear();
    for (float f = first; f <= v2d.cur.xmax; f += step) {
      const float x = ui::view2d_view_to_region_x(&v2d, f);
      ruler_labels_.append(label_of(f));
      this->label(ruler_labels_.last(), x, top - band * 0.5f, text, true);
    }
    if (scene == nullptr) {
      return;
    }
    const float frame = float(scene->r.cfra) + scene->r.subframe;
    const float x = ui::view2d_view_to_region_x(&v2d, frame);
    float4 cframe = theme(TH_CFRAME);
    this->rect(x - UI_SCALE_FAC, 0.0f, x + UI_SCALE_FAC, top - band, cframe);
    const std::string number = label_of(float(scene->r.cfra));
    const float box_w = std::max(band * 1.2f, 0.62f * band * float(number.size()) + band * 0.5f);
    cframe.w = 1.0f;
    this->rect(x - box_w / 2.0f, top - band + 2.0f * UI_SCALE_FAC, x + box_w / 2.0f, top - 2.0f * UI_SCALE_FAC, cframe);
    this->label(number, x, top - band * 0.5f, float4(1.0f, 1.0f, 1.0f, 1.0f), true);
  }

  /** The scene's markers (Blender's `ED_markers_draw` in the timeline): a line up from the
   * bottom edge and the marker's name beside it, the selected ones in the selection color. */
  void draw_markers(const bContext &C, const ARegion &region)
  {
    const Scene *scene = CTX_data_sequencer_scene(&C);
    if (scene == nullptr) {
      return;
    }
    const View2D &v2d = region.v2d;
    const float h = 1.2f * UI_TIME_SCRUB_MARGIN_Y;
    for (const TimeMarker &marker : scene->markers) {
      if (marker.frame < v2d.cur.xmin - 1 || marker.frame > v2d.cur.xmax + 1) {
        continue;
      }
      const float x = ui::view2d_view_to_region_x(&v2d, float(marker.frame));
      const float4 color = theme((marker.flag & SELECT) ? TH_TIME_MARKER_LINE_SELECTED : TH_TIME_MARKER_LINE);
      this->rect(x - 0.5f * UI_SCALE_FAC, 0.0f, x + 0.5f * UI_SCALE_FAC, h, color);
      if (marker.name[0] != '\0') {
        this->label(marker.name, x + 4.0f * UI_SCALE_FAC, h * 0.5f, theme(TH_TEXT_HI), false);
      }
    }
  }

  void draw_texts()
  {
    const uiStyle *style = ui::style_get();
    const int px = std::max(8, int(std::round(float(style->widget.points) * UI_SCALE_FAC)));
    for (const TimelineText &t : texts_) {
      int2 size;
      gpu::Texture *texture = node::text_texture(t.text, px, false, size);
      if (texture == nullptr) {
        continue;
      }
      const bool clipped = BLI_rcti_size_x(&t.rect) != 0 || BLI_rcti_size_y(&t.rect) != 0;
      float x = float(clipped ? t.rect.xmin : t.at.x);
      /* Vertically centered in the strip's text row, as Blender's offset centers its line. */
      float y_center = clipped ? 0.5f * float(t.rect.ymin + t.rect.ymax) :
                                 float(t.at.y) + 0.5f * float(size.y);
      float w = float(size.x), h = float(size.y);
      float u1 = 1.0f;
      if (clipped) {
        const float room = float(BLI_rcti_size_x(&t.rect));
        if (room <= 4.0f) {
          continue;
        }
        if (w > room) {
          u1 = room / w;
          w = room;
        }
      }
      const float y0 = y_center - h / 2.0f;
      GPUVertFormat *format = immVertexFormat();
      const uint pos = GPU_vertformat_attr_add(format, "pos", gpu::VertAttrType::SFLOAT_32_32_32);
      const uint uv = GPU_vertformat_attr_add(format, "texCoord", gpu::VertAttrType::SFLOAT_32_32);
      immBindBuiltinProgram(GPU_SHADER_3D_IMAGE_COLOR);
      immUniformColor4f(
          t.color.x / 255.0f, t.color.y / 255.0f, t.color.z / 255.0f, t.color.w / 255.0f);
      immBindTexture("image", texture);
      immBegin(GPU_PRIM_TRI_STRIP, 4);
      immAttr2f(uv, 0.0f, 1.0f);
      immVertex3f(pos, x, y0, 0.0f);
      immAttr2f(uv, u1, 1.0f);
      immVertex3f(pos, x + w, y0, 0.0f);
      immAttr2f(uv, 0.0f, 0.0f);
      immVertex3f(pos, x, y0 + h, 0.0f);
      immAttr2f(uv, u1, 0.0f);
      immVertex3f(pos, x + w, y0 + h, 0.0f);
      immEnd();
      immUnbindProgram();
    }
  }
};

/** VoiceOver (the host's v1.5): the strips in sight, each named as the timeline shows it, with
 * its state, channel and frames; VoiceOver's double tap on one is a tap at its middle (Blender's
 * click: it selects the strip). */
class TimelineClient : public canvas::CanvasClient {
 public:
  void accessibility_list(const bContext &C,
                          const ARegion &region,
                          std::vector<canvas::AccessibilityItem> &r_items) override
  {
    const Scene *scene = CTX_data_sequencer_scene(&C);
    Editing *ed = scene ? seq::editing_get(scene) : nullptr;
    if (ed == nullptr || ed->current_strips() == nullptr) {
      return;
    }
    const View2D &v2d = region.v2d;
    for (const Strip &strip : *ed->current_strips()) {
      const float left = float(strip.left_handle());
      const float right = float(strip.right_handle(scene));
      const float bottom = float(strip.channel), top = float(strip.channel + 1);
      if (right < v2d.cur.xmin || left > v2d.cur.xmax || top < v2d.cur.ymin || bottom > v2d.cur.ymax) {
        continue;
      }
      canvas::AccessibilityItem item;
      item.label = std::string("Strip ") + (strip.name + 2);
      std::string value;
      auto add = [&](const std::string &part) {
        value += value.empty() ? part : ", " + part;
      };
      item.selected = (strip.flag & SELECT) != 0;
      if (item.selected) {
        add("selected");
      }
      if (strip.flag & SEQ_MUTE) {
        add("muted");
      }
      if (strip.flag & SEQ_LOCK) {
        add("locked");
      }
      add("channel " + std::to_string(strip.channel));
      add("frames " + std::to_string(int(left)) + " to " + std::to_string(int(right)));
      item.value = value;
      float x0, y0, x1, y1;
      ui::view2d_view_to_region_fl(&v2d, std::max(left, v2d.cur.xmin), bottom, &x0, &y0);
      ui::view2d_view_to_region_fl(&v2d, std::min(right, v2d.cur.xmax), top, &x1, &y1);
      item.region_px = {x0, x1, y0, y1};
      r_items.push_back(std::move(item));
    }
  }
};

std::unique_ptr<canvas::CanvasClient> make_client(ScrArea & /*area*/, ARegion & /*region*/)
{
  auto client = std::make_unique<TimelineClient>();
  client->accessibility_name = "Sequencer Timeline";
  client->adapter = std::make_unique<TimelineAdapter>();
  client->gestures = std::make_unique<TimelineGestures>();
  client->drawer = std::make_unique<TimelineDrawer>();
  return client;
}

}  // namespace

/** Whether the native Sequencer is on for this editor (Touch, with the frame). Its regions, the
 * timeline and the channels column, go native or Blender's together. */
static bool seq_native_on(const bContext *C)
{
  return CTX_wm_space_seq(C) != nullptr &&
         U.interface_style.style == USER_INTERFACE_STYLE_TOUCH && frame_active();
}

/** Off: this region's host goes (through the host's own "not native" path, which also runs its
 * validity pass, so a host on a hidden region goes too), and the hosts on the editor's other
 * regions at once (with only the region Blender redrew losing its canvas, the other's view would
 * stay over Blender's drawing: the Movie Clip editor's land 26950). Only once after a native draw. */
static bool seq_native_or_off(const bContext *C, const ARegion *region, canvas::MakeClientFn make)
{
  static bool hosted = false;
  if (seq_native_on(C)) {
    hosted = true;
    /* A region of the editor that Blender hides (a view type without it: the preview in the
     * Sequencer view, the timeline and channels in the Preview view) isn't drawn, so its own draw
     * never removes its host: a sibling's draw does, at once (the host left over a hidden preview
     * covered the area and drew black once the region showed again: S3's first device checks). */
    if (ScrArea *area = CTX_wm_area(C)) {
      for (ARegion &other : area->regionbase) {
        if (&other != region &&
            ELEM(other.regiontype, RGN_TYPE_WINDOW, RGN_TYPE_CHANNELS, RGN_TYPE_PREVIEW) &&
            ((other.flag & (RGN_FLAG_HIDDEN | RGN_FLAG_TOO_SMALL)) || other.winx <= 1 ||
             other.winy <= 1))
        {
          canvas::canvas_host_remove(other);
        }
      }
    }
    return true;
  }
  if (hosted) {
    hosted = false;
    if (ScrArea *area = CTX_wm_area(C)) {
      for (ARegion &other : area->regionbase) {
        if (&other != region && ELEM(other.regiontype, RGN_TYPE_WINDOW, RGN_TYPE_CHANNELS, RGN_TYPE_PREVIEW)) {
          canvas::canvas_host_remove(other);
        }
      }
    }
    canvas::region_draw(*C, *const_cast<ARegion *>(region), false, make);
  }
  return false;
}

bool seq_region_native(const bContext *C, const ARegion *region)
{
  if (C == nullptr || region == nullptr || region->regiontype != RGN_TYPE_WINDOW) {
    return false;
  }
  return seq_native_or_off(C, region, make_client);
}

bool seq_region_draw(const bContext *C, ARegion *region)
{
  return canvas::region_draw(*C, *region, true, make_client);
}

bool seq_channels_native(const bContext *C, const ARegion *region)
{
  if (C == nullptr || region == nullptr || region->regiontype != RGN_TYPE_CHANNELS) {
    return false;
  }
  return seq_native_or_off(C, region, make_channels_client);
}

bool seq_channels_draw(const bContext *C, ARegion *region)
{
  return canvas::region_draw(*C, *region, true, make_channels_client);
}

bool seq_preview_native(const bContext *C, const ARegion *region)
{
  if (C == nullptr || region == nullptr || region->regiontype != RGN_TYPE_PREVIEW) {
    return false;
  }
  return seq_native_or_off(C, region, make_preview_client);
}

bool seq_preview_draw(const bContext *C, ARegion *region)
{
  return canvas::region_draw(*C, *region, true, make_preview_client);
}

}  // namespace blender::ed::sharit
