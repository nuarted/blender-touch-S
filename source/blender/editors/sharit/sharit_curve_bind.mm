/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit
 *
 * Native curve widgets' sources (see sharit_curve_bind.hh). CurveProfile: the path's points with
 * their handle types and stored handles, the selection and the active point, the preset, the
 * clipping flag and rectangle and the view rectangle. Written back as
 * `interface_template_curve_profile.cc` leaves a profile after an edit: a new path array, then
 * `BKE_curveprofile_update` (which rebuilds the table and the segments). CurveMapping: the active
 * channel's points (`cm[cur]`) with their handle types (Auto, Auto Clamped, Vector) and
 * selection, the clipping flag and rectangle, the view rectangle and the extend mode; written back
 * as `interface_templates.cc`'s curve buttons leave it: a new point array, then
 * `BKE_curvemapping_changed` (which sorts, removes doubles where asked, and rebuilds the table).
 */

#import "SKCurveView.h"

#include <climits>
#include <cmath>
#include <cstdio>

#include "MEM_guardedalloc.h"

#include "BKE_colortools.hh"
#include "BKE_curveprofile.h"


#include "DNA_color_types.h"
#include "DNA_curve_enums.h"
#include "DNA_curveprofile_types.h"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "sharit_curve_bind.hh"

#if !__has_feature(objc_arc)
#  error "sharit_curve_bind.mm must be compiled with -fobjc-arc"
#endif

namespace blender::ed::sharit {

/** Blender's own limit on a profile's points (`PROF_TABLE_MAX` in `curveprofile.cc`, not in a
 * header). */
static constexpr int k_profile_points_max = 512;

/* The kit's handle types and Blender's (`HD_*`): the kit keeps one type per point, Blender one
 * per handle; a point reads its first handle's type and writes it to both. */
static SKCurveHandleType kit_handle(const char hd)
{
  switch (hd) {
    case HD_VECT:
      return SKCurveHandleVector;
    case HD_FREE:
      return SKCurveHandleFree;
    case HD_ALIGN:
    case HD_ALIGN_DOUBLESIDE:
      return SKCurveHandleAligned;
    case HD_AUTO_ANIM:
      return SKCurveHandleAutoClamped;
    default:
      return SKCurveHandleAuto;
  }
}

static char blender_handle(const int kit)
{
  switch (SKCurveHandleType(kit)) {
    case SKCurveHandleVector:
      return HD_VECT;
    case SKCurveHandleFree:
      return HD_FREE;
    case SKCurveHandleAligned:
      return HD_ALIGN;
    case SKCurveHandleAutoClamped:
      return HD_AUTO_ANIM;
    default:
      return HD_AUTO;
  }
}

static CGRect cg_rect(const rctf &r)
{
  return CGRectMake(r.xmin, r.ymin, r.xmax - r.xmin, r.ymax - r.ymin);
}

static rctf rctf_from(const float r[4])
{
  rctf out;
  out.xmin = r[0];
  out.ymin = r[1];
  out.xmax = r[2];
  out.ymax = r[3];
  return out;
}

class ProfileSource : public CurveSource {
 public:
  explicit ProfileSource(const PointerRNA &profile) : profile_ptr_(profile) {}

  bool valid() const override
  {
    return profile_ptr_.data != nullptr;
  }

  int kind() const override
  {
    return SKCurveKindProfile;
  }

  std::string stamp() const override
  {
    const CurveProfile *p = profile();
    if (p == nullptr) {
      return "";
    }
    std::string s = std::to_string(p->path_len) + ":" + std::to_string(int(p->preset)) + ":" +
                    std::to_string(int(p->flag)) + ":";
    char buf[96];
    for (int i = 0; i < p->path_len; i++) {
      const CurveProfilePoint &pt = p->path[i];
      snprintf(buf, sizeof(buf), "%.5f,%.5f,%d,%d,%.4f,%.4f,%.4f,%.4f,%d;", pt.x, pt.y, pt.h1,
               pt.h2, pt.h1_loc[0], pt.h1_loc[1], pt.h2_loc[0], pt.h2_loc[1], int(pt.flag));
      s += buf;
    }
    return s;
  }

  void read(SKCurveModel *model, std::vector<CurveOrigin> *r_origins) const override
  {
    const CurveProfile *p = profile();
    if (p == nullptr) {
      return;
    }
    NSMutableArray<SKCurvePoint *> *points = [NSMutableArray array];
    NSInteger active = -1;
    r_origins->clear();
    for (int i = 0; i < p->path_len; i++) {
      const CurveProfilePoint &pt = p->path[i];
      CurveOrigin o;
      o.x = pt.x;
      o.y = pt.y;
      o.h1 = pt.h1;
      o.h2 = pt.h2;
      o.h1_loc[0] = pt.h1_loc[0];
      o.h1_loc[1] = pt.h1_loc[1];
      o.h2_loc[0] = pt.h2_loc[0];
      o.h2_loc[1] = pt.h2_loc[1];
      o.kit_type = int(kit_handle(pt.h1));
      r_origins->push_back(o);
      [points addObject:[SKCurvePoint pointWithLocation:CGPointMake(pt.x, pt.y)
                                             handleType:kit_handle(pt.h1)
                                                handle1:CGPointMake(pt.h1_loc[0], pt.h1_loc[1])
                                                handle2:CGPointMake(pt.h2_loc[0], pt.h2_loc[1])
                                               selected:(pt.flag & PROF_SELECT) != 0
                                                    tag:i]];
      if (pt.flag & PROF_ACTIVE) {
        active = i;
      }
    }
    model.preset = SKCurveProfilePreset(p->preset);
    model.segments = p->segments_len;
    model.clipping = (p->flag & PROF_USE_CLIP) != 0;
    model.clipRect = cg_rect(p->clip_rect);
    model.viewRect = cg_rect(p->view_rect);
    model.points = points;
    model.activeIndex = active;
  }

  void write(const CurveSnapshot &snapshot) override
  {
    CurveProfile *p = profile();
    if (p == nullptr || snapshot.points.size() < 2) {
      return;
    }
    const int n = int(std::min<size_t>(snapshot.points.size(), k_profile_points_max - 1));
    CurveProfilePoint *path = MEM_new_array<CurveProfilePoint>(size_t(n), __func__);
    for (int i = 0; i < n; i++) {
      const CurveSnapshot::Point &sp = snapshot.points[i];
      CurveProfilePoint &pt = path[i];
      pt.x = sp.x;
      pt.y = sp.y;
      /* By default (a new point, or one whose handle type was changed in the canvas): the
       * kit's type on both handles and the kit's handles. */
      pt.h1 = pt.h2 = blender_handle(sp.type);
      pt.h1_loc[0] = sp.h1[0];
      pt.h1_loc[1] = sp.h1[1];
      pt.h2_loc[0] = sp.h2[0];
      pt.h2_loc[1] = sp.h2[1];
      const bool kit_stores = sp.type == int(SKCurveHandleFree) ||
                              sp.type == int(SKCurveHandleAligned);
      if (sp.tag >= 0 && sp.tag < int(snapshot.origins.size()) &&
          snapshot.origins[sp.tag].kit_type == sp.type)
      {
        /* A point read from Blender whose type wasn't changed: both of its own types; its own
         * handle locations (the kit computes auto and vector handles itself, which would
         * overwrite a free or aligned second handle), moved with the point, or the kit's where
         * the kit stores them (a dragged free or aligned handle). */
        const CurveOrigin &o = snapshot.origins[sp.tag];
        const bool mirrored = fabsf(sp.x - o.y) < 1e-6f && fabsf(sp.y - o.x) < 1e-6f &&
                              !(fabsf(sp.x - o.x) < 1e-6f && fabsf(sp.y - o.y) < 1e-6f);
        if (mirrored) {
          /* Reverse Path, as `BKE_curveprofile_reverse`: types swapped, handles mirrored and
           * swapped. */
          pt.h1 = o.h2;
          pt.h2 = o.h1;
          if (!kit_stores) {
            pt.h1_loc[0] = o.h2_loc[1];
            pt.h1_loc[1] = o.h2_loc[0];
            pt.h2_loc[0] = o.h1_loc[1];
            pt.h2_loc[1] = o.h1_loc[0];
          }
        }
        else {
          pt.h1 = o.h1;
          pt.h2 = o.h2;
          if (!kit_stores) {
            const float dx = sp.x - o.x, dy = sp.y - o.y;
            pt.h1_loc[0] = o.h1_loc[0] + dx;
            pt.h1_loc[1] = o.h1_loc[1] + dy;
            pt.h2_loc[0] = o.h2_loc[0] + dx;
            pt.h2_loc[1] = o.h2_loc[1] + dy;
          }
        }
      }
      int flag = sp.selected ? PROF_SELECT : 0;
      if (i == snapshot.active) {
        flag |= PROF_ACTIVE;
      }
      pt.flag = eCurveProfilePoint_Flag(flag);
      pt.profile = p;
    }
    MEM_SAFE_DELETE(p->path);
    p->path = path;
    p->path_len = short(n);
    p->preset = eCurveProfilePresets(snapshot.preset);
    int flag = int(p->flag) & ~PROF_USE_CLIP;
    if (snapshot.clipping) {
      flag |= PROF_USE_CLIP;
    }
    p->flag = eCurveProfile_Flag(flag);
    p->clip_rect = rctf_from(snapshot.clip);
    p->view_rect = rctf_from(snapshot.view);
    /* (The model already clipped and removed doubles as Blender's edits do.) */
    BKE_curveprofile_update(p, PROF_UPDATE_NONE);
  }

 private:
  CurveProfile *profile() const
  {
    return static_cast<CurveProfile *>(profile_ptr_.data);
  }
  PointerRNA profile_ptr_;
};

class MappingSource : public CurveSource {
 public:
  explicit MappingSource(const PointerRNA &mapping) : mapping_ptr_(mapping) {}
  bool valid() const override
  {
    return map() != nullptr;
  }
  int kind() const override
  {
    return SKCurveKindMapping;
  }
  std::string stamp() const override
  {
    const CurveMapping *m = mapping();
    const CurveMap *cuma = map();
    if (cuma == nullptr) {
      return "";
    }
    std::string s = std::to_string(m->cur) + ":" + std::to_string(int(m->flag)) + ":" +
                    std::to_string(cuma->totpoint) + ":";
    char buf[64];
    snprintf(buf, sizeof(buf), "%.4f,%.4f,%.4f,%.4f;", m->clipr.xmin, m->clipr.ymin,
             m->clipr.xmax, m->clipr.ymax);
    s += buf;
    for (int i = 0; i < cuma->totpoint; i++) {
      const CurveMapPoint &pt = cuma->curve[i];
      snprintf(buf, sizeof(buf), "%.5f,%.5f,%d;", pt.x, pt.y, int(pt.flag));
      s += buf;
    }
    return s;
  }
  void read(SKCurveModel *model, std::vector<CurveOrigin> *r_origins) const override
  {
    const CurveMapping *m = mapping();
    const CurveMap *cuma = map();
    if (cuma == nullptr) {
      return;
    }
    NSMutableArray<SKCurvePoint *> *points = [NSMutableArray array];
    NSInteger active = -1;
    r_origins->clear();
    for (int i = 0; i < cuma->totpoint; i++) {
      const CurveMapPoint &pt = cuma->curve[i];
      const SKCurveHandleType type = (pt.flag & CUMA_HANDLE_VECTOR) ? SKCurveHandleVector :
                                     (pt.flag & CUMA_HANDLE_AUTO_ANIM) ?
                                                                      SKCurveHandleAutoClamped :
                                                                      SKCurveHandleAuto;
      CurveOrigin o;
      o.x = pt.x;
      o.y = pt.y;
      o.kit_type = int(type);
      r_origins->push_back(o);
      const bool selected = (pt.flag & CUMA_SELECT) != 0;
      [points addObject:[SKCurvePoint pointWithLocation:CGPointMake(pt.x, pt.y)
                                             handleType:type
                                                handle1:CGPointZero
                                                handle2:CGPointZero
                                               selected:selected
                                                    tag:i]];
      if (selected && active < 0) {
        active = i;
      }
    }
    model.clipping = (m->flag & CUMA_DO_CLIP) != 0;
    model.clipRect = cg_rect(m->clipr);
    model.viewRect = cg_rect(m->curr);
    model.extend = (m->flag & CUMA_EXTEND_EXTRAPOLATE) ? SKCurveExtendExtrapolated :
                                                          SKCurveExtendHorizontal;
    model.points = points;
    model.activeIndex = active;
  }
  void write(const CurveSnapshot &snapshot) override
  {
    CurveMapping *m = mapping();
    CurveMap *cuma = map();
    if (cuma == nullptr || snapshot.points.size() < 2) {
      return;
    }
    const int n = int(std::min<size_t>(snapshot.points.size(), SHRT_MAX));
    CurveMapPoint *curve = MEM_new_array<CurveMapPoint>(size_t(n), __func__);
    for (int i = 0; i < n; i++) {
      const CurveSnapshot::Point &sp = snapshot.points[i];
      CurveMapPoint &pt = curve[i];
      pt.x = sp.x;
      pt.y = sp.y;
      int flag = sp.selected ? CUMA_SELECT : 0;
      if (sp.type == int(SKCurveHandleVector)) {
        flag |= CUMA_HANDLE_VECTOR;
      }
      else if (sp.type == int(SKCurveHandleAutoClamped)) {
        flag |= CUMA_HANDLE_AUTO_ANIM;
      }
      pt.flag = eCurveMapPoint_Flag(flag);
    }
    MEM_SAFE_DELETE(cuma->curve);
    cuma->curve = curve;
    cuma->totpoint = short(n);
    int flag = int(m->flag) & ~(CUMA_DO_CLIP | CUMA_EXTEND_EXTRAPOLATE);
    if (snapshot.clipping) {
      flag |= CUMA_DO_CLIP;
    }
    if (snapshot.extend == int(SKCurveExtendExtrapolated)) {
      flag |= CUMA_EXTEND_EXTRAPOLATE;
    }
    m->flag = eCurveMappingFlags(flag);
    m->clipr = rctf_from(snapshot.clip);
    m->curr = rctf_from(snapshot.view);
    BKE_curvemapping_changed(m, false);
  }

 private:
  CurveMapping *mapping() const
  {
    return static_cast<CurveMapping *>(mapping_ptr_.data);
  }
  CurveMap *map() const
  {
    CurveMapping *m = mapping();
    return (m && m->cur >= 0 && m->cur < 4) ? &m->cm[m->cur] : nullptr;
  }
  PointerRNA mapping_ptr_;
};

std::unique_ptr<CurveSource> curve_source_for(const PointerRNA &owner, PropertyRNA *prop)
{
  if (prop == nullptr || RNA_property_type(prop) != PROP_POINTER) {
    return nullptr;
  }
  PointerRNA o = owner;
  PointerRNA target = RNA_property_pointer_get(&o, prop);
  if (target.data == nullptr) {
    return nullptr;
  }
  if (RNA_struct_is_a(target.type, RNA_CurveProfile)) {
    return std::make_unique<ProfileSource>(target);
  }
  if (RNA_struct_is_a(target.type, RNA_CurveMapping)) {
    return std::make_unique<MappingSource>(target);
  }
  return nullptr;
}

CurveSnapshot curve_snapshot(SKCurveModel *model, const std::vector<CurveOrigin> &origins)
{
  CurveSnapshot s;
  s.origins = origins;
  NSArray<SKCurvePoint *> *points = model.points;
  for (NSUInteger i = 0; i < points.count; i++) {
    SKCurvePoint *pt = points[i];
    CurveSnapshot::Point p;
    p.x = float(pt.location.x);
    p.y = float(pt.location.y);
    p.type = int(pt.handleType);
    CGPoint h1 = pt.handle1, h2 = pt.handle2;
    [model handlesForPointAtIndex:NSInteger(i) handle1:&h1 handle2:&h2];
    p.h1[0] = float(h1.x);
    p.h1[1] = float(h1.y);
    p.h2[0] = float(h2.x);
    p.h2[1] = float(h2.y);
    p.selected = pt.selected;
    p.tag = int(pt.tag);
    s.points.push_back(p);
  }
  s.active = int(model.activeIndex);
  s.preset = int(model.preset);
  s.extend = int(model.extend);
  s.clipping = model.clipping;
  const CGRect c = model.clipRect, v = model.viewRect;
  s.clip[0] = float(CGRectGetMinX(c));
  s.clip[1] = float(CGRectGetMinY(c));
  s.clip[2] = float(CGRectGetMaxX(c));
  s.clip[3] = float(CGRectGetMaxY(c));
  s.view[0] = float(CGRectGetMinX(v));
  s.view[1] = float(CGRectGetMinY(v));
  s.view[2] = float(CGRectGetMaxX(v));
  s.view[3] = float(CGRectGetMaxY(v));
  return s;
}

}  // namespace blender::ed::sharit
