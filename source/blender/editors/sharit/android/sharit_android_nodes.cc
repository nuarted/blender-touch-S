/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- Touch on Android: the node editors' tool control and the compositor backdrop's buttons
 * (the iPad's `node/sharit_node_tools.mm` and `node/sharit_node_backdrop_controls.mm`), shown by
 * `SharitNodeTools.java` over the node editor's region. Blender draws the node canvas itself here;
 * what the iPad's control adds is a finger's way to Blender's gesture tools: with Cut Links, Mute
 * Links, Add Reroute or Lasso a one-finger stroke runs Blender's own operator with the stroke as
 * its path; Circle selects under the finger as Blender's circle select; Annotate draws an
 * annotation stroke with Blender's annotate operator. The backdrop's buttons move it (a drag while
 * Move is on), sample its pixels (a tap while Sample is on), draw the Viewer Border (a drag while
 * Border is on), zoom it and fit it, by Blender's own operators.
 *
 * `ntool\t<slot>\t1\t<x>\t<y>\t<w>\t<h>\t<backdrop 0|1>\t<icons: move,sample,border,out,in,fit>`
 * or `ntool\t<slot>\t0`; Java sends `ntool\t<slot>\t<verb>\t...` back.
 */

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <sstream>
#include <string>
#include <vector>

#include "DNA_node_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "BLI_rect.hh"
#include "BLI_string.hh"

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_image.hh"
#include "BKE_main.hh"
#include "BKE_node.hh"
#include "BKE_screen.hh"

#include "ED_screen.hh"
#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"

#include "IMB_imbuf.hh"
#include "IMB_imbuf_types.hh"

#include "UI_interface_c.hh"
#include "UI_resources.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "sharit_door.hh"

extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit {

namespace android {
std::string icon_png_id(int icon);
}

namespace {

struct Place {
  wmWindow *win = nullptr;
  ScrArea *area = nullptr;
  ARegion *region = nullptr;
};

/** The node editor of a slot (the main editor 'm', the drawer's 'd') with a tree to edit. */
Place place_of(const char slot)
{
  Place p;
  wmWindowManager *wm = static_cast<wmWindowManager *>(G_MAIN->wm.first());
  p.win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
  bScreen *screen = p.win ? WM_window_get_active_screen(p.win) : nullptr;
  if (screen == nullptr || !frame_active()) {
    return p;
  }
  ScrArea *area = nullptr;
  if (slot == 'm') {
    area = frame_main_area(screen);
  }
  else {
    rcti rect;
    ScrArea *drawer = frame_drawer_area(screen, nullptr);
    if (drawer && frame_drawer_rect(&rect) && !frame_shelf_shown()) {
      area = drawer;
    }
  }
  if (area == nullptr || area->spacetype != SPACE_NODE) {
    return p;
  }
  const SpaceNode *snode = reinterpret_cast<const SpaceNode *>(area->spacedata.first());
  if (snode == nullptr || snode->edittree == nullptr) {
    return p;
  }
  ARegion *region = BKE_area_find_region_type(area, RGN_TYPE_WINDOW);
  if (region == nullptr || region->winx < 2 || region->winy < 2) {
    return p;
  }
  p.area = area;
  p.region = region;
  return p;
}

/** Blender's conditions in `draw_nodespace_back_pix` (the iPad's `node_backdrop_shows`). */
bool backdrop_shows(const SpaceNode &snode)
{
  if (!(snode.flag & SNODE_BACKDRAW) || !STREQ(snode.tree_idname, "CompositorNodeTree") ||
      snode.node_tree_sub_type != SNODE_COMPOSITOR_SCENE)
  {
    return false;
  }
  const bNodeTreePath *path = snode.treepath.last();
  const bNodeInstanceKey active_key = snode.nodetree ? snode.nodetree->active_viewer_key :
                                                       bke::NODE_INSTANCE_KEY_NONE;
  const bNodeInstanceKey parent_key = path ? path->parent_key : bke::NODE_INSTANCE_KEY_NONE;
  return parent_key.value == active_key.value;
}

/** The backdrop's pixel under a place of the region (the iPad's `backdrop_sample_text`). */
std::string sample_text(bContext &C, const SpaceNode &snode, const ARegion &region, float x, float y)
{
  Main *bmain = CTX_data_main(&C);
  Image *image = bmain ? BKE_image_ensure_viewer(bmain, IMA_TYPE_COMPOSITE, "Viewer Node") :
                         nullptr;
  if (image == nullptr) {
    return "";
  }
  void *lock = nullptr;
  ImBuf *ibuf = BKE_image_acquire_ibuf(image, nullptr, &lock);
  std::string out;
  if (ibuf != nullptr && ibuf->x > 0 && ibuf->y > 0) {
    const float ox = flag_is_set(ibuf->flags, ImBufFlags::HasDisplayWindow) ?
                         float(ibuf->display_offset[0]) :
                         0.0f;
    const float oy = flag_is_set(ibuf->flags, ImBufFlags::HasDisplayWindow) ?
                         float(ibuf->display_offset[1]) :
                         0.0f;
    const float x0 = (float(region.winx) - snode.zoom * float(ibuf->x)) / 2.0f + snode.xof +
                     ox * snode.zoom;
    const float y0 = (float(region.winy) - snode.zoom * float(ibuf->y)) / 2.0f + snode.yof +
                     oy * snode.zoom;
    const int px = int(std::floor((x - x0) / snode.zoom));
    const int py = int(std::floor((y - y0) / snode.zoom));
    if (px >= 0 && py >= 0 && px < ibuf->x && py < ibuf->y) {
      char line[256] = "";
      if (ibuf->float_buffer.data) {
        const float *f = ibuf->float_buffer.data + (size_t(py) * ibuf->x + px) * ibuf->channels;
        if (ibuf->channels >= 4) {
          snprintf(line,
                   sizeof(line),
                   "X: %d  Y: %d\x1fR: %.4f  G: %.4f\x1f" "B: %.4f  A: %.4f",
                   px,
                   py,
                   f[0],
                   f[1],
                   f[2],
                   f[3]);
        }
        else {
          snprintf(line, sizeof(line), "X: %d  Y: %d\x1fValue: %.4f", px, py, f[0]);
        }
      }
      else if (ibuf->byte_buffer.data) {
        const uchar *b = ibuf->byte_buffer.data + (size_t(py) * ibuf->x + px) * 4;
        snprintf(line,
                 sizeof(line),
                 "X: %d  Y: %d\x1fR: %d  G: %d\x1f" "B: %d  A: %d",
                 px,
                 py,
                 b[0],
                 b[1],
                 b[2],
                 b[3]);
      }
      out = line;
    }
  }
  BKE_image_release_ibuf(image, ibuf, lock);
  return out;
}

std::vector<std::string> split(const std::string &s, const char sep)
{
  std::vector<std::string> f;
  size_t start = 0;
  while (start <= s.size()) {
    const size_t at = std::min(s.find(sep, start), s.size());
    f.push_back(s.substr(start, at - start));
    start = at + 1;
  }
  return f;
}

/** `x,y[,p];...` in region pixels from the top left, to Blender's (from the bottom left). */
std::vector<std::array<float, 3>> points_of(const std::string &s, const int winy)
{
  std::vector<std::array<float, 3>> points;
  for (const std::string &p : split(s, ';')) {
    const std::vector<std::string> v = split(p, ',');
    if (v.size() < 2 || v[0].empty()) {
      continue;
    }
    points.push_back({float(std::atof(v[0].c_str())),
                      float(winy) - float(std::atof(v[1].c_str())),
                      v.size() > 2 ? float(std::atof(v[2].c_str())) : 1.0f});
  }
  return points;
}

std::string g_sent[2];
int g_coalesce_key = 0;

}  // namespace

namespace android {

void nodes_tick(bContext * /*C*/)
{
  for (int i = 0; i < 2; i++) {
    const char slot = i == 0 ? 'm' : 'd';
    const Place p = place_of(slot);
    std::string msg = std::string("ntool\t") + slot + "\t0";
    if (p.region != nullptr) {
      const int win_h = WM_window_native_pixel_y(p.win);
      const rcti &r = p.region->winrct;
      const SpaceNode *snode = reinterpret_cast<const SpaceNode *>(p.area->spacedata.first());
      std::ostringstream o;
      o << "ntool\t" << slot << "\t1\t" << r.xmin << '\t' << (win_h - r.ymax - 1) << '\t'
        << (BLI_rcti_size_x(&r) + 1) << '\t' << (BLI_rcti_size_y(&r) + 1) << '\t'
        << (backdrop_shows(*snode) ? 1 : 0) << '\t';
      const int icons[] = {
          ICON_VIEW_PAN, ICON_EYEDROPPER, ICON_SELECT_SET, ICON_ZOOM_OUT, ICON_ZOOM_IN, ICON_ZOOM_ALL};
      for (int k = 0; k < 6; k++) {
        o << (k ? "," : "") << icon_png_id(icons[k]);
      }
      msg = o.str();
    }
    if (msg != g_sent[i]) {
      g_sent[i] = msg;
      GHOST_android_sharit_ui(msg.c_str());
    }
  }
}

bool nodes_command(bContext * /*C*/, const std::string &command)
{
  if (command.compare(0, 6, "ntool\t") != 0) {
    return false;
  }
  const std::vector<std::string> f = split(command, '\t');
  if (f.size() < 3 || f[1].empty()) {
    return true;
  }
  const char slot = f[1][0];
  const Place p = place_of(slot);
  if (p.region == nullptr) {
    return true;
  }
  const std::string verb = f[2];
  const door::Where where = door::Where::region_of(p.win, p.area, p.region);
  auto arg = [&](const size_t i) { return i < f.size() ? f[i] : std::string(); };

  if (verb == "path") {
    /* `path <mode 1 cut, 2 mute, 3 reroute, 4 lasso> <points>` */
    const int mode = std::atoi(arg(3).c_str());
    const std::string pts = arg(4);
    door::run(where, [mode, pts](bContext *C2) {
      ARegion *region = CTX_wm_region(C2);
      const char *idname = mode == 1 ? "NODE_OT_links_cut" :
                           mode == 2 ? "NODE_OT_links_mute" :
                           mode == 3 ? "NODE_OT_add_reroute" :
                                       "NODE_OT_select_lasso";
      wmOperatorType *ot = WM_operatortype_find(idname, false);
      if (region == nullptr || ot == nullptr) {
        return;
      }
      const std::vector<std::array<float, 3>> points = points_of(pts, region->winy);
      if (points.size() < 2) {
        return;
      }
      /* The operators keep 256 points at most. */
      const size_t step = points.size() / 255 + 1;
      std::vector<door::OpItem> path;
      for (size_t i = 0; i < points.size(); i += step) {
        path.push_back({{"loc", {points[i][0], points[i][1]}}});
      }
      if ((points.size() - 1) % step != 0) {
        path.push_back({{"loc", {points.back()[0], points.back()[1]}}});
      }
      door::OpSettings settings;
      if (mode == 4) {
        settings.emplace_back("mode", "'SET'");
      }
      door::operator_call(C2, ot, false, settings, {{"path", std::move(path)}});
      ED_region_tag_redraw(region);
    });
    return true;
  }
  if (verb == "circle") {
    /* `circle <x> <y> <radius>`: Blender's circle select under the finger, adding. */
    const std::string x = arg(3), y = arg(4), radius = arg(5);
    door::run(
        where,
        [x, y, radius](bContext *C2) {
          ARegion *region = CTX_wm_region(C2);
          wmOperatorType *ot = WM_operatortype_find("NODE_OT_select_circle", false);
          if (region == nullptr || ot == nullptr) {
            return;
          }
          door::operator_call(C2,
                              ot,
                              false,
                              {{"x", x},
                               {"y", std::to_string(region->winy - std::atoi(y.c_str()))},
                               {"radius", radius},
                               {"mode", "'ADD'"}});
        },
        &g_coalesce_key);
    return true;
  }
  if (verb == "annotate") {
    const std::string pts = arg(3);
    door::run(where, [pts](bContext *C2) {
      ARegion *region = CTX_wm_region(C2);
      wmOperatorType *ot = WM_operatortype_find("GPENCIL_OT_annotate", false);
      if (region == nullptr || ot == nullptr) {
        return;
      }
      const std::vector<std::array<float, 3>> points = points_of(pts, region->winy);
      if (points.size() < 2) {
        return;
      }
      std::vector<door::OpItem> items;
      for (size_t i = 0; i < points.size(); i++) {
        items.push_back({{"mouse", {points[i][0], points[i][1]}},
                         {"pressure", {points[i][2]}},
                         {"time", {float(i) * 0.01f}},
                         {"is_start", {i == 0 ? 1.0f : 0.0f}}});
      }
      door::operator_call(C2, ot, false, {{"mode", "'DRAW'"}}, {{"stroke", std::move(items)}});
      ED_region_tag_redraw(region);
    });
    return true;
  }
  if (verb == "bmove") {
    /* `bmove <dx> <dy>` (pixels, y down): the backdrop's offset, as its move operator sets it. */
    const float dx = float(std::atof(arg(3).c_str())), dy = float(std::atof(arg(4).c_str()));
    door::run(where, [dx, dy](bContext *C2) {
      if (SpaceNode *snode = CTX_wm_space_node(C2)) {
        snode->xof += dx;
        snode->yof -= dy;
        ED_region_tag_redraw(CTX_wm_region(C2));
        WM_main_add_notifier(NC_SPACE | ND_SPACE_NODE_VIEW, nullptr);
      }
    });
    return true;
  }
  if (verb == "bzoom" || verb == "bfit") {
    const std::string factor = arg(3);
    door::run(where, [verb, factor](bContext *C2) {
      wmOperatorType *ot = WM_operatortype_find(
          verb == "bfit" ? "NODE_OT_backimage_fit" : "NODE_OT_backimage_zoom", false);
      if (ot == nullptr) {
        return;
      }
      if (verb == "bfit") {
        door::operator_call(C2, ot, false);
      }
      else {
        door::operator_call(C2, ot, false, {{"factor", factor}});
      }
    });
    return true;
  }
  if (verb == "border") {
    /* `border <x0> <y0> <x1> <y1>`: the compositor's Viewer Border (top-left pixels). */
    const int x0 = std::atoi(arg(3).c_str()), y0 = std::atoi(arg(4).c_str());
    const int x1 = std::atoi(arg(5).c_str()), y1 = std::atoi(arg(6).c_str());
    door::run(where, [x0, y0, x1, y1](bContext *C2) {
      ARegion *region = CTX_wm_region(C2);
      wmOperatorType *ot = WM_operatortype_find("NODE_OT_viewer_border", false);
      if (region == nullptr || ot == nullptr) {
        return;
      }
      const int h = region->winy;
      door::operator_call(C2,
                          ot,
                          false,
                          {{"xmin", std::to_string(std::min(x0, x1))},
                           {"xmax", std::to_string(std::max(x0, x1))},
                           {"ymin", std::to_string(h - std::max(y0, y1))},
                           {"ymax", std::to_string(h - std::min(y0, y1))},
                           {"wait_for_input", "False"}});
    });
    return true;
  }
  if (verb == "sample") {
    const float x = float(std::atof(arg(3).c_str())), y = float(std::atof(arg(4).c_str()));
    door::run(where, [slot, x, y](bContext *C2) {
      ARegion *region = CTX_wm_region(C2);
      SpaceNode *snode = CTX_wm_space_node(C2);
      if (region == nullptr || snode == nullptr || !backdrop_shows(*snode)) {
        return;
      }
      const std::string text = sample_text(*C2, *snode, *region, x, float(region->winy) - y);
      const std::string msg = std::string("nsample\t") + slot + "\t" +
                              std::to_string(int(x)) + "\t" + std::to_string(int(y)) + "\t" +
                              text;
      GHOST_android_sharit_ui(msg.c_str());
    });
    return true;
  }
  return true;
}

}  // namespace android

}  // namespace blender::ed::sharit
