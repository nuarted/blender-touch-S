/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/**
 * SHARiT sculpt renderer: the one surface pass. The vertex stage reads the mesh (the sculpt
 * buffers of the direct drawing path, or an object's surface batch); the fragment stage looks the
 * matcap up by the view-space normal and writes the final color. No G-buffer.
 *
 * The lighting matches Workbench's matcap resolve (`workbench_composite.bsl.hh`), without the
 * G-buffer's 16-bit storage of the color and the normal: rounding-level differences only.
 */

#pragma once

#include "draw_model.bsl.hh"
#include "draw_view.bsl.hh"
#include "sharit_sculpt_defines.hh"
#include "sharit_sculpt_tint.bsl.hh"
#include "workbench_matcap.bsl.hh"

namespace sharit_sculpt::surface {

struct VertOut {
  [[smooth]] float3 normal;
  [[smooth]] float3 view_pos;
  [[flat]] float3 base_color;
  /** #SS_FLAT_NORMAL_FLAG, or the first triangle in #FaceNormals (-1: neither). */
  [[flat]] int flat_normals;
  [[flat]] int normal_tri;
  /** The draw's resource (object matrices), for #FaceNormals. */
  [[flat]] int resource_index;
  /** The draw's first triangle (#SculptBatch::first_tri): `first_tri + primitive` indexes
   * per-triangle data exactly as the overlay's `fset_tri_offset` does. */
  [[flat]] int first_tri;
  /** Tints (S2): #SS_TINT_NONE, _VERTEX or _TRIANGLE, and the overlay's two factors. */
  [[flat]] int tint_mode;
  [[flat]] float3 face_set_factor;
  [[smooth]] float mask_factor;
  /** F6: the wires of this draw (`SS_WIRE_*`). */
  [[flat]] int wire_mode;
  /** F6, multires: the vertex's place in its grid (x, y), interpolated: the grid's quad edges are
   * where either is a whole number. */
  [[smooth]] float2 grid_xy;
  /** F6: this draw's wire color (scene-linear: the theme's, the object's or a random one). */
  [[flat]] float3 wire_rgb;
};

struct MeshIn {
  [[attribute(0)]] float3 pos;
  [[attribute(1)]] float3 nor;
  /** Sculpt batches with tints only (#SS_TINT_VERTEX): the overlay's mask and face set color. */
  [[attribute(2)]] float msk;
  [[attribute(3)]] float4 fset;
};

/**
 * SHARiT's own frame (F2): the drawable's rows run top to bottom, against Blender's frame-buffers
 * (the final copy into the drawable flipped them), so the pass flips Y itself. That also turns
 * the triangles' winding around (#frag reads `facing` the other way, the engine culls front faces).
 */
struct VertConstants {
  [[compilation_constant]] const bool flip_y;
};

/**
 * Two entries per draw (custom ID without its flags): base color with the face normals' first
 * triangle in alpha's bits, then the draw's first triangle in red's bits.
 */
struct DrawData {
  [[storage(SS_DRAW_DATA_SLOT, read)]] const float4 (&draw_data)[];
};

[[vertex]] void vert([[resource_table]] const VertConstants &vert_consts,
                     [[resource_table]] const DrawData &draws,
                     [[resource_table]] draw::View &views,
                     [[resource_table]] draw::Model &models,
                     [[resource_table]] draw::ResourceCustomID &resources,
                     [[resource_table]] sharit_sculpt::Tint &tint,
                     [[instance_index]] const int inst_id,
                     [[vertex_id]] const int vertex_id,
                     [[in]] const MeshIn &v_in,
                     [[out]] VertOut &v_out,
                     [[position]] float4 &out_position)
{
  int custom_id = int(resources.get_custom_id(inst_id));
  const bool flat_normals = (custom_id & SS_FLAT_NORMAL_FLAG) != 0;
  const bool use_face_normals = (custom_id & SS_FACE_NORMAL_FLAG) != 0;
  custom_id &= ~(SS_FLAT_NORMAL_FLAG | SS_FACE_NORMAL_FLAG);

  draw::ID id = resources.get(inst_id);
  ViewMatrices view = views.get(id.view_id<1>());
  ObjectMatrices obj = models.get(id.resource_id<1>());

  float3 world_pos = obj.point_object_to_world(v_in.pos);
  out_position = view.point_world_to_homogenous(world_pos);
  if (vert_consts.flip_y) [[static_branch]] {
    out_position.y = -out_position.y;
  }
  v_out.view_pos = view.point_world_to_view(world_pos);
  v_out.normal = normalize(obj.normal_object_to_view(view, v_in.nor));

  const float4 data = draws.draw_data[custom_id * 3];
  v_out.base_color = data.rgb;
  const float4 data2 = draws.draw_data[custom_id * 3 + 1];
  v_out.wire_rgb = draws.draw_data[custom_id * 3 + 2].rgb;
  v_out.first_tri = int(floatBitsToUint(data2.r) - 0x40000000u);
  v_out.tint_mode = int(floatBitsToUint(data2.g) - 0x40000000u);
  v_out.wire_mode = int(floatBitsToUint(data2.b) - 0x40000000u);
  /* Multires is drawn from the whole grids' array (direct drawing): the vertex's index is grid
   * `g`'s vertex `y * grid_size + x`, counted from `g * grid_size^2`. */
  const int grid_size = max(int(floatBitsToUint(data2.a) - 0x40000000u), 1);
  const int in_grid = vertex_id % (grid_size * grid_size);
  v_out.grid_xy = float2(float(in_grid % grid_size), float(in_grid / grid_size));
  v_out.face_set_factor = tint.face_set_factor(v_in.fset.rgb);
  v_out.mask_factor = tint.mask_factor(v_in.msk);
  v_out.flat_normals = flat_normals ? 1 : 0;
  /* The alpha's bits hold the first triangle plus 0x40000000 (a normal float, never flushed). */
  v_out.normal_tri = use_face_normals ? int(floatBitsToUint(data.a) - 0x40000000u) : -1;
  v_out.resource_index = int(id.resource_id<1>());
}

/** Flat faces' normals per triangle, object space (dummy where no draw reads it). */
/** F6: each triangle's face-edge bits (#SS_WIRE_TRI_MASK; a dummy buffer otherwise). */
struct WireEdges {
  [[storage(SS_WIRE_EDGE_SLOT, read)]] const uint (&wire_edge_tris)[];
};

struct FaceNormals {
  [[storage(SS_FACE_NORMAL_SLOT, read)]] const float4 (&face_normals)[];
};

struct Resources {
  /**
   * SHARiT's own frame (F2): the pass writes the drawable, so the color is turned into display
   * values here (extended sRGB). Otherwise it is scene-linear, for Blender's color management.
   */
  [[compilation_constant]] const bool display_out;

  [[sampler(SS_MATCAP_SLOT)]] sampler2DArray matcap_tx;
  /** `V3D_SHADING_MATCAP_FLIP_X`. */
  [[push_constant]] const bool matcap_flip;
  /** Workbench's `use_specular`: the specular layer is added. */
  [[push_constant]] const float matcap_specular;
  /** SHARiT's own frame: the display isn't HDR, so values stay within 0..1 (as Blender's path). */
  [[push_constant]] const bool display_clamp;
  /** Measurement only (`sharit_sculpt_flat_test_`): a constant color, no shading, so a frame's
   * time without the fragment work shows (the vertex work and rasterization stay). */
  [[push_constant]] const bool flat_test;

  /**
   * F6: the wireframe overlay drawn in this pass (no second draw of the mesh): the fragment's
   * distance to its triangle's edges, from the barycentric coordinates.
   */
  [[compilation_constant]] const bool wires;
  /** The theme's wire color (scene-linear), and the overlay's opacity in the alpha. */
  [[push_constant]] const float4 wire_color;
  /** The theme's background color (scene-linear): the Overlay engine mixes it into wires that
   * face the eye. */
  [[push_constant]] const float3 wire_back;
  /** The preference "smooth wires" (`USER_GPU_FLAG_OVERLAY_SMOOTH_WIRE`): 1, else 0. */
  [[push_constant]] const float wire_smooth;
  /** The Overlay engine's line kernel: `U.pixelsize * 0.5 - 0.5` (its `sizes.pixel` is the pixel
   * size), the half width with full coverage. */
  [[push_constant]] const float wire_kernel;
};

/**
 * F6: \a color with the wire over it. \a grid_xy is the fragment's place in its multires grid:
 * its distance to the nearest whole number over its screen-space change is the distance to the
 * nearest quad edge in pixels (the quads' diagonals are never whole numbers). Each of the two
 * faces on an edge draws its half of the line.
 */
float3 wires_apply(float3 color,
                   float2 grid_xy,
                   float3 bary,
                   int primitive,
                   int edge_bits,
                   int wire_mode,
                   float4 wire_color,
                   float3 wire_back,
                   float facing,
                   float wire_smooth,
                   float wire_kernel)
{
  if (wire_mode == SS_WIRE_NONE) {
    return color;
  }
  /* The Overlay engine's wire color in a paint mode (`overlay_wireframe_vert.glsl`, not colored
   * by selection): the theme's wire at the rim, mixed toward the background where the surface
   * faces the eye, in a gamma 2.2 space. The sculpt wire batches carry positions only (no
   * normal: `ensure_lines_batches`), so Blender's facing is `no_nor_facing`, 0 with the theme's
   * color: the theme's wire color itself. #facing is kept for wires with normals. */
  const float3 rim = pow(max(wire_color.rgb, float3(0.0f)), float3(1.0f / 2.2f));
  const float3 back = pow(max(wire_back, float3(0.0f)), float3(1.0f / 2.2f));
  const float3 front = mix(rim, back, 0.35f);
  const float3 wire = pow(mix(rim, front, clamp(abs(facing), 0.0f, 1.0f)), float3(2.2f));
  /* The distance across the line: each coordinate's change per pixel is its gradient's length. */
  float d;
  if (wire_mode == SS_WIRE_TRI_QUADS || wire_mode == SS_WIRE_TRIS ||
      wire_mode == SS_WIRE_TRI_MASK)
  {
    /* A barycentric coordinate is 0 on the edge across from its vertex. A quad's diagonal (its
     * corners 0 and 2) is across from the second vertex of its first triangle and from the third
     * of its second: left out. Dynamic topology's triangles keep all three edges. */
    const float3 dx = gpu_dfdx(bary);
    const float3 dy = gpu_dfdy(bary);
    float3 dist = bary / max(sqrt(dx * dx + dy * dy), float3(1e-8f));
    if (wire_mode == SS_WIRE_TRI_QUADS) {
      if ((primitive & 1) == 0) {
        dist.y = 1e6f;
      }
      else {
        dist.z = 1e6f;
      }
    }
    else if (wire_mode == SS_WIRE_TRI_MASK) {
      /* Only the triangle's edges that are faces' edges (an n-gon's inner edges left out). */
      if ((edge_bits & 1) == 0) {
        dist.x = 1e6f;
      }
      if ((edge_bits & 2) == 0) {
        dist.y = 1e6f;
      }
      if ((edge_bits & 4) == 0) {
        dist.z = 1e6f;
      }
    }
    d = min(dist.x, min(dist.y, dist.z));
  }
  else {
    const float2 dx = gpu_dfdx(grid_xy);
    const float2 dy = gpu_dfdy(grid_xy);
    const float2 change = sqrt(dx * dx + dy * dy);
    const float2 dist = abs(grid_xy - round(grid_xy)) / max(change, float2(1e-8f));
    d = min(dist.x, dist.y);
  }
  /* The Overlay engine's wires and their coverage (`overlay_antialiasing.bsl.hh`): full within the
   * kernel, then smooth, a disc of radius 1.05 / sqrt(pi); else the pixels within half a pixel. */
  const float disc = 0.5641895835477563f * 1.05f;
  const float line = (wire_smooth > 0.5f) ?
                         smoothstep(0.5f + disc, 0.5f - disc, d - wire_kernel) :
                         (d - wire_kernel <= 0.5f ? 1.0f : 0.0f);
  return mix(color, wire, line * wire_color.a);
}

/**
 * Scene-linear to the drawable's extended sRGB (the sRGB transfer function, mirrored below 0).
 * Exactly Blender's Solid-mode color management on an sRGB display: Solid mode uses the display's
 * default view ("Standard": this curve) and ignores the scene's view transform, look, exposure and
 * gamma (`draw_color_management.cc`). The engine checks the display's default view is this curve
 * before drawing (`frame_display_check`).
 */
float3 display_encode(float3 linear_color)
{
  float3 result;
  for (int i = 0; i < 3; i++) {
    const float v = abs(linear_color[i]);
    const float e = (v <= 0.0031308f) ? v * 12.92f : 1.055f * pow(v, 1.0f / 2.4f) - 0.055f;
    result[i] = (linear_color[i] < 0.0f) ? -e : e;
  }
  return result;
}

struct FragOut {
  [[frag_color(0)]] float4 color;
};

[[fragment]] void frag([[resource_table]] Resources &srt,
                       [[resource_table]] FaceNormals &face_nor,
                       [[resource_table]] sharit_sculpt::Tint &tint,
                       [[resource_table]] draw::View &views,
                       [[resource_table]] draw::Model &models,
                       [[in]] const VertOut &v_out,
                       [[front_facing]] const bool front_facing,
                       [[primitive_id]] const int primitive,
                       [[out]] FragOut &frag_out)
{
  if (srt.flat_test) {
    frag_out.color = float4(0.5f, 0.5f, 0.5f, 1.0f);
    return;
  }
  /* The drawable's flip turns the winding around (see #VertConstants). */
  const bool facing = srt.display_out ? !front_facing : front_facing;
  ViewMatrices view = views.get(0);
  float3 N = v_out.normal;
  if (v_out.normal_tri >= 0) {
    ObjectMatrices obj = models.get(uint(v_out.resource_index));
    N = normalize(obj.normal_object_to_view(
        view, face_nor.face_normals[v_out.normal_tri + primitive].xyz));
  }
  else if (v_out.flat_normals != 0) {
    /* The face normal toward the eye on a front face and away from it on a back face, as
     * Workbench's `flat_normal_from_position` (its G-buffer turns back faces around and its
     * matcap resolve turns them back, so the matcap sees this normal). */
    N = normalize(cross(gpu_dfdx(v_out.view_pos), gpu_dfdy(v_out.view_pos)));
    if ((dot(N, v_out.view_pos) < 0.0f) != facing) {
      N = -N;
    }
  }
  else {
    /* Workbench normalizes the interpolated normal before storing it. */
    N = normalize(N);
  }

  const float3 V = view.view_incident_vector(v_out.view_pos);
  const float2 uv = workbench::matcap_uv_compute(V, N, srt.matcap_flip);
  const float3 diffuse = textureLod(srt.matcap_tx, float3(uv, 0.0f), 0.0f).rgb;
  const float3 specular = textureLod(srt.matcap_tx, float3(uv, 1.0f), 0.0f).rgb;
  const float3 shaded = diffuse * v_out.base_color + specular * srt.matcap_specular;

  float3 color = tint.apply(shaded,
                            v_out.tint_mode,
                            v_out.face_set_factor,
                            v_out.mask_factor,
                            v_out.first_tri,
                            primitive);
  if (srt.display_out) [[static_branch]] {
    color = display_encode(color);
    if (srt.display_clamp) {
      color = clamp(color, float3(0.0f), float3(1.0f));
    }
  }
  frag_out.color = float4(color, 1.0f);
}

/** F6: #frag with the wireframe overlay's wires (barycentric coordinates: only these pipelines
 * need them, so a GPU without them still draws the surface; the engine then leaves wires to
 * Blender's path). */
[[fragment]] void frag_wires([[resource_table]] Resources &srt,
                       [[resource_table]] FaceNormals &face_nor,
                       [[resource_table]] WireEdges &wire_edges,
                       [[resource_table]] sharit_sculpt::Tint &tint,
                       [[resource_table]] draw::View &views,
                       [[resource_table]] draw::Model &models,
                       [[in]] const VertOut &v_out,
                       [[front_facing]] const bool front_facing,
                       [[primitive_id]] const int primitive,
                       [[bary_coord]] const float3 bary,
                       [[out]] FragOut &frag_out)
{
  /* The drawable's flip turns the winding around (see #VertConstants). */
  const bool facing = srt.display_out ? !front_facing : front_facing;
  ViewMatrices view = views.get(0);
  float3 N = v_out.normal;
  if (v_out.normal_tri >= 0) {
    ObjectMatrices obj = models.get(uint(v_out.resource_index));
    N = normalize(obj.normal_object_to_view(
        view, face_nor.face_normals[v_out.normal_tri + primitive].xyz));
  }
  else if (v_out.flat_normals != 0) {
    /* The face normal toward the eye on a front face and away from it on a back face, as
     * Workbench's `flat_normal_from_position` (its G-buffer turns back faces around and its
     * matcap resolve turns them back, so the matcap sees this normal). */
    N = normalize(cross(gpu_dfdx(v_out.view_pos), gpu_dfdy(v_out.view_pos)));
    if ((dot(N, v_out.view_pos) < 0.0f) != facing) {
      N = -N;
    }
  }
  else {
    /* Workbench normalizes the interpolated normal before storing it. */
    N = normalize(N);
  }

  const float3 V = view.view_incident_vector(v_out.view_pos);
  const float2 uv = workbench::matcap_uv_compute(V, N, srt.matcap_flip);
  const float3 diffuse = textureLod(srt.matcap_tx, float3(uv, 0.0f), 0.0f).rgb;
  const float3 specular = textureLod(srt.matcap_tx, float3(uv, 1.0f), 0.0f).rgb;
  const float3 shaded = diffuse * v_out.base_color + specular * srt.matcap_specular;

  float3 color = tint.apply(shaded,
                            v_out.tint_mode,
                            v_out.face_set_factor,
                            v_out.mask_factor,
                            v_out.first_tri,
                            primitive);
  int edge_bits = 7;
  if (v_out.wire_mode == SS_WIRE_TRI_MASK) {
    const int tri = v_out.first_tri + primitive;
    edge_bits = int((wire_edges.wire_edge_tris[tri / 10] >> uint(3 * (tri % 10))) & 7u);
  }
  color = wires_apply(color,
                      v_out.grid_xy,
                      bary,
                      primitive,
                      edge_bits,
                      v_out.wire_mode,
                      float4(v_out.wire_rgb, srt.wire_color.a),
                      srt.wire_back,
                      0.0f,
                      srt.wire_smooth,
                      srt.wire_kernel);
  if (srt.display_out) [[static_branch]] {
    color = display_encode(color);
    if (srt.display_clamp) {
      color = clamp(color, float3(0.0f), float3(1.0f));
    }
  }
  frag_out.color = float4(color, 1.0f);
}

/**
 * SHARiT's own frame (F2 step 5), when the frame's overlay hook asks for depth
 * (`sharit_frame_overlay.hh`): #frag, also writing the fragment's depth (as the depth attachment
 * holds it) to color attachment 2, which the hook's draws read in tile memory. Kept as a copy of
 * #frag's body: entry points can't share one through the resource tables.
 */
struct FragOutDepth {
  [[frag_color(0)]] float4 color;
  [[frag_color(2)]] float depth;
};

[[fragment]] void frag_depth([[resource_table]] Resources &srt,
                       [[resource_table]] FaceNormals &face_nor,
                       [[resource_table]] sharit_sculpt::Tint &tint,
                       [[resource_table]] draw::View &views,
                       [[resource_table]] draw::Model &models,
                       [[in]] const VertOut &v_out,
                       [[front_facing]] const bool front_facing,
                       [[primitive_id]] const int primitive,
                       [[frag_coord]] const float4 frag_coord,
                       [[out]] FragOutDepth &frag_out)
{
  if (srt.flat_test) {
    frag_out.color = float4(0.5f, 0.5f, 0.5f, 1.0f);
    frag_out.depth = frag_coord.z;
    return;
  }
  /* The drawable's flip turns the winding around (see #VertConstants). */
  const bool facing = srt.display_out ? !front_facing : front_facing;
  ViewMatrices view = views.get(0);
  float3 N = v_out.normal;
  if (v_out.normal_tri >= 0) {
    ObjectMatrices obj = models.get(uint(v_out.resource_index));
    N = normalize(obj.normal_object_to_view(
        view, face_nor.face_normals[v_out.normal_tri + primitive].xyz));
  }
  else if (v_out.flat_normals != 0) {
    /* The face normal toward the eye on a front face and away from it on a back face, as
     * Workbench's `flat_normal_from_position` (its G-buffer turns back faces around and its
     * matcap resolve turns them back, so the matcap sees this normal). */
    N = normalize(cross(gpu_dfdx(v_out.view_pos), gpu_dfdy(v_out.view_pos)));
    if ((dot(N, v_out.view_pos) < 0.0f) != facing) {
      N = -N;
    }
  }
  else {
    /* Workbench normalizes the interpolated normal before storing it. */
    N = normalize(N);
  }

  const float3 V = view.view_incident_vector(v_out.view_pos);
  const float2 uv = workbench::matcap_uv_compute(V, N, srt.matcap_flip);
  const float3 diffuse = textureLod(srt.matcap_tx, float3(uv, 0.0f), 0.0f).rgb;
  const float3 specular = textureLod(srt.matcap_tx, float3(uv, 1.0f), 0.0f).rgb;
  const float3 shaded = diffuse * v_out.base_color + specular * srt.matcap_specular;

  float3 color = tint.apply(shaded,
                            v_out.tint_mode,
                            v_out.face_set_factor,
                            v_out.mask_factor,
                            v_out.first_tri,
                            primitive);
  if (srt.display_out) [[static_branch]] {
    color = display_encode(color);
    if (srt.display_clamp) {
      color = clamp(color, float3(0.0f), float3(1.0f));
    }
  }
  frag_out.color = float4(color, 1.0f);
  frag_out.depth = frag_coord.z;
}

/** F6: #frag_depth with the wires (see #frag_wires). */
[[fragment]] void frag_depth_wires([[resource_table]] Resources &srt,
                       [[resource_table]] FaceNormals &face_nor,
                       [[resource_table]] WireEdges &wire_edges,
                       [[resource_table]] sharit_sculpt::Tint &tint,
                       [[resource_table]] draw::View &views,
                       [[resource_table]] draw::Model &models,
                       [[in]] const VertOut &v_out,
                       [[front_facing]] const bool front_facing,
                       [[primitive_id]] const int primitive,
                       [[bary_coord]] const float3 bary,
                       [[frag_coord]] const float4 frag_coord,
                       [[out]] FragOutDepth &frag_out)
{
  /* The drawable's flip turns the winding around (see #VertConstants). */
  const bool facing = srt.display_out ? !front_facing : front_facing;
  ViewMatrices view = views.get(0);
  float3 N = v_out.normal;
  if (v_out.normal_tri >= 0) {
    ObjectMatrices obj = models.get(uint(v_out.resource_index));
    N = normalize(obj.normal_object_to_view(
        view, face_nor.face_normals[v_out.normal_tri + primitive].xyz));
  }
  else if (v_out.flat_normals != 0) {
    /* The face normal toward the eye on a front face and away from it on a back face, as
     * Workbench's `flat_normal_from_position` (its G-buffer turns back faces around and its
     * matcap resolve turns them back, so the matcap sees this normal). */
    N = normalize(cross(gpu_dfdx(v_out.view_pos), gpu_dfdy(v_out.view_pos)));
    if ((dot(N, v_out.view_pos) < 0.0f) != facing) {
      N = -N;
    }
  }
  else {
    /* Workbench normalizes the interpolated normal before storing it. */
    N = normalize(N);
  }

  const float3 V = view.view_incident_vector(v_out.view_pos);
  const float2 uv = workbench::matcap_uv_compute(V, N, srt.matcap_flip);
  const float3 diffuse = textureLod(srt.matcap_tx, float3(uv, 0.0f), 0.0f).rgb;
  const float3 specular = textureLod(srt.matcap_tx, float3(uv, 1.0f), 0.0f).rgb;
  const float3 shaded = diffuse * v_out.base_color + specular * srt.matcap_specular;

  float3 color = tint.apply(shaded,
                            v_out.tint_mode,
                            v_out.face_set_factor,
                            v_out.mask_factor,
                            v_out.first_tri,
                            primitive);
  int edge_bits = 7;
  if (v_out.wire_mode == SS_WIRE_TRI_MASK) {
    const int tri = v_out.first_tri + primitive;
    edge_bits = int((wire_edges.wire_edge_tris[tri / 10] >> uint(3 * (tri % 10))) & 7u);
  }
  color = wires_apply(color,
                      v_out.grid_xy,
                      bary,
                      primitive,
                      edge_bits,
                      v_out.wire_mode,
                      float4(v_out.wire_rgb, srt.wire_color.a),
                      srt.wire_back,
                      0.0f,
                      srt.wire_smooth,
                      srt.wire_kernel);
  if (srt.display_out) [[static_branch]] {
    color = display_encode(color);
    if (srt.display_clamp) {
      color = clamp(color, float3(0.0f), float3(1.0f));
    }
  }
  frag_out.color = float4(color, 1.0f);
  frag_out.depth = frag_coord.z;
}

PipelineGraphic mesh_matcap(vert,
                            frag,
                            Resources{.display_out = false, .wires = false},
                            VertConstants{.flip_y = false});
PipelineGraphic mesh_matcap_display(vert,
                                    frag,
                                    Resources{.display_out = true, .wires = false},
                                    VertConstants{.flip_y = true});
PipelineGraphic mesh_matcap_display_depth(vert,
                                          frag_depth,
                                          Resources{.display_out = true, .wires = false},
                                          VertConstants{.flip_y = true});
/* F6: with the wireframe overlay's wires (SHARiT's frame only). */
PipelineGraphic mesh_matcap_display_wires(vert,
                                          frag_wires,
                                          Resources{.display_out = true, .wires = true},
                                          VertConstants{.flip_y = true});
PipelineGraphic mesh_matcap_display_depth_wires(vert,
                                                frag_depth_wires,
                                                Resources{.display_out = true, .wires = true},
                                                VertConstants{.flip_y = true});

}  // namespace sharit_sculpt::surface
