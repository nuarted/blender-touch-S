/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas, P3: the node bodies at medium zoom. Where a row is smaller than
 * 44 pt on screen its controls are not live (the level-of-detail rule), but the node must still
 * show its settings: the canvas draws a picture of the same rows the live body would have (the
 * panel engine's rows for the body's set, built off screen and rendered once), so a node looks
 * the same on both sides of the threshold and nothing is laid out twice.
 *
 * - The draw asks for a body's picture (`rows_image`); a missing or stale one is built on a
 *   following run-loop turn (a few per turn, never inside Blender's draw) inside a hidden holder in
 *   the canvas' window, rendered on the turn after (laid out with the window's traits by then, as
 *   the live rows are), and uploaded as a texture by the next draw (Blender's GPU context is
 *   active there).
 * - A picture is stale when the node's values changed: a stamp of its RNA values (and of the
 *   structs it points to that are not data-blocks) is compared at each draw; cheap, no UIKit.
 * - Rendered at one of three sizes by the zoom, so a pinch doesn't render every size on the way;
 *   kept in a cache with a byte limit, least recently drawn first out.
 * Compiled with ARC.
 */

#import <UIKit/UIKit.h>

#include <string>
#include <vector>

#include "BLI_hash.hh"
#include "BLI_map.hh"
#include "BLI_math_vector_types.hh"
#include "BLI_fileops.hh"
#include "BLI_time.hh"

#include "BLI_vector.hh"

#include "BKE_node.hh"
#include "BKE_node_runtime.hh"

#include "DNA_ID.h"
#include "DNA_node_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"

#include "ED_screen.hh"

#include "GPU_texture.hh"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "BLI_sharit_dev_switch.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh"
#include "sharit_node_intern.hh"
#include "sharit_node_layout.hh"

using namespace blender;
using namespace blender::ed::sharit;

namespace blender::ed::sharit::node {

namespace {

/** Pictures rendered per run-loop turn (each builds a rows view). */
constexpr int renders_per_turn = 3;
/** The cache's limit in bytes of pixels. */
constexpr int64_t cache_bytes_max = 64 * 1024 * 1024;
/** A picture not drawn for this many draws may go when the cache is full. */
constexpr uint64_t idle_draws_min = 30;

struct ImageKey {
  uint32_t tree_uid;
  int32_t node_identifier;
  int layout_index;
  int width_pt;
  /** Pixels per kit point, in tenths (10, 15 or 20). */
  int scale10;

  uint64_t hash() const
  {
    return get_default_hash(get_default_hash(tree_uid, node_identifier, layout_index),
                            get_default_hash(width_pt, scale10));
  }
  friend bool operator==(const ImageKey &a, const ImageKey &b)
  {
    return a.tree_uid == b.tree_uid && a.node_identifier == b.node_identifier &&
           a.layout_index == b.layout_index && a.width_pt == b.width_pt &&
           a.scale10 == b.scale10;
  }
};

struct ImageEntry {
  gpu::Texture *texture = nullptr;
  int2 size_px = int2(0);
  /** Its size in kit points. */
  float2 size_pt = float2(0.0f);
  /** The node's values when it was rendered, and when a render was last asked for. */
  uint64_t stamp = 0;
  uint64_t asked_stamp = 0;
  /** Rendered and waiting for the next draw to upload it. */
  std::vector<uint8_t> pending;
  int2 pending_size_px = int2(0);
  float2 pending_size_pt = float2(0.0f);
  uint64_t pending_stamp = 0;
  uint64_t last_drawn = 0;
};

struct Request {
  ImageKey key;
  std::string set_name;
  uint64_t stamp;
};

/** Rows built and put in the holder, to be rendered on the next turn. */
struct Staged {
  Request request;
  UIView *rows = nil;
};

struct ImageCache {
  Map<ImageKey, ImageEntry> entries;
  Vector<Request> requests;
  std::vector<Staged> staged;
  /** Hidden, in the canvas' window (one per region the pictures were asked for). */
  Map<keys::Place, UIView *> holders;
  Map<keys::Place, double> holder_times;
  /** The region of the last draw that asked (F2: its place, not its address). */
  keys::Place place;
  bool pass_pending = false;
  uint64_t draw = 0;
  int64_t bytes = 0;
};

ImageCache &cache()
{
  static ImageCache c;
  return c;
}

/** A stamp of what the rows can show: the struct's values, and those of the structs it points to
 * that are not data-blocks (a node's image user, its color ramp), one level down. */
uint64_t values_stamp(PointerRNA &ptr, const int depth)
{
  uint64_t stamp = get_default_hash(ptr.data);
  if (ptr.data == nullptr || ptr.type == nullptr) {
    return stamp;
  }
  RNA_STRUCT_BEGIN (&ptr, prop) {
    uint64_t value = 0;
    const int length = RNA_property_array_check(prop) ? RNA_property_array_length(&ptr, prop) : 0;
    switch (RNA_property_type(prop)) {
      case PROP_BOOLEAN:
        if (length > 0) {
          for (int i = 0; i < std::min(length, 32); i++) {
            value = value * 2 + (RNA_property_boolean_get_index(&ptr, prop, i) ? 1 : 0);
          }
        }
        else {
          value = RNA_property_boolean_get(&ptr, prop) ? 1 : 0;
        }
        break;
      case PROP_INT:
        if (length > 0) {
          for (int i = 0; i < std::min(length, 16); i++) {
            value = get_default_hash(value, RNA_property_int_get_index(&ptr, prop, i));
          }
        }
        else {
          value = uint64_t(RNA_property_int_get(&ptr, prop));
        }
        break;
      case PROP_FLOAT:
        if (length > 0) {
          for (int i = 0; i < std::min(length, 16); i++) {
            value = get_default_hash(value, RNA_property_float_get_index(&ptr, prop, i));
          }
        }
        else {
          value = get_default_hash(RNA_property_float_get(&ptr, prop));
        }
        break;
      case PROP_ENUM:
        value = uint64_t(RNA_property_enum_get(&ptr, prop));
        break;
      case PROP_STRING: {
        const std::string text = RNA_property_string_get(&ptr, prop);
        value = get_default_hash(StringRef(text));
        break;
      }
      case PROP_POINTER: {
        PointerRNA sub = RNA_property_pointer_get(&ptr, prop);
        value = get_default_hash(sub.data);
        if (depth > 0 && sub.data != nullptr && sub.type != nullptr && !RNA_struct_is_ID(sub.type)) {
          value = get_default_hash(value, values_stamp(sub, depth - 1));
        }
        break;
      }
      default:
        break;
    }
    stamp = get_default_hash(stamp, value);
  }
  RNA_STRUCT_END;
  return stamp;
}

/**
 * A hidden view in the canvas' window for the rows to be laid out in before they are rendered:
 * outside a window the kit doesn't see the window's traits (its text size, light or dark), and the
 * rows came out with larger text, wrapped labels and menus in place of segments (the first device
 * run, 2026-11-23). In the holder they are laid out as the live rows are. Null until the host has
 * put it in its view (one main-queue turn after the first ask).
 */
UIView *holder_for(const keys::Place &place, ARegion &region)
{
  ImageCache &c = cache();
  UIView *holder = c.holders.lookup_default(place, nil);
  if (holder != nil && holder.window != nil) {
    return holder;
  }
  const double now = BLI_time_now_seconds();
  if (holder != nil && now - c.holder_times.lookup_default(place, 0.0) < 2.0) {
    /* Handed to the host a moment ago: it is in its view on a following turn. */
    return nil;
  }
  /* None yet, or its host went with the region's canvas (a new host has none of ours). */
  /* Holders of places gone (a file load, a closed editor) go now. */
  drop_gone_places(c.holders);
  drop_gone_places(c.holder_times);
  c.holder_times.add_overwrite(place, now);
  holder = [[UIView alloc] initWithFrame:CGRectZero];
  holder.hidden = YES;
  holder.userInteractionEnabled = NO;
  holder.isAccessibilityElement = NO;
  holder.accessibilityElementsHidden = YES;
  c.holders.add_overwrite(place, holder);
  canvas::overlay_view_add(region, (__bridge void *)holder);
  return nil;
}

void render_rows(ImageCache &c, const Staged &staged, const PointerRNA &root)
{
  ImageEntry *entry = c.entries.lookup_ptr(staged.request.key);
  UIView *rows = staged.rows;
  if (entry == nullptr || rows == nil) {
    return;
  }
  /* Laid out in the window now: its height may differ from the one it was built with. */
  const float height = panel_rows_refresh((__bridge void *)rows, root);
  if (height > 0.0f) {
    CGRect bounds = rows.bounds;
    bounds.size.height = CGFloat(height);
    rows.bounds = bounds;
  }
  [rows layoutIfNeeded];
  const CGSize size_pt = rows.bounds.size;
  const CGFloat scale = CGFloat(staged.request.key.scale10) / 10.0;
  const int w = std::max(1, int(std::ceil(size_pt.width * scale)));
  const int h = std::max(1, int(std::ceil(size_pt.height * scale)));
  if (int64_t(w) * h > 4096 * 4096) {
    return;
  }
  std::vector<uint8_t> pixels(size_t(w) * h * 4, 0);
  CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
  CGContextRef context = CGBitmapContextCreate(
      pixels.data(), w, h, 8, w * 4, space, kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(space);
  if (context == nullptr) {
    return;
  }
  /* UIKit's coordinates: the origin at the top left (the bitmap's first row is its top, as the
   * label textures). */
  CGContextTranslateCTM(context, 0.0, CGFloat(h));
  CGContextScaleCTM(context, scale, -scale);
  UIGraphicsPushContext(context);
  [rows.layer renderInContext:context];
  UIGraphicsPopContext();
  CGContextRelease(context);
  entry->pending = std::move(pixels);
  entry->pending_size_px = int2(w, h);
  entry->pending_size_pt = float2(float(size_pt.width), float(size_pt.height));
  entry->pending_stamp = staged.request.stamp;
}

/** Development (`sharit_nodes_timing_`): a pass's start and duration in the timing file. */
struct PassTiming {
  const char *name;
  double start;
  int *count;
  PassTiming(const char *n, int *c) : name(n), start(BLI_time_now_seconds()), count(c) {}
  ~PassTiming()
  {
    if (!SHARIT_DEV_SWITCH("sharit_nodes_timing_")) {
      return;
    }
    const double end = BLI_time_now_seconds();
    const std::string path = documents_dir() + "/run/sharit_nodes_timing.txt";
    if (FILE *f = BLI_fopen(path.c_str(), "a")) {
      fprintf(f, "pass %s %.6f %.3f %d\n", name, start, (end - start) * 1000.0, count ? *count : 0);
      fclose(f);
    }
  }
};

void render_pass(const keys::Place &place, Vector<Request> requests)
{
  int timed_requests = int(requests.size());
  PassTiming timing("pictures", &timed_requests);
  ImageCache &c = cache();
  c.pass_pending = false;
  /* Whatever happens, the rows staged on the last turn leave the holder. */
  std::vector<Staged> staged = std::move(c.staged);
  c.staged.clear();
  auto drop_staged = [&]() {
    for (const Staged &item : staged) {
      [item.rows removeFromSuperview];
    }
  };
  const std::optional<keys::PlaceFound> now = place_found(place);
  if (!now || now->area->spacetype != SPACE_NODE) {
    drop_staged();
    c.holders.remove(place);
    c.holder_times.remove(place);
    return;
  }
  wmWindow *win = now->win;
  ScrArea *area = now->area;
  ARegion *region = now->region;
  SpaceNode *snode = reinterpret_cast<SpaceNode *>(area->spacedata.first());
  bNodeTree *ntree = snode ? snode->edittree : nullptr;
  if (ntree == nullptr) {
    drop_staged();
    return;
  }
  /* Step two, for the rows staged on the last turn: rendered now that they are laid out in the
   * window. */
  bool rendered = false;
  for (const Staged &item : staged) {
    bNode *node = item.request.key.tree_uid == ntree->id.session_uid ?
                      ntree->node_by_id(item.request.key.node_identifier) :
                      nullptr;
    if (node != nullptr && item.rows.window != nil) {
      render_rows(c, item, body_root_pointer(*ntree, *node, item.request.key.layout_index));
      rendered = true;
    }
    else if (ImageEntry *entry = c.entries.lookup_ptr(item.request.key)) {
      entry->asked_stamp = 0;
    }
  }
  drop_staged();

  /* Step one, for what the last draw asked: built and put in the holder. */
  UIView *holder = holder_for(place, *region);
  int built = 0;
  bool more = false;
  for (const Request &request : requests) {
    ImageEntry *entry = c.entries.lookup_ptr(request.key);
    if (entry == nullptr) {
      continue;
    }
    bNode *node = request.key.tree_uid == ntree->id.session_uid ?
                      ntree->node_by_id(request.key.node_identifier) :
                      nullptr;
    if (node == nullptr) {
      continue;
    }
    if (holder == nil || built >= renders_per_turn) {
      /* Asked again by the next draw (the holder is in the window by then). */
      entry->asked_stamp = 0;
      more = true;
      continue;
    }
    PointerRNA root = body_root_pointer(*ntree, *node, request.key.layout_index);
    UIView *rows = (__bridge_transfer UIView *)panel_rows_view(
        request.set_name.c_str(), root, win, area, region, float(request.key.width_pt));
    if (rows == nil) {
      continue;
    }
    built++;
    [holder addSubview:rows];
    [rows setNeedsLayout];
    c.staged.push_back({request, rows});
  }
  if (!c.staged.empty()) {
    /* Their step two on the next turn, whether or not anything draws meanwhile. */
    c.pass_pending = true;
    next_turn([place](bContext * /*C*/) { render_pass(place, {}); });
  }
  if (rendered || more) {
    ED_region_tag_redraw(region);
  }
}

void entry_free(ImageCache &c, ImageEntry &entry)
{
  if (entry.texture) {
    c.bytes -= int64_t(entry.size_px.x) * entry.size_px.y * 4;
    GPU_texture_free(entry.texture);
    entry.texture = nullptr;
  }
}

}  // namespace

gpu::Texture *rows_image(const keys::Place &place,
                         bNodeTree &ntree,
                         bNode &node,
                         const int layout_index,
                         const float width_pt,
                         const float pixels_per_kit_point,
                         float2 &r_size_pt)
{
  ImageCache &c = cache();
  c.place = place;
  ImageKey key;
  key.tree_uid = ntree.id.session_uid;
  key.node_identifier = node.identifier;
  key.layout_index = layout_index;
  key.width_pt = int(std::lround(width_pt));
  key.scale10 = pixels_per_kit_point <= 1.0f ? 10 : (pixels_per_kit_point <= 1.5f ? 15 : 20);
  ImageEntry &entry = c.entries.lookup_or_add_default(key);
  entry.last_drawn = c.draw;

  /* Rendered since the last draw: uploaded now (the GPU context is this draw's). */
  if (!entry.pending.empty()) {
    entry_free(c, entry);
    entry.texture = GPU_texture_create_2d("sharit_node_rows",
                                          entry.pending_size_px.x,
                                          entry.pending_size_px.y,
                                          1,
                                          gpu::TextureFormat::UNORM_8_8_8_8,
                                          GPU_TEXTURE_USAGE_SHADER_READ,
                                          nullptr);
    if (entry.texture) {
      GPU_texture_update(entry.texture, GPU_DATA_UBYTE, entry.pending.data());
      entry.size_px = entry.pending_size_px;
      entry.size_pt = entry.pending_size_pt;
      entry.stamp = entry.pending_stamp;
      c.bytes += int64_t(entry.size_px.x) * entry.size_px.y * 4;
    }
    entry.pending.clear();
    entry.pending.shrink_to_fit();
  }

  /* What the rows can show: the node's values (its own texture's for a texture node), or for an
   * input's row the socket's (its value, its name) and whether it is linked. */
  uint64_t stamp = 0;
  if (is_input_layout_index(layout_index)) {
    const int index = input_index_of_layout_index(layout_index);
    if (!node.input_sockets().index_range().contains(index)) {
      return nullptr;
    }
    bNodeSocket &socket = *node.input_sockets()[index];
    PointerRNA socket_ptr = RNA_pointer_create_discrete(&ntree.id, RNA_NodeSocket, &socket);
    stamp = get_default_hash(values_stamp(socket_ptr, 1), uint64_t(2));
  }
  else {
    PointerRNA root = body_root_pointer(ntree, node, layout_index);
    stamp = get_default_hash(values_stamp(root, 1), uint64_t(1));
  }
  if ((entry.texture == nullptr || entry.stamp != stamp) && entry.asked_stamp != stamp) {
    const std::string set_name = body_set_name(node, layout_index);
    if (set_name.empty()) {
      return entry.texture;
    }
    entry.asked_stamp = stamp;
    c.requests.append({key, set_name, stamp});
  }
  r_size_pt = entry.size_pt;
  /* (A stale picture is shown until its new one is there: no flicker while a value is dragged
   * in another editor.) */
  return entry.texture;
}

void rows_images_frame_end()
{
  ImageCache &c = cache();
  c.draw++;
  if (c.bytes > cache_bytes_max) {
    /* Least recently drawn first, until under the limit. */
    Vector<std::pair<uint64_t, ImageKey>> idle;
    for (const auto &item : c.entries.items()) {
      if (item.value.texture && c.draw - item.value.last_drawn > idle_draws_min) {
        idle.append({item.value.last_drawn, item.key});
      }
    }
    std::sort(idle.begin(), idle.end(), [](const auto &a, const auto &b) {
      return a.first < b.first;
    });
    for (const auto &item : idle) {
      if (c.bytes <= cache_bytes_max * 3 / 4) {
        break;
      }
      entry_free(c, *c.entries.lookup_ptr(item.second));
      c.entries.remove(item.second);
    }
  }
  if (c.requests.is_empty() || c.pass_pending || !c.place.is_set()) {
    return;
  }
  c.pass_pending = true;
  const keys::Place place = c.place;
  Vector<Request> requests = std::move(c.requests);
  c.requests.clear();
  next_turn([place, requests = std::move(requests)](bContext * /*C*/) {
    render_pass(place, requests);
  });
}

void rows_images_forget()
{
  /* (From a draw: textures are freed with the GPU context active.) */
  ImageCache &c = cache();
  for (ImageEntry &entry : c.entries.values()) {
    entry_free(c, entry);
  }
  c.entries.clear();
  c.requests.clear();
  for (const Staged &item : c.staged) {
    [item.rows removeFromSuperview];
  }
  c.staged.clear();
  c.bytes = 0;
}

}  // namespace blender::ed::sharit::node
