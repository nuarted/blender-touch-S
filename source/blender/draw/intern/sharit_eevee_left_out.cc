/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw
 *
 * -=S=-: EEVEE is left out of a viewport frame in which it would draw nothing but a plain
 * background (`sharit_eevee_left_out.hh`).
 */

#include <cmath>
#include <cstring>

#include "BLI_listbase.hh"
#include "BLI_sharit_dev_switch.hh"
#include "BLI_sharit_switch.hh"

#include "DNA_camera_types.h"
#include "DNA_layer_types.h"
#include "DNA_modifier_types.h"
#include "DNA_node_types.h"
#include "DNA_object_types.h"
#include "DNA_scene_types.h"
#include "DNA_view3d_types.h"
#include "DNA_world_types.h"

#include "BKE_camera.h"
#include "BKE_global.hh"
#include "BKE_node.hh"
#include "BKE_node_legacy_types.hh"
#include "BKE_node_runtime.hh"

#include "DEG_depsgraph_query.hh"

#include "NOD_shader.h"

#include "DRW_render.hh"

#include "sharit_eevee_left_out.hh"

namespace blender::draw::sharit_eevee {

/**
 * The half float at or below \a value: what the GPU keeps of a colour that a shader writes to a
 * half-float image, as EEVEE's world shader does (the bits that do not fit are dropped; EEVEE's
 * film counts on that in `patch_float_for_16f_storage`). A clear would round to the nearest.
 */
static float half_float_floor(const float value)
{
  if (!(value > 0.0f)) {
    return 0.0f;
  }
  if (value < 6.103515625e-05f) {
    /* Below the smallest normal half float (2^-14): steps of 2^-24. */
    return std::floor(value * 16777216.0f) / 16777216.0f;
  }
  uint32_t bits;
  memcpy(&bits, &value, sizeof(bits));
  bits &= ~uint32_t(0x1FFF);
  float result;
  memcpy(&result, &bits, sizeof(result));
  return result;
}

/** The world's nodes are one Background node of a set colour into the output's Surface. */
static bool world_is_plain_color(const blender::World &world, float r_color[3])
{
  bNodeTree *ntree = world.nodetree;
  if (ntree == nullptr) {
    return false;
  }
  ntree->ensure_topology_cache();
  const bNode *output = ntreeShaderOutputNode(ntree, SHD_OUTPUT_EEVEE);
  if (output == nullptr || output->is_muted()) {
    return false;
  }
  const bNodeSocket *surface = bke::node_find_socket(*output, SOCK_IN, "Surface"_ustr);
  const bNodeSocket *volume = bke::node_find_socket(*output, SOCK_IN, "Volume"_ustr);
  if (surface == nullptr || volume == nullptr || volume->is_directly_linked()) {
    return false;
  }
  const Span<const bNodeLink *> links = surface->directly_linked_links();
  if (links.size() != 1 || links[0]->is_muted()) {
    return false;
  }
  const bNode *background = links[0]->fromnode;
  if (background == nullptr || background->type_legacy != SH_NODE_BACKGROUND ||
      background->is_muted())
  {
    return false;
  }
  const bNodeSocket *color = bke::node_find_socket(*background, SOCK_IN, "Color"_ustr);
  const bNodeSocket *strength = bke::node_find_socket(*background, SOCK_IN, "Strength"_ustr);
  if (color == nullptr || strength == nullptr || color->is_directly_linked() ||
      strength->is_directly_linked() || color->type != SOCK_RGBA || strength->type != SOCK_FLOAT)
  {
    return false;
  }
  const float *rgba = color->default_value_typed<bNodeSocketValueRGBA>()->value;
  const float factor = strength->default_value_typed<bNodeSocketValueFloat>()->value;
  for (int i = 0; i < 3; i++) {
    r_color[i] = rgba[i] * factor;
    /* What EEVEE's world shader keeps as it is (`safe_color`, its clamp to the film's range). */
    if (!std::isfinite(r_color[i]) || r_color[i] < 0.0f || r_color[i] > 1000.0f) {
      return false;
    }
  }
  return true;
}

/** Why EEVEE has to run for this draw; null when it can be left out. */
static const char *reason_to_run(const DRWContext &draw_ctx, float r_clear_color[4])
{
  if (draw_ctx.mode != DRWContext::VIEWPORT) {
    return "not a draw for the screen";
  }
  const View3D *v3d = draw_ctx.v3d;
  const RegionView3D *rv3d = draw_ctx.rv3d;
  const Scene *scene = draw_ctx.scene;
  const ViewLayer *view_layer = draw_ctx.view_layer;
  Depsgraph *depsgraph = draw_ctx.depsgraph;
  if (v3d == nullptr || rv3d == nullptr || scene == nullptr || view_layer == nullptr ||
      depsgraph == nullptr)
  {
    return "no 3D view";
  }
  if (!ELEM(v3d->shading.type, OB_MATERIAL, OB_RENDER)) {
    return "not Material Preview or Rendered";
  }
  if (G.debug_value != 0) {
    return "a debug value";
  }

  /* The world, as `eevee::World::sync` picks it. */
  const bool scene_world = (v3d->shading.type == OB_MATERIAL) ?
                               (v3d->shading.flag & V3D_SHADING_SCENE_WORLD) != 0 :
                               (v3d->shading.flag & V3D_SHADING_SCENE_WORLD_RENDER) != 0;
  if (!scene_world) {
    return "the studio light's world";
  }
  if ((view_layer->layflag & SCE_LAY_SKY) == 0) {
    return "the view layer's environment is off";
  }
  if (view_layer->world_override != nullptr) {
    return "a world override";
  }
  float color[3];
  if (scene->world == nullptr || !world_is_plain_color(*scene->world, color)) {
    return "the world is more than one colour";
  }

  /* The view. */
  if (v3d->shading.render_pass != SCE_PASS_COMBINED) {
    return "a render pass is shown";
  }
  if (draw_ctx.is_viewport_compositor_used()) {
    return "the viewport's compositor";
  }
  if (v3d->shading.type == OB_MATERIAL && (v3d->overlay.flag & V3D_OVERLAY_LOOK_DEV)) {
    return "the HDRI preview";
  }
  rctf border;
  if (BKE_camera_view_render_border(scene,
                                    depsgraph,
                                    v3d,
                                    rv3d,
                                    int(draw_ctx.size.x),
                                    int(draw_ctx.size.y),
                                    &border,
                                    nullptr))
  {
    return "a render border";
  }
  if (rv3d->persp == RV3D_CAMOB && v3d->camera != nullptr && v3d->camera->type == OB_CAMERA) {
    const blender::Camera *camera = reinterpret_cast<const blender::Camera *>(v3d->camera->data);
    if (camera != nullptr && (camera->dof.flag & CAM_DOF_ENABLED)) {
      return "depth of field";
    }
  }

  /* Nothing EEVEE draws: every object the scene's evaluation holds, seen or hidden. (Not
   * `DEG_id_type_any_exists`: what it says stays true after the last mesh is gone.) */
  bool has_drawn_object = false;
  bool has_nodes_modifier = false;
  DEGObjectIterSettings settings = {nullptr};
  settings.depsgraph = depsgraph;
  settings.flags = DEG_ITER_OBJECT_FLAG_LINKED_DIRECTLY | DEG_ITER_OBJECT_FLAG_LINKED_VIA_SET |
                   DEG_ITER_OBJECT_FLAG_LINKED_INDIRECTLY;
  DEG_OBJECT_ITER_BEGIN (&settings, ob) {
    if (ELEM(ob->type,
             OB_MESH,
             OB_CURVES_LEGACY,
             OB_SURF,
             OB_FONT,
             OB_MBALL,
             OB_CURVES,
             OB_POINTCLOUD,
             OB_VOLUME,
             OB_LIGHTPROBE))
    {
      has_drawn_object = true;
    }
    for (const ModifierData &md : ob->modifiers) {
      if (md.type == eModifierType_Nodes) {
        has_nodes_modifier = true;
      }
    }
  }
  DEG_OBJECT_ITER_END;
  if (has_drawn_object) {
    return "something EEVEE draws is in the scene";
  }
  if (has_nodes_modifier) {
    return "a Geometry Nodes modifier";
  }

  if (r_clear_color != nullptr) {
    const bool film_transparent = scene->r.alphamode == R_ALPHAPREMUL;
    r_clear_color[0] = film_transparent ? 0.0f : half_float_floor(color[0]);
    r_clear_color[1] = film_transparent ? 0.0f : half_float_floor(color[1]);
    r_clear_color[2] = film_transparent ? 0.0f : half_float_floor(color[2]);
    r_clear_color[3] = film_transparent ? 0.0f : 1.0f;
  }
  return nullptr;
}

bool viewport_left_out(const DRWContext &draw_ctx, float r_clear_color[4], const bool count)
{
  /* Off by the rebuild's switch `gp_eevee_left_out` (default on) or the bench builds'
   * development switch `eevee_left_out_off_`. */
  const char *why = "switched off";
  if (sharit::switch_on("gp_eevee_left_out", true) && !SHARIT_DEV_SWITCH("eevee_left_out_off_")) {
    why = reason_to_run(draw_ctx, r_clear_color);
  }
  if (count) {
    /* For the tests: `_sharit_frame.gp_counters("gp_eevee_left_out.")`. */
    sharit::counter_add(why == nullptr ? "gp_eevee_left_out.left" : "gp_eevee_left_out.ran");
    if (why != nullptr) {
      sharit::note_set("gp_eevee_left_out.why", why);
    }
  }
  return why == nullptr;
}

}  // namespace blender::draw::sharit_eevee
