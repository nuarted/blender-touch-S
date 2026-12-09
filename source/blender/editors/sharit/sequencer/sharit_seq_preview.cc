/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Video Sequencer: the preview region (S3). The canvas host on Blender's preview
 * region. The picture stays Blender's (the frame, the scopes, the selected strips' outlines, the
 * 2D cursor, text editing and the gizmos: `sequencer_preview_region_draw_sharit` draws them into
 * the host's two targets, merged color managed with the scene's settings, as Blender merges the
 * region). The touches are native: pan and pinch by the host (the view keeps its aspect), a tap is
 * Blender's click in the preview (`SEQUENCER_OT_select`), a drag that starts on a strip's image
 * goes to Blender's own tools (its tweak moves the strip; a gizmo's handle takes it), two fingers
 * double-tapped frame the picture (`SEQUENCER_OT_view_all_preview`), a long press opens the
 * preview's context menu.
 */

#include <memory>

#include "BLI_math_geom_c.hh"
#include "BLI_rect.hh"

#include "BKE_context.hh"

#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_sequence_types.h"
#include "DNA_space_types.h"
#include "DNA_view2d_types.h"

#include "ED_screen.hh"

#include "SEQ_channels.hh"
#include "SEQ_iterator.hh"
#include "SEQ_sequencer.hh"
#include "SEQ_transform.hh"

#include "UI_view2d.hh"

#include "WM_ios_input_table.hh"
#include "WM_toolsystem.hh"

#include "../sharit_editor_canvas.hh"
#include "sequencer_intern.hh"
#include "sharit_seq_intern.hh"

namespace blender::ed::sharit {

namespace {

/** The preview's View2D: pan moves `v2d.cur`; a pinch scales it about the pinch, both axes alike
 * (Blender keeps the preview's aspect, `V2D_KEEPASPECT`). */
class PreviewAdapter : public canvas::SpaceAdapter {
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
    v2d.cur.xmin += dx;
    v2d.cur.xmax += dx;
    v2d.cur.ymin += dy;
    v2d.cur.ymax += dy;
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
    v2d.cur.xmin = ax + (v2d.cur.xmin - ax) / factor;
    v2d.cur.xmax = ax + (v2d.cur.xmax - ax) / factor;
    v2d.cur.ymin = ay + (v2d.cur.ymin - ay) / factor;
    v2d.cur.ymax = ay + (v2d.cur.ymax - ay) / factor;
    this->changed(C, region);
  }

 private:
  /* As Blender's view2d pan and zoom: #view2d_curRect_changed validates and tells the region its
   * view changed, which for the preview turns Zoom to Fit off (sequencer_preview_region_view2d_changed);
   * with validate only, the preview's layout fits the view again on the next redraw (S3's fourth try,
   * found by its diagnosis, 11-26). The host's context has the preview's area and region. */
  void changed(bContext &C, ARegion &region)
  {
    ui::view2d_curRect_changed(&C, &region.v2d);
    ED_region_tag_redraw_no_rebuild(&region);
  }
};

/** The preview the gestures last saw (the host asks `forward_to_blender` without a context). */
const Scene *g_scene = nullptr;
const ARegion *g_region = nullptr;
int g_chanshown = 0;

void remember(const bContext &C)
{
  g_scene = CTX_data_sequencer_scene(&C);
  g_region = CTX_wm_region(&C);
  const SpaceSeq *sseq = CTX_wm_space_seq(&C);
  g_chanshown = sseq ? sseq->chanshown : 0;
}

/** Whether `view` (the preview's 2D space) is on the image of a strip shown at the current frame,
 * as Blender's click in the preview tests it (`strip_point_image_isect`). */
bool strip_image_at(const Scene &scene, const int chanshown, const float2 view)
{
  Editing *ed = seq::editing_get(&scene);
  if (ed == nullptr) {
    return false;
  }
  VectorSet<Strip *> strips = seq::query_rendered_strips(&scene,
                                                         seq::channels_displayed_get(ed),
                                                         seq::active_seqbase_get(ed),
                                                         scene.r.cfra,
                                                         chanshown);
  for (Strip *strip : strips) {
    const Array<float2> quad = seq::image_transform_quad_get(&scene, strip);
    if (isect_point_quad_v2(view, quad[0], quad[1], quad[2], quad[3])) {
      return true;
    }
  }
  return false;
}

class PreviewGestures : public canvas::GestureHandler {
 public:
  const char *view_all_operator() const override
  {
    return "SEQUENCER_OT_view_all_preview";
  }

  const char *menu_name(const canvas::Touch & /*t*/) const override
  {
    return "SEQUENCER_MT_preview_context_menu";
  }

  bool tap(bContext &C, const canvas::Touch &t) override
  {
    remember(C);
    if (seq_blender_operator_running()) {
      /* A click confirms Blender's running operator. */
      return false;
    }
    if (g_scene != nullptr && strip_image_at(*g_scene, g_chanshown, t.view)) {
      /* On a strip's image: Blender's own click there (`sequencer.select`), so a second tap is
       * its double click. F1 step 2's first part. */
      return false;
    }
    seq_select_at(C, t.region_px, t.modifiers);
    return true;
  }

  bool forward_to_blender(const canvas::Touch &start) const override
  {
    if (seq_blender_operator_running()) {
      return true;
    }
    return g_scene != nullptr && strip_image_at(*g_scene, g_chanshown, start.view);
  }

  /**
   * What is under a touch, for the input table (F4 step 3, piece f), from Blender's preview tools
   * (`space_toolsystem_toolbar.py`, 'PREVIEW') and their keymaps (`blender_default.py`):
   * - Tweak (`km_sequencer_preview_tool_generic_select`, 8911): `sequencer.select` on the press,
   *   the drag then moves the strip: a strip's image under the touch is an item, else empty.
   * - Select Box, Circle, Lasso (8928, 8957, 8944): the shape starts wherever the drag starts:
   *   empty. Cursor (8971) and the Annotate tools: empty (the Pencil places, draws).
   * - Move, Rotate, Scale (9062, 9073, ...): `tool_maybe_tweak_event`, a drag anywhere runs the
   *   tool: paint (decision 32: a finger moves the view, the Pencil is the tool).
   * - Transform: "No keymap default action, only for gizmo" (`space_toolsystem_toolbar.py`):
   *   beside its gizmo the fallback tool (Tweak) decides, as for Tweak.
   * - A gizmo's handle under the touch is an item with any tool (Blender's own pick,
   *   #WM_ios_gizmo_group_at).
   * - Sample: unchanged (the canvas' older rule). A running operator of Blender's: the same.
   */
  canvas::Under under(bContext &C, const canvas::Touch &t) override
  {
    remember(C);
    if (seq_blender_operator_running()) {
      return canvas::Under::Unconverted;
    }
    const bToolRef *tref = WM_toolsystem_ref_from_context(&C);
    const StringRef tool = tref ? tref->idname : "";
    if (tool == "builtin.sample") {
      return canvas::Under::Unconverted;
    }
    const int mval[2] = {int(t.region_px.x), int(t.region_px.y)};
    const char *gizmo = WM_ios_gizmo_group_at(&C, mval);
    if (gizmo != nullptr && !STREQ(gizmo, "VIEW2D_GGT_navigate")) {
      return canvas::Under::Item;
    }
    if (ELEM(tool, "builtin.move", "builtin.rotate", "builtin.scale")) {
      return canvas::Under::Paint;
    }
    if (ELEM(tool, "builtin.select", "builtin.transform") || tool.is_empty()) {
      const Scene *scene = CTX_data_sequencer_scene(&C);
      return (scene != nullptr && strip_image_at(*scene, g_chanshown, t.view)) ?
                 canvas::Under::Item :
                 canvas::Under::Empty;
    }
    return canvas::Under::Empty;
  }
};

class PreviewDrawer final : public canvas::ContentDrawer {
 public:
  bool wants_viewport(const bContext & /*C*/) override
  {
    return true;
  }

  /** Blender's whole preview drawing into the host's targets (the picture into the color target,
   * the rest into the overlay), merged color managed with the scene's view and display settings,
   * as Blender's own viewport for the region. */
  bool draw_viewport(const bContext &C,
                     const ARegion &region,
                     const canvas::DrawInfo &info,
                     canvas::ColorSource &r_color) override
  {
    if (info.color_fb == nullptr || info.overlay_fb == nullptr) {
      return false;
    }
    remember(C);
    r_color.managed = true;
    r_color.scene = CTX_data_sequencer_scene(&C);
    vse::sequencer_preview_region_draw_sharit(
        &C, const_cast<ARegion *>(&region), info.color_fb, info.overlay_fb);
    return true;
  }

  void draw(const bContext & /*C*/, const ARegion & /*region*/, const canvas::DrawInfo & /*info*/) override
  {
    /* Everything is in the viewport's targets. */
  }
};

}  // namespace

std::unique_ptr<canvas::CanvasClient> make_preview_client(ScrArea & /*area*/, ARegion & /*region*/)
{
  auto client = std::make_unique<canvas::CanvasClient>();
  client->accessibility_name = "Sequencer Preview";
  client->adapter = std::make_unique<PreviewAdapter>();
  client->gestures = std::make_unique<PreviewGestures>();
  client->drawer = std::make_unique<PreviewDrawer>();
  return client;
}

}  // namespace blender::ed::sharit
