/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup draw_engine
 *
 * SHARiT sculpt renderer (plan section S), phase S1: one matcap pass for every mesh in the view.
 * The sculpted object is drawn from the sculpt buffers (direct drawing, merged draws, level of
 * detail and back-face culling); other meshes from their surface batches. The fragment shader
 * writes the final color into the viewport's color target, so the Overlay engine and the
 * color-managed output work unchanged.
 */

#include "BLI_sharit_dev_switch.hh" /* Android: unguarded; false off iOS. */
#include "BLI_map.hh"
#include "BLI_math_color.hh"
#include "BLI_math_color_c.hh"
#include "BLI_math_matrix_types.hh"
#include "BLI_math_vector_types.hh"
#include "BLI_rect.hh"
#include "BLI_string.hh"
#include "BLI_utildefines.hh"

#include "DNA_color_types.h"
#include "DNA_material_types.h"
#include "DNA_modifier_types.h"
#include "DNA_object_types.h"
#include "DNA_scene_types.h"
#include "DNA_userdef_types.h"
#include "DNA_view3d_types.h"
#include "DNA_windowmanager_types.h"
#include "DNA_world_types.h"

#include "BKE_attribute.hh"
#include "BKE_colortools.hh"
#include "BKE_context.hh"
#include "BKE_layer.hh"
#include "BKE_material.hh"
#include "BKE_mesh.hh"
#include "BKE_modifier.hh"
#include "BKE_object.hh"
#include "BKE_object_types.hh"
#include "BKE_paint.hh"
#include "BKE_paint_bvh.hh"
#include "BKE_studiolight.h"
#include "BKE_subdiv_ccg.hh"
#include "BKE_undo_system.hh"
#include "BKE_wm_runtime.hh"

#include "DEG_depsgraph_query.hh"

#include "ED_view3d.hh"

#include "UI_resources.hh"

#include "IMB_colormanagement.hh"
#include "IMB_imbuf_types.hh"

#include "GPU_framebuffer.hh"
#include "GPU_shader.hh"
#include "GPU_state.hh"
#include "GPU_sharit_msaa.hh"
#include "GPU_matrix.hh"
#include "GPU_texture.hh"

#include "draw_cache.hh"
#include "draw_common.hh"
#include "draw_manager.hh"
#include "draw_pass.hh"
#include "draw_sculpt.hh"
#include "sharit_view_motion.hh"
#include "draw_view_data.hh"

#include "DRW_engine.hh"
#include "DRW_pbvh.hh"

#include "../workbench/workbench_private.hh"

#include "sharit_frame.hh"
#include "sharit_frame_damage.hh"
#include "sharit_frame_grid.hh"
#include "sharit_frame_overlay.hh"
#include "sharit_sculpt_defines.hh"
#include "sharit_sculpt_engine.h" /* Own include. */

#include "BLI_sharit_dev_switch.hh"

namespace blender::draw::sharit_sculpt {

/* -------------------------------------------------------------------- */
/** \name When the engine draws (the fallback conditions)
 * \{ */

/**
 * An object only Workbench draws (or draws differently), if visible.
 *
 * No draw context needed: SHARiT's frame asks before one exists (`engine_refusal_for_view`), and
 * `DRW_object_is_renderable` / `DRW_object_visibility_in_active_context` read the active draw
 * context (a null thread-local outside a draw: the frame-on land's crash on the first sculpt frame
 * of a launch, 2026-11-19). The same tests: visibility for the depsgraph's own evaluation mode,
 * and a mesh in Edit Mode under the retopology overlay isn't drawn.
 */
static bool object_needs_workbench(Object &ob, const Depsgraph &depsgraph, const View3D &v3d)
{
  const View3DShading &shading = v3d.shading;
  const bool retopology_hidden = ob.type == OB_MESH && ob.mode == OB_MODE_EDIT &&
                                 (v3d.flag2 & V3D_HIDE_OVERLAYS) == 0 && RETOPOLOGY_ENABLED(&v3d);
  if (retopology_hidden ||
      !(BKE_object_visibility(&ob, DEG_get_mode(&depsgraph)) & OB_VISIBLE_SELF) ||
      ob.dt < OB_SOLID)
  {
    return false;
  }
  if (ELEM(ob.type, OB_POINTCLOUD, OB_CURVES, OB_VOLUME)) {
    return true;
  }
  if (ob.type != OB_MESH) {
    /* Drawn by other engines (grease pencil, overlays), or evaluated to a mesh instance. */
    return false;
  }
  if (ob.dtx & OB_DRAW_IN_FRONT) {
    return true;
  }
  for (ModifierData &md : ob.modifiers) {
    if (ELEM(md.type, eModifierType_ParticleSystem, eModifierType_Fluid)) {
      return true;
    }
  }
  /* Transparent colors go to Workbench's transparent pipeline. */
  switch (shading.color_type) {
    case V3D_SHADING_OBJECT_COLOR:
      return ob.color[3] < 1.0f;
    case V3D_SHADING_MATERIAL_COLOR: {
      const int count = BKE_object_material_used_with_fallback_eval(ob);
      for (int slot = 0; slot < count; slot++) {
        if (const Material *mat = BKE_object_material_get_eval(&ob, slot + 1)) {
          if (mat->a < 1.0f) {
            return true;
          }
        }
      }
      return false;
    }
    default:
      return false;
  }
}

/**
 * What of the view decides which objects it shows, besides the depsgraph (hide with H and the
 * collections' visibility are base flags, evaluated with it): local view, local collections and
 * the Object Types Visibility filter (`BKE_object_is_visible_in_viewport_ex`). They change without
 * a depsgraph update, so they are part of the scene check's key.
 */
struct ViewFilter {
  bool local_view = false;
  unsigned short local_view_uid = 0;
  bool local_collections = false;
  unsigned short local_collections_uid = 0;
  int object_type_exclude = 0;
  /** `sharit_sculpt_scene_hidden_off_` "on": the control, every object the depsgraph iterates
   * counts, as before (hidden objects too). */
  bool count_hidden = false;

  ViewFilter() = default;
  explicit ViewFilter(const View3D &v3d)
      : local_view(v3d.localvd != nullptr),
        local_view_uid(v3d.local_view_uid),
        local_collections((v3d.flag & V3D_LOCAL_COLLECTIONS) != 0),
        local_collections_uid(v3d.local_collections_uid),
        object_type_exclude(v3d.object_type_exclude_viewport)
  {
#ifdef WITH_APPLE_CROSSPLATFORM
    count_hidden = SHARIT_DEV_SWITCH("sharit_sculpt_scene_hidden_off_");
#endif
  }
  bool operator==(const ViewFilter &other) const = default;
};

/** The last scene check (#object_needs_workbench over the scene), per depsgraph update. */
struct SceneCheck {
  uint64_t update = uint64_t(-1);
  const Depsgraph *depsgraph = nullptr;
  int color_type = -1;
  ViewFilter filter;
  bool needs_workbench = false;
  /** Visible objects with geometry (the wireframe overlay wires each of them: F6). */
  int geometry_objects = 0;
};
static SceneCheck g_scene_check;

/** Whether #g_scene_check is the answer for this depsgraph update and view. */
static bool scene_check_current(const Depsgraph *depsgraph, const View3D &v3d)
{
  return depsgraph == g_scene_check.depsgraph &&
         DEG_get_update_count(depsgraph) == g_scene_check.update &&
         v3d.shading.color_type == g_scene_check.color_type &&
         ViewFilter(v3d) == g_scene_check.filter;
}

/**
 * Whether the view shows \a ob, as Blender's draw loop decides
 * (`draw_filter_from_viewport_object_impl`): objects hidden with H, outside local view or the
 * local collections, or of a type the view filters out are never drawn, so they neither need
 * Workbench nor get wires. A dupli goes by the type of the object it instances.
 */
static bool object_shown_in_view(const Object &ob,
                                 const DupliObject *dupli,
                                 const View3D &v3d,
                                 const ViewFilter &filter)
{
  if (filter.count_hidden) {
    return true;
  }
  const ObjectType ob_type = dupli ? ObjectType(dupli->ob->type) : ObjectType(ob.type);
  return BKE_object_is_visible_in_viewport_ex(&v3d, &ob, ob_type);
}

/** Whether the scene holds anything #object_needs_workbench (the evaluated depsgraph's
 * objects the view shows), kept per depsgraph update and view filter. Main thread. */
static bool scene_needs_workbench(const Depsgraph *depsgraph, const View3D &v3d)
{
  if (scene_check_current(depsgraph, v3d)) {
    return g_scene_check.needs_workbench;
  }

  const ViewFilter filter(v3d);
  bool result = false;
  int geometry_objects = 0;
  DEGObjectIterSettings deg_iter_settings = {nullptr};
  deg_iter_settings.depsgraph = const_cast<Depsgraph *>(depsgraph);
  deg_iter_settings.flags = DEG_OBJECT_ITER_FOR_RENDER_ENGINE_FLAGS;
  DEG_OBJECT_ITER_BEGIN (&deg_iter_settings, ob) {
    if (!object_shown_in_view(*ob, data_.dupli_object_current, v3d, filter)) {
      continue;
    }
    if (!result && object_needs_workbench(*ob, *depsgraph, v3d)) {
      result = true;
    }
    if (ELEM(ob->type,
             OB_MESH,
             OB_CURVES_LEGACY,
             OB_SURF,
             OB_FONT,
             OB_MBALL,
             OB_CURVES,
             OB_POINTCLOUD,
             OB_VOLUME,
             OB_GREASE_PENCIL))
    {
      geometry_objects++;
    }
  }
  DEG_OBJECT_ITER_END;

  g_scene_check = {DEG_get_update_count(depsgraph),
                   depsgraph,
                   v3d.shading.color_type,
                   filter,
                   result,
                   geometry_objects};
  return result;
}

/**
 * F6: visible objects with geometry, from the same per-update check: the wireframe overlay wires
 * every one of them, and this pass only the sculpted object.
 */
static int scene_geometry_objects(const Depsgraph *depsgraph, const View3D &v3d)
{
  if (!scene_check_current(depsgraph, v3d) && !DEG_is_fully_evaluated(depsgraph)) {
    /* As #engine_refusal_for_view: objects may be being rebuilt (not counted: no wires here). */
    return INT_MAX;
  }
  scene_needs_workbench(depsgraph, v3d);
  return g_scene_check.geometry_objects;
}

static bool scene_needs_workbench(const DRWContext &draw_ctx)
{
  return scene_needs_workbench(draw_ctx.depsgraph, *draw_ctx.v3d);
}

/** Everything #engine_refusal looks at. */
struct WantedInputs {
  const View3D *v3d = nullptr;
  const RegionView3D *rv3d = nullptr;
  const Depsgraph *depsgraph = nullptr;
  const Scene *scene = nullptr;
  const Object *obact = nullptr;
  eObjectMode object_mode = OB_MODE_OBJECT;
  bool image_render = false;
  bool compositor = false;
  /** The frame is SHARiT's own (F2): only there are the wireframe overlay's wires drawn (F6). */
  bool frame = false;
};

/**
 * F6, dense meshes: whether every face is a quad split into the triangles (0, 1, 2) and (0, 2, 3)
 * (`mesh_tessellate.cc`; a quad that would be degenerate is split the other way), so the shader
 * knows each triangle's diagonal from its parity (`SS_WIRE_TRI_QUADS`). Read once per topology:
 * the answer is kept for the mesh's corner triangles array.
 */
static bool mesh_all_quads_split_02(const Mesh &mesh)
{
  static const void *checked_tris = nullptr;
  static int64_t checked_size = -1;
  static bool checked_result = false;
  const OffsetIndices<int> faces = mesh.faces();
  const Span<int3> tris = mesh.corner_tris();
  if (tris.data() == checked_tris && tris.size() == checked_size) {
    return checked_result;
  }
  bool ok = tris.size() == 2 * faces.size();
  for (int f = 0; ok && f < faces.size(); f++) {
    const IndexRange face = faces[f];
    const int s = int(face.start());
    ok = face.size() == 4 && tris[2 * f] == int3(s, s + 1, s + 2) &&
         tris[2 * f + 1] == int3(s, s + 2, s + 3);
  }
  checked_tris = tris.data();
  checked_size = tris.size();
  checked_result = ok;
  return ok;
}

/**
 * F6: the wireframe overlay's wires are drawn in the surface pass (`wires_apply` in the shader),
 * only: in SHARiT's own frame (on Blender's path the Overlay engine draws them), with the wires
 * in the theme's color, on multires (the grids' quads), on a dense mesh of quads split the usual
 * way (#mesh_all_quads_split_02) and with dynamic topology (every triangle edge). The wire
 * pipelines need barycentric coordinates (#wire_shaders_ok). `sharit_sculpt_wires_off_` "on" is
 * the control (Blender's path draws the frame, as before F6).
 */
static bool wire_shaders_ok();

static bool wires_in_pass(const WantedInputs &in)
{
#ifdef WITH_APPLE_CROSSPLATFORM
  if (SHARIT_DEV_SWITCH("sharit_sculpt_wires_off_")) {
    return false;
  }
#endif
  if (!in.frame || in.obact == nullptr) {
    return false;
  }
  if (!ELEM(in.v3d->shading.wire_color_type,
            V3D_SHADING_SINGLE_COLOR,
            V3D_SHADING_OBJECT_COLOR,
            V3D_SHADING_RANDOM_COLOR))
  {
    return false;
  }
#ifdef WITH_APPLE_CROSSPLATFORM
  /* Object and random wire colors: off by default (the master, 11-23: their color didn't match
   * Blender's on the device; the fix lands as its own patch). `sharit_sculpt_wires_color_on_`
   * "on" draws them in the pass. */
  if (in.v3d->shading.wire_color_type != V3D_SHADING_SINGLE_COLOR &&
      !SHARIT_DEV_SWITCH("sharit_sculpt_wires_color_on_"))
  {
    return false;
  }
#else
  if (in.v3d->shading.wire_color_type != V3D_SHADING_SINGLE_COLOR) {
    return false;
  }
#endif
  /* The wire pipelines need barycentric coordinates; without them (a GPU or driver that can't),
   * the wires stay on Blender's path and the surface is unaffected. */
  if (!wire_shaders_ok()) {
    return false;
  }
  const Object *ob_orig = DEG_get_original(in.obact);
  const bke::pbvh::Tree *tree = ob_orig ? bke::object::pbvh_get(*ob_orig) : nullptr;
  if (tree == nullptr) {
    return false;
  }
  /* Other visible objects get wires from the Overlay engine only: then Blender's path draws the
   * view (the sculpted object's wires alone would leave theirs out). */
  if (in.depsgraph == nullptr || scene_geometry_objects(in.depsgraph, *in.v3d) > 1) {
    return false;
  }
  if (tree->type() == bke::pbvh::Type::Grids) {
    return true;
  }
  if (tree->type() == bke::pbvh::Type::BMesh) {
#ifdef WITH_APPLE_CROSSPLATFORM
    /* Dynamic topology: control `sharit_sculpt_wires_dyntopo_off_`. */
    return !SHARIT_DEV_SWITCH("sharit_sculpt_wires_dyntopo_off_");
#else
    return true;
#endif
  }
#ifdef WITH_APPLE_CROSSPLATFORM
  /* Dense meshes: control `sharit_sculpt_wires_dense_off_`. */
  if (SHARIT_DEV_SWITCH("sharit_sculpt_wires_dense_off_")) {
    return false;
  }
#endif
  if (tree->type() != bke::pbvh::Type::Mesh || ob_orig->type != OB_MESH) {
    return false;
  }
  if (mesh_all_quads_split_02(DRW_object_get_data_for_drawing<Mesh>(*ob_orig))) {
    return true;
  }
#ifdef WITH_APPLE_CROSSPLATFORM
  /* Triangles or n-gons: each triangle's face-edge bits. Their lines come out a touch lighter than
   * Blender's (no edge missing): the user's answer to the 11-23 question, 12-06 (plan decision
   * 39, "for this lets always go with faster!"), draws them in the pass, the wires' check at 12%
   * of their own change for these meshes (10% for multires and quads;
   * `test_sculpt_wires.py`). */
  return true;
#else
  return false;
#endif
}

/** Why the engine doesn't draw this view (nullptr: it does), without the scene check. */
static const char *engine_refusal(const WantedInputs &in)
{
#ifdef WITH_APPLE_CROSSPLATFORM
  /* On by default in SHARiT's interface (F1); `Documents/sharit_sculpt_engine_off_<n>` "on" is
   * the control (Workbench). */
  if (SHARIT_DEV_SWITCH("sharit_sculpt_engine_off_")) {
    return "engine switched off";
  }
#else
  return "not iOS";
#endif
  /* SHARiT's two interfaces (decision 33: Touch sculpts as the SHARiT style does); Desktop always
   * draws with Workbench. */
  if (!ELEM(U.interface_style.style, USER_INTERFACE_STYLE_NATIVE_IOS, USER_INTERFACE_STYLE_TOUCH)) {
    return "Classic interface";
  }
  if (in.v3d == nullptr || in.rv3d == nullptr || in.image_render || in.depsgraph == nullptr) {
    return "not a 3D View frame";
  }
  if (in.obact == nullptr || (in.object_mode & OB_MODE_SCULPT) == 0) {
    return "not Sculpt Mode";
  }
  const View3DShading &shading = in.v3d->shading;
  if (shading.type != OB_SOLID || shading.light != V3D_LIGHTING_MATCAP) {
    return "not Solid with a matcap";
  }
  if (XRAY_ENABLED(in.v3d)) {
    return "X-ray";
  }
  if (RV3D_CLIPPING_ENABLED(in.v3d, in.rv3d)) {
    return "clipping region";
  }
  /* Solid mode's Outline option (on by default) is ignored: this renderer draws no outline, which
   * would need an object ID target and a full-screen pass. It doesn't send the view back to
   * Workbench; the S5 setting for Blender's Solid mode brings it back (decided 2026-11-18). */
  if (shading.flag & V3D_SHADING_CAVITY) {
    return "cavity";
  }
  if (shading.flag & V3D_SHADING_SHADOW) {
    return "shadows";
  }
  if (shading.flag & V3D_SHADING_DEPTH_OF_FIELD) {
    return "depth of field";
  }
  if (!ELEM(shading.color_type,
            V3D_SHADING_MATERIAL_COLOR,
            V3D_SHADING_OBJECT_COLOR,
            V3D_SHADING_SINGLE_COLOR,
            V3D_SHADING_RANDOM_COLOR))
  {
    return "attribute or texture color";
  }
  if ((in.v3d->flag2 & V3D_HIDE_OVERLAYS) == 0 &&
      (in.v3d->overlay.flag & V3D_OVERLAY_WIREFRAMES) && !wires_in_pass(in))
  {
    return "wireframe overlay";
  }
  /* The viewport compositor reads Workbench's passes. */
  if (in.compositor) {
    return "viewport compositor";
  }
  /* Sculpt debug "show BVH nodes": Workbench colors the nodes. */
  if (in.scene && in.scene->toolsettings && in.scene->toolsettings->sculpt &&
      (in.scene->toolsettings->sculpt->paint.debug_flags & PAINT_DEBUG_SHOW_BVH_NODES))
  {
    return "BVH node debug";
  }
  return nullptr;
}

bool engine_wanted(const DRWContext &draw_ctx)
{
  WantedInputs in;
  in.v3d = draw_ctx.v3d;
  in.rv3d = draw_ctx.rv3d;
  in.depsgraph = draw_ctx.depsgraph;
  in.scene = draw_ctx.scene;
  in.obact = draw_ctx.obact;
  in.object_mode = draw_ctx.object_mode;
  in.image_render = draw_ctx.is_image_render();
  in.compositor = in.v3d && in.rv3d && draw_ctx.is_viewport_compositor_used();
  in.frame = sharit_frame::target_get() != nullptr;
  if (engine_refusal(in) != nullptr) {
    return false;
  }
  return !scene_needs_workbench(draw_ctx);
}

const char *engine_refusal_for_view(const Depsgraph *depsgraph,
                                    const Scene *scene,
                                    const Object *obact,
                                    const View3D *v3d,
                                    const RegionView3D *rv3d,
                                    const bool compositor)
{
  WantedInputs in;
  in.v3d = v3d;
  in.rv3d = rv3d;
  in.depsgraph = depsgraph;
  in.scene = scene;
  in.obact = obact;
  in.object_mode = obact ? eObjectMode(obact->mode) : OB_MODE_OBJECT;
  in.compositor = compositor;
  /* Only SHARiT's frame asks this way. */
  in.frame = true;
  if (const char *reason = engine_refusal(in)) {
    return reason;
  }
  /* SHARiT's frame decides before any draw context exists: check the scene here (once per
   * depsgraph update), or the frame after every dab would go to Blender's path. Only on an
   * evaluated depsgraph: a draw outside the event loop's update (`wm.redraw_timer` from a script,
   * after objects were removed through `bpy.data`) would read objects being rebuilt. */
  if (!scene_check_current(depsgraph, *v3d) && !DEG_is_fully_evaluated(depsgraph)) {
    return "scene not evaluated";
  }
  return scene_needs_workbench(depsgraph, *v3d) ? "objects only Workbench draws" : nullptr;
}

/**
 * S2's off switch (`Documents/sharit_sculpt_tints_off_<n>` "on"): the Overlay engine draws the
 * mask and face sets on top again, as with Workbench.
 */
static bool tints_off()
{
#ifdef WITH_APPLE_CROSSPLATFORM
  return SHARIT_DEV_SWITCH("sharit_sculpt_tints_off_");
#else
  return true;
#endif
}

/**
 * Test-only (`Documents/sharit_sculpt_tints_proof_<n>` "on"): the engine tints and the Overlay
 * engine tints again on top, so a test can tell that the engine's tints are drawn.
 */
static bool tints_proof()
{
#ifdef WITH_APPLE_CROSSPLATFORM
  return SHARIT_DEV_SWITCH("sharit_sculpt_tints_proof_");
#else
  return false;
#endif
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Shaders and the matcap
 * \{ */

class ShaderCache {
 public:
  gpu::StaticShader surface = {"sharit_sculpt_surface_mesh_matcap"};
  /** SHARiT's own frame (F2): display values, for the drawable. */
  gpu::StaticShader surface_display = {"sharit_sculpt_surface_mesh_matcap_display"};
  /** F2 step 5: also the depth, for the frame's overlay hook (`sharit_frame_overlay.hh`). */
  gpu::StaticShader surface_display_depth = {
      "sharit_sculpt_surface_mesh_matcap_display_depth"};
  /** F6: the same two with the wireframe overlay's wires. */
  gpu::StaticShader surface_display_wires = {"sharit_sculpt_surface_mesh_matcap_display_wires"};
  gpu::StaticShader surface_display_depth_wires = {
      "sharit_sculpt_surface_mesh_matcap_display_depth_wires"};
  /** SHARiT's own frame (F2): the background, after the mesh in the same pass. */
  gpu::StaticShader frame_background = {"sharit_frame_background_draw"};
  /** SHARiT's own frame (F2 step 5): the grid into the overlay layer, and the layer's merge. */
  gpu::StaticShader frame_grid = {"overlay_grid_sharit_frame"};
  gpu::StaticShader frame_merge = {"sharit_frame_merge_draw"};
  /** SHARiT's own frame (F3): the kept image into the frame's target. */
  gpu::StaticShader frame_keep = {"sharit_frame_keep_draw"};

  static gpu::StaticShaderCache<ShaderCache> &static_cache()
  {
    static gpu::StaticShaderCache<ShaderCache> cache;
    return cache;
  }
  static ShaderCache &get()
  {
    return static_cache().get();
  }
  static void release()
  {
    static_cache().release();
  }
};

static bool wire_shaders_ok()
{
  return ShaderCache::get().surface_display_wires.get() != nullptr &&
         ShaderCache::get().surface_display_depth_wires.get() != nullptr;
}

/** Diffuse and specular matcap layers in one array texture, as Workbench's `get_matcap_tx`. */
static bool matcap_texture_make(Texture &matcap_tx, StudioLight &studio_light)
{
  BKE_studiolight_ensure_flag(&studio_light,
                              STUDIOLIGHT_MATCAP_DIFFUSE_GPUTEXTURE |
                                  STUDIOLIGHT_MATCAP_SPECULAR_GPUTEXTURE);
  ImBuf *matcap_diffuse = studio_light.matcap_diffuse.ibuf;
  ImBuf *matcap_specular = studio_light.matcap_specular.ibuf;
  if (matcap_diffuse == nullptr || matcap_diffuse->float_data() == nullptr) {
    return false;
  }
  int layers = 1;
  const float *buffer = matcap_diffuse->float_data();
  Vector<float> combined_buffer;
  if (matcap_specular && matcap_specular->float_data()) {
    const int size = matcap_diffuse->x * matcap_diffuse->y * 4;
    combined_buffer.extend(matcap_diffuse->float_data(), size);
    combined_buffer.extend(matcap_specular->float_data(), size);
    buffer = combined_buffer.begin();
    layers++;
  }
  matcap_tx = Texture(studio_light.name,
                      gpu::TextureFormat::SFLOAT_16_16_16_16,
                      GPU_TEXTURE_USAGE_SHADER_READ,
                      int2(matcap_diffuse->x, matcap_diffuse->y),
                      layers,
                      buffer);
  return true;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The engine
 * \{ */

class Instance : public DrawEngine {
 private:
  const DRWContext *draw_ctx_ = nullptr;

  /** The one surface pass. Custom ID: index in #draw_data_buf_ plus the normal flags. */
  PassMain surface_ps_ = {"SHARiT Sculpt Surface"};
  PassMain::Sub *surface_sub_ = nullptr;
  /** False if the surface shader failed to compile: nothing is drawn (no crash). */
  bool shader_ok_ = false;
  /** Sub-passes binding a draw's face normals and face set colors per triangle, by buffers. */
  Map<std::pair<gpu::VertBuf *, std::pair<gpu::StorageBuf *, gpu::StorageBuf *>>,
      PassMain::Sub *>
      buffer_subs_;

  /**
   * Three entries per draw (custom ID): base color with the first triangle in the face normals in
   * alpha's bits; then the draw's first triangle (#SculptBatch::first_tri, the overlay's
   * `fset_tri_offset`) in red's bits, for per-triangle tint data (S2), with the wire mode and the
   * grid size; then the draw's wire color (F6).
   */
  StorageVectorBuffer<float4> draw_data_buf_ = {"sharit_sculpt_draw_data"};
  StorageBuffer<float4> dummy_face_normal_buf_ = {"sharit_sculpt_dummy_face_normals"};
  /** Read as `uint` (packed RGBA8); one `uint4` for the buffer's 16-byte alignment. */
  StorageBuffer<uint4> dummy_face_set_tri_buf_ = {"sharit_sculpt_dummy_face_set_tris"};
  /** F6: read as `uint` (each triangle's face-edge bits); one `uint4` for the alignment. */
  StorageBuffer<uint4> dummy_wire_edge_buf_ = {"sharit_sculpt_dummy_wire_edges"};

  /** The overlay's sculpt mask and face set options (S2; `overlay_sculpt.hh`). */
  bool show_mask_ = false;
  bool show_face_sets_ = false;

  Texture matcap_tx_ = {"sharit_sculpt_matcap"};
  std::string matcap_name_;
  std::string matcap_working_space_;
  bool matcap_flip_ = false;
  float matcap_specular_ = 0.0f;

  View3DShading shading_ = {};
  DRWState cull_state_ = DRW_STATE_NO_DRAW;

  Framebuffer surface_fb_ = {"sharit_sculpt_surface_fb"};

  /**
   * S3: color and depth multisampled in tile memory (memoryless), resolved into the viewport's
   * color and depth at the end of the pass, on every frame, still or moving (no TAA or SMAA).
   * Depth is still stored (resolved): the cursor, gizmos and other tools read it.
   */
  gpu::Texture *msaa_color_tx_ = nullptr;
  gpu::Texture *msaa_depth_tx_ = nullptr;
  int msaa_samples_ = 1;
  int msaa_tx_samples_ = 0;
  Framebuffer msaa_fb_ = {"sharit_sculpt_msaa_fb"};

  /**
   * The samples this frame draws with: #msaa_samples_ on still frames, 1 on moving ones (the view
   * changed, a stroke runs, or an undo step was pushed, undone or redone since the last frame),
   * as Workbench's anti-aliasing restarts on every moving frame. A moving frame asks for one more
   * frame (the settle frame), so the image left on screen is the anti-aliased one.
   */
  int frame_msaa_ = 1;
  /** This (moving) frame asked for a settle frame. */
  bool frame_settle_requested_ = false;
  /** F6: this frame draws the wireframe overlay's wires in the surface pass. */
  bool wires_ = false;
  /** F6: the theme's wire color this frame (scene-linear). */
  float3 wire_theme_rgb_ = float3(0.0f);
  bool have_last_frame_ = false;
  float4x4 last_persmat_ = float4x4::identity();
  const void *last_undo_step_ = nullptr;

  /**
   * SHARiT's own frame (F2): its target this frame (set at sync), depth and frame-buffer. Depth
   * (and the multisampled color) per sample count: [0] without MSAA, [1] with #msaa_samples_.
   */
  gpu::Texture *frame_target_ = nullptr;
  /** F3: the frame's damage since the last frame SHARiT's frame drew. */
  sharit_frame::DamageTracker frame_damage_;
  /**
   * F3 ("Redraw only what changed"): how this frame is drawn (#frame_plan).
   * - Direct: everything straight into the target, the paint cursors in the same pass. Frames
   *   whose view changed, and whatever the kept image doesn't cover.
   * - KeepFull: the scene (no paint cursors) into the kept image, then the kept image and the
   *   paint cursors into the target (#keep_present).
   * - KeepPartial: only #frame_rect_ of the scene changed: that rectangle drawn again into the
   *   kept image (loaded, scissored, only the sculpt nodes it shows), then #keep_present. Frames
   *   without MSAA only (after a dab, an undo, a redo); `sharit_frame_whole_` "on" switches
   *   these off (every changed frame draws the whole scene: the control).
   * - KeepNone: nothing of the scene changed since the kept image was drawn: only #keep_present.
   */
  enum class FrameMode { Direct, KeepFull, KeepPartial, KeepNone };
  FrameMode frame_mode_ = FrameMode::Direct;
  /** KeepPartial: the rectangle in the target's pixels (rows from the top), and the frustum that
   * shows it, for the sculpt batches (#sharit_sculpt_cull_planes_set). */
  rcti frame_rect_ = {0, 0, 0, 0};
  View frame_cull_view_ = {"sharit_frame_cull_view"};
  std::array<float4, 6> frame_cull_planes_ = {};
  /**
   * The kept image: the last frame's display values without the paint cursors, the target's size
   * and format; and, when the paint cursor asked for it, the mesh's depth with it (what the
   * frame's pass has as its depth color, 1 where no mesh). #keep_lowq_: drawn without MSAA while
   * still frames have it, so the next still frame draws it again.
   */
  gpu::Texture *keep_tx_ = nullptr;
  gpu::Texture *keep_depth_tx_ = nullptr;
  /** Stands in for the overlay layer in #keep_present's pass, so the depth keeps its slot. */
  gpu::Texture *keep_dummy_tx_ = nullptr;
  bool keep_valid_ = false;
  bool keep_depth_valid_ = false;
  bool keep_lowq_ = false;
  uint64_t keep_epoch_ = 0;
  /** A frame was planned (the damage taken) and hasn't been drawn: if it never is, what it would
   * have drawn is missing from the kept image. */
  bool keep_plan_pending_ = false;
  Framebuffer keep_fb_ = {"sharit_frame_keep_fb"};
  Framebuffer keep_overlay_fb_ = {"sharit_frame_keep_overlay_fb"};
  Framebuffer keep_present_fb_ = {"sharit_frame_keep_present_fb"};
  Framebuffer keep_present_depth_fb_ = {"sharit_frame_keep_present_depth_fb"};
  PassSimple keep_present_ps_ = {"SHARiT Frame Keep Present"};
  /** The background as #frame_background_sync gave it to its shader (for #frame_settings_hash). */
  float4 frame_bg_high_ = float4(0.0f);
  float4 frame_bg_low_ = float4(0.0f);
  int frame_bg_type_ = 0;
  /** #frame_scene_hash, per depsgraph update. */
  uint64_t scene_hash_ = 0;
  uint64_t scene_hash_update_ = uint64_t(-1);
  const Depsgraph *scene_hash_depsgraph_ = nullptr;
  int scene_hash_color_type_ = -1;
  gpu::Texture *frame_depth_tx_[2] = {nullptr, nullptr};
  /** The display's default view is the sRGB curve (#frame_display_check), and whether it's HDR. */
  bool frame_display_ok_ = false;
  bool frame_display_hdr_ = false;
  std::string frame_display_key_;
  gpu::Texture *frame_color_tx_ = nullptr;
  int frame_samples_[2] = {0, 0};
  Framebuffer frame_fb_ = {"sharit_frame_fb"};
  PassSimple frame_background_ps_ = {"SHARiT Frame Background"};
  /**
   * F2 step 5 (#draw_frame): the overlay layer (the grid) and, when the overlay hook asks, the
   * mesh's depth as a color the hook reads (`sharit_frame_overlay.hh`), both in tile memory per
   * sample count like the depth; the frame keeps its two attachments when neither is used.
   * Overlay draws use the frame's view flipped in Y.
   */
  gpu::Texture *frame_overlay_tx_[2] = {nullptr, nullptr};
  gpu::Texture *frame_depth_color_tx_[2] = {nullptr, nullptr};
  Framebuffer frame_overlay_fb_ = {"sharit_frame_overlay_fb"};
  PassSimple frame_layer_ps_ = {"SHARiT Frame Overlay Layer"};
  PassSimple frame_merge_ps_ = {"SHARiT Frame Merge"};
  PassSimple frame_hook_ps_ = {"SHARiT Frame Overlay Hook"};
  View frame_overlay_view_ = {"sharit_frame_overlay_view"};
  sharit_frame::FrameGrid frame_grid_;
  /** This frame: the grid drew into the layer; the hook drew; the hook reads the depth. */
  bool frame_layer_used_ = false;
  bool frame_hook_used_ = false;
  bool frame_depth_wanted_ = false;
  Framebuffer clear_in_front_fb_ = {"sharit_sculpt_clear_in_front_fb"};

  /** For #DRW_cache_object_surface_material_get (never read). */
  Vector<GPUMaterial *> dummy_gpu_materials_ = {1, nullptr, {}};

 public:
  ~Instance() override
  {
    GPU_TEXTURE_FREE_SAFE(msaa_color_tx_);
    GPU_TEXTURE_FREE_SAFE(msaa_depth_tx_);
    GPU_TEXTURE_FREE_SAFE(frame_depth_tx_[0]);
    GPU_TEXTURE_FREE_SAFE(frame_depth_tx_[1]);
    GPU_TEXTURE_FREE_SAFE(frame_color_tx_);
    GPU_TEXTURE_FREE_SAFE(keep_tx_);
    GPU_TEXTURE_FREE_SAFE(keep_depth_tx_);
    GPU_TEXTURE_FREE_SAFE(keep_dummy_tx_);
    for (int i : IndexRange(2)) {
      GPU_TEXTURE_FREE_SAFE(frame_overlay_tx_[i]);
      GPU_TEXTURE_FREE_SAFE(frame_depth_color_tx_[i]);
    }
  }

  StringRefNull name_get() final
  {
    return "-=S=- Sculpt";
  }

  void init() final
  {
    draw_ctx_ = DRW_context_get();
    shading_ = draw_ctx_->v3d->shading;
    cull_state_ = (shading_.flag & V3D_SHADING_BACKFACE_CULLING) ? DRW_STATE_CULL_BACK :
                                                                    DRW_STATE_NO_DRAW;
    matcap_flip_ = (shading_.flag & V3D_SHADING_MATCAP_FLIP_X) != 0;

    StudioLight *studio_light = BKE_studiolight_find(shading_.matcap, STUDIOLIGHT_TYPE_MATCAP);
    const StringRefNull working_space = IMB_colormanagement_working_space_get();
    if (studio_light &&
        (studio_light->name != matcap_name_ || working_space != matcap_working_space_))
    {
      if (matcap_texture_make(matcap_tx_, *studio_light)) {
        matcap_name_ = studio_light->name;
        matcap_working_space_ = working_space;
      }
    }
    if (!matcap_tx_.is_valid()) {
      matcap_tx_.ensure_2d_array(
          gpu::TextureFormat::SFLOAT_16_16_16_16, int2(1), 1, GPU_TEXTURE_USAGE_SHADER_READ);
    }
    /* As Workbench's `use_specular`. */
    matcap_specular_ = (studio_light && (shading_.flag & V3D_SHADING_SPECULAR_HIGHLIGHT) &&
                        (studio_light->flag & STUDIOLIGHT_SPECULAR_HIGHLIGHT_PASS)) ?
                           1.0f :
                           0.0f;

    dummy_face_normal_buf_.push_update();
    dummy_face_set_tri_buf_.push_update();
    dummy_wire_edge_buf_.push_update();

    /* As `overlay::Sculpts::begin_sync`: nothing while overlays are hidden. */
    const View3D &v3d = *draw_ctx_->v3d;
    const bool overlays = (v3d.flag2 & V3D_HIDE_OVERLAYS) == 0 && !tints_off();
    show_mask_ = overlays && (v3d.overlay.flag & V3D_OVERLAY_SCULPT_SHOW_MASK);
    show_face_sets_ = overlays && (v3d.overlay.flag & V3D_OVERLAY_SCULPT_SHOW_FACE_SETS);

    /* 4x on still frames (no TAA or SMAA; moving frames: #frame_msaa_update), since the mask and
     * face-set tints are drawn in this pass (S2). `sharit_sculpt_msaa_off_` (none) and
     * `sharit_sculpt_msaa8_` (8x) are for measuring. */
    int wanted = 4;
#ifdef WITH_APPLE_CROSSPLATFORM
    if (SHARIT_DEV_SWITCH("sharit_sculpt_msaa_off_")) {
      wanted = 1;
    }
    else if (SHARIT_DEV_SWITCH("sharit_sculpt_msaa8_")) {
      wanted = 8;
    }
#endif
    msaa_samples_ = GPU_sharit_msaa_samples_supported(wanted);
    this->frame_msaa_update();
  }

  /** The active undo step (it changes when a stroke ends, and on undo and redo). */
  const void *undo_step_active() const
  {
    const bContext *C = draw_ctx_->evil_C;
    const wmWindowManager *wm = C ? CTX_wm_manager(C) : nullptr;
    const UndoStack *ustack = wm ? wm->runtime->undo_stack : nullptr;
    return ustack ? ustack->step_active : nullptr;
  }

  /** #frame_msaa_ for this frame, and the settle frame after a moving one. */
  void frame_msaa_update()
  {
    const RegionView3D *rv3d = draw_ctx_->rv3d;
    const float4x4 persmat = rv3d ? float4x4(rv3d->persmat) : float4x4::identity();
    const void *undo_step = this->undo_step_active();
    const bool painting = rv3d && (rv3d->rflag & RV3D_PAINTING);
    const bool moving = painting || (have_last_frame_ && (persmat != last_persmat_ ||
                                                          undo_step != last_undo_step_));
    have_last_frame_ = true;
    last_persmat_ = persmat;
    last_undo_step_ = undo_step;
    frame_msaa_ = msaa_samples_;
    frame_settle_requested_ = false;
#ifdef WITH_APPLE_CROSSPLATFORM
    /* `sharit_sculpt_msaa_always_`: moving frames anti-aliased too (for measuring). */
    if (moving && msaa_samples_ > 1 && !SHARIT_DEV_SWITCH("sharit_sculpt_msaa_always_")) {
      frame_msaa_ = 1;
      /* `sharit_sculpt_settle_off_`: no settle frame (for testing that the check can fail). */
      if (!SHARIT_DEV_SWITCH("sharit_sculpt_settle_off_")) {
        DRW_viewport_request_redraw();
        frame_settle_requested_ = true;
      }
    }
#endif
  }

  /** The multisampled targets, made again when the viewport's size or the sample count change. */
  bool msaa_ensure(gpu::Texture *color, gpu::Texture *depth)
  {
    const int2 size = int2(GPU_texture_width(color), GPU_texture_height(color));
    if (msaa_color_tx_ && (msaa_tx_samples_ != msaa_samples_ ||
                           GPU_texture_width(msaa_color_tx_) != size.x ||
                           GPU_texture_height(msaa_color_tx_) != size.y))
    {
      GPU_TEXTURE_FREE_SAFE(msaa_color_tx_);
      GPU_TEXTURE_FREE_SAFE(msaa_depth_tx_);
    }
    if (msaa_color_tx_ == nullptr) {
      const eGPUTextureUsage usage = GPU_TEXTURE_USAGE_ATTACHMENT | GPU_TEXTURE_USAGE_MEMORYLESS;
      msaa_color_tx_ = GPU_sharit_texture_create_2d_msaa(
          "sharit_sculpt_msaa_color", size.x, size.y, GPU_texture_format(color), usage,
          msaa_samples_);
      msaa_depth_tx_ = GPU_sharit_texture_create_2d_msaa(
          "sharit_sculpt_msaa_depth", size.x, size.y, GPU_texture_format(depth), usage,
          msaa_samples_);
      msaa_tx_samples_ = msaa_samples_;
    }
    return msaa_color_tx_ && msaa_depth_tx_;
  }

  void begin_sync() final
  {
    draw_data_buf_.clear_and_trim();
    buffer_subs_.clear();

    surface_ps_.init();
    surface_ps_.use_custom_ids = true;
    /* SHARiT's own frame (F2) writes the drawable, flipped in Y: the winding turns around. */
    frame_target_ = sharit_frame::target_get();
    const DRWState cull = (frame_target_ && cull_state_ == DRW_STATE_CULL_BACK) ?
                              DRW_STATE_CULL_FRONT :
                              cull_state_;
    surface_ps_.state_set(DRW_STATE_WRITE_COLOR | DRW_STATE_WRITE_DEPTH |
                          DRW_STATE_DEPTH_LESS_EQUAL | cull);
    surface_ps_.bind_ssbo(SS_DRAW_DATA_SLOT, &draw_data_buf_);
    surface_ps_.bind_ssbo(SS_FACE_NORMAL_SLOT, &dummy_face_normal_buf_);
    surface_ps_.bind_ssbo(SS_FACE_SET_TRI_SLOT, &dummy_face_set_tri_buf_);
    surface_ps_.bind_ssbo(SS_WIRE_EDGE_SLOT, &dummy_wire_edge_buf_);
    surface_ps_.bind_texture(SS_MATCAP_SLOT, matcap_tx_);
    if (frame_target_) {
      this->frame_display_check();
      this->frame_background_sync();
      this->frame_overlay_sync();
      this->frame_plan();
    }
    else {
      /* A frame on Blender's path: the next frame of SHARiT's is compared with nothing. */
      frame_damage_.invalidate();
      keep_valid_ = false;
    }
    surface_sub_ = &surface_ps_.sub("Surface");
    shader_ok_ = false;
    /* SHARiT's own frame (F2) writes the drawable: display values. */
    /* F6: the wireframe overlay's wires, in this pass (the engine is only asked to draw a view
     * with them when it can: #wires_in_pass). */
    const View3D &v3d_wires = *draw_ctx_->v3d;
    wires_ = frame_target_ && (v3d_wires.flag2 & V3D_HIDE_OVERLAYS) == 0 &&
             (v3d_wires.overlay.flag & V3D_OVERLAY_WIREFRAMES);
    gpu::StaticShader &surface = !frame_target_ ? ShaderCache::get().surface :
                                 wires_ ? (frame_depth_wanted_ ?
                                               ShaderCache::get().surface_display_depth_wires :
                                               ShaderCache::get().surface_display_wires) :
                                 frame_depth_wanted_ ? ShaderCache::get().surface_display_depth :
                                                       ShaderCache::get().surface_display;
    if (gpu::Shader *shader = surface.get()) {
      /* Push constants are looked up in the shader set before them. */
      surface_sub_->shader_set(shader);
      surface_sub_->push_constant("matcap_flip", matcap_flip_);
      surface_sub_->push_constant("matcap_specular", matcap_specular_);
      const View3D &v3d = *draw_ctx_->v3d;
      surface_sub_->push_constant("mask_opacity",
                                  show_mask_ ? v3d.overlay.sculpt_mode_mask_opacity : 0.0f);
      surface_sub_->push_constant(
          "face_sets_opacity", show_face_sets_ ? v3d.overlay.sculpt_mode_face_sets_opacity : 0.0f);
      if (frame_target_) {
        surface_sub_->push_constant("display_clamp", !frame_display_hdr_);
      }
#ifdef WITH_APPLE_CROSSPLATFORM
      /* Measurement only: see the shader's `flat_test`. */
      surface_sub_->push_constant("flat_test", SHARIT_DEV_SWITCH("sharit_sculpt_flat_test_"));
#else
      surface_sub_->push_constant("flat_test", false);
#endif
      if (wires_) {
        /* As the Overlay engine's wires in a paint mode with the theme's wire color
         * (`overlay_wireframe_vert.glsl`: not colored by selection, facing 0): the theme's wire
         * color at the overlay's opacity. */
        float4 wire_color;
        ui::theme::get_color_4fv(TH_WIRE, wire_color);
        srgb_to_linearrgb_v3_v3(wire_color, wire_color);
        wire_theme_rgb_ = wire_color.xyz();
        wire_color.w = v3d.overlay.wireframe_opacity;
        float3 wire_back;
        ui::theme::get_color_3fv(TH_BACK, wire_back);
        srgb_to_linearrgb_v3_v3(wire_back, wire_back);
        surface_sub_->push_constant("wire_color", wire_color);
        surface_sub_->push_constant("wire_back", wire_back);
        surface_sub_->push_constant(
            "wire_smooth", (U.gpu_flag & USER_GPU_FLAG_OVERLAY_SMOOTH_WIRE) ? 1.0f : 0.0f);
        surface_sub_->push_constant("wire_kernel", U.pixelsize * 0.5f - 0.5f);
      }
      shader_ok_ = true;
    }
  }

  /** Base color as Workbench gives it (`Instance::get_material`). */
  float3 base_color_get(Object &ob, const int slot)
  {
    switch (shading_.color_type) {
      case V3D_SHADING_OBJECT_COLOR:
        return workbench::Material(ob).base_color;
      case V3D_SHADING_RANDOM_COLOR:
        return workbench::Material(ob, true).base_color;
      case V3D_SHADING_SINGLE_COLOR:
        return workbench::Material(float3(shading_.single_color)).base_color;
      case V3D_SHADING_MATERIAL_COLOR:
      default:
        if (Material *mat = BKE_object_material_get_eval(&ob, slot + 1)) {
          return workbench::Material(*mat).base_color;
        }
        return workbench::Material(*BKE_material_default_empty()).base_color;
    }
  }

  void draw_surface(gpu::Batch *batch,
                    ResourceHandleRange handle,
                    const float3 &color,
                    const bool flat_normals,
                    gpu::VertBuf *face_normals = nullptr,
                    const int first_normal_tri = 0,
                    const int first_tri = 0,
                    const int tint_mode = SS_TINT_NONE,
                    gpu::StorageBuf *face_set_tris = nullptr,
                    const int wire_mode = SS_WIRE_NONE,
                    const int grid_size = 0,
                    gpu::StorageBuf *wire_edge_tris = nullptr,
                    const float3 wire_rgb = float3(0.0f))
  {
    if (!shader_ok_) {
      return;
    }
    /* Indices are stored as bits plus 0x40000000 (a normal float, never flushed). */
    const auto index_bits = [](const int index) {
      const uint32_t bits = 0x40000000u + uint32_t(index);
      float value;
      memcpy(&value, &bits, sizeof(bits));
      return value;
    };
    const uint32_t custom_id_index = uint32_t(draw_data_buf_.size() / 3);
    draw_data_buf_.append(float4(color, face_normals ? index_bits(first_normal_tri) : 0.0f));
    draw_data_buf_.append(
        float4(index_bits(first_tri),
               index_bits(tint_mode),
               index_bits(wire_mode),
               index_bits(grid_size)));
    draw_data_buf_.append(float4(wire_rgb, 0.0f));
    uint32_t custom_id = custom_id_index;
    if (face_normals) {
      custom_id |= SS_FACE_NORMAL_FLAG;
    }
    else if (flat_normals) {
      custom_id |= SS_FLAT_NORMAL_FLAG;
    }

    PassMain::Sub *sub = surface_sub_;
    if (face_normals || face_set_tris || wire_edge_tris) {
      sub = buffer_subs_.lookup_or_add_cb({face_normals, {face_set_tris, wire_edge_tris}}, [&]() {
        PassMain::Sub *buffer_sub = &surface_sub_->sub("Per Triangle");
        if (face_normals) {
          buffer_sub->bind_ssbo(SS_FACE_NORMAL_SLOT, face_normals);
        }
        if (face_set_tris) {
          buffer_sub->bind_ssbo(SS_FACE_SET_TRI_SLOT, face_set_tris);
        }
        if (wire_edge_tris) {
          buffer_sub->bind_ssbo(SS_WIRE_EDGE_SLOT, wire_edge_tris);
        }
        return buffer_sub;
      });
    }
    sub->draw(batch, handle, custom_id);
  }

  /**
   * F6: an object's wire color as the Overlay engine's in a paint mode (`overlay_wireframe_vert.glsl`,
   * wires without normals, so its facing mix leaves the rim color): the theme's wire color, the
   * object's color halved, or a random color from the object's random number (scene-linear).
   */
  float3 wire_color_get(const ObjectRef &ob_ref) const
  {
    const View3D &v3d = *draw_ctx_->v3d;
    switch (v3d.shading.wire_color_type) {
      case V3D_SHADING_OBJECT_COLOR:
        return float3(ob_ref.object->color) * 0.5f;
      case V3D_SHADING_RANDOM_COLOR: {
        float3 rgb;
        hsv_to_rgb(ob_ref.random(0), 0.75f, 0.8f, &rgb.x, &rgb.y, &rgb.z);
        return rgb;
      }
      default:
        return wire_theme_rgb_;
    }
  }

  void sculpt_sync(Manager &manager, ObjectRef &ob_ref)
  {
    Object &ob = *ob_ref.object;
    const ResourceHandleRange handle = manager.unique_handle_for_sculpt(ob_ref);
    const bool flat_from_derivatives = pbvh_grids_flat_from_derivatives(ob);
    const SculptBatchFeature tints = this->sculpt_tints_get(ob);
    /* F3: a partial frame draws the nodes its rectangle shows. */
    if (frame_target_ && frame_mode_ == FrameMode::KeepPartial) {
      sharit_sculpt_cull_planes_set(&frame_cull_planes_);
    }
    /* F6: the wires follow the grids' quads (multires), the quads' triangles (dense meshes,
     * #wires_in_pass checked they are all quads split the usual way) or every triangle edge
     * (dynamic topology). */
    int grid_size = 0;
    int wire_mode = SS_WIRE_NONE;
    if (wires_) {
      const Object &ob_orig = *DEG_get_original(&ob);
      const bke::pbvh::Tree *tree = bke::object::pbvh_get(ob_orig);
      const SculptSession *ss = ob_orig.runtime->sculpt_session;
      if (tree != nullptr && tree->type() == bke::pbvh::Type::Grids && ss && ss->subdiv_ccg) {
        grid_size = ss->subdiv_ccg->grid_size;
        wire_mode = SS_WIRE_GRID_QUADS;
      }
      else if (tree != nullptr && tree->type() == bke::pbvh::Type::Mesh) {
        wire_mode = mesh_all_quads_split_02(DRW_object_get_data_for_drawing<Mesh>(ob_orig)) ?
                        SS_WIRE_TRI_QUADS :
                        SS_WIRE_TRI_MASK;
      }
      else if (tree != nullptr && tree->type() == bke::pbvh::Type::BMesh) {
        wire_mode = SS_WIRE_TRIS;
      }
    }
    /* Dense meshes' coarse level while the view moves (F4) isn't made of the faces' triangles:
     * not with wires. */
    sharit_sculpt_lod_block_set(ELEM(wire_mode, SS_WIRE_TRI_QUADS, SS_WIRE_TRI_MASK));
    /* Triangles or n-gons: each triangle's face-edge bits (`ensure_direct_wire_edge_tris`). */
    sharit_sculpt_wire_edges_set(wire_mode == SS_WIRE_TRI_MASK);
    Vector<SculptBatch> batches = sculpt_batches_get(&ob, tints);
    sharit_sculpt_cull_planes_set(nullptr);
    sharit_sculpt_lod_block_set(false);
    sharit_sculpt_wire_edges_set(false);
    for (SculptBatch &batch : batches) {
      const int tint_mode = tints == SCULPT_BATCH_DEFAULT ? SS_TINT_NONE :
                            batch.face_set_tri_colors     ? SS_TINT_TRIANGLE :
                                                            SS_TINT_VERTEX;
      this->draw_surface(batch.batch,
                         handle,
                         this->base_color_get(ob, batch.material_slot),
                         flat_from_derivatives || batch.flat_normals,
                         batch.face_normals,
                         batch.first_normal_tri,
                         batch.first_tri,
                         tint_mode,
                         tint_mode == SS_TINT_TRIANGLE ? batch.face_set_tri_colors : nullptr,
                         /* Without the bits (a run not made from the mesh's triangles), no wires. */
                         (wire_mode == SS_WIRE_TRI_MASK && batch.wire_edge_tris == nullptr) ?
                             SS_WIRE_NONE :
                             wire_mode,
                         grid_size,
                         batch.wire_edge_tris,
                         this->wire_color_get(ob_ref));
    }
  }

  /**
   * The tints the sculpted object gets, from the same batches and in the same cases as the
   * overlay's `SculptMaskAndFaceSet` pass, which leaves this object to the engine
   * (#tints_in_engine). Dynamic topology keeps the overlay.
   */
  SculptBatchFeature sculpt_tints_get(Object &ob)
  {
    if (!show_mask_ && !show_face_sets_) {
      return SCULPT_BATCH_DEFAULT;
    }
    const SculptSession *ss = ob.runtime->sculpt_session;
    const bke::pbvh::Tree *pbvh = ss ? bke::object::pbvh_get(ob) : nullptr;
    const Object *object_orig = DEG_get_original(&ob);
    if (pbvh == nullptr || object_orig == nullptr) {
      return SCULPT_BATCH_DEFAULT;
    }
    const Mesh &mesh = DRW_object_get_data_for_drawing<Mesh>(*object_orig);
    switch (pbvh->type()) {
      case bke::pbvh::Type::Mesh:
        if (!mesh.attributes().contains(".sculpt_face_set") &&
            !mesh.attributes().contains(".sculpt_mask"))
        {
          return SCULPT_BATCH_DEFAULT;
        }
        break;
      case bke::pbvh::Type::Grids:
        if (ss->subdiv_ccg->masks.is_empty() && !mesh.attributes().contains(".sculpt_face_set"))
        {
          return SCULPT_BATCH_DEFAULT;
        }
        break;
      case bke::pbvh::Type::BMesh:
        return SCULPT_BATCH_DEFAULT;
    }
    return (show_face_sets_ ? SCULPT_BATCH_FACE_SET : SCULPT_BATCH_DEFAULT) |
           (show_mask_ ? SCULPT_BATCH_MASK : SCULPT_BATCH_DEFAULT);
  }

  void mesh_sync(Manager &manager, ObjectRef &ob_ref)
  {
    Object &ob = *ob_ref.object;
    const ResourceHandleRange handle = manager.unique_handle(ob_ref);
    if (shading_.color_type == V3D_SHADING_MATERIAL_COLOR) {
      const int material_count = BKE_object_material_used_with_fallback_eval(ob);
      if (material_count > dummy_gpu_materials_.size()) {
        dummy_gpu_materials_.resize(material_count, nullptr);
      }
      const Span<gpu::Batch *> batches = DRW_cache_object_surface_material_get(
          &ob, dummy_gpu_materials_.as_span().slice(IndexRange(material_count)));
      for (const int slot : batches.index_range()) {
        if (batches[slot]) {
          this->draw_surface(batches[slot], handle, this->base_color_get(ob, slot), false);
        }
      }
    }
    else if (gpu::Batch *batch = DRW_cache_object_surface_get(&ob)) {
      this->draw_surface(batch, handle, this->base_color_get(ob, 0), false);
    }
  }

  void object_sync(ObjectRef &ob_ref, Manager &manager) final
  {
    Object *ob = ob_ref.object;
    if (!DRW_object_is_renderable(ob) ||
        !(DRW_object_visibility_in_active_context(ob) & OB_VISIBLE_SELF) || ob->dt < OB_SOLID)
    {
      return;
    }
    if (BKE_sculptsession_use_pbvh_draw(ob, draw_ctx_->rv3d)) {
      this->sculpt_sync(manager, ob_ref);
    }
    else if (ob->type == OB_MESH) {
      this->mesh_sync(manager, ob_ref);
    }
  }

  void end_sync() final
  {
    draw_data_buf_.push_update();
  }

  /** FNV-1a over \a len bytes, continuing \a hash. */
  static void hash_mix(uint64_t &hash, const void *data, const size_t len)
  {
    const uint8_t *bytes = static_cast<const uint8_t *>(data);
    for (size_t i = 0; i < len; i++) {
      hash = (hash ^ bytes[i]) * 1099511628211ull;
    }
  }

  /**
   * F3: the scene's objects as far as they change the picture: which ones, where, their draw type
   * and colors, and when the depsgraph last changed their transform, geometry and shading. The
   * sculpted object's shading updates are left out (every dab is one: its changes come as damage,
   * `sharit_frame_damage.hh`). Kept per depsgraph update.
   */
  uint64_t frame_scene_hash(const Object *obact_orig)
  {
    const Depsgraph *depsgraph = draw_ctx_->depsgraph;
    const uint64_t update = DEG_get_update_count(depsgraph);
    const int color_type = shading_.color_type;
    if (depsgraph == scene_hash_depsgraph_ && update == scene_hash_update_ &&
        color_type == scene_hash_color_type_)
    {
      return scene_hash_;
    }
    uint64_t hash = 1469598103934665603ull;
    DEGObjectIterSettings deg_iter_settings = {nullptr};
    deg_iter_settings.depsgraph = const_cast<Depsgraph *>(depsgraph);
    deg_iter_settings.flags = DEG_OBJECT_ITER_FOR_RENDER_ENGINE_FLAGS;
    DEG_OBJECT_ITER_BEGIN (&deg_iter_settings, ob) {
      const Object *orig = DEG_get_original(ob);
      hash_mix(hash, &orig, sizeof(orig));
      const float4x4 &object_to_world = ob->object_to_world();
      hash_mix(hash, &object_to_world, sizeof(object_to_world));
      const int state[4] = {int(ob->type),
                            int(ob->dt),
                            int(ob->dtx),
                            int(BKE_object_visibility(ob, DEG_get_mode(depsgraph)))};
      hash_mix(hash, state, sizeof(state));
      hash_mix(hash, ob->color, sizeof(ob->color));
      const bke::ObjectRuntime &runtime = *ob->runtime;
      const uint64_t updates[3] = {runtime.last_update_transform,
                                   runtime.last_update_geometry,
                                   orig == obact_orig ? 0 : runtime.last_update_shading};
      hash_mix(hash, updates, sizeof(updates));
      if (ob->type == OB_MESH && color_type == V3D_SHADING_MATERIAL_COLOR) {
        const int count = BKE_object_material_used_with_fallback_eval(*ob);
        for (int slot = 0; slot < count; slot++) {
          if (const Material *mat = BKE_object_material_get_eval(ob, slot + 1)) {
            const float color[4] = {mat->r, mat->g, mat->b, mat->a};
            hash_mix(hash, color, sizeof(color));
          }
        }
      }
    }
    DEG_OBJECT_ITER_END;
    scene_hash_ = hash;
    scene_hash_update_ = update;
    scene_hash_depsgraph_ = depsgraph;
    scene_hash_color_type_ = color_type;
    return hash;
  }

  /**
   * F3: everything that changes the frame's picture besides the view, the frame's size and the
   * sculpted object's own edits (those the damage tracker follows): the shading and overlay
   * settings, the matcap, the display, the background, the grid, the tints and the other objects.
   */
  uint64_t frame_settings_hash(Object &ob_orig)
  {
    const View3D *v3d = draw_ctx_->v3d;
    uint64_t hash = 1469598103934665603ull;
    hash_mix(hash, &v3d->shading, sizeof(v3d->shading));
    hash_mix(hash, &v3d->overlay, sizeof(v3d->overlay));
    hash_mix(hash, &v3d->flag2, sizeof(v3d->flag2));
    hash_mix(hash, &v3d->gridflag, sizeof(v3d->gridflag));
    hash_mix(hash, matcap_name_.data(), matcap_name_.size());
    hash_mix(hash, matcap_working_space_.data(), matcap_working_space_.size());
    hash_mix(hash, frame_display_key_.data(), frame_display_key_.size());
    hash_mix(hash, &frame_bg_high_, sizeof(frame_bg_high_));
    hash_mix(hash, &frame_bg_low_, sizeof(frame_bg_low_));
    const float values[2] = {matcap_specular_, U.pixelsize};
    hash_mix(hash, values, sizeof(values));
    /* The coarser level of detail while the view moves (`draw_sculpt.cc`, the same test): the
     * frame after is drawn at full detail again. */
    const RegionView3D *rv3d = draw_ctx_->rv3d;
    const bool navigating = rv3d && ((rv3d->rflag & RV3D_NAVIGATING) ||
                                     SHARIT_DEV_SWITCH("force_navigating_") ||
                                     sharit_view_motion_moved(rv3d));
    const int state[11] = {frame_bg_type_,
                           int(navigating),
                           int(matcap_flip_),
                           int(frame_display_hdr_),
                           int(show_mask_),
                           int(show_face_sets_),
                           int(this->sculpt_tints_get(ob_orig)),
                           msaa_samples_,
                           int(frame_layer_used_),
                           int(tints_off()),
                           int(cull_state_)};
    hash_mix(hash, state, sizeof(state));
    if (frame_layer_used_) {
      const uint64_t grid = frame_grid_.state_hash();
      hash_mix(hash, &grid, sizeof(grid));
    }
    const uint64_t scene = this->frame_scene_hash(&ob_orig);
    hash_mix(hash, &scene, sizeof(scene));
    return hash;
  }

  /** F3: the kept image (and, when \a depth, its depth) for a target of \a size. */
  bool keep_ensure(const int2 size, const gpu::TextureFormat format, const bool depth)
  {
    if (keep_tx_ && (GPU_texture_width(keep_tx_) != size.x ||
                     GPU_texture_height(keep_tx_) != size.y ||
                     GPU_texture_format(keep_tx_) != format))
    {
      GPU_TEXTURE_FREE_SAFE(keep_tx_);
      GPU_TEXTURE_FREE_SAFE(keep_depth_tx_);
      GPU_TEXTURE_FREE_SAFE(keep_dummy_tx_);
    }
    const eGPUTextureUsage usage = GPU_TEXTURE_USAGE_ATTACHMENT | GPU_TEXTURE_USAGE_SHADER_READ;
    if (keep_tx_ == nullptr) {
      keep_valid_ = false;
      keep_depth_valid_ = false;
      keep_tx_ = GPU_texture_create_2d("sharit_frame_keep", size.x, size.y, 1, format, usage,
                                       nullptr);
    }
    if (depth && keep_tx_ && keep_depth_tx_ == nullptr) {
      keep_depth_valid_ = false;
      keep_depth_tx_ = GPU_texture_create_2d("sharit_frame_keep_depth",
                                             size.x,
                                             size.y,
                                             1,
                                             gpu::TextureFormat::SFLOAT_32,
                                             usage,
                                             nullptr);
      keep_dummy_tx_ = GPU_sharit_texture_create_2d_msaa(
          "sharit_frame_keep_dummy",
          size.x,
          size.y,
          gpu::TextureFormat::SFLOAT_16_16_16_16,
          GPU_TEXTURE_USAGE_ATTACHMENT | GPU_TEXTURE_USAGE_MEMORYLESS,
          1);
    }
    return keep_tx_ && (!depth || (keep_depth_tx_ && keep_dummy_tx_));
  }

  /**
   * F3 ("Redraw only what changed"): how this frame is drawn (#FrameMode), from what changed
   * since the last frame of SHARiT's. `sharit_frame_keep_off_` "on" draws every frame directly
   * (the control); `sharit_frame_damage_log_` "on" logs each frame's damage and plan.
   */
  void frame_plan()
  {
    frame_mode_ = FrameMode::Direct;
    if (keep_plan_pending_) {
      keep_valid_ = false;
    }
    keep_plan_pending_ = true;
    const bool wake = sharit_frame::wake_take();
    const Object *obact = draw_ctx_->obact;
    const RegionView3D *rv3d = draw_ctx_->rv3d;
    const View3D *v3d = draw_ctx_->v3d;
    const int2 size(GPU_texture_width(frame_target_), GPU_texture_height(frame_target_));
    const bool log = sharit_frame::damage_log_enabled();
    const char *off = nullptr;
    if (SHARIT_DEV_SWITCH("sharit_frame_keep_off_")) {
      off = "direct (the kept image is switched off)";
    }
    else if (obact == nullptr || rv3d == nullptr || v3d == nullptr) {
      off = "direct (no object or view)";
    }
    else if (frame_hook_used_) {
      /* The hook's draws test the frame's depth, which the kept image's pass doesn't have. */
      off = "direct (overlay hook)";
    }
    else if (!frame_display_ok_ || ShaderCache::get().frame_keep.get() == nullptr) {
      off = "direct (display or shader)";
    }
    if (off) {
      frame_damage_.invalidate();
      keep_valid_ = false;
      if (log) {
        sharit_frame::damage_log(sharit_frame::FrameDamage(), size, off);
      }
      return;
    }

    Object &ob_orig = *DEG_get_original(const_cast<Object *>(obact));
    pbvh::SharitChanges changes;
    if (bke::pbvh::Tree *tree = const_cast<bke::pbvh::Tree *>(bke::object::pbvh_get(ob_orig))) {
      changes = pbvh::ensure_draw_data(tree->draw_data).sharit_changes_take(*tree);
    }
    const sharit_frame::FrameDamage damage = frame_damage_.update(
        ob_orig,
        obact->object_to_world(),
        float4x4(rv3d->persmat),
        size,
        this->frame_settings_hash(ob_orig),
        changes.cache_id,
        changes.all,
        changes.positions,
        changes.bounds);

    const bool keep_ok = keep_valid_ && keep_tx_ && GPU_texture_width(keep_tx_) == size.x &&
                         GPU_texture_height(keep_tx_) == size.y &&
                         keep_epoch_ == sharit_frame::other_path_epoch();
    /* The paint cursor reads the mesh's depth and the kept image has none. */
    const bool depth_missing = frame_depth_wanted_ && !(keep_ok && keep_depth_valid_);
    const char *plan = nullptr;
    FrameMode mode = FrameMode::KeepFull;
    if (damage.full &&
        ELEM(damage.reason, sharit_frame::FullReason::View, sharit_frame::FullReason::Size))
    {
      /* While the view moves nothing is kept: no copy on those frames. */
      mode = FrameMode::Direct;
      plan = "direct";
      keep_valid_ = false;
    }
    else if (damage.full) {
      plan = "scene into the kept image";
    }
    else if (!keep_ok) {
      plan = "scene into the kept image (nothing kept)";
    }
    else if (frame_msaa_ > 1 && keep_lowq_) {
      plan = "scene into the kept image (settle: MSAA)";
    }
    else if (damage.none && wake) {
      /* The wake frame. After seconds without a frame the GPU runs slow and the first frame of
       * real work takes 10 to 17 ms of it, whatever the mesh; presenting the kept image doesn't
       * speed it up, drawing the scene does. So when input begins after a pause (a touch, the
       * Pencil starting to hover: `wm_sharit_frame.cc`, off with `sharit_frame_wake_off_`), one
       * frame draws the scene again: the same picture, and the stroke or orbit that follows
       * starts on a GPU that is awake. */
      plan = "scene into the kept image (wake after a pause)";
    }
    else if (damage.none && (!depth_missing || frame_settle_requested_)) {
      /* Without the depth the cursor asked for, when a settle frame follows anyway: the cursor
       * draws without its falloff once (as on the first frame it comes onto the mesh). */
      mode = FrameMode::KeepNone;
      plan = "kept image";
    }
    else if (damage.none) {
      plan = "scene into the kept image (cursor depth)";
    }
    else if (frame_msaa_ > 1) {
      /* A multisampled pass resolves every pixel: no partial frames with MSAA. */
      plan = "scene into the kept image (rectangle, with MSAA)";
    }
    else if (SHARIT_DEV_SWITCH("sharit_frame_whole_")) {
      plan = "scene into the kept image (rectangle: partial frames are switched off)";
    }
    else if (double(BLI_rcti_size_x(&damage.rect)) * double(BLI_rcti_size_y(&damage.rect)) >
             0.6 * double(size.x) * double(size.y))
    {
      plan = "scene into the kept image (rectangle over 60% of the frame)";
    }
    else {
      mode = FrameMode::KeepPartial;
      plan = "rectangle into the kept image";
      frame_rect_ = damage.rect;
      /* The frustum that shows the rectangle: the view's projection cropped to it (NDC, y up;
       * the rectangle's rows run from the top). */
      const float x0 = 2.0f * float(frame_rect_.xmin) / float(size.x) - 1.0f;
      const float x1 = 2.0f * float(frame_rect_.xmax) / float(size.x) - 1.0f;
      const float y0 = 1.0f - 2.0f * float(frame_rect_.ymax) / float(size.y);
      const float y1 = 1.0f - 2.0f * float(frame_rect_.ymin) / float(size.y);
      float4x4 crop = float4x4::identity();
      crop[0][0] = 2.0f / (x1 - x0);
      crop[1][1] = 2.0f / (y1 - y0);
      crop[3][0] = -(x0 + x1) / (x1 - x0);
      crop[3][1] = -(y0 + y1) / (y1 - y0);
      const View &main_view = View::default_get();
      frame_cull_view_.sync(main_view.viewmat(), crop * main_view.winmat());
      frame_cull_planes_ = frame_cull_view_.frustum_planes_get();
      /* The paint cursor's depth isn't kept through a partial frame (#keep_depth_valid_): the
       * cursor draws without its falloff until the settle frame. */
      frame_depth_wanted_ = false;
    }
    frame_mode_ = mode;
    if (!damage.none) {
      /* The scene changed: the pause is over, the next one may have its wake frame. */
      sharit_frame::wake_rearm();
    }
    if (frame_mode_ != FrameMode::Direct &&
        !this->keep_ensure(size, GPU_texture_format(frame_target_), frame_depth_wanted_))
    {
      frame_mode_ = FrameMode::Direct;
      keep_valid_ = false;
      plan = "direct (no kept image texture)";
    }
    if (log) {
      sharit_frame::damage_log(damage, size, plan);
    }

    keep_present_ps_.init();
    keep_present_ps_.state_set(DRW_STATE_WRITE_COLOR);
    keep_present_ps_.shader_set(ShaderCache::get().frame_keep.get());
    keep_present_ps_.bind_texture("keep_tx", &keep_tx_);
    keep_present_ps_.draw_procedural(GPU_PRIM_TRIS, 1, 3);
  }

  /**
   * SHARiT's own frame (F2): Solid mode's color management is the display's default view
   * (`draw_color_management.cc`, ignoring the scene's view transform, look, exposure and gamma).
   * The pass writes it as the sRGB curve, so check the view really is that curve (an sRGB display
   * with "Standard"); otherwise the frame goes to Blender's path.
   */
  void frame_display_check()
  {
    const Scene *scene = draw_ctx_->scene;
    if (scene == nullptr) {
      frame_display_ok_ = false;
      return;
    }
    ColorManagedViewSettings view_settings;
    BKE_color_managed_view_settings_init(&view_settings, &scene->display_settings, nullptr);
    const std::string key = std::string(scene->display_settings.display_device) + "|" +
                            view_settings.view_transform;
    if (key == frame_display_key_) {
      return;
    }
    frame_display_key_ = key;
    frame_display_hdr_ = IMB_colormanagement_display_is_hdr(&scene->display_settings,
                                                            view_settings.view_transform);
    ColormanageProcessor processor = ColormanageProcessor::display_processor_new(
        &view_settings, &scene->display_settings);
    const auto encode = [](const float v) {
      return (v <= 0.0031308f) ? v * 12.92f : 1.055f * powf(v, 1.0f / 2.4f) - 0.055f;
    };
    const float samples[] = {0.0f, 0.0005f, 0.002f, 0.01f, 0.05f, 0.18f, 0.4f, 0.75f, 1.0f};
    float max_error = 0.0f;
    for (const float r : samples) {
      for (const float g : {0.0f, 0.18f, 1.0f}) {
        float3 rgb = float3(r, g, 0.4f);
        processor.apply_v3(rgb);
        max_error = std::max({max_error,
                              fabsf(rgb.x - encode(r)),
                              fabsf(rgb.y - encode(g)),
                              fabsf(rgb.z - encode(0.4f))});
      }
    }
    /* Well under 1/255: the same curve (OCIO's own rounding aside). */
    frame_display_ok_ = max_error < 1.0f / 1024.0f;
  }

  /**
   * SHARiT's own frame (F2): the viewport's background as the Overlay engine draws it
   * (`overlay::Background`): the theme's solid or gradient, or the viewport or world color.
   */
  void frame_background_sync()
  {
    float4 high, low;
    ui::theme::get_color_4fv(TH_BACK, high);
    ui::theme::get_color_4fv(TH_BACK_GRAD, low);
    srgb_to_linearrgb_v4(high, high);
    srgb_to_linearrgb_v4(low, low);
    int bg_type = 0;
    const Scene *scene = draw_ctx_->scene;
    if (shading_.background_type == V3D_SHADING_BACKGROUND_WORLD && scene && scene->world) {
      high = float4(UNPACK3(&scene->world->horr), 1.0f);
    }
    else if (shading_.background_type == V3D_SHADING_BACKGROUND_VIEWPORT) {
      high = float4(UNPACK3(shading_.background_color), 1.0f);
    }
    else {
      switch (ui::theme::get_value(TH_BACKGROUND_TYPE)) {
        case TH_BACKGROUND_GRADIENT_LINEAR:
          bg_type = 1;
          break;
        case TH_BACKGROUND_GRADIENT_RADIAL:
          bg_type = 2;
          break;
        default:
          break;
      }
    }
    frame_bg_high_ = high;
    frame_bg_low_ = low;
    frame_bg_type_ = bg_type;
    const int2 size = int2(GPU_texture_width(frame_target_), GPU_texture_height(frame_target_));
    frame_background_ps_.init();
    /* Drawn after the mesh at the far depth: only the pixels it left. */
    frame_background_ps_.state_set(DRW_STATE_WRITE_COLOR | DRW_STATE_DEPTH_LESS_EQUAL);
    frame_background_ps_.shader_set(ShaderCache::get().frame_background.get());
    frame_background_ps_.push_constant("bg_type", bg_type);
    frame_background_ps_.push_constant("color_high", float3(high));
    frame_background_ps_.push_constant("color_low", float3(low));
    frame_background_ps_.push_constant("target_size", float2(size));
    frame_background_ps_.draw_procedural(GPU_PRIM_TRIS, 1, 3);
  }

  /**
   * SHARiT's own frame (F2 step 5): the overlay layer (the floor grid and axes, as the Overlay
   * engine draws them for the sculpt renderer's frames, S4b), its merge, and the overlay hook's
   * draws (the sculpt cursor's falloff, `sharit_frame_overlay.hh`). Drawn with the frame's view
   * flipped in Y (the drawable's rows run top to bottom).
   */
  void frame_overlay_sync()
  {
    frame_layer_used_ = false;
    frame_hook_used_ = false;
    frame_depth_wanted_ = false;
    frame_layer_ps_.init();
    frame_merge_ps_.init();
    frame_hook_ps_.init();
    /* The paint cursor's request (S4): its surface falloff reads the depth. */
    const bool cursor_depth = sharit_frame::depth_wanted_take();
    const View &main_view = View::default_get();
    float4x4 flip_y = float4x4::identity();
    flip_y[1][1] = -1.0f;
    frame_overlay_view_.sync(main_view.viewmat(), flip_y * main_view.winmat());
    const float2 size = float2(GPU_texture_width(frame_target_),
                               GPU_texture_height(frame_target_));
    if (gpu::Shader *grid = ShaderCache::get().frame_grid.get()) {
      frame_layer_used_ = frame_grid_.sync(frame_layer_ps_,
                                           grid,
                                           draw_ctx_->depsgraph,
                                           draw_ctx_->scene,
                                           draw_ctx_->v3d,
                                           draw_ctx_->region,
                                           draw_ctx_->rv3d,
                                           size);
    }
    if (frame_layer_used_) {
      if (gpu::Shader *merge = ShaderCache::get().frame_merge.get()) {
        frame_merge_ps_.state_set(DRW_STATE_WRITE_COLOR);
        frame_merge_ps_.shader_set(merge);
        frame_merge_ps_.draw_procedural(GPU_PRIM_TRIS, 1, 3);
      }
      else {
        frame_layer_used_ = false;
      }
    }
    if (sharit_frame::OverlayDrawFn hook = sharit_frame::overlay_draw_get()) {
      sharit_frame::OverlayInfo info;
      info.depsgraph = draw_ctx_->depsgraph;
      info.scene = draw_ctx_->scene;
      info.v3d = draw_ctx_->v3d;
      info.region = draw_ctx_->region;
      info.rv3d = draw_ctx_->rv3d;
      info.obact = draw_ctx_->obact;
      info.target_size = size;
      info.samples = frame_msaa_;
      info.view = &frame_overlay_view_;
      frame_hook_used_ = hook(frame_hook_ps_, info);
      /* Also without draws of its own: the paint cursor's surface falloff reads it. */
      frame_depth_wanted_ = info.wants_depth;
    }
    frame_depth_wanted_ = (frame_depth_wanted_ || cursor_depth) &&
                          ShaderCache::get().surface_display_depth.get() != nullptr;
  }

  /**
   * SHARiT's own frame (F2): the depth and color it needs for \a samples, all in tile memory
   * (memoryless). Both sample counts are kept, as frames go between them.
   */
  bool frame_targets_ensure(gpu::Texture *target, const int samples)
  {
    const int2 size = int2(GPU_texture_width(target), GPU_texture_height(target));
    const int i = samples > 1 ? 1 : 0;
    gpu::Texture *&depth = frame_depth_tx_[i];
    if (depth && (frame_samples_[i] != samples || GPU_texture_width(depth) != size.x ||
                  GPU_texture_height(depth) != size.y))
    {
      GPU_TEXTURE_FREE_SAFE(depth);
      GPU_TEXTURE_FREE_SAFE(frame_overlay_tx_[i]);
      GPU_TEXTURE_FREE_SAFE(frame_depth_color_tx_[i]);
      if (i == 1) {
        GPU_TEXTURE_FREE_SAFE(frame_color_tx_);
      }
    }
    if (depth == nullptr) {
      const eGPUTextureUsage usage = GPU_TEXTURE_USAGE_ATTACHMENT | GPU_TEXTURE_USAGE_MEMORYLESS;
      depth = GPU_sharit_texture_create_2d_msaa("sharit_frame_depth",
                                                size.x,
                                                size.y,
                                                gpu::TextureFormat::SFLOAT_32_DEPTH,
                                                usage,
                                                samples);
      if (i == 1) {
        frame_color_tx_ = GPU_sharit_texture_create_2d_msaa("sharit_frame_msaa_color",
                                                          size.x,
                                                          size.y,
                                                          GPU_texture_format(target),
                                                          usage,
                                                          samples);
      }
      frame_samples_[i] = samples;
    }
    /* F2 step 5's attachments, made when first used. The layer is also attached (unused) when
     * only the depth color is, so attachment indices stay fixed. */
    const eGPUTextureUsage usage = GPU_TEXTURE_USAGE_ATTACHMENT | GPU_TEXTURE_USAGE_MEMORYLESS;
    if ((frame_layer_used_ || frame_depth_wanted_) && depth && !frame_overlay_tx_[i]) {
      frame_overlay_tx_[i] = GPU_sharit_texture_create_2d_msaa(
          "sharit_frame_overlay", size.x, size.y, gpu::TextureFormat::SFLOAT_16_16_16_16, usage,
          samples);
    }
    if (frame_depth_wanted_ && depth && !frame_depth_color_tx_[i]) {
      frame_depth_color_tx_[i] = GPU_sharit_texture_create_2d_msaa(
          "sharit_frame_depth_color", size.x, size.y, gpu::TextureFormat::SFLOAT_32, usage,
          samples);
    }
    return depth && (i == 0 || frame_color_tx_) &&
           (!(frame_layer_used_ || frame_depth_wanted_) || frame_overlay_tx_[i]) &&
           (!frame_depth_wanted_ || frame_depth_color_tx_[i]);
  }

  /**
   * SHARiT's own frame (F2): the scene in one pass into \a dst, depth in tile memory. \a direct:
   * \a dst is the frame's target (the drawable), and the overlay hook's draws and the paint
   * cursors follow in the same pass. Otherwise \a dst is the kept image (F3): no cursors, and
   * the depth the paint cursor asked for is stored with it (#keep_depth_tx_).
   */
  bool draw_scene(Manager &manager,
                  gpu::Texture *dst,
                  const int samples,
                  const bool direct,
                  const rcti *rect = nullptr)
  {
    if (!this->frame_targets_ensure(dst, samples)) {
      return false;
    }
    /* The background pass fills what the mesh leaves (#frame_background_sync). */
    const double4 clear = double4(0.0, 0.0, 0.0, 1.0);
    const int i = samples > 1 ? 1 : 0;
    gpu::Texture *color = samples > 1 ? frame_color_tx_ : dst;
    /* F2 step 5: attachments 2 (the overlay layer) and 3 (the mesh's depth for the hook), in tile
     * memory, only when used: the frame keeps two attachments otherwise. */
    const int attachments = frame_depth_wanted_ ? 4 : frame_layer_used_ ? 3 : 2;
    /* F3: the kept image's depth, written straight into it (1x) or resolved into it. */
    const bool keep_depth = !direct && frame_depth_wanted_;
    gpu::Texture *depth_color = (keep_depth && samples == 1) ? keep_depth_tx_ :
                                                                frame_depth_color_tx_[i];
    Framebuffer &fb = direct ? (attachments > 2 ? frame_overlay_fb_ : frame_fb_) :
                               (attachments > 2 ? keep_overlay_fb_ : keep_fb_);
    if (attachments == 4) {
      fb.ensure(GPU_ATTACHMENT_TEXTURE(frame_depth_tx_[i]),
                GPU_ATTACHMENT_TEXTURE(color),
                GPU_ATTACHMENT_TEXTURE(frame_overlay_tx_[i]),
                GPU_ATTACHMENT_TEXTURE(depth_color));
    }
    else if (attachments == 3) {
      fb.ensure(GPU_ATTACHMENT_TEXTURE(frame_depth_tx_[i]),
                GPU_ATTACHMENT_TEXTURE(color),
                GPU_ATTACHMENT_TEXTURE(frame_overlay_tx_[i]));
    }
    else {
      fb.ensure(GPU_ATTACHMENT_TEXTURE(frame_depth_tx_[i]), GPU_ATTACHMENT_TEXTURE(color));
    }
    GPU_sharit_framebuffer_msaa_resolve_set(fb, 0, samples > 1 ? dst : nullptr);
    if (!direct) {
      GPU_sharit_framebuffer_msaa_resolve_set(
          fb, 2, (keep_depth && samples > 1) ? keep_depth_tx_ : nullptr);
    }
    /* F3 measurement (test only, `sharit_frame_load_test_`): at 1x, load the target's contents
     * instead of clearing them, the load a partial frame into a kept image would pay. */
    const bool load_test = samples == 1 &&
                           (rect != nullptr || SHARIT_DEV_SWITCH("sharit_frame_load_test_"));
    const GPULoadStore load_store[4] = {
        {GPU_LOADACTION_CLEAR, GPU_STOREACTION_DONT_CARE, {1.0, 0.0, 0.0, 0.0}},
        {load_test ? GPU_LOADACTION_LOAD : GPU_LOADACTION_CLEAR,
         samples > 1 ? GPU_STOREACTION_DONT_CARE : GPU_STOREACTION_STORE,
         {clear.x, clear.y, clear.z, clear.w}},
        {GPU_LOADACTION_CLEAR, GPU_STOREACTION_DONT_CARE, {0.0, 0.0, 0.0, 0.0}},
        /* Far where the mesh doesn't draw. */
        {GPU_LOADACTION_CLEAR,
         (keep_depth && samples == 1) ? GPU_STOREACTION_STORE : GPU_STOREACTION_DONT_CARE,
         {1.0, 1.0, 1.0, 1.0}}};
    GPU_framebuffer_bind_loadstore(fb, load_store, attachments);
    /* F3, a partial frame: the kept image loaded, and only \a rect of it drawn again (every step
     * below: mesh, background, overlay layer and merge). */
    if (rect) {
      GPU_scissor(rect->xmin, rect->ymin, BLI_rcti_size_x(rect), BLI_rcti_size_y(rect));
      GPU_scissor_test(true);
    }
    /* Per step: depth, display values, overlay layer, depth color. */
    const auto transition = [&](const GPUAttachmentState d,
                                const GPUAttachmentState c0,
                                const GPUAttachmentState c1,
                                const GPUAttachmentState c2) {
      if (attachments > 2) {
        const GPUAttachmentState states[4] = {d, c0, c1, c2};
        GPU_framebuffer_subpass_transition_array(fb, states, attachments);
      }
    };
    const GPUAttachmentState W = GPU_ATTACHMENT_WRITE, R = GPU_ATTACHMENT_READ,
                             I = GPU_ATTACHMENT_IGNORE;
    /* 1. The mesh (and its depth for the hook) and the background. */
    transition(W, W, I, frame_depth_wanted_ ? W : I);
    sharit_frame::depth_written_set(direct && frame_depth_wanted_);
    manager.submit(surface_ps_, View::default_get());
    manager.submit(frame_background_ps_);
    /* 2. The overlay layer, then 3. its merge into the display values (read in tile memory). */
    if (frame_layer_used_) {
      transition(W, I, W, I);
      manager.submit(frame_layer_ps_, frame_overlay_view_);
      transition(I, W, R, I);
      manager.submit(frame_merge_ps_);
    }
    if (rect) {
      GPU_scissor_test(false);
    }
    if (!direct) {
      return true;
    }
    /* 4. The hook's draws and Blender's paint cursors, onto the display values. */
    transition(W, W, I, frame_depth_wanted_ ? R : I);
    if (frame_hook_used_) {
      manager.submit(frame_hook_ps_, frame_overlay_view_);
    }
    if (sharit_frame::PaintCursorDrawFn paint_cursors = sharit_frame::paint_cursor_draw_get()) {
      GPU_matrix_sharit_flip_y_set(true);
      paint_cursors();
      GPU_matrix_sharit_flip_y_set(false);
    }
    return true;
  }

  /**
   * F3: the kept image into \a target (every pixel, so nothing is loaded), then Blender's paint
   * cursors onto it, in one pass. The cursor's surface falloff reads the kept depth where the
   * frame's pass has its depth color (color attachment 2, `sharit_frame.hh`).
   */
  void keep_present(Manager &manager, gpu::Texture *target)
  {
    const bool depth = frame_depth_wanted_ && keep_depth_valid_ && keep_depth_tx_ &&
                       keep_dummy_tx_;
    Framebuffer &fb = depth ? keep_present_depth_fb_ : keep_present_fb_;
    if (depth) {
      fb.ensure(GPU_ATTACHMENT_NONE,
                GPU_ATTACHMENT_TEXTURE(target),
                GPU_ATTACHMENT_TEXTURE(keep_dummy_tx_),
                GPU_ATTACHMENT_TEXTURE(keep_depth_tx_));
    }
    else {
      fb.ensure(GPU_ATTACHMENT_NONE, GPU_ATTACHMENT_TEXTURE(target));
    }
    const GPULoadStore load_store[4] = {
        {GPU_LOADACTION_DONT_CARE, GPU_STOREACTION_DONT_CARE, {0.0, 0.0, 0.0, 0.0}},
        {GPU_LOADACTION_DONT_CARE, GPU_STOREACTION_STORE, {0.0, 0.0, 0.0, 1.0}},
        {GPU_LOADACTION_DONT_CARE, GPU_STOREACTION_DONT_CARE, {0.0, 0.0, 0.0, 0.0}},
        {GPU_LOADACTION_LOAD, GPU_STOREACTION_DONT_CARE, {1.0, 1.0, 1.0, 1.0}}};
    GPU_framebuffer_bind_loadstore(fb, load_store, depth ? 4 : 2);
    const GPUAttachmentState W = GPU_ATTACHMENT_WRITE, R = GPU_ATTACHMENT_READ,
                             I = GPU_ATTACHMENT_IGNORE;
    if (depth) {
      const GPUAttachmentState states[4] = {I, W, I, I};
      GPU_framebuffer_subpass_transition_array(fb, states, 4);
    }
    manager.submit(keep_present_ps_);
    if (depth) {
      const GPUAttachmentState states[4] = {I, W, I, R};
      GPU_framebuffer_subpass_transition_array(fb, states, 4);
    }
    sharit_frame::depth_written_set(depth);
    if (sharit_frame::PaintCursorDrawFn paint_cursors = sharit_frame::paint_cursor_draw_get()) {
      GPU_matrix_sharit_flip_y_set(true);
      paint_cursors();
      GPU_matrix_sharit_flip_y_set(false);
    }
  }

  /** SHARiT's own frame (F2, F3): this frame into \a target as #frame_plan decided. */
  void draw_frame(Manager &manager, gpu::Texture *target)
  {
    if (!frame_display_ok_) {
      sharit_frame::engine_refusal_set("display transform isn't the sRGB curve");
      keep_valid_ = false;
      return;
    }
    /* Before any pass of the frame's (the region's text: its glyph uploads, #pre_pass_draw_set). */
    if (sharit_frame::PaintCursorDrawFn pre_pass = sharit_frame::pre_pass_draw_get()) {
      pre_pass();
    }
    const int samples = frame_msaa_;
    switch (frame_mode_) {
      case FrameMode::Direct:
        keep_valid_ = false;
        if (!this->draw_scene(manager, target, samples, true)) {
          return;
        }
        break;
      case FrameMode::KeepFull:
        keep_valid_ = false;
        if (!this->draw_scene(manager, keep_tx_, samples, false)) {
          return;
        }
        keep_valid_ = true;
        keep_epoch_ = sharit_frame::other_path_epoch();
        keep_lowq_ = samples == 1 && msaa_samples_ > 1;
        keep_depth_valid_ = frame_depth_wanted_;
        this->keep_present(manager, target);
        break;
      case FrameMode::KeepPartial:
        keep_valid_ = false;
        if (samples != 1 || !this->draw_scene(manager, keep_tx_, 1, false, &frame_rect_)) {
          return;
        }
        keep_valid_ = true;
        keep_epoch_ = sharit_frame::other_path_epoch();
        keep_lowq_ = keep_lowq_ || msaa_samples_ > 1;
        keep_depth_valid_ = false;
        this->keep_present(manager, target);
        sharit_frame::keep_frame_add(true);
        break;
      case FrameMode::KeepNone:
        this->keep_present(manager, target);
        sharit_frame::keep_frame_add(false);
        break;
    }
    keep_plan_pending_ = false;
    sharit_frame::drawn_set();
    sharit_frame::engine_frame_add(samples);
  }

  void draw(Manager &manager) final
  {
    if (frame_target_ && frame_target_ == sharit_frame::target_get()) {
      DRW_submission_start();
      this->draw_frame(manager, frame_target_);
      DRW_submission_end();
      STRNCPY(info, "");
      return;
    }
    DefaultTextureList *dtxl = draw_ctx_->viewport_texture_list_get();

    DRW_submission_start();

    /* Nothing is drawn in front (#object_needs_workbench); the Overlay engine reads it. */
    clear_in_front_fb_.ensure(GPU_ATTACHMENT_TEXTURE(dtxl->depth_in_front));
    clear_in_front_fb_.bind();
    GPU_framebuffer_clear_depth_stencil(clear_in_front_fb_, 1.0f, 0x00);

    if (frame_msaa_ > 1 && this->msaa_ensure(dtxl->color, dtxl->depth)) {
      /* Cleared and drawn in tile memory, resolved into the viewport's color and depth. */
      msaa_fb_.ensure(GPU_ATTACHMENT_TEXTURE(msaa_depth_tx_),
                      GPU_ATTACHMENT_TEXTURE(msaa_color_tx_));
      GPU_sharit_framebuffer_msaa_resolve_set(msaa_fb_, 0, dtxl->color);
      GPU_sharit_framebuffer_msaa_resolve_set(msaa_fb_, -1, dtxl->depth);
      GPU_framebuffer_bind_ex(msaa_fb_,
                              {{GPU_LOADACTION_CLEAR, GPU_STOREACTION_DONT_CARE, {1.0f}},
                               {GPU_LOADACTION_CLEAR, GPU_STOREACTION_DONT_CARE, {0.0f}}});
      manager.submit(surface_ps_, View::default_get());
      sharit_frame::engine_frame_add(frame_msaa_);
    }
    else {
      surface_fb_.ensure(GPU_ATTACHMENT_TEXTURE(dtxl->depth), GPU_ATTACHMENT_TEXTURE(dtxl->color));
      surface_fb_.bind();
      GPU_framebuffer_clear_color_depth(surface_fb_, double4(0.0), 1.0f);
      manager.submit(surface_ps_, View::default_get());
      sharit_frame::engine_frame_add(1);
    }

    DRW_submission_end();
    STRNCPY(info, "");
  }
};

bool tints_in_engine(const DRWContext &draw_ctx, const bke::pbvh::Type type)
{
  if (!ELEM(type, bke::pbvh::Type::Mesh, bke::pbvh::Type::Grids) ||
      draw_ctx.view_data_active == nullptr || tints_off() || tints_proof())
  {
    return false;
  }
  const DrawEngine *instance = draw_ctx.view_data_active->sharit_sculpt.instance;
  return instance && instance->used;
}

DrawEngine *Engine::create_instance()
{
  return new Instance();
}

void Engine::free_static()
{
  ShaderCache::release();
}

/** \} */

}  // namespace blender::draw::sharit_sculpt
