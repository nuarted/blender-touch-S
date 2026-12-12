/* SPDX-FileCopyrightText: 2023 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup spview3d
 */

#include "BLI_math_base_c.hh"
#include "BLI_rect.hh"

#include "BKE_camera.h"
#include "BKE_context.hh"
#include "BKE_layer.hh"
#include "BKE_screen.hh"

#include "DEG_depsgraph.hh"

#include "ED_screen.hh"

#include "WM_api.hh"

#include "view3d_intern.hh"

#include "view3d_navigate.hh" /* own include */

namespace blender {

/* -------------------------------------------------------------------- */
/** \name View Camera Operator
 * \{ */

/**
 * -=S=- (12-09, decision 45): the camera's frame centred in the view and fitted to it (camzoom,
 * camdx, camdy), as `view3d.view_center_camera` sets it (#view3d_center_camera_exec).
 */
static void camera_frame_fitted(bContext *C,
                                const View3D *v3d,
                                const ARegion *region,
                                const RegionView3D *rv3d,
                                float r_frame[3])
{
  const rctf viewborder = BKE_camera_view_border(CTX_data_scene(C),
                                                 CTX_data_ensure_evaluated_depsgraph(C),
                                                 v3d,
                                                 rv3d,
                                                 region->winx,
                                                 region->winy,
                                                 true,
                                                 true,
                                                 false);
  /* 4px is just a little room from the edge of the area */
  const float xfac = float(region->winx) / float(BLI_rctf_size_x(&viewborder) + 4);
  const float yfac = float(region->winy) / float(BLI_rctf_size_y(&viewborder) + 4);
  r_frame[0] = BKE_screen_view3d_zoom_from_fac(min_ff(xfac, yfac));
  CLAMP(r_frame[0], RV3D_CAMZOOM_MIN, RV3D_CAMZOOM_MAX);
  r_frame[1] = r_frame[2] = 0.0f;
}

static wmOperatorStatus view_camera_exec(bContext *C, wmOperator *op)
{
  View3D *v3d;
  ARegion *region;
  RegionView3D *rv3d;
  const int smooth_viewtx = WM_operator_smooth_viewtx_get(op);

  /* no nullptr check is needed, poll checks */
  ED_view3d_context_user_region(C, &v3d, &region);
  rv3d = static_cast<RegionView3D *>(region->regiondata);

  ED_view3d_smooth_view_force_finish(C, v3d, region);

  if ((RV3D_LOCK_FLAGS(rv3d) & RV3D_LOCK_ANY_TRANSFORM) == 0) {
    const Main *bmain = CTX_data_main(C);
    ViewLayer *view_layer = CTX_data_view_layer(C);
    Scene *scene = CTX_data_scene(C);

    if (rv3d->persp != RV3D_CAMOB) {
      BKE_view_layer_synced_ensure(*bmain, scene, view_layer);
      Object *ob = BKE_view_layer_active_object_get(view_layer);

      if (!rv3d->smooth_timer) {
        /* store settings of current view before allowing overwriting with camera view
         * only if we're not currently in a view transition */

        ED_view3d_lastview_store(rv3d);
      }

      /* first get the default camera for the view lock type */
      if (v3d->scenelock) {
        /* sets the camera view if available */
        v3d->camera = scene->camera;
      }
      else {
        /* use scene camera if one is not set (even though we're unlocked) */
        if (v3d->camera == nullptr) {
          v3d->camera = scene->camera;
        }
      }

      /* if the camera isn't found, check a number of options */
      if (v3d->camera == nullptr && ob && ob->type == OB_CAMERA) {
        v3d->camera = ob;
      }

      if (v3d->camera == nullptr) {
        v3d->camera = BKE_view_layer_camera_find(*bmain, scene, view_layer);
      }

      /* couldn't find any useful camera, bail out */
      if (v3d->camera == nullptr) {
        return OPERATOR_CANCELLED;
      }

      /* important these don't get out of sync for locked scenes */
      if (v3d->scenelock && scene->camera != v3d->camera) {
        scene->camera = v3d->camera;
        DEG_id_tag_update(&scene->id, ID_RECALC_SYNC_TO_EVAL);
      }

      /* finally do snazzy view zooming */
      rv3d->persp = RV3D_CAMOB;

      /* -=S=- (12-09, decision 45): in a view whose rotation is the gizmo's alone this button is
       * the way back (the user: "we'll just use the camera button"): it ends through the camera
       * with the frame centred and fitted, whatever the frame was left at. */
      if (ED_view3d_rotation_gizmo_only(rv3d)) {
        float frame[3];
        rv3d->camroll = 0.0f;
        rv3d->rflag &= ~RV3D_FLIP_X;
        camera_frame_fitted(C, v3d, region, rv3d, frame);
        rv3d->camzoom = frame[0];
        rv3d->camdx = frame[1];
        rv3d->camdy = frame[2];
      }

      V3D_SmoothParams sview = {nullptr};
      sview.camera = v3d->camera;
      sview.ofs = rv3d->ofs;
      sview.quat = rv3d->viewquat;
      sview.dist = &rv3d->dist;
      sview.lens = &v3d->lens;
      /* No undo because this changes cameras (and wont move the camera). */
      sview.undo_str = nullptr;

      ED_view3d_smooth_view(C, v3d, region, smooth_viewtx, &sview);
    }
    else if (ED_view3d_rotation_gizmo_only(rv3d)) {
      /* -=S=- (12-09, decision 45): through the camera already, in a view whose rotation is the
       * gizmo's alone: the button never leaves the camera's view there (the gizmo's ball does
       * that); a frame that was panned or zoomed goes back centred and fitted, eased as a view
       * change is. Elsewhere it is Blender's toggle, below. */
      float frame[3];
      rv3d->camroll = 0.0f;
      rv3d->rflag &= ~RV3D_FLIP_X;
      camera_frame_fitted(C, v3d, region, rv3d, frame);
      view3d_camera_frame_ease(C, region, frame, smooth_viewtx);
    }
    else {
      /* return to settings of last view */
      /* does view3d_smooth_view too */
      axis_set_view(C,
                    v3d,
                    region,
                    rv3d->lviewquat,
                    rv3d->lview,
                    rv3d->lview_axis_roll,
                    rv3d->lpersp,
                    nullptr,
                    smooth_viewtx);
    }
  }

  return OPERATOR_FINISHED;
}

void VIEW3D_OT_view_camera(wmOperatorType *ot)
{
  /* identifiers */
  ot->name = "View Camera";
  ot->description = "Toggle the camera view";
  ot->idname = "VIEW3D_OT_view_camera";

  /* API callbacks. */
  ot->exec = view_camera_exec;
  ot->poll = ED_operator_rv3d_user_region_poll;

  /* flags */
  ot->flag = 0;
}

/** \} */

}  // namespace blender
