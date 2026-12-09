/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup io_usd
 *
 * -=S=- (SHARiT_USD_PLAN.md, U6): many USD scene-graph instances of one prototype under one
 * parent, read as one point cloud object that instances the prototype's collection with Geometry
 * Nodes (as #USDPointInstancerReader does a PointInstancer), in place of one object per instance
 * (#USDInstanceReader): a few bytes per instance instead of an object's.
 *
 * Each point holds its instance's local transform (`position`, `orientation`, `scale`); the
 * instances' USD names, in point order, are kept on the object (#USD_INSTANCE_NAMES_PROP), so
 * `WM_OT_usd_instances_make_real` can bring the objects back with their names.
 */

#pragma once

#include "usd_reader_xform.hh"

#include <pxr/usd/usd/prim.h>

#include <string>
#include <vector>

namespace blender {

struct Collection;

namespace io::usd {

/** The object's ID property with the instances' USD names, one per line, in point order. */
constexpr const char *USD_INSTANCE_NAMES_PROP = "usd_instance_names";

class USDInstanceGroupReader : public USDXformReader {
 private:
  /** The instance prims, in USD's child order (the points' order). */
  std::vector<pxr::UsdPrim> instances_;
  pxr::SdfPath proto_path_;
  /** The object's name (`name_` refers to it). */
  std::string group_name_;

 public:
  /** `instances`: at least one; all instances of `proto_path` with one parent. */
  USDInstanceGroupReader(const std::vector<pxr::UsdPrim> &instances,
                         const pxr::SdfPath &proto_path,
                         const USDImportParams &import_params,
                         const ImportSettings &settings);

  bool valid() const override
  {
    return !instances_.empty();
  }

  void create_object(Main *bmain) override;
  void read_object_data(Main *bmain, pxr::UsdTimeCode time) override;

  const pxr::SdfPath &proto_path() const
  {
    return proto_path_;
  }
  int64_t instance_count() const
  {
    return int64_t(instances_.size());
  }

  /** The prototype's collection, instanced on every point. */
  void set_collection(Main *bmain, Collection &coll);

 protected:
  /* The group's object sits at its parent's origin: the points carry the instances' transforms. */
  std::optional<XformResult> get_local_usd_xform(pxr::UsdTimeCode time) const override;
};

/**
 * Whether an instance prim may become a point without anything of it being lost besides being
 * a separate object: its transform is not animated and has no shear, and it has no material
 * binding, authored visibility or custom attributes of its own (decision 39).
 */
bool usd_instance_fits_points(const pxr::UsdPrim &instance);

}  // namespace io::usd
}  // namespace blender
