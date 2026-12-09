/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas, P4: a node's warnings. Geometry Nodes and the compositor log what
 * went wrong at each node while they evaluate; Blender shows the most severe kind as an icon in
 * the node's header with the messages as its tooltip (`node_add_error_message_button`). The canvas
 * reads the same log once per draw and shows a symbol in the header; a tap on it shows the
 * messages in a glass popover (a finger has no hover for a tooltip).
 */

#include "BLI_sharit_dev_switch.hh" /* Android: unguarded; false off iOS. */
#include <string>

#include <cstdio>

#include "BLI_fileops.hh"
#include "BLI_map.hh"

#include "BKE_context.hh"
#include "BKE_node.hh"
#include "BKE_node_runtime.hh"
#include "BKE_node_tree_zones.hh"

#include "DNA_node_types.h"
#include "DNA_space_types.h"

#include "NOD_eval_log.hh"
#include "NOD_warning.hh"

#include "BLI_sharit_dev_switch.hh"
#include "../sharit_internal.hh"
#include "sharit_node_intern.hh"


namespace blender::ed::sharit::node {

namespace {

struct TreeWarnings {
  uint32_t tree_uid = 0;
  Map<int32_t, NodeWarnings> by_node;
};

TreeWarnings &state()
{
  static TreeWarnings s;
  return s;
}

}  // namespace

void node_warnings_update(const bContext &C, const SpaceNode &snode, const bNodeTree &ntree)
{
  TreeWarnings &s = state();
  s.tree_uid = ntree.id.session_uid;
  s.by_node.clear();
  if (!ELEM(ntree.type, NTREE_GEOMETRY, NTREE_COMPOSIT)) {
    return;
  }
  const bke::bNodeTreeZones *zones = ntree.zones();
  if (zones == nullptr) {
    return;
  }
  const nodes::eval_log::ContextualNodeTreeLogs logs =
      nodes::eval_log::NodesEvalLog::get_contextual_tree_logs(snode);
  if (Main *bmain = CTX_data_main(&C)) {
    logs.foreach_tree_log(
        [&](nodes::eval_log::NodeTreeLog &log) { log.ensure_node_warnings(*bmain); });
  }
  for (const bNode *node : ntree.all_nodes()) {
    /* As Blender: a zone's own input and output nodes are logged with the zone around it. */
    const bke::bNodeTreeZone *zone = zones->get_zone_by_node(node->identifier);
    if (zone && ELEM(node->identifier, zone->input_node_id, zone->output_node_id)) {
      zone = zone->parent_zone;
    }
    nodes::eval_log::NodeTreeLog *tree_log = logs.get_main_tree_log(zone);
    if (tree_log == nullptr) {
      continue;
    }
    const nodes::eval_log::NodeLog *node_log = tree_log->find_node_log(node->identifier);
    if (node_log == nullptr || node_log->warnings.is_empty()) {
      continue;
    }
    NodeWarnings warnings;
    int severity = -1;
    for (const nodes::NodeWarning &warning : node_log->warnings) {
      const int warning_severity = nodes::node_warning_type_severity(warning.type);
      if (warning_severity > severity) {
        severity = warning_severity;
        warnings.kind = int(warning.type);
      }
      if (!warnings.text.empty()) {
        warnings.text += '\n';
      }
      warnings.text += warning.message;
    }
    s.by_node.add(node->identifier, std::move(warnings));
  }

  /* Development (`sharit_nodes_log_`): a line in `Documents/run/sharit_nodes.log` whenever what
   * the tree's nodes warn about changes ("warnings 1: Sample Nearest Surface=0"). */
  if (SHARIT_DEV_SWITCH("sharit_nodes_log_")) {
    std::string line = "warnings " + std::to_string(s.by_node.size()) + ":";
    for (const bNode *node : ntree.all_nodes()) {
      if (const NodeWarnings *warnings = s.by_node.lookup_ptr(node->identifier)) {
        line += std::string(" ") + node->name + "=" + std::to_string(warnings->kind) + ";";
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

const NodeWarnings *node_warnings(const bNode &node)
{
  const TreeWarnings &s = state();
  if (s.by_node.is_empty() || node.owner_tree().id.session_uid != s.tree_uid) {
    return nullptr;
  }
  return s.by_node.lookup_ptr(node.identifier);
}

}  // namespace blender::ed::sharit::node
