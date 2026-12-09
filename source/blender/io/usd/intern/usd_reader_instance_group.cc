/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup io_usd
 */

#include "usd_reader_instance_group.hh"

#include "BKE_attribute.hh"
#include "BKE_geometry_set.hh"
#include "BKE_idprop.hh"
#include "BKE_modifier.hh"
#include "BKE_node.hh"
#include "BKE_node_legacy_types.hh"
#include "BKE_node_runtime.hh"
#include "BKE_node_tree_update.hh"
#include "BKE_object.hh"
#include "BKE_pointcloud.hh"
#include "BLI_listbase.hh"
#include "BLI_math_matrix.hh"
#include "BLI_math_quaternion_types.hh"
#include "BLI_string.hh"

#include "DNA_collection_types.h"
#include "DNA_node_types.h"
#include "DNA_object_types.h"
#include "DNA_pointcloud_types.h"

#include <pxr/base/gf/matrix4d.h>
#include <pxr/base/gf/matrix4f.h>
#include <pxr/usd/usdGeom/xformable.h>
#include <pxr/usd/usdShade/materialBindingAPI.h>

#include <string>

namespace blender::io::usd {

USDInstanceGroupReader::USDInstanceGroupReader(const std::vector<pxr::UsdPrim> &instances,
                                               const pxr::SdfPath &proto_path,
                                               const USDImportParams &import_params,
                                               const ImportSettings &settings)
    : USDXformReader(instances.front(), import_params, settings),
      instances_(instances),
      proto_path_(proto_path)
{
  /* Named for what it holds: "<first instance's prototype>_instances". */
  const pxr::UsdPrim proto = instances.front().GetPrototype();
  group_name_ = (proto ? proto.GetName().GetString() : std::string(name_)) + "_instances";
  name_ = group_name_;
}

bool usd_instance_fits_points(const pxr::UsdPrim &instance)
{
  const pxr::UsdGeomXformable xformable(instance);
  if (!xformable || xformable.TransformMightBeTimeVarying()) {
    return false;
  }
  bool reset_xform_stack = false;
  pxr::GfMatrix4d xform;
  if (!xformable.GetLocalTransformation(&xform, &reset_xform_stack) || reset_xform_stack) {
    return false;
  }
  /* No shear: a point's rotation and scale must give the transform back. */
  const pxr::GfVec3d x = xform.GetRow3(0), y = xform.GetRow3(1), z = xform.GetRow3(2);
  const double lx = x.GetLength(), ly = y.GetLength(), lz = z.GetLength();
  if (lx == 0.0 || ly == 0.0 || lz == 0.0) {
    return false;
  }
  constexpr double eps = 1e-5;
  if (std::abs(pxr::GfDot(x, y)) > eps * lx * ly || std::abs(pxr::GfDot(y, z)) > eps * ly * lz ||
      std::abs(pxr::GfDot(z, x)) > eps * lz * lx)
  {
    return false;
  }
  /* Nothing of its own besides its transform: no material binding, no authored visibility,
   * purpose or custom attributes. */
  if (instance.HasAPI<pxr::UsdShadeMaterialBindingAPI>()) {
    return false;
  }
  for (const pxr::UsdAttribute &attr : instance.GetAuthoredAttributes()) {
    const std::string name = attr.GetName().GetString();
    if (name.rfind("xformOp", 0) != 0) {
      return false;
    }
  }
  for (const pxr::UsdRelationship &rel : instance.GetAuthoredRelationships()) {
    (void)rel;
    return false;
  }
  return true;
}

std::optional<XformResult> USDInstanceGroupReader::get_local_usd_xform(
    const pxr::UsdTimeCode /*time*/) const
{
  return XformResult(pxr::GfMatrix4f(1.0f), true);
}

void USDInstanceGroupReader::create_object(Main *bmain)
{
  PointCloud *pointcloud = BKE_pointcloud_add(bmain, name_.c_str());
  this->object_ = BKE_object_add_only_object(bmain, OB_POINTCLOUD, name_.c_str());
  this->object_->data = id_cast<ID *>(pointcloud);
}

static bNode *add_named_attribute_node(bNodeTree *ntree, const char *name, int8_t prop_type)
{
  bNode *node = bke::node_add_static_node(nullptr, *ntree, GEO_NODE_INPUT_NAMED_ATTRIBUTE);
  auto *storage = reinterpret_cast<NodeGeometryInputNamedAttribute *>(node->storage);
  storage->data_type = prop_type;
  bNodeSocket *socket = bke::node_find_socket(*node, SOCK_IN, "Name"_ustr);
  STRNCPY(static_cast<bNodeSocketValueString *>(socket->default_value)->value, name);
  return node;
}

void USDInstanceGroupReader::read_object_data(Main *bmain, const pxr::UsdTimeCode time)
{
  const int64_t count = int64_t(instances_.size());
  PointCloud *pointcloud = id_cast<PointCloud *>(object_->data);
  if (pointcloud->totpoint != count) {
    PointCloud *sized = BKE_pointcloud_new_nomain(PointCloudType::Points, int(count));
    BKE_pointcloud_nomain_to_pointcloud(sized, pointcloud);
  }

  MutableSpan<float3> positions = pointcloud->positions_for_write();
  bke::MutableAttributeAccessor attributes = pointcloud->attributes_for_write();
  bke::SpanAttributeWriter<math::Quaternion> orientations =
      attributes.lookup_or_add_for_write_only_span<math::Quaternion>("orientation",
                                                                     bke::AttrDomain::Point);
  bke::SpanAttributeWriter<float3> scales = attributes.lookup_or_add_for_write_only_span<float3>(
      "scale", bke::AttrDomain::Point);

  std::string names;
  for (const int64_t i : IndexRange(count)) {
    const pxr::UsdPrim &instance = instances_[i];
    bool reset_xform_stack = false;
    pxr::GfMatrix4d xform(1.0);
    pxr::UsdGeomXformable(instance).GetLocalTransformation(&xform, &reset_xform_stack, time);
    float4x4 mat;
    pxr::GfMatrix4f(xform).Get(mat.ptr());
    float3 location, scale;
    math::Quaternion rotation;
    math::to_loc_rot_scale<true>(mat, location, rotation, scale);
    positions[i] = location;
    orientations.span[i] = rotation;
    scales.span[i] = scale;
    names += instance.GetName().GetString();
    names += '\n';
  }
  orientations.finish();
  scales.finish();
  pointcloud->tag_positions_changed();

  /* The instances' names, for bringing them back as objects (WM_OT_usd_instances_make_real). */
  IDProperty *props = IDP_EnsureProperties(&object_->id);
  IDP_ReplaceInGroup(props, bke::idprop::create(USD_INSTANCE_NAMES_PROP, names).release());

  /* Points -> Instance on Points (the prototype's collection, as one instance) -> output. */
  ModifierData *md = BKE_modifier_new(eModifierType_Nodes);
  BLI_addtail(&object_->modifiers, md);
  BKE_modifiers_persistent_uid_init(*object_, *md);
  NodesModifierData &nmd = *reinterpret_cast<NodesModifierData *>(md);
  nmd.node_group = bke::node_tree_add_tree(bmain, "USD Instances", "GeometryNodeTree");
  bNodeTree *ntree = nmd.node_group;
  ntree->tree_interface.add_socket(
      "Geometry", "", "NodeSocketGeometry", NODE_INTERFACE_SOCKET_OUTPUT, nullptr);
  ntree->tree_interface.add_socket(
      "Geometry", "", "NodeSocketGeometry", NODE_INTERFACE_SOCKET_INPUT, nullptr);
  bNode *group_input = bke::node_add_static_node(nullptr, *ntree, NODE_GROUP_INPUT);
  group_input->location[0] = -400.0f;
  bNode *group_output = bke::node_add_static_node(nullptr, *ntree, NODE_GROUP_OUTPUT);
  group_output->location[0] = 500.0f;
  group_output->flag |= NODE_DO_OUTPUT;
  bNode *instance_on_points = bke::node_add_static_node(
      nullptr, *ntree, GEO_NODE_INSTANCE_ON_POINTS);
  instance_on_points->location[0] = 300.0f;
  bNode *collection_info = bke::node_add_static_node(nullptr, *ntree, GEO_NODE_COLLECTION_INFO);
  collection_info->location[0] = 100.0f;
  collection_info->location[1] = -300.0f;
  bNode *rotation = add_named_attribute_node(ntree, "orientation", CD_PROP_QUATERNION);
  rotation->location[0] = 100.0f;
  rotation->location[1] = -500.0f;
  bNode *scale = add_named_attribute_node(ntree, "scale", CD_PROP_FLOAT3);
  scale->location[0] = 100.0f;
  scale->location[1] = -700.0f;

  bke::node_add_link(*ntree,
                     *group_input,
                     *group_input->outputs.first(),
                     *instance_on_points,
                     *bke::node_find_socket(*instance_on_points, SOCK_IN, "Points"_ustr));
  bke::node_add_link(*ntree,
                     *collection_info,
                     *bke::node_find_socket(*collection_info, SOCK_OUT, "Instances"_ustr),
                     *instance_on_points,
                     *bke::node_find_socket(*instance_on_points, SOCK_IN, "Instance"_ustr));
  bke::node_add_link(*ntree,
                     *rotation,
                     *bke::node_find_socket(*rotation, SOCK_OUT, "Attribute"_ustr),
                     *instance_on_points,
                     *bke::node_find_socket(*instance_on_points, SOCK_IN, "Rotation"_ustr));
  bke::node_add_link(*ntree,
                     *scale,
                     *bke::node_find_socket(*scale, SOCK_OUT, "Attribute"_ustr),
                     *instance_on_points,
                     *bke::node_find_socket(*instance_on_points, SOCK_IN, "Scale"_ustr));
  bke::node_add_link(*ntree,
                     *instance_on_points,
                     *bke::node_find_socket(*instance_on_points, SOCK_OUT, "Instances"_ustr),
                     *group_output,
                     *group_output->inputs.first());
  BKE_ntree_update_after_single_tree_change(*bmain, *ntree);
  BKE_object_modifier_set_active(object_, md);

  USDXformReader::read_object_data(bmain, time);
}

void USDInstanceGroupReader::set_collection(Main *bmain, Collection &coll)
{
  ModifierData *md = object_ ? BKE_modifiers_findby_type(object_, eModifierType_Nodes) : nullptr;
  NodesModifierData *nmd = reinterpret_cast<NodesModifierData *>(md);
  bNodeTree *ntree = nmd ? nmd->node_group : nullptr;
  bNode *node = ntree ? bke::node_find_node_by_name(*ntree, "Collection Info") : nullptr;
  bNodeSocket *sock = node ? bke::node_find_socket(*node, SOCK_IN, "Collection"_ustr) : nullptr;
  if (!sock) {
    BLI_assert_unreachable();
    return;
  }
  auto *value = static_cast<bNodeSocketValueCollection *>(sock->default_value);
  if (value->value != &coll) {
    value->value = &coll;
    BKE_ntree_update_tag_socket_property(ntree, sock);
    BKE_ntree_update_after_single_tree_change(*bmain, *ntree);
  }
}

}  // namespace blender::io::usd
