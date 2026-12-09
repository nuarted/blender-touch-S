/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editor/io
 *
 * -=S=- (SHARiT_USD_PLAN.md, U6): Make USD Instances Real. A group of USD scene-graph instances
 * imported as points (one point cloud instancing the prototype's collection, the importer's
 * Instances mode) becomes again what the Objects mode makes: one empty per instance, instancing
 * the same collection, with the instance's USD name and its transform, under the group's
 * parent, in the group's collections. The group's object goes. Blender's own Make Instances Real
 * also gives objects back, under generic names; this gives the import's.
 */

#ifdef WITH_USD

#  include <cstring>
#  include <string>

#  include "BLI_math_matrix.hh"
#  include "BLI_math_quaternion.hh"
#  include "BLI_string.hh"
#  include "BLI_vector.hh"

#  include "BKE_attribute.hh"
#  include "BKE_collection.hh"
#  include "BKE_context.hh"
#  include "BKE_idprop.hh"
#  include "BKE_lib_id.hh"
#  include "BKE_main.hh"
#  include "BKE_modifier.hh"
#  include "BKE_node.hh"
#  include "BKE_object.hh"
#  include "BKE_report.hh"

#  include "DEG_depsgraph.hh"
#  include "DEG_depsgraph_build.hh"
#  include "DEG_depsgraph_query.hh"

#  include "DNA_collection_types.h"
#  include "DNA_modifier_types.h"
#  include "DNA_node_types.h"
#  include "DNA_object_types.h"
#  include "DNA_pointcloud_types.h"

#  include "WM_api.hh"
#  include "WM_types.hh"

#  include "io_usd.hh"

namespace blender {

/* Matches io/usd/intern/usd_reader_instance_group.hh. */
static const char *const usd_instance_names_prop = "usd_instance_names";

/** The collection a points group instances (its Collection Info node), or null. */
static Collection *group_collection(Object *ob)
{
  ModifierData *md = BKE_modifiers_findby_type(ob, eModifierType_Nodes);
  NodesModifierData *nmd = reinterpret_cast<NodesModifierData *>(md);
  bNodeTree *ntree = nmd ? nmd->node_group : nullptr;
  bNode *node = ntree ? bke::node_find_node_by_name(*ntree, "Collection Info") : nullptr;
  bNodeSocket *sock = node ? bke::node_find_socket(*node, SOCK_IN, "Collection"_ustr) : nullptr;
  return sock ? static_cast<bNodeSocketValueCollection *>(sock->default_value)->value : nullptr;
}

static bool is_points_group(const Object *ob)
{
  return ob && ob->type == OB_POINTCLOUD && ob->id.properties &&
         IDP_GetPropertyFromGroup(ob->id.properties, usd_instance_names_prop) != nullptr;
}

/** The group's instances as objects; how many. */
static int make_real(bContext *C, Object *group)
{
  Main *bmain = CTX_data_main(C);
  Scene *scene = CTX_data_scene(C);
  Depsgraph *depsgraph = CTX_data_ensure_evaluated_depsgraph(C);
  Collection *collection = group_collection(group);
  const PointCloud *points = id_cast<const PointCloud *>(group->data);
  if (collection == nullptr || points == nullptr) {
    return 0;
  }

  Vector<std::string> names;
  const IDProperty *prop = IDP_GetPropertyFromGroup(group->id.properties, usd_instance_names_prop);
  if (prop && prop->type == IDP_STRING) {
    std::string all = IDP_string_get(prop);
    size_t at = 0;
    while (at < all.size()) {
      const size_t end = all.find('\n', at);
      names.append(all.substr(at, end == std::string::npos ? std::string::npos : end - at));
      at = end == std::string::npos ? all.size() : end + 1;
    }
  }

  const bke::AttributeAccessor attributes = points->attributes();
  const Span<float3> positions = points->positions();
  const VArraySpan<math::Quaternion> orientations = *attributes.lookup_or_default<math::Quaternion>(
      "orientation", bke::AttrDomain::Point, math::Quaternion::identity());
  const VArraySpan<float3> scales = *attributes.lookup_or_default<float3>(
      "scale", bke::AttrDomain::Point, float3(1.0f));

  const Object *group_eval = DEG_get_evaluated(depsgraph, group);
  const float4x4 group_world = group_eval ? group_eval->object_to_world() :
                                            group->object_to_world();

  for (const int i : positions.index_range()) {
    const std::string name = i < names.size() ? names[i] : std::string(group->id.name + 2);
    Object *ob = BKE_object_add_only_object(bmain, OB_EMPTY, name.c_str());
    ob->instance_collection = collection;
    id_us_plus(&collection->id);
    ob->transflag |= OB_DUPLICOLLECTION;
    ob->parent = group->parent;
    ob->partype = PAROBJECT;
    BKE_collection_object_add_from(bmain, scene, group, ob);
    const float4x4 local = math::from_loc_rot_scale<float4x4>(
        positions[i], orientations[i], scales[i]);
    const float4x4 world = group_world * local;
    if (ob->parent) {
      const Object *parent_eval = DEG_get_evaluated(depsgraph, ob->parent);
      const float4x4 parent_world = parent_eval ? parent_eval->object_to_world() :
                                                  ob->parent->object_to_world();
      const float4x4 parent_inverse = math::invert(parent_world);
      memcpy(ob->parentinv, parent_inverse.ptr(), sizeof(ob->parentinv));
    }
    BKE_object_apply_mat4(ob, world.ptr(), false, true);
    DEG_id_tag_update(&ob->id, ID_RECALC_TRANSFORM);
  }
  const int count = int(positions.size());
  BKE_id_delete(bmain, group);
  return count;
}

static bool usd_instances_make_real_poll(bContext *C)
{
  return is_points_group(CTX_data_active_object(C)) ||
         !CTX_data_collection_get(C, "selected_objects").is_empty();
}

static wmOperatorStatus usd_instances_make_real_exec(bContext *C, wmOperator *op)
{
  Vector<Object *> groups;
  CTX_DATA_BEGIN (C, Object *, ob, selected_objects) {
    if (is_points_group(ob)) {
      groups.append(ob);
    }
  }
  CTX_DATA_END;
  Object *active = CTX_data_active_object(C);
  if (groups.is_empty() && is_points_group(active)) {
    groups.append(active);
  }
  if (groups.is_empty()) {
    BKE_report(op->reports, RPT_WARNING, "No USD instances imported as points are selected");
    return OPERATOR_CANCELLED;
  }
  int made = 0;
  for (Object *group : groups) {
    made += make_real(C, group);
  }
  Main *bmain = CTX_data_main(C);
  DEG_relations_tag_update(bmain);
  WM_event_add_notifier(C, NC_SCENE | ND_OB_ACTIVE, CTX_data_scene(C));
  WM_event_add_notifier(C, NC_SCENE | ND_LAYER_CONTENT, CTX_data_scene(C));
  BKE_reportf(op->reports, RPT_INFO, "Made %d USD instances real", made);
  return OPERATOR_FINISHED;
}

void WM_OT_usd_instances_make_real(wmOperatorType *ot)
{
  ot->name = "Make USD Instances Real";
  ot->idname = "WM_OT_usd_instances_make_real";
  ot->description =
      "Bring USD instances imported as points back as objects, one per instance, with their "
      "USD names and transforms";
  ot->exec = usd_instances_make_real_exec;
  ot->poll = usd_instances_make_real_poll;
  ot->flag = OPTYPE_REGISTER | OPTYPE_UNDO;
}

}  // namespace blender

#endif /* WITH_USD */
