/* SPDX-FileCopyrightText: 2018 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup bke
 */

#pragma once

#include "BLI_math_vector_types.hh"
#include "BLI_span.hh"
struct OpenSubdiv_EvaluatorCache;
struct OpenSubdiv_EvaluatorSettings;
namespace blender {

struct Mesh;
namespace bke::subdiv {

struct Subdiv;

enum eSubdivEvaluatorType {
  SUBDIV_EVALUATOR_TYPE_CPU,
  SUBDIV_EVALUATOR_TYPE_GPU,
};

/** Returns true if evaluator is ready for use. */
bool eval_begin(Subdiv *subdiv,
                eSubdivEvaluatorType evaluator_type,
                OpenSubdiv_EvaluatorCache *evaluator_cache,
                const OpenSubdiv_EvaluatorSettings *settings);

/**
 * \param coarse_vert_positions: optional span of positions to override the mesh positions.
 */
bool eval_begin_from_mesh(Subdiv *subdiv,
                          const Mesh *mesh,
                          eSubdivEvaluatorType evaluator_type,
                          Span<float3> coarse_vert_positions = {},
                          OpenSubdiv_EvaluatorCache *evaluator_cache = nullptr);
bool eval_refine_from_mesh(Subdiv *subdiv, const Mesh *mesh, Span<float3> coarse_vert_positions);

/**
 * Makes sure displacement evaluator is initialized.
 *
 * \note This function must be called once before evaluating displacement or
 * final surface position.
 */
void eval_init_displacement(Subdiv *subdiv);

/* Single point queries. */

/* Evaluate point at a limit surface, with optional derivatives and normal. */

float3 eval_limit_point(Subdiv *subdiv, int ptex_face_index, float u, float v);

/** A point on the limit surface: a ptex face and a location in it (as #OpenSubdiv_PatchCoord). */
struct PatchPoint {
  int ptex_face;
  float u, v;
};

/**
 * #eval_limit_point_and_derivatives for many points at once: on the GPU for large batches where
 * possible (iOS: OpenSubdiv's Metal evaluator), otherwise on the CPU in parallel. With
 * `nudge_degenerate`, points whose derivatives are degenerate are evaluated again slightly inside
 * the face, as #eval_limit_point_and_derivatives does (#eval_limit_point doesn't).
 */
void eval_limit_points_and_derivatives(Subdiv *subdiv,
                                       Span<PatchPoint> points,
                                       bool nudge_degenerate,
                                       MutableSpan<float3> r_P,
                                       MutableSpan<float3> r_dPdu,
                                       MutableSpan<float3> r_dPdv);
/**
 * The limit positions of `points`, each exactly the value #eval_limit_points_and_derivatives gives
 * it in a batch of `batch_points` points (each point is evaluated on its own: the batch's size
 * only picks the GPU or the CPU), without derivatives where that gives the same positions (the
 * CPU). No nudging of degenerate points.
 */
void eval_limit_points_as_batch(Subdiv *subdiv,
                                Span<PatchPoint> points,
                                int64_t batch_points,
                                MutableSpan<float3> r_P);
/**
 * A number that changes whenever the subdivision's limit surface may change (its evaluator's
 * control points are set or refined), unique across evaluators; 0 without an evaluator.
 */
uint64_t eval_data_generation(const Subdiv *subdiv);
/** Points a batch for #eval_limit_points_and_derivatives should hold (memory vs. GPU calls). */
constexpr int64_t EVAL_BATCH_POINTS = 1 << 18;
void eval_limit_point_and_derivatives(Subdiv *subdiv,
                                      int ptex_face_index,
                                      float u,
                                      float v,
                                      float3 &r_P,
                                      float3 &r_dPdu,
                                      float3 &r_dPdv);
void eval_limit_point_and_normal(
    Subdiv *subdiv, int ptex_face_index, float u, float v, float3 &r_P, float3 &r_N);

/** Evaluate smoothly interpolated vertex data (such as ORCO). */
void eval_vert_data(Subdiv *subdiv, int ptex_face_index, float u, float v, float r_vert_data[]);

/** Evaluate face-varying layer (such as UV). */
void eval_face_varying(Subdiv *subdiv,
                       int face_varying_channel,
                       int ptex_face_index,
                       float u,
                       float v,
                       float2 &r_face_varying);

/**
 * \note Expects derivatives to be correct.
 *
 * TODO(sergey): This is currently used together with
 * eval_final_point() which can easily evaluate derivatives.
 * Would be nice to have displacement evaluation function which does not require
 * knowing derivatives ahead of a time.
 */
void eval_displacement(Subdiv *subdiv,
                       int ptex_face_index,
                       float u,
                       float v,
                       const float3 &dPdu,
                       const float3 &dPdv,
                       float3 &r_D);

/** Evaluate point on a limit surface with displacement applied to it. */
float3 eval_final_point(Subdiv *subdiv, int ptex_face_index, float u, float v);

}  // namespace bke::subdiv
}  // namespace blender
