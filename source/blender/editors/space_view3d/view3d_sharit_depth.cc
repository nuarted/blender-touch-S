/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup spview3d
 *
 * SHARiT (S4, brushes): SHARiT's own frame draws a region's scene with memoryless depth, so after
 * such a frame the viewport's depth texture still holds an older frame's depth. The readers that
 * use that texture as drawn (the 3D gizmo highlight, Transfer Mode's pivot, NDOF orbit's center)
 * call #ED_view3d_depth_ensure first: when the region's latest frame was SHARiT's, it draws the
 * depth once with #ED_view3d_depth_override, and not again until SHARiT's frame has drawn the
 * region again (the gizmo highlight asks on every pointer move), by the number of the last
 * frame SHARiT's frame drew the region in (#draw::sharit_frame::region_frame_epoch, viewport). A region freed
 * and another at its address: at worst one extra depth draw, never a missed one.
 */

#ifdef WITH_APPLE_CROSSPLATFORM

#  include <cstdio>

#  include "BLI_fileops.hh"
#  include "BLI_map.hh"
#  include "BLI_path_utils.hh"

#  include "BKE_appdir.hh"
#  include "BKE_context.hh"

#  include "DEG_depsgraph_query.hh"

#  include "DNA_screen_types.h"
#  include "DNA_view3d_types.h"

#  include "ED_screen.hh"
#  include "ED_view3d.hh"

#  include "WM_api.hh"
#  include "WM_types.hh"

#  include "view3d_intern.hh"

#  include "engines/sharit_sculpt/sharit_frame.hh"

namespace blender {

/** Per region: the number of SHARiT's frame of it whose depth was drawn here (main thread). */
static Map<const ARegion *, uint64_t> &depth_drawn_epochs()
{
  static Map<const ARegion *, uint64_t> map;
  return map;
}

bool ED_view3d_depth_ensure(Depsgraph *depsgraph, ARegion *region, View3D *v3d)
{
  if (depsgraph == nullptr || region == nullptr || v3d == nullptr) {
    return false;
  }
  /* Its latest frame was Blender's path (styles 0 and 1 always): the depth is Blender's. */
  if (!draw::sharit_frame::region_last_frame_sharit(region)) {
    return false;
  }
  const uint64_t epoch = draw::sharit_frame::region_frame_epoch(region);
  uint64_t &drawn = depth_drawn_epochs().lookup_or_add(region, 0);
  if (drawn == epoch) {
    return false;
  }
  /* The view's "depth already drawn" flag is cleared by Blender's region draw
   * (#view3d_main_region_draw), which SHARiT's frame doesn't run: left set by an earlier ensure,
   * it would make the override return at once. SHARiT's frame has drawn the region since. */
  v3d->runtime.flag &= ~V3D_RUNTIME_DEPTHBUF_OVERRIDDEN;
  /* What the main frame's depth holds: every object, with the overlays' depth as Blender's path
   * would have drawn it. */
  ED_view3d_depth_override(depsgraph, region, v3d, nullptr, V3D_DEPTH_ALL, true, nullptr);
  drawn = epoch;
  return true;
}

/* -------------------------------------------------------------------- */
/** \name Development check: `view3d.sharit_depth_check`
 *
 * What the depth readers see at the region's center before and after #ED_view3d_depth_ensure
 * (#ED_view3d_autodist_simple, as Transfer Mode reads it), appended as one line to
 * `Documents/run/sharit_depth_check.txt`: whether the region's latest frame was SHARiT's, whether
 * the depth was drawn, and the world location read before and after (or "none": no depth there).
 * \{ */

static wmOperatorStatus sharit_depth_check_exec(bContext *C, wmOperator * /*op*/)
{
  ARegion *region = CTX_wm_region(C);
  View3D *v3d = CTX_wm_view3d(C);
  if (region == nullptr || v3d == nullptr) {
    return OPERATOR_CANCELLED;
  }
  const int mval[2] = {region->winx / 2, region->winy / 2};
  float before[3] = {0.0f, 0.0f, 0.0f}, after[3] = {0.0f, 0.0f, 0.0f};
  const uint64_t sharit = draw::sharit_frame::region_last_frame_sharit(region) ?
                              draw::sharit_frame::region_frame_epoch(region) :
                              0;
  const bool had_before = ED_view3d_autodist_simple(region, mval, before, 0, nullptr);
  const bool drew = ED_view3d_depth_ensure(CTX_data_ensure_evaluated_depsgraph(C), region, v3d);
  const bool had_after = ED_view3d_autodist_simple(region, mval, after, 0, nullptr);
  char dir[FILE_MAX], path[FILE_MAX];
  if (BKE_appdir_folder_documents(dir)) {
    BLI_path_join(path, sizeof(path), dir, "run", "sharit_depth_check.txt");
    if (FILE *f = BLI_fopen(path, "a")) {
      fprintf(f,
              "sharit %llu drew %d before %s %.5f %.5f %.5f after %s %.5f %.5f %.5f\n",
              (unsigned long long)sharit,
              int(drew),
              had_before ? "at" : "none",
              before[0],
              before[1],
              before[2],
              had_after ? "at" : "none",
              after[0],
              after[1],
              after[2]);
      fclose(f);
    }
  }
  return OPERATOR_FINISHED;
}

void VIEW3D_OT_sharit_depth_check(wmOperatorType *ot)
{
  ot->name = "-=S=- Depth Check";
  ot->idname = "VIEW3D_OT_sharit_depth_check";
  ot->description = "Development: the depth at the view's center before and after it is ensured";
  ot->exec = sharit_depth_check_exec;
  ot->poll = ED_operator_view3d_active;
  ot->flag = OPTYPE_INTERNAL;
}

/** \} */

}  // namespace blender

#endif /* WITH_APPLE_CROSSPLATFORM */
