/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Video Sequencer timeline: picking strips and their handles for a finger.
 * Selecting, moving and trimming are Blender's own (the click, the tweak, `transform.seq_slide`
 * with its snapping and overlap rules); this file only decides where a touch means to be.
 */

#include <cmath>

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_wm_runtime.hh"

#include "BLI_listbase_iterator.hh"
#include "BLI_rect.hh"

#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_sequence_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "ED_sequencer.hh"

#include "RNA_access.hh"

#include "SEQ_sequencer.hh"

#include "UI_view2d.hh"

#include "WM_api.hh"
#include "WM_types.hh"
#include "wm_event_system.hh"

#include "../sharit_editor_canvas.hh"
#include "sharit_seq_intern.hh"

namespace blender::ed::sharit {

bool seq_strip_at(const Scene &scene, const View2D &v2d, const float2 view)
{
  float co[2] = {view.x, view.y};
  return vse::pick_strip_and_handle(&scene, &v2d, co).strip1 != nullptr;
}

bool seq_handle_reach(const Scene &scene,
                      const ARegion &region,
                      const float2 region_px,
                      const float reach_px,
                      float2 &r_region_px)
{
  const View2D &v2d = region.v2d;
  float view[2];
  ui::view2d_region_to_view(&v2d, region_px.x, region_px.y, &view[0], &view[1]);
  if (vse::pick_strip_and_handle(&scene, &v2d, view).strip1 != nullptr) {
    /* Blender's own pick finds a strip or a handle there. */
    return false;
  }
  Editing *ed = seq::editing_get(&scene);
  if (ed == nullptr || ed->current_strips() == nullptr) {
    return false;
  }
  const float pixelx = ui::view2d_pixel_size_get_x(&v2d);
  const int channel = int(view[1]);
  float best = reach_px;
  bool found = false;
  for (Strip &strip : *ed->current_strips()) {
    if (strip.channel != channel || !vse::can_select_handle(&scene, &strip)) {
      continue;
    }
    const float left = float(strip.left_handle());
    const float right = float(strip.right_handle(&scene));
    /* Just inside the strip's end, in Blender's inner clickable handle zone
     * (`inner_clickable_handle_size_get`): two pixels in, or less on a tiny strip, so the reach is
     * the finger's distance to the end itself (the host takes a reach only within `reach_px` of
     * the touch: from the zone's middle a touch 32 px out was 47 px away, S2's check, 11-25). */
    const float handsize = std::min(15.0f * pixelx * U.pixelsize, (right - left) / 4.0f);
    const float inward = std::min(2.0f * pixelx, handsize / 2.0f);
    const float ends[2][2] = {{left, left + inward}, {right, right - inward}};
    for (const auto &end : ends) {
      const float distance_px = std::fabs(end[1] - view[0]) / pixelx;
      if (distance_px < best) {
        best = distance_px;
        float x, y;
        ui::view2d_view_to_region_fl(&v2d, end[1], view[1], &x, &y);
        r_region_px = float2(x, region_px.y);
        found = true;
      }
    }
  }
  return found;
}

void seq_select_at(bContext &C, const float2 region_px, const int modifiers)
{
  wmOperatorType *ot = WM_operatortype_find("SEQUENCER_OT_select", false);
  if (ot == nullptr) {
    return;
  }
  PointerRNA ptr = WM_operator_properties_create_ptr(ot);
  RNA_int_set(&ptr, "mouse_x", int(std::lround(region_px.x)));
  RNA_int_set(&ptr, "mouse_y", int(std::lround(region_px.y)));
  const bool shift = modifiers & canvas::MOD_SHIFT;
  if (modifiers & canvas::MOD_CTRL) {
    /* Ctrl click: the strips at the same time (Shift adds them). */
    RNA_boolean_set(&ptr, "linked_time", true);
    RNA_boolean_set(&ptr, "extend", shift);
  }
  else {
    RNA_boolean_set(&ptr, shift ? "toggle" : "deselect_all", true);
    if (modifiers & canvas::MOD_ALT) {
      RNA_boolean_set(&ptr, "ignore_connections", true);
    }
  }
  WM_operator_name_call_ptr(&C, ot, wm::OpCallContext::ExecDefault, &ptr, nullptr);
  WM_operator_properties_free(&ptr);
}

bool seq_blender_operator_running()
{
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  if (wm == nullptr) {
    return false;
  }
  for (wmWindow &win : wm->windows) {
    for (wmEventHandler &handler_base : win.runtime->modalhandlers) {
      if (handler_base.type == WM_HANDLER_TYPE_OP &&
          reinterpret_cast<wmEventHandler_Op *>(&handler_base)->op != nullptr)
      {
        return true;
      }
    }
  }
  return false;
}

}  // namespace blender::ed::sharit
