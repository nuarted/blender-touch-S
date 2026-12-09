/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas, P4: the lines over a node. While the editor's overlays show,
 * Blender stacks lines of text with an icon over a node (under a frame's lower left): how long the
 * node took at the last evaluation (the Timings overlay), how many named attributes it used (the
 * Named Attributes overlay), what a node type says about itself (a viewer's, a bake's, "Deprecated")
 * and a tree's debug messages (`node_get_extra_info`, `node_draw_extra_info_panel`). The canvas
 * takes the very rows Blender makes (the hook `space_node::node_extra_info_texts`: Blender's layout
 * pass collects them, so which nodes show what is Blender's own code), once per redraw, and draws
 * them; a tap on them shows their
 * tooltips in a glass popover (a finger has no hover).
 */

#include "BLI_sharit_dev_switch.hh" /* Android: unguarded; false off iOS. */
#include <optional>
#include <string>

#include <cstdio>

#include "BLI_fileops.hh"
#include "BLI_map.hh"
#include "BLI_set.hh"
#include "BLI_rect.hh"
#include "BLI_vector.hh"

#include "BKE_context.hh"
#include "BKE_node.hh"
#include "BKE_node_runtime.hh"
#include "BKE_node_tree_zones.hh"

#include "DNA_node_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"

#include "IMB_imbuf_types.hh"

#include "NOD_eval_log.hh"

#include "UI_resources.hh"

#include "../../space_node/node_intern.hh"

#include "BLI_sharit_dev_switch.hh"
#include "../sharit_internal.hh"
#include "sharit_node_intern.hh"


namespace blender::ed::sharit::node {

namespace {

struct TreeExtraInfo {
  uint32_t tree_uid = 0;
  Map<int32_t, Vector<ExtraInfoRow>> by_node;
};

/** The nodes' previews at the draw that is running (Blender's own buffers, owned by the
 * evaluation's log, which is kept here while they are used) and their sizes, which stay until the
 * next draw for the places of the lines over them. */
struct TreePreviews {
  uint32_t tree_uid = 0;
  std::optional<nodes::eval_log::ContextualNodeTreeLogs> logs;
  /** The nodes with a preview at this draw (F2: their identifiers; the buffers are found in the
   * logs again when they are drawn, never kept). */
  Set<int32_t> with_preview;
  Map<int32_t, int2> size_by_node;
};

TreePreviews &previews()
{
  static TreePreviews s;
  return s;
}

TreeExtraInfo &state()
{
  static TreeExtraInfo s;
  return s;
}

/** A system symbol for the icons Blender's rows use. */
const char *symbol_for_icon(const int icon)
{
  switch (icon) {
    case ICON_PREVIEW_RANGE:
      /* The execution time. */
      return "timer";
    case ICON_SPREADSHEET:
      /* Named attributes. */
      return "tablecells";
    case ICON_STATUS_ERROR:
    case ICON_CANCEL:
      return "exclamationmark.octagon.fill";
    case ICON_STATUS_WARNING:
    case ICON_ERROR:
      return "exclamationmark.triangle.fill";
    default:
      return "info.circle";
  }
}

}  // namespace

float extra_info_row_height()
{
  /* Blender's `EXTRA_INFO_ROW_HEIGHT`. */
  return 20.0f * UI_SCALE_FAC;
}

void node_extra_info_update(const SpaceNode &snode, const bNodeTree &ntree)
{
  TreeExtraInfo &s = state();
  s.tree_uid = ntree.id.session_uid;
  s.by_node.clear();
  if (snode.overlay.flag & SN_OVERLAY_SHOW_OVERLAYS) {
    /* (Empty when Blender's layout pass did not run for this tree at this redraw.) */
    const Span<Vector<space_node::NodeExtraInfoText>> rows = space_node::node_extra_info_texts(ntree);
    for (const bNode *node : ntree.all_nodes()) {
      if (!rows.index_range().contains(node->index()) || rows[node->index()].is_empty()) {
        continue;
      }
      Vector<ExtraInfoRow> own;
      for (const space_node::NodeExtraInfoText &row : rows[node->index()]) {
        own.append({row.text, symbol_for_icon(row.icon)});
      }
      s.by_node.add(node->identifier, std::move(own));
    }
  }

  /* Development (`sharit_nodes_log_`): a line in `Documents/run/sharit_nodes.log` whenever the
   * nodes that show lines change ("extra 2: Set Position=1; Group Output=1;"; the times themselves
   * change at every evaluation and are left out). */
  if (SHARIT_DEV_SWITCH("sharit_nodes_log_")) {
    std::string line = "extra " + std::to_string(s.by_node.size()) + ":";
    for (const bNode *node : ntree.all_nodes()) {
      if (const Vector<ExtraInfoRow> *rows = s.by_node.lookup_ptr(node->identifier)) {
        line += std::string(" ") + node->name + "=" + std::to_string(rows->size()) + ";";
      }
    }
    static std::string last_line;
    if (line != last_line && !(s.by_node.is_empty() && last_line.empty())) {
      last_line = line;
      const std::string path = documents_dir() + "/run/sharit_nodes.log";
      if (FILE *file = BLI_fopen(path.c_str(), "a")) {
        fprintf(file, "%s\n", line.c_str());
        fclose(file);
      }
    }
  }
}

Span<ExtraInfoRow> node_extra_info(const bNode &node)
{
  const TreeExtraInfo &s = state();
  if (s.by_node.is_empty() || node.owner_tree().id.session_uid != s.tree_uid) {
    return {};
  }
  const Vector<ExtraInfoRow> *rows = s.by_node.lookup_ptr(node.identifier);
  return rows ? Span<ExtraInfoRow>(*rows) : Span<ExtraInfoRow>();
}

/** The picture the evaluation logged for `node`, from the logs this draw holds; null without one. */
static const ImBuf *logged_preview(TreePreviews &s, const bNode &node)
{
  if (!s.logs) {
    return nullptr;
  }
  const nodes::eval_log::NodeTreeLog *tree_log = s.logs->get_main_tree_log(node);
  const nodes::eval_log::NodeLog *node_log = tree_log ? tree_log->find_node_log(node.identifier) :
                                                        nullptr;
  const ImBuf *preview = node_log ? node_log->image_preview : nullptr;
  return (preview != nullptr && preview->x > 0 && preview->y > 0) ? preview : nullptr;
}

void node_previews_update(const bContext &C, const SpaceNode &snode, const bNodeTree &ntree)
{
  TreePreviews &s = previews();
  s.tree_uid = ntree.id.session_uid;
  s.with_preview.clear();
  s.size_by_node.clear();
  s.logs.reset();
  /* As `node_draw_basis`: the Previews overlay, a node whose preview is switched on, and the
   * picture the evaluation logged for it (the compositor's; a shader node's preview is an
   * experimental feature of Blender's and comes from elsewhere: not shown). */
  if ((snode.overlay.flag & SN_OVERLAY_SHOW_OVERLAYS) &&
      (snode.overlay.flag & SN_OVERLAY_SHOW_PREVIEWS) &&
      ELEM(ntree.type, NTREE_GEOMETRY, NTREE_COMPOSIT) && ntree.zones() != nullptr)
  {
    s.logs.emplace(nodes::eval_log::NodesEvalLog::get_contextual_tree_logs(snode));
    s.logs->foreach_tree_log(
        [&](nodes::eval_log::NodeTreeLog &log) { log.ensure_node_image_previews(); });
    for (const bNode *node : ntree.all_nodes()) {
      if (!(node->flag & NODE_PREVIEW) || (node->flag & NODE_COLLAPSED) || node->is_frame() ||
          node->is_reroute())
      {
        continue;
      }
      if (const ImBuf *preview = logged_preview(s, *node)) {
        s.with_preview.add(node->identifier);
        s.size_by_node.add(node->identifier, int2(preview->x, preview->y));
      }
    }
  }
  UNUSED_VARS(C);

  /* Development (`sharit_nodes_log_`): a line whenever the previews change ("previews 1: Box
   * Mask=120x68;"). */
  if (SHARIT_DEV_SWITCH("sharit_nodes_log_")) {
    std::string line = "previews " + std::to_string(s.size_by_node.size()) + ":";
    for (const bNode *node : ntree.all_nodes()) {
      if (const int2 *size = s.size_by_node.lookup_ptr(node->identifier)) {
        line += std::string(" ") + node->name + "=" + std::to_string(size->x) + "x" +
                std::to_string(size->y) + ";";
      }
    }
    static std::string last_line;
    if (line != last_line && !(s.size_by_node.is_empty() && last_line.empty())) {
      last_line = line;
      const std::string path = documents_dir() + "/run/sharit_nodes.log";
      if (FILE *file = BLI_fopen(path.c_str(), "a")) {
        fprintf(file, "%s\n", line.c_str());
        fclose(file);
      }
    }
  }
}

void node_previews_draw_end()
{
  /* (The buffers are the log's: not kept beyond the draw. The sizes stay.) */
  TreePreviews &s = previews();
  s.with_preview.clear();
  s.logs.reset();
}

const ImBuf *node_preview(const bNode &node)
{
  TreePreviews &s = previews();
  if (!s.with_preview.contains(node.identifier) ||
      node.owner_tree().id.session_uid != s.tree_uid)
  {
    return nullptr;
  }
  return logged_preview(s, node);
}

/** As `node_draw_extra_info_panel`: the picture's place over the node and the height it takes
 * there (with its margins); false without a preview. */
bool node_preview_rect(const bNode &node, rctf &r_rect, float &r_height)
{
  r_height = 0.0f;
  const TreePreviews &s = previews();
  if (s.size_by_node.is_empty() || node.owner_tree().id.session_uid != s.tree_uid) {
    return false;
  }
  const int2 *size = s.size_by_node.lookup_ptr(node.identifier);
  if (size == nullptr) {
    return false;
  }
  const rctf &rct = node.runtime->draw_bounds;
  const float padding = 3.0f * UI_SCALE_FAC;
  const float xmin = rct.xmin + padding, xmax = rct.xmax - padding;
  const float width = xmax - xmin;
  if (size->x > size->y) {
    r_height = (width - 2.0f * padding) * float(size->y) / float(size->x) + 2.0f * padding;
    r_rect.xmin = xmin + padding;
    r_rect.xmax = xmax - padding;
  }
  else {
    r_height = width;
    const float preview_width = (width - 2.0f * padding) * float(size->x) / float(size->y) +
                                2.0f * padding;
    r_rect.xmin = xmin + padding + (width - preview_width) / 2.0f;
    r_rect.xmax = xmax - padding - (width - preview_width) / 2.0f;
  }
  r_rect.ymin = rct.ymax + padding;
  r_rect.ymax = rct.ymax + r_height - padding;
  return true;
}

bool node_extra_info_rect(const bNode &node, rctf &r_rect)
{
  const int rows = int(node_extra_info(node).size());
  if (rows == 0) {
    return false;
  }
  /* As `node_draw_extra_info_panel`. */
  const rctf &rct = node.runtime->draw_bounds;
  if (node.is_frame()) {
    r_rect.xmin = rct.xmin;
    r_rect.xmax = rct.xmin + 95.0f * UI_SCALE_FAC;
    r_rect.ymin = rct.ymin + 2.0f * UI_SCALE_FAC;
    r_rect.ymax = r_rect.ymin + float(rows) * extra_info_row_height();
  }
  else {
    const float padding = 3.0f * UI_SCALE_FAC;
    /* (Over the node's preview when it shows one.) */
    rctf preview_rect;
    float preview_height = 0.0f;
    node_preview_rect(node, preview_rect, preview_height);
    r_rect.xmin = rct.xmin + padding;
    r_rect.xmax = rct.xmax - padding;
    r_rect.ymin = rct.ymax + preview_height;
    r_rect.ymax = r_rect.ymin + float(rows) * extra_info_row_height();
  }
  return true;
}

const bNode *node_extra_info_at(const bNodeTree &ntree, const float2 view)
{
  const TreeExtraInfo &s = state();
  if (s.by_node.is_empty() || ntree.id.session_uid != s.tree_uid) {
    return nullptr;
  }
  /* (Points per unit at the last draw: the lines' area is made 44 pt high at least, upward.) */
  const float2 scale = last_draw_scale();
  const float touch = scale.x > 0.0f ? 44.0f * scale.y / scale.x : 0.0f;
  const bNode *best = nullptr;
  for (const bNode *node : ntree.all_nodes()) {
    rctf rect;
    if (!node_extra_info_rect(*node, rect)) {
      continue;
    }
    if (!node->is_frame()) {
      rect.ymax = std::max(rect.ymax, rect.ymin + touch);
    }
    if (BLI_rctf_isect_pt_v(&rect, view) && (best == nullptr || node->ui_order > best->ui_order)) {
      best = node;
    }
  }
  return best;
}

std::string node_extra_info_message(const bContext &C, const SpaceNode &snode, const bNode &node)
{
  /* Top line first, as they read on the node (Blender stacks them upward). The tooltips are
   * asked for now and not at every redraw: one of them is built by a function (the named
   * attributes' list). */
  const Span<ExtraInfoRow> rows = node_extra_info(node);
  const Vector<std::string> tooltips = space_node::node_extra_info_tooltips(C, snode, node);
  std::string text;
  for (int i = int(rows.size()) - 1; i >= 0; i--) {
    if (!text.empty()) {
      text += "\n\n";
    }
    text += rows[i].text;
    if (i < tooltips.size() && !tooltips[i].empty()) {
      text += "\n" + tooltips[i];
    }
  }
  return text;
}

}  // namespace blender::ed::sharit::node
