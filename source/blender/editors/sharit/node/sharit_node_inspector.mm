/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas, P3: the node inspector. A glass popover beside a node with what
 * Blender's sidebar shows for it (`template_node_inputs`): the node's buttons (its "Properties"
 * when it has them, `draw_buttons_ex`, else `draw_buttons`), then the values of its inputs that
 * are not linked, in the declaration's order with its panels as sections, then the declaration's
 * own layout items. First of all, closed until it is opened, the "Node" section every node has in
 * Blender's sidebar (name, label, color, Show Options, Mute): a node is renamed there. Every row is the panel engine's (`panel_rows_view`, SHARiT's panel engine) at its
 * full 44 pt, so a node is edited here whatever the canvas' zoom (the level-of-detail rule: live
 * rows on the node only where a row is 44 pt on screen).
 *
 * The inputs have no fixed description: it is written here from the node (one property row per
 * input, `inputs[i].default_value`, a data-block picker for a pointer) and registered with the
 * panel engine under a name made from its text, so nodes that show the same inputs share a set.
 *
 * One inspector at a time (the kit's popovers never cascade). It is opened on the next run-loop
 * turn, refreshed from the region's draws (at most four times a second, and at once after a
 * change: an undo, another editor), and closed when its node or region is gone.
 * Compiled with ARC.
 */

#import <UIKit/UIKit.h>

#include <cstdio>
#include <functional>
#include <string>
#include <vector>

#include "BLI_hash.hh"
#include "BLI_set.hh"
#include "BLI_string_ref.hh"
#include "BLI_time.hh"

#include "BLT_translation.hh"

#include "BKE_node.hh"
#include "BKE_node_runtime.hh"

#include "DNA_ID.h"
#include "DNA_node_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"

#include "NOD_node_declaration.hh"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "BLI_sharit_dev_switch.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh"
#include "../sharit_panel_desc.hh"
#include "sharit_node_intern.hh"
#include "sharit_node_layout.hh"

#import "SKNumberField.h"
#import "SKNumberPad.h"
#import "SKPopover.h"

#import "sharit_node_dev.hh"

using namespace blender;
using namespace blender::ed::sharit;


/** The inspector's width and its largest height, in points (taller content scrolls). */
static const CGFloat kInspectorWidth = 344.0;
static const CGFloat kInspectorMaxHeight = 560.0;
static const CGFloat kTitleHeight = 44.0;

/** Over the node in the canvas, to anchor the popover; it takes no touch. */
@interface SHNodeInspectorAnchor : UIView
@end

@implementation SHNodeInspectorAnchor
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
  return nil;
}
@end

namespace blender::ed::sharit::node {

namespace {

struct Part {
  std::string set;
  UIView *rows = nil;
  bool is_inputs = false;
  /** The "Node" section: read from the node itself, whatever the body's rows read from. */
  bool is_node = false;
};

struct Inspector {
  bool open = false;
  /** Its region and its node by name (F2, 12-04), found again at each refresh: an undo reads the
   * tree again at new addresses, a file load makes every editor anew. */
  keys::Place place;
  NodeKey node;
  SHNodeInspectorAnchor *anchor = nil;
  UIView *content = nil;
  UILabel *title = nil;
  UIScrollView *scroll = nil;
  std::vector<Part> parts;
  /** The popover is up (it goes up one main-queue turn after the anchor is in the canvas). */
  bool presented = false;
  bool refresh_pending = false;
  double last_refresh = 0.0;
  /** Refreshes while the inspector is open and the region doesn't draw: a section opened or closed
   * in it changes its height and nothing of Blender's. */
  NSTimer *timer = nil;
  /** The number pad over the rows, in the inspector's own popover (the kit's way for a popover's
   * number fields, as the color picker's: popovers never stack). Until 11-30 the pad opened as a
   * popover of its own, which took the inspector's place: the inspector closed and freed its
   * rows, the pad's field with them (the pad holds it weakly), and Done did nothing at all. */
  SKNumberPad *pad = nil;
  /** The presenter the inspector put aside while it is open (SHARiT's: the pad as a popover). */
  void (^previous_presenter)(SKNumberField *) = nil;
};

Inspector &state()
{
  static Inspector s;
  return s;
}

CGFloat place_parts(Inspector &s);
CGSize popover_size(CGFloat rows_height);

/** The rows back from under the pad. */
void hide_pad()
{
  Inspector &s = state();
  SKNumberPad *pad = s.pad;
  s.pad = nil;
  if (pad == nil) {
    return;
  }
  [pad removeFromSuperview];
  s.title.hidden = NO;
  s.scroll.hidden = NO;
  if (s.content != nil) {
    const CGSize size = popover_size(place_parts(s));
    s.content.frame = CGRectMake(0, 0, size.width, size.height);
    if (SKPopover.currentContent == s.content) {
      [SKPopover setCurrentPreferredSize:size animated:YES];
    }
  }
  UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, s.content);
  /* The value the pad applied, read back at once. */
  s.last_refresh = 0.0;
}

/** The pad in the inspector's place, for one of its fields. */
void show_pad(SKNumberField *field)
{
  Inspector &s = state();
  if (s.pad != nil || s.content == nil) {
    return;
  }
  SKNumberPad *pad = [SKNumberPad embeddedPadForField:field
                                             onFinish:^{
                                               hide_pad();
                                             }];
  const CGSize size = [pad sizeThatFits:CGSizeZero];
  s.content.frame = CGRectMake(0, 0, size.width, size.height);
  pad.frame = s.content.bounds;
  pad.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  s.pad = pad;
  s.title.hidden = YES;
  s.scroll.hidden = YES;
  [s.content addSubview:pad];
  [pad becomeFirstResponder];
  if (SKPopover.currentContent == s.content) {
    [SKPopover setCurrentPreferredSize:size animated:YES];
  }
  UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, pad);
}

/** While the inspector is open its number fields open the pad inside it; any other field as
 * before. */
void install_pad_presenter()
{
  Inspector &s = state();
  void (^previous)(SKNumberField *) = SKNumberField.padPresenter;
  if (previous == nil || s.previous_presenter != nil) {
    return; /* Fields edit inline with the system keyboard; or installed already. */
  }
  s.previous_presenter = previous;
  SKNumberField.padPresenter = ^(SKNumberField *field) {
    Inspector &now = state();
    if (now.open && now.content != nil && [field isDescendantOfView:now.content]) {
      show_pad(field);
    }
    else {
      previous(field);
    }
  };
}

void restore_pad_presenter()
{
  Inspector &s = state();
  if (s.previous_presenter != nil) {
    SKNumberField.padPresenter = s.previous_presenter;
    s.previous_presenter = nil;
  }
}

/* -------------------------------------------------------------------- */
/** \name The inputs' description
 * \{ */

/** One row for an input, when it has a value RNA reaches (`default_value`). */
void append_input_row(std::string &rows, bNodeTree & /*ntree*/, const bNode &node, bNodeSocket &socket)
{
  const std::string row = input_row_json(node, socket);
  if (row.empty()) {
    return;
  }
  if (!rows.empty()) {
    rows += ',';
  }
  rows += row;
}

/** A panel of the declaration as a section, its panels as the section's children. */
void append_panel_section(std::string &sections,
                          bNodeTree &ntree,
                          bNode &node,
                          const nodes::PanelDeclaration &panel)
{
  std::string rows, children;
  for (const nodes::ItemDeclaration *item : panel.items) {
    if (const auto *socket_decl = dynamic_cast<const nodes::SocketDeclaration *>(item)) {
      if (socket_decl->in_out == SOCK_IN) {
        append_input_row(rows, ntree, node, node.socket_by_decl(*socket_decl));
      }
    }
    else if (const auto *sub = dynamic_cast<const nodes::PanelDeclaration *>(item)) {
      append_panel_section(children, ntree, node, *sub);
    }
  }
  if (rows.empty() && children.empty()) {
    return;
  }
  if (!sections.empty()) {
    sections += ',';
  }
  sections += "{\"id\":";
  json_string(sections, std::string(node.idname) + "_panel_" + std::to_string(panel.identifier));
  sections += ",\"title\":";
  const char *context = panel.translation_context.has_value() ?
                            panel.translation_context->c_str() :
                            nullptr;
  json_string(sections, CTX_IFACE_(context, panel.name.ref().c_str()));
  sections += ",\"data\":\"node\"";
  if (panel.default_collapsed) {
    sections += ",\"closed\":true";
  }
  sections += ",\"rows\":[" + rows + "]";
  if (!children.empty()) {
    sections += ",\"children\":[" + children + "]";
  }
  sections += '}';
}

/** The description of the node's inputs as it shows them now; empty when it shows none. */
std::string inputs_json(bNodeTree &ntree, bNode &node)
{
  std::string rows, sections;
  if (const nodes::NodeDeclaration *decl = node.declaration()) {
    for (const nodes::ItemDeclaration *item : decl->root_items) {
      if (const auto *socket_decl = dynamic_cast<const nodes::SocketDeclaration *>(item)) {
        if (socket_decl->in_out == SOCK_IN) {
          append_input_row(rows, ntree, node, node.socket_by_decl(*socket_decl));
        }
      }
      else if (const auto *panel = dynamic_cast<const nodes::PanelDeclaration *>(item)) {
        append_panel_section(sections, ntree, node, *panel);
      }
    }
  }
  else {
    for (bNodeSocket *socket : node.input_sockets()) {
      append_input_row(rows, ntree, node, *socket);
    }
  }
  if (rows.empty() && sections.empty()) {
    return "";
  }
  std::string json = "{\"root\":\"node\",\"sections\":[";
  if (!rows.empty()) {
    json += "{\"id\":";
    json_string(json, std::string(node.idname) + "_inputs");
    json += ",\"hide_header\":true,\"title\":\"\",\"data\":\"node\",\"rows\":[" + rows + "]}";
    if (!sections.empty()) {
      json += ',';
    }
  }
  json += sections + "]}";
  return json;
}

/** The set the inputs' description is registered under (registered on its first use); empty
 * when the node shows no input value or the description doesn't parse. */
std::string inputs_set_name(bNodeTree &ntree, bNode &node)
{
  const std::string json = inputs_json(ntree, node);
  if (json.empty()) {
    return "";
  }
  char hex[32];
  snprintf(hex, sizeof(hex), "%016llx", (unsigned long long)(get_default_hash(StringRef(json))));
  const std::string name = std::string("node_inputs_") + hex;
  static Set<std::string> registered, refused;
  if (registered.contains(name)) {
    return name;
  }
  if (refused.contains(name)) {
    return "";
  }
  if (!panel_set_parse(name, json)) {
    refused.add(name);
    fprintf(stderr, "SHARiT node inspector: the inputs of %s don't parse\n", node.idname);
    return "";
  }
  panel_set_register(name, json);
  registered.add(name);
  return name;
}

/** The "Node" section: what Blender's sidebar shows for every node (`NODE_PT_active_node_generic`):
 * its name, its label (renaming a node is typing here), its own color, Show Options, Mute, and
 * the warnings' propagation in the trees that have warnings. Closed until the user opens it, so
 * the node's own rows stay first in view. Empty when the description doesn't parse. */
std::string generic_set_name(const bNodeTree &ntree)
{
  const bool propagate = ELEM(ntree.type, NTREE_GEOMETRY, NTREE_COMPOSIT, NTREE_SHADER);
  const std::string name = propagate ? "node_generic_propagate" : "node_generic";
  static Set<std::string> registered, refused;
  if (registered.contains(name)) {
    return name;
  }
  if (refused.contains(name)) {
    return "";
  }
  std::string json =
      "{\"root\":\"node\",\"sections\":[{\"id\":\"NODE_PT_active_node_generic\",\"title\":";
  json_string(json, IFACE_("Node"));
  json += ",\"data\":\"node\",\"closed\":true,\"rows\":["
          "{\"prop\":\"name\"},"
          "{\"prop\":\"label\"},"
          "{\"prop\":\"use_custom_color\",\"active\":\"bl_idname != 'NodeReroute'\"},"
          "{\"prop\":\"color\",\"active\":\"use_custom_color and bl_idname != 'NodeReroute'\"},"
          "{\"prop\":\"show_options\"},"
          "{\"prop\":\"mute\"}";
  if (propagate) {
    json += ",{\"prop\":\"warning_propagation\",\"text\":";
    json_string(json, IFACE_("Propagate"));
    json += "}";
  }
  json += "]}]}";
  if (!panel_set_parse(name, json)) {
    refused.add(name);
    fprintf(stderr, "SHARiT node inspector: the Node section doesn't parse\n");
    return "";
  }
  panel_set_register(name, json);
  registered.add(name);
  return name;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The popover
 * \{ */

/** The sets the inspector shows for the node, in order (see the file's comment). */
std::vector<Part> wanted_parts(bNodeTree &ntree, bNode &node)
{
  std::vector<Part> parts;
  const std::string generic = generic_set_name(ntree);
  if (!generic.empty()) {
    Part part;
    part.set = generic;
    part.is_node = true;
    parts.push_back(part);
  }
  /* (On glass the rows sit in cards: the "Properties" set is carded, and a body's set has a
   * carded copy beside its plain one.) */
  const std::string body = body_set_name(node, -1);
  if (body_set_described(body + "_ex")) {
    parts.push_back({body + "_ex"});
  }
  else if (body_set_described(body_card_set_name(node, -1))) {
    parts.push_back({body_card_set_name(node, -1)});
  }
  const std::string inputs = inputs_set_name(ntree, node);
  if (!inputs.empty()) {
    Part part;
    part.set = inputs;
    part.is_inputs = true;
    parts.push_back(part);
  }
  if (const nodes::NodeDeclaration *decl = node.declaration()) {
    std::function<void(Span<nodes::ItemDeclaration *>)> add_layouts =
        [&](const Span<nodes::ItemDeclaration *> items) {
          for (const nodes::ItemDeclaration *item : items) {
            if (const auto *layout_decl = dynamic_cast<const nodes::LayoutDeclaration *>(item)) {
              if (!layout_decl->is_default) {
                const std::string set = body_card_set_name(
                    node, layout_item_index(node, *layout_decl));
                if (body_set_described(set)) {
                  parts.push_back({set});
                }
              }
            }
            else if (const auto *panel = dynamic_cast<const nodes::PanelDeclaration *>(item)) {
              add_layouts(panel->items);
            }
          }
        };
    add_layouts(decl->root_items);
  }
  return parts;
}

/** Stacks the rows under the title; the content's height. */
CGFloat place_parts(Inspector &s)
{
  CGFloat y = 0.0;
  for (const Part &part : s.parts) {
    if (part.rows == nil) {
      continue;
    }
    CGRect frame = part.rows.frame;
    frame.origin = CGPointMake(0.0, y);
    frame.size.width = kInspectorWidth;
    part.rows.frame = frame;
    y += frame.size.height;
  }
  s.scroll.contentSize = CGSizeMake(kInspectorWidth, y);
  return y;
}

CGSize popover_size(const CGFloat rows_height)
{
  return CGSizeMake(kInspectorWidth, MIN(kTitleHeight + MAX(rows_height, 44.0), kInspectorMaxHeight));
}

void close_now(const bool dismiss)
{
  Inspector &s = state();
  if (!s.open) {
    return;
  }
  s.open = false;
  s.presented = false;
  [s.timer invalidate];
  s.timer = nil;
  restore_pad_presenter();
  if (s.pad != nil) {
    /* Closing with the pad up (a tap outside, another popover): it applies, the iOS way. */
    SKNumberPad *pad = s.pad;
    s.pad = nil;
    [pad applyFromOutside];
  }
  UIView *content = s.content;
  if (s.anchor) {
    if (ARegion *region = place_region(s.place)) {
      canvas::canvas_view_remove(*region, (__bridge void *)s.anchor);
    }
  }
  s.anchor = nil;
  s.content = nil;
  s.title = nil;
  s.scroll = nil;
  s.parts.clear();
  s.place = {};
  if (dismiss && content != nil && SKPopover.currentContent == content) {
    [SKPopover dismissCurrentAnimated:YES];
  }
}

/** The open inspector's node, when it and its region are still there (found by name now). */
bNode *current_node(
    Inspector &s, wmWindow **r_win, ScrArea **r_area, ARegion **r_region, bNodeTree **r_tree)
{
  if (!s.open) {
    return nullptr;
  }
  const std::optional<keys::PlaceFound> found = place_found(s.place);
  if (!found || found->area->spacetype != SPACE_NODE) {
    return nullptr;
  }
  *r_win = found->win;
  *r_area = found->area;
  *r_region = found->region;
  SpaceNode *snode = reinterpret_cast<SpaceNode *>(found->area->spacedata.first());
  bNodeTree *ntree = snode ? snode->edittree : nullptr;
  if (ntree == nullptr) {
    return nullptr;
  }
  *r_tree = ntree;
  return s.node.in(*ntree);
}

/** Values from Blender again; the parts built again when what the node shows changed. */
void refresh_pass()
{
  Inspector &s = state();
  s.refresh_pending = false;
  if (!s.open) {
    return;
  }
  wmWindow *win = nullptr;
  ScrArea *area = nullptr;
  ARegion *region = nullptr;
  bNodeTree *ntree = nullptr;
  bNode *node = current_node(s, &win, &area, &region, &ntree);
  if (node == nullptr || (s.presented && SKPopover.currentContent != s.content)) {
    /* The node, its tree or its region is gone, or another popover took the inspector's place. */
    close_now(node == nullptr);
    return;
  }
  if (s.pad != nil) {
    /* The pad is over the rows: nothing rebuilt or resized under it (its field is a row's). */
    return;
  }
  s.last_refresh = BLI_time_now_seconds();
  ntree->ensure_topology_cache();
  const std::vector<Part> wanted = wanted_parts(*ntree, *node);
  bool same = wanted.size() == s.parts.size();
  for (size_t i = 0; same && i < wanted.size(); i++) {
    same = wanted[i].set == s.parts[i].set;
  }
  if (!same) {
    /* Another input linked, a panel's inputs changed: the rows of the sets it shows now. */
    for (const Part &part : s.parts) {
      [part.rows removeFromSuperview];
    }
    s.parts = wanted;
    for (Part &part : s.parts) {
      PointerRNA root = body_root_pointer(*ntree, *node);
      if (part.is_inputs || part.is_node) {
        root = RNA_pointer_create_discrete(&ntree->id, RNA_Node, node);
      }
      part.rows = (__bridge_transfer UIView *)panel_rows_view(
          part.set.c_str(), root, win, area, region, float(kInspectorWidth));
      if (part.rows) {
        [s.scroll addSubview:part.rows];
      }
    }
  }
  else {
    for (Part &part : s.parts) {
      if (part.rows == nil) {
        continue;
      }
      PointerRNA root = body_root_pointer(*ntree, *node);
      if (part.is_inputs || part.is_node) {
        root = RNA_pointer_create_discrete(&ntree->id, RNA_Node, node);
      }
      const float height = panel_rows_refresh((__bridge void *)part.rows, root);
      if (!(height > 0.0f)) {
        close_now(true);
        return;
      }
      CGRect frame = part.rows.frame;
      frame.size.height = height;
      part.rows.frame = frame;
    }
  }
  s.title.text = @(bke::node_label(*ntree, *node).c_str());
  const CGSize size = popover_size(place_parts(s));
  if (std::abs(size.height - s.content.bounds.size.height) > 0.5) {
    s.content.frame = CGRectMake(0, 0, size.width, size.height);
    [SKPopover setCurrentPreferredSize:size animated:YES];
  }
  /* The anchor follows the node (moved by another editor, a script, an undo). */
  const rctf &bounds = node->runtime->draw_bounds;
  canvas::canvas_view_move(*region,
                           (__bridge void *)s.anchor,
                           float2(bounds.xmin, bounds.ymax),
                           float2(BLI_rctf_size_x(&bounds), BLI_rctf_size_y(&bounds)));
}

void open_pass(const keys::Place &place, const NodeKey &key)
{
  close_now(true);
  Inspector &s = state();
  s.place = place;
  s.node = key;
  s.open = true;
  wmWindow *win = nullptr;
  ScrArea *area = nullptr;
  ARegion *region_now = nullptr;
  bNodeTree *ntree = nullptr;
  bNode *node = current_node(s, &win, &area, &region_now, &ntree);
  if (node == nullptr) {
    s.open = false;
    s.place = {};
    return;
  }
  ARegion &region = *region_now;
  const rctf &bounds = node->runtime->draw_bounds;

  s.content = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kInspectorWidth, kTitleHeight + 44.0)];
  s.title = [[UILabel alloc]
      initWithFrame:CGRectMake(16.0, 0.0, kInspectorWidth - 32.0, kTitleHeight)];
  s.title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
  s.title.adjustsFontForContentSizeCategory = YES;
  s.title.textColor = UIColor.labelColor;
  s.title.autoresizingMask = UIViewAutoresizingFlexibleWidth;
  s.title.accessibilityTraits = UIAccessibilityTraitHeader;
  [s.content addSubview:s.title];
  s.scroll = [[UIScrollView alloc]
      initWithFrame:CGRectMake(0, kTitleHeight, kInspectorWidth, 44.0)];
  s.scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  s.scroll.alwaysBounceVertical = NO;
  [s.content addSubview:s.scroll];

  /* Over the node in the canvas (the host places it on the main queue), then the popover beside
   * it. */
  s.anchor = [[SHNodeInspectorAnchor alloc] initWithFrame:CGRectZero];
  s.anchor.userInteractionEnabled = NO;
  s.anchor.isAccessibilityElement = NO;
  canvas::canvas_view_add(region,
                          (__bridge void *)s.anchor,
                          float2(bounds.xmin, bounds.ymax),
                          float2(BLI_rctf_size_x(&bounds), BLI_rctf_size_y(&bounds)));
  /* The rows and the size (as a refresh that finds nothing built yet). */
  refresh_pass();
  if (!s.open) {
    return;
  }
  bool any_rows = false;
  for (const Part &part : s.parts) {
    any_rows |= part.rows != nil;
  }
  if (!any_rows) {
    /* Nothing to show (the Node section's description did not parse and the node has no rows). */
    close_now(false);
    return;
  }
  UIView *content = s.content;
  SHNodeInspectorAnchor *anchor = s.anchor;
  dispatch_async(dispatch_get_main_queue(), ^{
    Inspector &now = state();
    if (!now.open || now.content != content || anchor.window == nil) {
      /* Closed meanwhile, or the canvas went (no view to grow out of). */
      if (now.open && now.content == content) {
        close_now(false);
      }
      return;
    }
    now.presented = true;
    [now.timer invalidate];
    now.timer = [NSTimer scheduledTimerWithTimeInterval:0.25
                                                repeats:YES
                                                  block:^(NSTimer * /*timer*/) {
                                                    Inspector &at = state();
                                                    if (!at.open || at.refresh_pending ||
                                                        BLI_time_now_seconds() - at.last_refresh < 0.25)
                                                    {
                                                      return;
                                                    }
                                                    at.refresh_pending = true;
                                                    next_turn([](bContext * /*C*/) { refresh_pass(); });
                                                  }];
    now.timer.tolerance = 0.05;
    install_pad_presenter();
    [SKPopover presentContent:content
                preferredSize:content.bounds.size
                     fromRect:anchor.bounds
                       inView:anchor
                      options:SKPopoverOptionPreferSide
                    onDismiss:^(SKPopoverDismissReason /*reason*/) {
                      if (state().content == content) {
                        close_now(false);
                      }
                    }];
  });
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Development check
 * \{ */

/** `sharit_nodes_inspector_check_`: the inspector's state in
 * `Documents/run/sharit_nodes_inspector.txt` (closed, or its node, size, sets, texts and controls
 * with their size on screen and whether a touch reaches them), and a request in
 * `Documents/sharit_nodes_inspector_request` ("open <node name>", "toggle": its first switch,
 * "section <title>": a section opened or closed by its header, "type <label>|<text>": a text
 * field filled and its edit ended, "close"), answered in
 * `Documents/run/sharit_nodes_inspector_answer.txt`. */
void dev_pass(const keys::Place &place)
{
  Inspector &s = state();
  NSString *docs = @(documents_dir().c_str());
  NSString *run = [docs stringByAppendingPathComponent:@"run"];
  NSString *request_path = [docs stringByAppendingPathComponent:@"sharit_nodes_inspector_request"];
  NSString *request = [[NSString stringWithContentsOfFile:request_path
                                                 encoding:NSUTF8StringEncoding
                                                    error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  NSString *answer = nil;
  if (request != nil) {
    [NSFileManager.defaultManager removeItemAtPath:request_path error:nil];
    answer = [@"unknown request: " stringByAppendingString:request];
    if ([request hasPrefix:@"open "]) {
      NSString *name = [request substringFromIndex:5];
      answer = [NSString stringWithFormat:@"no node '%@' in the editor's tree", name];
      const std::optional<keys::PlaceFound> found = place_found(place);
      if (found && found->area->spacetype == SPACE_NODE) {
        SpaceNode *snode = reinterpret_cast<SpaceNode *>(found->area->spacedata.first());
        bNodeTree *ntree = snode ? snode->edittree : nullptr;
        if (ntree) {
          for (bNode *node : ntree->all_nodes()) {
            if ([name isEqualToString:@(node->name)]) {
              open_pass(place, NodeKey::of(*ntree, *node));
              answer = [NSString stringWithFormat:@"%@ for node '%@'",
                                                  s.open ? @"opened" : @"nothing to show",
                                                  name];
              break;
            }
          }
        }
      }
    }
    else if ([request isEqualToString:@"toggle"]) {
      answer = s.open ? (dev_toggle_first_switch(s.content) ?: @"no switch in the inspector") :
                        @"the inspector is closed";
    }
    else if ([request hasPrefix:@"section "]) {
      NSString *title = [request substringFromIndex:8];
      answer = s.open ? (dev_toggle_section(s.content, title) ?:
                             [NSString stringWithFormat:@"no section '%@' in the inspector", title]) :
                        @"the inspector is closed";
    }
    else if ([request hasPrefix:@"type "]) {
      /* "type <field's label>|<text>". */
      NSString *rest = [request substringFromIndex:5];
      const NSRange bar = [rest rangeOfString:@"|"];
      if (bar.location == NSNotFound) {
        answer = @"type needs '<label>|<text>'";
      }
      else {
        NSString *label = [rest substringToIndex:bar.location];
        NSString *text = [rest substringFromIndex:bar.location + 1];
        answer = s.open ? (dev_type_text(s.content, label, text) ?:
                               [NSString stringWithFormat:@"no text field '%@' in the inspector", label]) :
                          @"the inspector is closed";
      }
    }
    else if ([request hasPrefix:@"tool "]) {
      const int mode = [[request substringFromIndex:5] intValue];
      if (const ARegion *region = place_region(place)) {
        tools_set_mode(*region, mode);
      }
      answer = [NSString stringWithFormat:@"tool %d", int(tool_mode())];
    }
    else if ([request hasPrefix:@"backdrop "]) {
      /* "backdrop <button's label>": Move Backdrop, Zoom In Backdrop, Zoom Out Backdrop, Fit
       * Backdrop. */
      NSString *label = [request substringFromIndex:9];
      if (const ARegion *region = place_region(place)) {
        backdrop_controls_dev_press(*region, label.UTF8String);
      }
      answer = [NSString stringWithFormat:@"pressed '%@'", label];
    }
    else if ([request isEqualToString:@"close"]) {
      answer = s.open ? @"closed" : @"the inspector was closed already";
      close_now(true);
      /* Any other popover of the canvas too (a node's warnings): a script can't tap outside. */
      if (SKPopover.currentContent != nil) {
        [SKPopover dismissCurrentAnimated:NO];
        answer = [answer stringByAppendingString:@"; a popover dismissed"];
      }
    }
    [answer writeToFile:[run stringByAppendingPathComponent:@"sharit_nodes_inspector_answer.txt"]
             atomically:YES
               encoding:NSUTF8StringEncoding
                  error:nil];
  }
  NSMutableString *out = [NSMutableString string];
  if (!s.open) {
    [out appendString:@"closed\n"];
  }
  else {
    [out appendFormat:@"open '%@' presented %d size %.0fx%.0f pt content %.0f pt parts",
                      s.title.text ?: @"",
                      s.presented ? 1 : 0,
                      s.content.bounds.size.width,
                      s.content.bounds.size.height,
                      s.scroll.contentSize.height];
    for (const Part &part : s.parts) {
      [out appendFormat:@" %s(%.0f)", part.set.c_str(), part.rows ? part.rows.frame.size.height : -1.0];
    }
    [out appendString:@"\n"];
    [out appendString:dev_view_lines(s.content, @"  ")];
  }
  if (const ARegion *region = place_region(place)) {
    [out appendFormat:@"%s\n", backdrop_controls_dev_text(*region).c_str()];
  }
  {
    /* Which glass popover is up (the warnings', the sample's, the tooltip's: their first label). */
    UIView *popover = SKPopover.currentContent;
    NSString *title = @"none";
    if (popover != nil) {
      for (UIView *sub in popover.subviews) {
        if ([sub isKindOfClass:UILabel.class]) {
          title = ((UILabel *)sub).text ?: @"";
          break;
        }
      }
    }
    [out appendFormat:@"popover: %@\n", title];
  }
  [out writeToFile:[run stringByAppendingPathComponent:@"sharit_nodes_inspector.txt"]
        atomically:YES
          encoding:NSUTF8StringEncoding
             error:nil];
}

/** \} */

}  // namespace

void inspector_open(const ARegion &region, const bNodeTree &ntree, const bNode &node)
{
  const keys::Place place = region_place(region);
  const NodeKey key = NodeKey::of(ntree, node);
  next_turn([place, key](bContext * /*C*/) { open_pass(place, key); });
}

/** The glass popover's content: a title over a text. */
static UIView *message_content(const std::string &title, const std::string &text)
{
  const CGFloat width = 320.0, pad = 16.0;
  UILabel *title_label = [[UILabel alloc] initWithFrame:CGRectZero];
  title_label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
  title_label.adjustsFontForContentSizeCategory = YES;
  title_label.textColor = UIColor.labelColor;
  title_label.text = @(title.c_str());
  title_label.accessibilityTraits = UIAccessibilityTraitHeader;
  UILabel *text_label = [[UILabel alloc] initWithFrame:CGRectZero];
  text_label.font = [UIFont monospacedDigitSystemFontOfSize:[UIFont preferredFontForTextStyle:UIFontTextStyleBody].pointSize
                                                     weight:UIFontWeightRegular];
  text_label.textColor = UIColor.labelColor;
  text_label.numberOfLines = 0;
  text_label.text = @(text.c_str());
  const CGSize title_size = [title_label sizeThatFits:CGSizeMake(width - 2 * pad, 1000.0)];
  const CGSize text_size = [text_label sizeThatFits:CGSizeMake(width - 2 * pad, 1000.0)];
  const CGFloat height = MIN(pad + title_size.height + 8.0 + text_size.height + pad, 480.0);
  UIView *content = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, height)];
  title_label.frame = CGRectMake(pad, pad, width - 2 * pad, title_size.height);
  text_label.frame = CGRectMake(
      pad, pad + title_size.height + 8.0, width - 2 * pad, height - 2 * pad - title_size.height - 8.0);
  [content addSubview:title_label];
  [content addSubview:text_label];
  return content;
}

void message_popover_at(const ARegion &region,
                        const float2 view_point,
                        const std::string &title,
                        const std::string &text)
{
  const keys::Place place = region_place(region);
  next_turn([place, view_point, title, text](bContext * /*C*/) {
    close_now(true);
    ARegion *region_now = place_region(place);
    if (region_now == nullptr) {
      return;
    }
    UIView *content = message_content(title, text);
    SHNodeInspectorAnchor *anchor = [[SHNodeInspectorAnchor alloc] initWithFrame:CGRectZero];
    anchor.userInteractionEnabled = NO;
    anchor.isAccessibilityElement = NO;
    /* A point: a tiny anchor where the finger was. */
    canvas::canvas_view_add(*region_now,
                            (__bridge void *)anchor,
                            view_point,
                            float2(1.0f, 1.0f));
    dispatch_async(dispatch_get_main_queue(), ^{
      if (anchor.window == nil) {
        return;
      }
      [SKPopover presentContent:content
                  preferredSize:content.bounds.size
                       fromRect:anchor.bounds
                         inView:anchor
                        options:SKPopoverOptionPreferSide
                      onDismiss:^(SKPopoverDismissReason /*reason*/) {
                        if (ARegion *region_then = place_region(place)) {
                          canvas::canvas_view_remove(*region_then, (__bridge void *)anchor);
                        }
                      }];
    });
  });
}

void message_popover(const ARegion &region,
                     const bNodeTree &ntree,
                     const bNode &node,
                     const std::string &title,
                     const std::string &text)
{
  const keys::Place place = region_place(region);
  const NodeKey key = NodeKey::of(ntree, node);
  next_turn([place, key, title, text](bContext * /*C*/) {
    /* (One popover at a time: the inspector goes.) */
    close_now(true);
    const std::optional<keys::PlaceFound> now = place_found(place);
    if (!now || now->area->spacetype != SPACE_NODE) {
      return;
    }
    SpaceNode *snode = reinterpret_cast<SpaceNode *>(now->area->spacedata.first());
    bNodeTree *tree = snode ? snode->edittree : nullptr;
    bNode *found = tree ? key.in(*tree) : nullptr;
    if (found == nullptr) {
      return;
    }
    ARegion &mutable_region = *now->region;
    const rctf &bounds = found->runtime->draw_bounds;

    const CGFloat width = 320.0, pad = 16.0;
    UILabel *title_label = [[UILabel alloc] initWithFrame:CGRectZero];
    title_label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    title_label.adjustsFontForContentSizeCategory = YES;
    title_label.textColor = UIColor.labelColor;
    title_label.text = @(title.c_str());
    title_label.accessibilityTraits = UIAccessibilityTraitHeader;
    UILabel *text_label = [[UILabel alloc] initWithFrame:CGRectZero];
    text_label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    text_label.adjustsFontForContentSizeCategory = YES;
    text_label.textColor = UIColor.labelColor;
    text_label.numberOfLines = 0;
    text_label.text = @(text.c_str());
    const CGSize title_size = [title_label sizeThatFits:CGSizeMake(width - 2 * pad, 1000.0)];
    const CGSize text_size = [text_label sizeThatFits:CGSizeMake(width - 2 * pad, 1000.0)];
    const CGFloat height = MIN(pad + title_size.height + 8.0 + text_size.height + pad, 480.0);
    UIView *content = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, height)];
    title_label.frame = CGRectMake(pad, pad, width - 2 * pad, title_size.height);
    text_label.frame = CGRectMake(
        pad, pad + title_size.height + 8.0, width - 2 * pad, height - 2 * pad - title_size.height - 8.0);
    [content addSubview:title_label];
    [content addSubview:text_label];

    SHNodeInspectorAnchor *anchor = [[SHNodeInspectorAnchor alloc] initWithFrame:CGRectZero];
    anchor.userInteractionEnabled = NO;
    anchor.isAccessibilityElement = NO;
    canvas::canvas_view_add(mutable_region,
                            (__bridge void *)anchor,
                            float2(bounds.xmin, bounds.ymax),
                            float2(BLI_rctf_size_x(&bounds), BLI_rctf_size_y(&bounds)));
    dispatch_async(dispatch_get_main_queue(), ^{
      if (anchor.window == nil) {
        return;
      }
      [SKPopover presentContent:content
                  preferredSize:content.bounds.size
                       fromRect:anchor.bounds
                         inView:anchor
                        options:SKPopoverOptionPreferSide
                      onDismiss:^(SKPopoverDismissReason /*reason*/) {
                        /* (Nothing to take out when the region is gone: its host went with
                         * it.) */
                        if (ARegion *region_then = place_region(place)) {
                          canvas::canvas_view_remove(*region_then, (__bridge void *)anchor);
                        }
                      }];
    });
  });
}

void inspector_sync(const ARegion &region)
{
  if (SHARIT_DEV_SWITCH("sharit_nodes_inspector_check_")) {
    static double last_dev = 0.0;
    static bool dev_pending = false;
    const double now = BLI_time_now_seconds();
    if (!dev_pending && now - last_dev >= 0.5) {
      last_dev = now;
      dev_pending = true;
      const keys::Place place = region_place(region);
      next_turn([place](bContext * /*C*/) {
        dev_pending = false;
        dev_pass(place);
      });
    }
  }
  Inspector &s = state();
  if (!s.open || s.refresh_pending || s.place != region_place(region)) {
    return;
  }
  if (BLI_time_now_seconds() - s.last_refresh < 0.25) {
    return;
  }
  s.refresh_pending = true;
  next_turn([](bContext * /*C*/) { refresh_pass(); });
}

void inspector_close()
{
  if (!state().open) {
    return;
  }
  next_turn([](bContext * /*C*/) { close_now(true); });
}

bool inspector_is_open(const ARegion &region, const bNode *node)
{
  const Inspector &s = state();
  return s.open && s.place == region_place(region) &&
         (node == nullptr || node->identifier == s.node.identifier);
}

}  // namespace blender::ed::sharit::node
