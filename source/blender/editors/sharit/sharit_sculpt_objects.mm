/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * The SHARiT style's sculpting interface: the Objects panel. The first button of the rail at
 * the 3D view's right (`sharit_sculpt_rail.hh`) opens it.
 *
 * One row per mesh object of the view layer, drawn as Touch's Outliner draws a row
 * (`sharit_outliner_row.hh`): its icon, its name, an eye. The
 * scene's collections are folders (an arrow, a folder, the name), their rows indented under
 * them; Blender's default "Collection" is no folder: what it holds shows loose, at its level. A
 * mesh in two collections shows under the first. A tap on a row makes that object the one
 * being sculpted, from any mode; its row is lit as the Outliner's active row is. The eye hides or shows
 * an object; the one being sculpted always shows, whatever its eye says. The button at the top
 * makes a new folder above the row of the object being sculpted and asks its name, in place
 * (as the Files app names a new folder: the name open for typing, all of it selected).
 *
 * A folder's eye shows or hides every object in it. A row lifted by a touch and hold and let go
 * BETWEEN two rows moves there, into the folder of the row under it (an object leaves every other
 * collection of the scene; a folder moves among its own folder's rows only); an object let go ON
 * a folder goes last into it; ON another object it is combined into that object (Blender's Join:
 * the target keeps its name, origin and modifiers) and that object is sculpted. Before the
 * finger lifts the panel shows what the drop will do: a line between the rows, the folder lit,
 * "Combine" on the object. Each drop is one undo step. A touch and hold on a row lifts it (and
 * nothing else: no menu competes with the lift). Duplicate, beside New Folder, copies the object
 * being sculpted (its own mesh) right under it and sculpts the copy (the reference's Ctrl D over
 * the editor). A second tap on a row renames it.
 *
 * Everything Blender has is read from Blender at each refresh and never kept: the objects, the
 * collections, the names, the active object. Three things Blender has not are SHARiT's own
 * custom properties, saved with the file:
 * - `sharit_objects_order` on an object or a collection: its place among its folder's rows;
 * - `sharit_objects_shut` on a collection: its folder is closed;
 * - `sharit_objects_eye_off` on an object: its eye is shut (it may still show: while sculpted).
 *
 * Rows are known by name (`sharit_keys.hh`: a data-block's session id), never by address, and
 * every change is made inside a door action (`sharit_door.hh`). The actions on the object being
 * sculpted are sculpt's (`ED_sharit_sculpt.hh`: object_sculpt, object_duplicate_and_sculpt,
 * object_combine, object_eye_set, objects_eyes_apply), each one undo step of its own.
 */

#import <UIKit/UIKit.h>

#include <algorithm>
#include <climits>
#include <string>
#include <vector>

#import "SKButton.h"
#import "SKGlass.h"
#import "SKLabel.h"
#import "SKItems.h"
#import "SKTheme.h"

#include "DNA_ID.h"
#include "DNA_collection_types.h"
#include "DNA_layer_types.h"
#include "DNA_object_types.h"
#include "DNA_scene_types.h"
#include "DNA_space_types.h"


#include "BLI_listbase_iterator.hh"

#include "BKE_collection.hh"
#include "BKE_context.hh"
#include "BKE_icons.hh"
#include "BKE_idprop.hh"
#include "BKE_layer.hh"
#include "BKE_lib_id.hh"
#include "BKE_main.hh"
#include "BKE_object_types.hh"
#include "BKE_preview_image.hh"

#include "DEG_depsgraph.hh"
#include "DEG_depsgraph_build.hh"
#include "DEG_depsgraph_query.hh"

#include "ED_object.hh"
#include "ED_sharit_sculpt.hh"

#include "RNA_access.hh"

#include "UI_interface_icons.hh"


#include "WM_api.hh"
#include "WM_types.hh"
#include "wm_event_system.hh"

#include "sharit_door.hh"
#include "sharit_keys.hh"
#include "sharit_panel_bind.hh"
#include "sharit_outliner_row.hh"
#include "sharit_sculpt_rail.hh"

using namespace blender;
using namespace blender::ed::sharit;

namespace {

const char *k_order = "sharit_objects_order";
const char *k_shut = "sharit_objects_shut";
const char *k_eye_off = "sharit_objects_eye_off";
/** Blender's default collection: no folder, what it holds shows loose. */
const char *k_default_collection = "Collection";

/** The most rows the list grows to (the master, 12-03, from the user's hand test); then it
 * scrolls. */
const size_t k_list_rows_shown = 7;
/** The list's inset from the card's sides: Touch's Outliner rows lie 4 pt in from its list's
 * edges (`sharit_outliner.mm`, sk_configure). */
const CGFloat k_row_inset = 4.0;
/** The top row's icon buttons (the note, 3: Touch's icon buttons; the kit widens the hit area to
 * 44 pt). */
const CGFloat k_icon_button = 38.0;
/** A row's picture: the object's own render, or a big folder (the user, 12-03: "a little render
 * of the actual object", "the folders look like big folders"), and the row that holds it. */
const CGFloat k_thumb = 38.0;
/* (editors, 12-06) 64 (was 54): room for the large eye (#k_eye_scale). */
const CGFloat k_row_height = 64.0;
/** The eye's glyph at 2.5 times the kit's icons (the user, 12-06: "the visibility eye ... far too
 * small ... double or triple the size ... it should be pretty big"); its column never under
 * 44 pt (#SHOutlinerRowView.eyeScale). */
const CGFloat k_eye_scale = 2.5;

/* -------------------------------------------------------------------- */
/** \name SHARiT's own properties on an object or a collection
 * \{ */

int prop_int(const ID *id, const char *name, const int fallback)
{
  const IDProperty *group = IDP_GetProperties(const_cast<ID *>(id));
  const IDProperty *prop = group ? IDP_GetPropertyFromGroup(group, name) : nullptr;
  if (prop == nullptr) {
    return fallback;
  }
  if (prop->type == IDP_INT) {
    return IDP_int_get(prop);
  }
  if (prop->type == IDP_BOOLEAN) {
    return IDP_bool_get(prop) ? 1 : 0;
  }
  return fallback;
}

void prop_int_set(ID *id, const char *name, const int value)
{
  IDProperty *group = IDP_EnsureProperties(id);
  IDP_ReplaceInGroup(group, bke::idprop::create(name, value).release());
}

void prop_bool_set(ID *id, const char *name, const bool value)
{
  IDProperty *group = IDP_EnsureProperties(id);
  IDP_ReplaceInGroup(group, bke::idprop::create_bool(name, value).release());
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The rows, read from Blender
 * \{ */

struct RowInfo {
  bool folder = false;
  keys::Data key;
  /** The collection whose rows it is among (unset: the scene's own collection). */
  keys::Data parent;
  std::string name;
  int depth = 0;
  /** An object: the one being sculpted (the view layer's active object). */
  bool lit = false;
  bool eye_off = false;
  /** A folder: closed. */
  bool shut = false;
  /** An object's preview: its size and when Blender last changed it (0: none yet). Not compared:
   * a new picture is put in its row's view, the list is not reloaded (a reload under a finger
   * loses its tap: `test_separate_on_one_piece_does_nothing`, 1 run in 5 after the pictures came
   * back, 12-03). */
  int preview_stamp = 0;
  /** When the object's geometry was last evaluated (`Object::runtime::last_update_geometry`, of
   * the evaluated object): the picture is made again once this moves on. Not compared: a new
   * picture changes the stamp. */
  uint64_t shape = 0;

  bool operator==(const RowInfo &o) const
  {
    return folder == o.folder && key == o.key && parent == o.parent && name == o.name &&
           depth == o.depth && lit == o.lit && eye_off == o.eye_off && shut == o.shut;
  }
};

bool is_folder(const Collection *collection)
{
  return !STREQ(collection->id.name + 2, k_default_collection);
}

/** A folder's rows in the panel's order: its collections, then its meshes of the view layer,
 * by #k_order (what has none yet comes last, in Blender's order). */
std::vector<ID *> kids_of(Collection *collection, ViewLayer *view_layer)
{
  std::vector<ID *> kids;
  for (CollectionChild &child : collection->children) {
    kids.push_back(&child.collection->id);
  }
  for (CollectionObject &cob : collection->gobject) {
    if (cob.ob && cob.ob->type == OB_MESH && BKE_view_layer_base_find(view_layer, cob.ob)) {
      kids.push_back(&cob.ob->id);
    }
  }
  std::stable_sort(kids.begin(), kids.end(), [](const ID *a, const ID *b) {
    return prop_int(a, k_order, INT_MAX) < prop_int(b, k_order, INT_MAX);
  });
  return kids;
}

int preview_stamp(const Object *ob)
{
  const PreviewImage *prv = BKE_previewimg_id_get(&ob->id);
  if (prv == nullptr || prv->rect[ICON_SIZE_PREVIEW] == nullptr || prv->w[ICON_SIZE_PREVIEW] == 0)
  {
    return 0;
  }
  return 1 + int(prv->w[ICON_SIZE_PREVIEW]) + 7919 * int(prv->runtime ? prv->runtime->icon_id : 0) +
         31 * int(prv->flag[ICON_SIZE_PREVIEW]) +
         104729 * int(prv->changed_timestamp[ICON_SIZE_PREVIEW]);
}

/** When the object's geometry was last evaluated (0: not known). */
uint64_t shape_of(const Depsgraph *depsgraph, const Object *ob)
{
  const Object *eval = depsgraph ? DEG_get_evaluated(depsgraph, ob) : nullptr;
  return (eval && eval->runtime) ? eval->runtime->last_update_geometry : 0;
}

/** The meshes a folder holds, its folders' too. */
void folder_meshes(Collection *collection, std::vector<Object *> &r_meshes)
{
  for (CollectionObject &cob : collection->gobject) {
    if (cob.ob && cob.ob->type == OB_MESH &&
        std::find(r_meshes.begin(), r_meshes.end(), cob.ob) == r_meshes.end())
    {
      r_meshes.push_back(cob.ob);
    }
  }
  for (CollectionChild &child : collection->children) {
    folder_meshes(child.collection, r_meshes);
  }
}

void walk(Collection *collection,
          const bool is_root,
          ViewLayer *view_layer,
          const Object *active,
          const int depth,
          std::vector<uint32_t> &seen,
          std::vector<RowInfo> &rows)
{
  const keys::Data parent = is_root ? keys::Data() : keys::Data::of_id(&collection->id);
  for (ID *kid : kids_of(collection, view_layer)) {
    if (GS(kid->name) == ID_GR) {
      Collection *child = reinterpret_cast<Collection *>(kid);
      if (!is_folder(child)) {
        walk(child, false, view_layer, active, depth, seen, rows);
        continue;
      }
      RowInfo row;
      row.folder = true;
      row.key = keys::Data::of_id(kid);
      row.parent = parent;
      row.name = kid->name + 2;
      row.depth = depth;
      row.shut = prop_int(kid, k_shut, 0) != 0;
      /* A folder's eye is shut when every object in it has its eye shut. */
      std::vector<Object *> held;
      folder_meshes(child, held);
      row.eye_off = !held.empty() && std::all_of(held.begin(), held.end(), [](const Object *ob) {
        return prop_int(&ob->id, k_eye_off, 0) != 0;
      });
      rows.push_back(row);
      if (!row.shut) {
        walk(child, false, view_layer, active, depth + 1, seen, rows);
      }
      continue;
    }
    if (std::find(seen.begin(), seen.end(), kid->session_uid) != seen.end()) {
      continue; /* (In two collections: under the first.) */
    }
    seen.push_back(kid->session_uid);
    const Object *ob = reinterpret_cast<const Object *>(kid);
    RowInfo row;
    row.key = keys::Data::of_id(kid);
    row.parent = parent;
    row.name = kid->name + 2;
    row.depth = depth;
    row.lit = ob == active;
    row.eye_off = prop_int(kid, k_eye_off, 0) != 0;
    row.preview_stamp = preview_stamp(ob);
    rows.push_back(row);
  }
}

std::vector<RowInfo> rows_read(bContext *C)
{
  std::vector<RowInfo> rows;
  Main *bmain = CTX_data_main(C);
  Scene *scene = CTX_data_scene(C);
  ViewLayer *view_layer = CTX_data_view_layer(C);
  if (bmain == nullptr || scene == nullptr || view_layer == nullptr ||
      scene->master_collection == nullptr)
  {
    return rows;
  }
  BKE_view_layer_synced_ensure(*bmain, scene, view_layer);
  const Object *active = BKE_view_layer_active_object_get(view_layer);
  std::vector<uint32_t> seen;
  walk(scene->master_collection, true, view_layer, active, 0, seen, rows);
  const Depsgraph *depsgraph = CTX_data_depsgraph_pointer(C);
  for (RowInfo &row : rows) {
    if (!row.folder) {
      row.shape = shape_of(depsgraph, reinterpret_cast<const Object *>(row.key.id(bmain)));
    }
  }
  return rows;
}

/** \} */

/** An object's preview as an image: Blender's rows run bottom up with straight alpha. */
UIImage *preview_image(const Object *ob)
{
  const PreviewImage *prv = BKE_previewimg_id_get(&ob->id);
  if (prv == nullptr) {
    return nil;
  }
  const uint w = prv->w[ICON_SIZE_PREVIEW], h = prv->h[ICON_SIZE_PREVIEW];
  const uint *rect = prv->rect[ICON_SIZE_PREVIEW];
  if (rect == nullptr || w == 0 || h == 0) {
    return nil;
  }
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(
      nullptr, w, h, 8, w * 4, space, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
  CGColorSpaceRelease(space);
  if (ctx == nullptr) {
    return nil;
  }
  uint8_t *dst = static_cast<uint8_t *>(CGBitmapContextGetData(ctx));
  const uint8_t *src = reinterpret_cast<const uint8_t *>(rect);
  bool any = false;
  for (uint y = 0; y < h; y++) {
    const uint8_t *row = src + size_t(h - 1 - y) * w * 4;
    uint8_t *out = dst + size_t(y) * w * 4;
    for (uint x = 0; x < w; x++) {
      const uint a = row[x * 4 + 3];
      any = any || a != 0;
      out[x * 4 + 0] = uint8_t(row[x * 4 + 0] * a / 255);
      out[x * 4 + 1] = uint8_t(row[x * 4 + 1] * a / 255);
      out[x * 4 + 2] = uint8_t(row[x * 4 + 2] * a / 255);
      out[x * 4 + 3] = uint8_t(a);
    }
  }
  CGImageRef image = any ? CGBitmapContextCreateImage(ctx) : nullptr;
  CGContextRelease(ctx);
  UIImage *ui = image ? [UIImage imageWithCGImage:image] : nil;
  CGImageRelease(image);
  return ui; /* (nil for a picture still empty: Blender is drawing it.) */
}

/** Whether one of Blender's modal operators runs in the window (a stroke): a preview is not asked
 * for meanwhile, so a stroke never waits on one. */
bool modal_running(const bContext *C)
{
  const wmWindow *win = CTX_wm_window(C);
  if (win == nullptr) {
    return false;
  }
  for (const wmEventHandler &handler : win->runtime->modalhandlers) {
    if (handler.type == WM_HANDLER_TYPE_OP &&
        reinterpret_cast<const wmEventHandler_Op *>(&handler)->op != nullptr)
    {
      return true;
    }
  }
  return false;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Changes (each inside a door action)
 * \{ */

door::Where view3d()
{
  return door::Where::main_view(SPACE_VIEW3D);
}

/** `item` among `parent`'s rows, before the row `before` (null: last): the rows numbered anew. */
void order_put(Collection *parent, ViewLayer *view_layer, ID *item, const ID *before)
{
  std::vector<ID *> kids = kids_of(parent, view_layer);
  kids.erase(std::remove(kids.begin(), kids.end(), item), kids.end());
  auto at = std::find(kids.begin(), kids.end(), before);
  kids.insert(at, item);
  int i = 0;
  for (ID *kid : kids) {
    prop_int_set(kid, k_order, i++);
  }
}

/** The scene collection's own row that holds `ob` (its outermost folder), or `ob` itself when
 * it lies loose; null when the panel does not list it. */
ID *outermost_row_of(Collection *root, ViewLayer *view_layer, Object *ob)
{
  for (ID *kid : kids_of(root, view_layer)) {
    if (kid == &ob->id) {
      return kid;
    }
    if (GS(kid->name) == ID_GR) {
      Collection *child = reinterpret_cast<Collection *>(kid);
      if (BKE_collection_has_object_recursive(child, ob)) {
        /* (What the default collection holds shows loose: the object's own row, or the folder
         * inside it that holds the object.) */
        return is_folder(child) ? kid : outermost_row_of(child, view_layer, ob);
      }
    }
  }
  return nullptr;
}

/** A new collection in the scene, its folder above the row of the object being sculpted (that
 * object's outermost folder), else first; one undo step. Returns its session id (0: none). */
uint32_t folder_new(bContext *C, const std::string &name)
{
  Main *bmain = CTX_data_main(C);
  Scene *scene = CTX_data_scene(C);
  ViewLayer *view_layer = CTX_data_view_layer(C);
  if (bmain == nullptr || scene == nullptr || view_layer == nullptr) {
    return 0;
  }
  Collection *root = scene->master_collection;
  BKE_view_layer_synced_ensure(*bmain, scene, view_layer);
  Object *active = BKE_view_layer_active_object_get(view_layer);
  const ID *before = active ? outermost_row_of(root, view_layer, active) : nullptr;
  if (before == nullptr) {
    const std::vector<ID *> kids = kids_of(root, view_layer);
    before = kids.empty() ? nullptr : kids.front();
  }
  /* (A row that lies loose in the default collection is not one of the root's own rows: the
   * new folder then goes before the default collection's place, which is where its rows show.) */
  if (before && GS(before->name) == ID_OB) {
    for (CollectionChild &child : root->children) {
      if (!is_folder(child.collection) &&
          BKE_collection_has_object(child.collection, reinterpret_cast<const Object *>(before)))
      {
        before = &child.collection->id;
        break;
      }
    }
  }
  uint32_t made = 0;
  /* One undo step (in Sculpt Mode too: the state before is kept first; sculpt's). */
  ed::sharit_sculpt::undo_push_scene_change(C, "New Folder", [&]() {
    Collection *collection = BKE_collection_add(
        bmain, root, name.empty() ? "Folder" : name.c_str());
    if (collection == nullptr) {
      return false;
    }
    order_put(root, view_layer, &collection->id, before);
    DEG_id_tag_update(&scene->id, ID_RECALC_SYNC_TO_EVAL);
    DEG_relations_tag_update(bmain);
    WM_event_add_notifier(C, NC_SCENE | ND_LAYER, scene);
    made = collection->id.session_uid;
    return true;
  });
  return made;
}

/** A data-block renamed through its `name` property (Blender's own rules: a name taken gets a
 * number); one undo step. */
void id_rename(bContext *C, ID *id, const std::string &name)
{
  if (name.empty() || name == id->name + 2) {
    return;
  }
  PointerRNA ptr = RNA_id_pointer_create(id);
  PropertyRNA *prop = RNA_struct_find_property(&ptr, "name");
  if (prop == nullptr) {
    return;
  }
  ed::sharit_sculpt::undo_push_scene_change(C, "Rename", [&]() {
    set_string(C, Binding{ptr, prop}, name); /* (With the property's update.) */
    WM_event_add_notifier(C, NC_ID | NA_RENAME, nullptr);
    return true;
  });
}

/** The scene's collection and every collection under it. */
void scene_tree(Collection *collection, std::vector<Collection *> &r_tree)
{
  r_tree.push_back(collection);
  for (CollectionChild &child : collection->children) {
    scene_tree(child.collection, r_tree);
  }
}

/** The collection whose folder holds `collection`'s folder; null: none in the scene. */
Collection *parent_of(Scene *scene, const Collection *collection)
{
  std::vector<Collection *> tree;
  scene_tree(scene->master_collection, tree);
  for (Collection *c : tree) {
    for (CollectionChild &child : c->children) {
      if (child.collection == collection) {
        return c;
      }
    }
  }
  return nullptr;
}

/** A row's collection by its key (unset: the scene's own); null: gone. */
Collection *collection_of(bContext *C, const keys::Data &key)
{
  Scene *scene = CTX_data_scene(C);
  if (!key.is_set()) {
    return scene ? scene->master_collection : nullptr;
  }
  ID *id = key.id(CTX_data_main(C));
  return (id && GS(id->name) == ID_GR) ? reinterpret_cast<Collection *>(id) : nullptr;
}

void scene_changed(bContext *C)
{
  Main *bmain = CTX_data_main(C);
  Scene *scene = CTX_data_scene(C);
  BKE_main_collection_sync(bmain);
  DEG_id_tag_update(&scene->id, ID_RECALC_SYNC_TO_EVAL);
  DEG_relations_tag_update(bmain);
  WM_event_add_notifier(C, NC_SCENE | ND_LAYER, scene);
}

/** `item` (an object or a collection) among `parent`'s rows, before `before` (null: last). An
 * object goes into `parent` and leaves every other collection of the scene. */
void item_move(bContext *C, ID *item, Collection *parent, const ID *before)
{
  Main *bmain = CTX_data_main(C);
  Scene *scene = CTX_data_scene(C);
  ViewLayer *view_layer = CTX_data_view_layer(C);
  if (GS(item->name) == ID_OB) {
    Object *ob = reinterpret_cast<Object *>(item);
    if (!BKE_collection_has_object(parent, ob)) {
      BKE_collection_object_add(bmain, parent, ob);
    }
    std::vector<Collection *> tree;
    scene_tree(scene->master_collection, tree);
    for (Collection *c : tree) {
      if (c != parent && BKE_collection_has_object(c, ob)) {
        BKE_collection_object_remove(bmain, c, ob, false);
      }
    }
    scene_changed(C);
    BKE_view_layer_synced_ensure(*bmain, scene, view_layer);
  }
  order_put(parent, view_layer, item, before);
}

/** `ob`'s folder: the collection that lists it (the first that holds it, as the rows). */
Collection *holder_of(bContext *C, Object *ob)
{
  std::vector<Collection *> tree;
  scene_tree(CTX_data_scene(C)->master_collection, tree);
  for (Collection *c : tree) {
    if (BKE_collection_has_object(c, ob)) {
      return c;
    }
  }
  return nullptr;
}

/** A copy of `ob` (sculpt's `object_duplicate_and_sculpt`: its own mesh, sculpted, one undo step
 * "Duplicate Objects"), then given its place in `holder` right under `ob`. (The place is the
 * panel's own order and collections: it lands in the next undo step.) */
void object_duplicate(bContext *C, Object *ob, Collection *holder)
{
  Object *copy = ed::sharit_sculpt::object_duplicate_and_sculpt(C, ob);
  if (copy == nullptr || copy == ob) {
    return;
  }
  ViewLayer *view_layer = CTX_data_view_layer(C);
  const std::vector<ID *> kids = kids_of(holder, view_layer);
  auto at = std::find(kids.begin(), kids.end(), &ob->id);
  const ID *before = (at != kids.end() && at + 1 != kids.end()) ? *(at + 1) : nullptr;
  item_move(C, &copy->id, holder, before);
  scene_changed(C);
}

/** Every object in the folder shown or hidden by its eye: any open, all are shut; all shut, all
 * open. The object being sculpted stays in view. One undo step. */
void folder_eye(bContext *C, Collection *collection)
{
  std::vector<Object *> held;
  folder_meshes(collection, held);
  if (held.empty()) {
    return;
  }
  const bool shut = !std::all_of(held.begin(), held.end(), [](const Object *ob) {
    return prop_int(&ob->id, k_eye_off, 0) != 0;
  });
  ed::sharit_sculpt::undo_push_scene_change(C, shut ? "Hide Folder" : "Show Folder", [&]() {
    for (Object *ob : held) {
      prop_bool_set(&ob->id, k_eye_off, shut);
    }
    ed::sharit_sculpt::objects_eyes_apply(C);
    return true;
  });
}

/** \} */

}  // namespace

/* -------------------------------------------------------------------- */
/** \name A row's cell
 * \{ */

@interface SHSculptObjectsCell : UITableViewCell
/** Touch's Outliner row (`sharit_outliner_row.hh`): the same disclosure, icon, name, eye, indent
 * and lit row (the user, 12-03: the Objects rows look as the Outliner's). */
@property(nonatomic, readonly) SHOutlinerRowView *row;
/** What a drop on this row will do ("Combine"), shown while a row is held over it. */
@property(nonatomic, readonly) UILabel *badge;
@property(nonatomic, copy) void (^onEye)(void);
@end

@implementation SHSculptObjectsCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier
{
  if ((self = [super initWithStyle:style reuseIdentifier:identifier])) {
    self.backgroundColor = UIColor.clearColor;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    _row = [[SHOutlinerRowView alloc] initWithFrame:CGRectZero];
    /* (The name and the eye are each their own element, as the panel's tests and VoiceOver
     * find them.) */
    _row.isAccessibilityElement = NO;
    _row.hasEye = YES;
    _row.name.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [_row.eye addTarget:self
                  action:@selector(eyeChanged)
        forControlEvents:UIControlEventValueChanged];
    [self.contentView addSubview:_row];
    _badge = [[UILabel alloc] initWithFrame:CGRectZero];
    _badge.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _badge.textAlignment = NSTextAlignmentCenter;
    _badge.textColor = SKTheme.accentContent;
    _badge.backgroundColor = SKTheme.accentFill;
    _badge.layer.cornerRadius = 9.0;
    _badge.layer.masksToBounds = YES;
    _badge.hidden = YES;
    [self.contentView addSubview:_badge];
  }
  return self;
}

- (void)eyeChanged
{
  if (self.onEye) {
    self.onEye();
  }
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect bounds = self.contentView.bounds;
  _row.frame = bounds;
  [_row layoutIfNeeded];
  const CGFloat h = bounds.size.height;
  const CGSize badge = [_badge sizeThatFits:CGSizeMake(200.0, 18.0)];
  _badge.frame = CGRectMake(CGRectGetMinX(_row.eye.frame) - badge.width - 16.0 - 4.0,
                            (h - 18.0) * 0.5,
                            badge.width + 16.0,
                            18.0);
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name The panel
 * \{ */

@interface SHSculptObjectsPanel : UIView <SHSculptRailPanel,
                                           UITableViewDataSource,
                                           UITableViewDelegate,
                                           UITableViewDragDelegate,
                                           UITableViewDropDelegate,
                                           UITextFieldDelegate>
@end

/** Where a held row goes if let go now. */
enum class DropKind { None, Line, Into, Combine };
struct DropAt {
  DropKind kind = DropKind::None;
  /** #DropKind::Line: the gap (the row it goes before; the count: last). Else the row under it. */
  size_t row = 0;
};

/** The panel (development: the bench's drop request finds it here). */
static __weak SHSculptObjectsPanel *g_objects_panel = nil;

@implementation SHSculptObjectsPanel {
  SKButton *_new_folder;
  SKButton *_duplicate;
  SKButton *_separate;
  SKButton *_delete;
  UITableView *_table;
  std::vector<RowInfo> _rows;
  /** A name being typed in place: the field, and the row's data-block by name. */
  UITextField *_rename;
  keys::Data _rename_key;
  /** A folder just made, whose name opens for typing once its row shows (0: none). */
  uint32_t _rename_soon;
  /** The row lifted by a drag (its data by name), while one is. */
  bool _dragging;
  RowInfo _drag_row;
  /** What the drop will do, shown: a line between rows, or a row lit (and "Combine"). */
  UIView *_drop_line;
  UIView *_drop_lit;
  size_t _drop_badge_row;
  /** The last tap: a second one on the same row soon after renames it. */
  NSInteger _last_tap_row;
  double _last_tap_time;
  /** The previews shown, by the object's session id, each with the stamp it was made for. */
  NSMutableDictionary<NSNumber *, UIImage *> *_thumbs;
  NSMutableDictionary<NSNumber *, NSNumber *> *_thumb_stamps;
  /** When a preview was last asked of Blender, by the object's session id. */
  NSMutableDictionary<NSNumber *, NSNumber *> *_asked;
  /** The object's geometry update its preview was asked for (#RowInfo::shape). */
  NSMutableDictionary<NSNumber *, NSNumber *> *_asked_shape;
}

- (instancetype)init
{
  if ((self = [super initWithFrame:CGRectZero])) {
    self.accessibilityIdentifier = @"sculpt.objects";
    g_objects_panel = self;
    /* The top row: four square buttons, icons only (the user, 12-03: "just use the icons, little
     * square icons"); each named for VoiceOver and, on Pencil or pointer hover, by its tooltip. */
    _new_folder = [self topButton:@"folder.badge.plus"
                             name:@"New Folder"
                            ident:@"sculpt.objects.new_folder"
                           action:@selector(newFolderTapped)];
    _duplicate = [self topButton:@"plus.square.on.square"
                            name:@"Duplicate"
                           ident:@"sculpt.objects.duplicate"
                          action:@selector(duplicateTapped)];
    _duplicate.accessibilityHint = @"Copies the object being sculpted";
    _separate = [self topButton:@"square.split.2x1"
                           name:@"Separate"
                          ident:@"sculpt.objects.separate"
                         action:@selector(separateTapped)];
    _separate.accessibilityHint = @"Splits the object being sculpted into its loose parts";
    _delete = [self topButton:@"trash"
                         name:@"Delete"
                        ident:@"sculpt.objects.delete"
                       action:@selector(deleteTapped)];
    _delete.accessibilityHint = @"Deletes the object being sculpted";
    /* (The undo brings it back, so it asks nothing first: Apple's "Delete" without an alert.) */
    _delete.destructive = YES;
    _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _table.backgroundColor = UIColor.clearColor;
    _table.separatorStyle = UITableViewCellSeparatorStyleNone;
    _table.dataSource = self;
    _table.delegate = self;
    _table.accessibilityIdentifier = @"sculpt.objects.list";
    [_table registerClass:SHSculptObjectsCell.class forCellReuseIdentifier:@"row"];
    /* A row is lifted by the system's touch and hold (so a scroll never moves one). */
    _table.dragDelegate = self;
    _table.dropDelegate = self;
    _table.dragInteractionEnabled = YES;
    [self addSubview:_table];
    _drop_line = [[UIView alloc] initWithFrame:CGRectZero];
    _drop_line.backgroundColor = SKTheme.accent;
    _drop_line.layer.cornerRadius = 1.5;
    _drop_line.userInteractionEnabled = NO;
    _drop_line.hidden = YES;
    _drop_line.accessibilityIdentifier = @"sculpt.objects.drop_line";
    [_table addSubview:_drop_line];
    /* (The Outliner's drop target: its row's fill and corners.) */
    _drop_lit = [[UIView alloc] initWithFrame:CGRectZero];
    _drop_lit.backgroundColor = [SHOutlinerRowView fillActive:NO selected:NO dropTarget:YES];
    _drop_lit.layer.cornerRadius = SKTheme.fieldCornerRadius;
    _drop_lit.layer.cornerCurve = kCACornerCurveContinuous;
    _drop_lit.userInteractionEnabled = NO;
    _drop_lit.hidden = YES;
    _drop_lit.accessibilityIdentifier = @"sculpt.objects.drop_target";
    [_table insertSubview:_drop_lit atIndex:0];
    _drop_badge_row = SIZE_MAX;
    _last_tap_row = -1;
    _thumbs = [NSMutableDictionary dictionary];
    _thumb_stamps = [NSMutableDictionary dictionary];
    _asked = [NSMutableDictionary dictionary];
    _asked_shape = [NSMutableDictionary dictionary];
  }
  return self;
}

/** One of the top row's buttons: the symbol alone, square. */
- (SKButton *)topButton:(NSString *)symbol
                   name:(NSString *)name
                  ident:(NSString *)ident
                 action:(SEL)action
{
  /* The rail glass note, 3: the icon alone on the card's glass, which shows the glass's own
   * highlight while pressed (no box: a Field button is content, a solid slab on the glass). */
  SKButton *button = [SKButton buttonWithTitle:nil icon:nil style:SKButtonStyleBareIcon];
  button.symbol = symbol;
  button.accessibilityLabel = name;
  button.accessibilityIdentifier = ident;
  button.tooltip = name;
  [button addTarget:self action:action forControlEvents:UIControlEventPrimaryActionTriggered];
  [self addSubview:button];
  return button;
}

/** The list's height: a row at a time as rows come (folders count), up to #k_list_rows_shown;
 * past that it scrolls. (The rail gives less when other panels leave less room.) */
- (CGFloat)rowsHeight
{
  CGFloat height = 0.0;
  size_t shown = 0;
  for (const RowInfo &row : _rows) {
    if (shown++ == k_list_rows_shown) {
      break;
    }
    height += k_row_height;
  }
  return height;
}

- (CGFloat)heightForWidth:(CGFloat)width
{
  (void)width; /* (Always the rail's own width.) */
  return 2.0 * sculpt_rail::k_panel_margin + k_icon_button + sculpt_rail::k_row_gap +
         MAX([self rowsHeight], k_row_height);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGFloat margin = sculpt_rail::k_panel_margin;
  const CGSize size = self.bounds.size;
  const CGFloat width = MAX(0.0, size.width - 2.0 * margin);
  /* The four squares spread over the width, the first and last at the margins. */
  const CGFloat side = k_icon_button;
  NSArray<SKButton *> *top = @[ _new_folder, _duplicate, _separate, _delete ];
  const CGFloat step = (top.count > 1) ? MAX(side, (width - side) / CGFloat(top.count - 1)) : 0.0;
  for (NSUInteger i = 0; i < top.count; i++) {
    top[i].frame = CGRectMake(margin + step * CGFloat(i), margin, side, side);
  }
  /* The list takes what is left and scrolls inside it. */
  const CGFloat top_y = margin + side + sculpt_rail::k_row_gap;
  /* (The rows lie #k_row_inset in from the card's sides, as the Outliner's from its list's.) */
  _table.frame = CGRectMake(k_row_inset,
                            top_y,
                            MAX(0.0, size.width - 2.0 * k_row_inset),
                            MAX(0.0, size.height - top_y - margin));
}

/* ---- Reading ---- */

- (void)refreshWithContext:(bContext *)C
{
  if (C == nullptr) {
    return;
  }
  const std::vector<RowInfo> rows = rows_read(C);
  /* The previews first: an image for each object whose preview Blender has made or changed; one
   * that has none yet, or whose shape changed since it was asked for (Blender does not mark an
   * object's preview out of date when its geometry changes), is asked for, one at a time, at most
   * every 2 s an object, and never while a stroke or another modal operator runs (Blender renders
   * it in a job, off the stroke's way). */
  Main *bmain = CTX_data_main(C);
  bool thumbs_changed = false;
  const double now = CACurrentMediaTime();
  const bool busy = modal_running(C);
  for (const RowInfo &row : rows) {
    if (row.folder) {
      continue;
    }
    NSNumber *uid = @(row.key.session_uid);
    if (row.preview_stamp != 0 && _thumb_stamps[uid].intValue != row.preview_stamp) {
      const Object *ob = reinterpret_cast<const Object *>(row.key.id(bmain));
      UIImage *image = ob ? preview_image(ob) : nil;
      if (image) {
        _thumbs[uid] = image;
        _thumb_stamps[uid] = @(row.preview_stamp);
        thumbs_changed = true;
        continue;
      }
    }
    const bool reshaped = _asked_shape[uid] != nil &&
                          _asked_shape[uid].unsignedLongLongValue != row.shape;
    if (!busy && (_thumbs[uid] == nil || reshaped) && now - _asked[uid].doubleValue > 2.0) {
      _asked[uid] = @(now);
      _asked_shape[uid] = @(row.shape);
      const keys::Data key = row.key;
      door::run(view3d(), [key, reshaped](bContext *C) {
        if (ID *id = key.id(CTX_data_main(C))) {
          if (PreviewImage *prv = reshaped ? BKE_previewimg_id_get(id) : nullptr) {
            /* Out of date: rendered again (`icon_render_id_ex` renders a changed preview). */
            prv->flag[ICON_SIZE_PREVIEW] |= PRV_CHANGED;
            prv->changed_timestamp[ICON_SIZE_PREVIEW]++;
          }
          ui::icon_render_id(C, nullptr, id, ICON_SIZE_PREVIEW, true);
        }
      });
      break; /* (One at a time.) */
    }
  }
  const bool any_lit = std::any_of(rows.begin(), rows.end(), [](const RowInfo &r) { return r.lit; });
  /* Duplicate, Separate and Delete act on the object being sculpted: dim while none is. */
  for (SKButton *button in @[ _duplicate, _separate, _delete ]) {
    if (button.enabled != any_lit) {
      button.enabled = any_lit;
    }
  }
  if (rows == _rows) {
    if (thumbs_changed) {
      [self showPictures];
    }
    [self openRenameSoon];
    return;
  }
  if (_rename != nil &&
      std::none_of(rows.begin(), rows.end(), [&](const RowInfo &r) { return r.key == _rename_key; }))
  {
    /* The row whose name is being typed is gone (another file, an undo, a delete): the typing
     * ends and renames nothing (else the list would stay as it was, showing a file that is no
     * longer there). */
    UITextField *field = _rename;
    _rename = nil;
    field.delegate = nil;
    [field removeFromSuperview];
  }
  if (_rename != nil || _dragging) {
    /* (A name being typed, a row held: the list stays as it is until they end.) */
    return;
  }
  _rows = rows;
  [_table reloadData];
  [self openRenameSoon];
}

/** The objects' pictures put in the rows on screen, nothing else touched. */
- (void)showPictures
{
  for (NSIndexPath *path in _table.indexPathsForVisibleRows) {
    const size_t i = size_t(path.row);
    SHSculptObjectsCell *cell = (SHSculptObjectsCell *)[_table cellForRowAtIndexPath:path];
    if (i >= _rows.size() || _rows[i].folder || cell == nil) {
      continue;
    }
    UIImage *thumb = _thumbs[@(_rows[i].key.session_uid)];
    if (thumb != nil && cell.row.icon.image != thumb) {
      cell.row.icon.image = thumb;
      cell.row.icon.contentMode = UIViewContentModeScaleAspectFit;
    }
  }
}

/* ---- A name typed in place ---- */

/** The folder just made: its name open for typing, all of it selected, once its row shows. */
- (void)openRenameSoon
{
  if (_rename_soon == 0) {
    return;
  }
  for (size_t i = 0; i < _rows.size(); i++) {
    if (_rows[i].key.session_uid == _rename_soon) {
      _rename_soon = 0;
      [self openRenameAt:NSInteger(i)];
      return;
    }
  }
}

- (void)openRenameAt:(NSInteger)i
{
  if (i < 0 || size_t(i) >= _rows.size()) {
    return;
  }
  NSIndexPath *path = [NSIndexPath indexPathForRow:i inSection:0];
  [_table scrollToRowAtIndexPath:path atScrollPosition:UITableViewScrollPositionNone animated:NO];
  [_table layoutIfNeeded];
  SHSculptObjectsCell *cell = (SHSculptObjectsCell *)[_table cellForRowAtIndexPath:path];
  if (cell == nil) {
    return;
  }
  [_rename removeFromSuperview];
  _rename_key = _rows[size_t(i)].key;
  UILabel *label = cell.row.name;
  CGRect frame = [_table convertRect:label.frame fromView:label.superview];
  _rename = [[UITextField alloc] initWithFrame:CGRectInset(frame, -4.0, 2.0)];
  _rename.text = [NSString stringWithUTF8String:_rows[size_t(i)].name.c_str()] ?: @"";
  _rename.font = label.font;
  _rename.textColor = SKTheme.labelPrimary;
  _rename.backgroundColor = SKTheme.fieldFillActive;
  _rename.layer.cornerRadius = 6.0;
  _rename.returnKeyType = UIReturnKeyDone;
  _rename.autocorrectionType = UITextAutocorrectionTypeNo;
  _rename.accessibilityLabel = @"Name";
  _rename.accessibilityIdentifier = @"sculpt.objects.rename";
  _rename.delegate = self;
  [_table addSubview:_rename];
  label.alpha = 0.0; /* (The field stands in for the name while it is typed.) */
  [_rename becomeFirstResponder];
  [_rename selectAll:nil];
}

- (BOOL)textFieldShouldReturn:(UITextField *)field
{
  [field resignFirstResponder];
  return YES;
}

- (void)textFieldDidEndEditing:(UITextField *)field
{
  if (field != _rename) {
    return;
  }
  const std::string name = (field.text ?: @"").UTF8String;
  const keys::Data key = _rename_key;
  [field removeFromSuperview];
  _rename = nil;
  door::run(view3d(), [key, name](bContext *C) {
    if (ID *id = key.id(CTX_data_main(C))) {
      id_rename(C, id, name);
    }
    sculpt_rail::refresh_soon();
  });
}

/* ---- The list ---- */

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
  return NSInteger(_rows.size());
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath
{
  return k_row_height;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
  SHSculptObjectsCell *cell = [tableView dequeueReusableCellWithIdentifier:@"row"
                                                              forIndexPath:indexPath];
  const size_t i = size_t(indexPath.row);
  if (i >= _rows.size()) {
    return cell;
  }
  const RowInfo &row = _rows[i];
  NSString *name = [NSString stringWithUTF8String:row.name.c_str()] ?: @"";
  /* Touch's Outliner row, as its list configures one (`sharit_outliner.mm`, sk_configure): the
   * font, the icon at its size and tint, the disclosure, the eye, the lit fill. */
  UITraitCollection *traits = tableView.traitCollection;
  const CGFloat icon_size = [SHOutlinerRowView iconSizeForTraits:traits];
  SHOutlinerRowView *v = cell.row;
  v.rowIndex = indexPath.row;
  v.depth = row.depth;
  v.name.font = [SHOutlinerRowView fontForTraits:traits];
  v.name.text = name;
  v.name.alpha = 1.0;
  v.name.textColor = [SHOutlinerRowView nameColorActive:row.lit];
  /* The picture (the user, 12-03): an object's own render, on the field's fill while Blender
   * draws it (Blender's mesh icon meanwhile); a folder as a big folder in the accent colour. */
  v.largeIconSize = k_thumb;
  v.eyeScale = k_eye_scale;
  if (row.folder) {
    v.icon.image = [UIImage systemImageNamed:@"folder.fill"
                           withConfiguration:[UIImageSymbolConfiguration
                                                 configurationWithPointSize:k_thumb * 0.8
                                                                     weight:UIImageSymbolWeightRegular]];
    v.icon.contentMode = UIViewContentModeCenter;
    v.icon.tintColor = SKTheme.accent;
    v.icon.backgroundColor = UIColor.clearColor;
  }
  else {
    UIImage *thumb = _thumbs[@(row.key.session_uid)];
    v.icon.image = thumb ?: [SKIcons icon:@"OUTLINER_OB_MESH" size:icon_size];
    v.icon.contentMode = thumb ? UIViewContentModeScaleAspectFit : UIViewContentModeCenter;
    v.icon.tintColor = [SHOutlinerRowView iconTintObject:YES collection:NO];
    v.icon.backgroundColor = SKTheme.fieldFill;
  }
  [v setDisclosure:row.folder open:!row.shut iconSize:icon_size];
  v.backgroundColor = [SHOutlinerRowView fillActive:row.lit selected:NO dropTarget:NO];
  v.eye.value = row.eye_off;
  cell.isAccessibilityElement = NO;
  v.name.isAccessibilityElement = YES;
  v.name.accessibilityTraits = UIAccessibilityTraitButton |
                               (row.lit ? UIAccessibilityTraitSelected : 0);
  if (row.folder) {
    v.name.accessibilityLabel = [NSString
        stringWithFormat:@"%@, folder, %@", name, row.shut ? @"closed" : @"open"];
    v.name.accessibilityIdentifier = [@"sculpt.objects.folder." stringByAppendingString:name];
    v.eye.accessibilityIdentifier = [@"sculpt.objects.folder_eye." stringByAppendingString:name];
    const keys::Data key = row.key;
    cell.onEye = ^{
      door::run(view3d(), [key](bContext *C) {
        if (Collection *collection = collection_of(C, key)) {
          folder_eye(C, collection);
          sculpt_rail::refresh_soon();
        }
      });
    };
  }
  else {
    v.eye.accessibilityIdentifier = [@"sculpt.objects.eye." stringByAppendingString:name];
    v.name.accessibilityLabel = name;
    v.name.accessibilityIdentifier = [@"sculpt.objects.row." stringByAppendingString:name];
    const keys::Data key = row.key;
    const bool shut_now = row.eye_off;
    cell.onEye = ^{
      door::run(view3d(), [key, shut_now](bContext *C) {
        if (ID *id = key.id(CTX_data_main(C))) {
          if (GS(id->name) == ID_OB) {
            Object *ob = reinterpret_cast<Object *>(id);
            ed::sharit_sculpt::undo_push_scene_change(
                C, shut_now ? "Show Object" : "Hide Object", [&]() {
                  return ed::sharit_sculpt::object_eye_set(C, ob, shut_now);
                });
          }
          sculpt_rail::refresh_soon();
        }
      });
    };
  }
  v.eye.accessibilityLabel = [NSString
      stringWithFormat:@"%@ %@", row.eye_off ? @"Show" : @"Hide", name];
  v.eye.tooltip = row.eye_off ? @"Show" : @"Hide";
  v.eye.accessibilityValue = row.eye_off ? @"0" : @"1";
  cell.badge.text = @"Combine";
  cell.badge.hidden = i != _drop_badge_row;
  /* The row view lays out its indent and columns from its depth: a reused cell keeps its frame,
   * so the row view must be told, as the Outliner's list tells it (sk_configure); else it shows
   * the indent of the row it showed before. */
  [v setNeedsLayout];
  [cell setNeedsLayout];
  return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
  const size_t i = size_t(indexPath.row);
  if (i >= _rows.size()) {
    return;
  }
  const keys::Data key = _rows[i].key;
  const double now = CACurrentMediaTime();
  const bool second = _last_tap_row == indexPath.row && now - _last_tap_time < 0.4;
  _last_tap_row = second ? -1 : indexPath.row;
  _last_tap_time = now;
  if (second) {
    /* A second tap renames (a folder: the first tap's open or close is taken back). */
    if (_rows[i].folder) {
      const bool shut_now = _rows[i].shut;
      door::run(view3d(), [key, shut_now](bContext *C) {
        if (ID *id = key.id(CTX_data_main(C))) {
          prop_bool_set(id, k_shut, shut_now);
        }
      });
    }
    [self openRenameAt:indexPath.row];
    return;
  }
  if (_rows[i].folder) {
    /* A folder opens or closes (its state is the panel's own: no undo step, as an Outliner
     * row's arrow has none). */
    const bool shut_now = _rows[i].shut;
    door::run(view3d(), [key, shut_now](bContext *C) {
      if (ID *id = key.id(CTX_data_main(C))) {
        prop_bool_set(id, k_shut, !shut_now);
        sculpt_rail::refresh_soon();
      }
    });
    return;
  }
  door::run(view3d(), [key](bContext *C) {
    if (ID *id = key.id(CTX_data_main(C))) {
      if (GS(id->name) == ID_OB) {
        ed::sharit_sculpt::object_sculpt(C, reinterpret_cast<Object *>(id));
        sculpt_rail::refresh_soon();
      }
    }
  });
}

/* ---- Duplicate ---- */

/** The object being sculpted copied right under it in its folder, the copy sculpted. */
- (void)duplicateTapped
{
  door::run(view3d(), [](bContext *C) {
    Object *ob = ed::sharit_sculpt::object_sculpted(C);
    if (ob == nullptr) {
      Main *bmain = CTX_data_main(C);
      Scene *scene = CTX_data_scene(C);
      ViewLayer *view_layer = CTX_data_view_layer(C);
      BKE_view_layer_synced_ensure(*bmain, scene, view_layer);
      ob = BKE_view_layer_active_object_get(view_layer);
    }
    if (ob == nullptr || ob->type != OB_MESH) {
      return;
    }
    Collection *holder = holder_of(C, ob);
    if (holder) {
      object_duplicate(C, ob, holder);
    }
    sculpt_rail::refresh_soon();
  });
}

/* ---- Delete and Separate ---- */

/** The object being sculpted deleted; the object row under it is sculpted next (else the one
 * above). Sculpt's `object_delete`: one undo step. */
- (void)deleteTapped
{
  keys::Data next_key;
  bool has_next = false;
  const auto lit = std::find_if(_rows.begin(), _rows.end(), [](const RowInfo &r) { return r.lit; });
  if (lit != _rows.end()) {
    for (auto it = lit + 1; it != _rows.end() && !has_next; ++it) {
      if (!it->folder) {
        next_key = it->key;
        has_next = true;
      }
    }
    for (auto it = lit; it != _rows.begin() && !has_next;) {
      --it;
      if (!it->folder) {
        next_key = it->key;
        has_next = true;
      }
    }
  }
  door::run(view3d(), [next_key, has_next](bContext *C) {
    Object *ob = ed::sharit_sculpt::object_sculpted(C);
    if (ob == nullptr) {
      return;
    }
    Object *next = has_next ? reinterpret_cast<Object *>(next_key.id(CTX_data_main(C))) : nullptr;
    if (next == ob) {
      next = nullptr;
    }
    ed::sharit_sculpt::object_delete(C, ob, next);
    sculpt_rail::refresh_soon();
  });
}

/** The object being sculpted split by its loose parts (sculpt's `object_separate`, one undo
 * step); the parts placed right under it in its folder, in the same step. One piece: nothing. */
- (void)separateTapped
{
  door::run(view3d(), [](bContext *C) {
    Object *ob = ed::sharit_sculpt::object_sculpted(C);
    if (ob == nullptr || ob->type != OB_MESH) {
      return;
    }
    Collection *holder = holder_of(C, ob);
    ed::sharit_sculpt::object_separate(C, ob, [&](Span<Object *> parts) {
      if (holder == nullptr) {
        return;
      }
      /* Each part right under the one before it: under `ob` in the order Blender made them. */
      const ID *after = &ob->id;
      for (Object *part : parts) {
        ViewLayer *view_layer = CTX_data_view_layer(C);
        const std::vector<ID *> kids = kids_of(holder, view_layer);
        auto at = std::find(kids.begin(), kids.end(), after);
        const ID *before = (at != kids.end() && at + 1 != kids.end()) ? *(at + 1) : nullptr;
        item_move(C, &part->id, holder, before);
        after = &part->id;
      }
      scene_changed(C);
    });
    sculpt_rail::refresh_soon();
  });
}

/* ---- Dragging a row ---- */

- (NSArray<UIDragItem *> *)tableView:(UITableView *)tableView
        itemsForBeginningDragSession:(id<UIDragSession>)session
                         atIndexPath:(NSIndexPath *)indexPath
{
  const size_t i = size_t(indexPath.row);
  if (i >= _rows.size() || _rename != nil) {
    return @[];
  }
  _dragging = true;
  _drag_row = _rows[i];
  UIDragItem *item = [[UIDragItem alloc] initWithItemProvider:[[NSItemProvider alloc] init]];
  item.localObject = @(_rows[i].key.session_uid);
  return @[ item ];
}

- (void)tableView:(UITableView *)tableView dragSessionDidEnd:(id<UIDragSession>)session
{
  _dragging = false;
  [self showDrop:DropAt()];
  sculpt_rail::refresh_soon();
}

- (BOOL)tableView:(UITableView *)tableView canHandleDropSession:(id<UIDropSession>)session
{
  return _dragging && session.localDragSession != nil;
}

/** Where the held row goes if let go at `p` (the table's points). Between two rows it goes
 * before the lower one, into that row's folder; an object on a row's middle half goes into that
 * folder (last) or is combined into that object; a folder moves among its own folder's rows only
 * (checked when it lands). */
- (DropAt)dropAt:(CGPoint)p
{
  DropAt at;
  if (!_dragging) {
    return at;
  }
  NSIndexPath *path = [_table indexPathForRowAtPoint:p];
  size_t gap = _rows.size();
  if (path != nil && size_t(path.row) < _rows.size()) {
    const CGRect rect = [_table rectForRowAtIndexPath:path];
    const CGFloat f = (p.y - CGRectGetMinY(rect)) / MAX(1.0, rect.size.height);
    const RowInfo &row = _rows[size_t(path.row)];
    if (!_drag_row.folder && f >= 0.25 && f <= 0.75 && !(row.key == _drag_row.key)) {
      at.kind = row.folder ? DropKind::Into : DropKind::Combine;
      at.row = size_t(path.row);
      return at;
    }
    gap = f < 0.5 ? size_t(path.row) : size_t(path.row) + 1;
  }
  else if (p.y < 0.0) {
    gap = 0;
  }
  at.kind = DropKind::Line;
  at.row = gap;
  return at;
}

- (void)showDrop:(DropAt)at
{
  const size_t badge = at.kind == DropKind::Combine ? at.row : SIZE_MAX;
  if (badge != _drop_badge_row) {
    _drop_badge_row = badge;
    for (NSIndexPath *path in _table.indexPathsForVisibleRows) {
      SHSculptObjectsCell *cell = (SHSculptObjectsCell *)[_table cellForRowAtIndexPath:path];
      cell.badge.hidden = size_t(path.row) != badge;
      [cell setNeedsLayout];
    }
  }
  _drop_line.hidden = at.kind != DropKind::Line;
  _drop_lit.hidden = !(at.kind == DropKind::Into || at.kind == DropKind::Combine);
  if (at.kind == DropKind::Line) {
    CGFloat y = 0.0, indent = 0.0;
    if (at.row < _rows.size()) {
      y = CGRectGetMinY([_table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:NSInteger(at.row)
                                                                         inSection:0]]);
      indent = [SHOutlinerRowView indentForTraits:_table.traitCollection] *
               CGFloat(_rows[at.row].depth);
    }
    else if (!_rows.empty()) {
      y = CGRectGetMaxY([_table
          rectForRowAtIndexPath:[NSIndexPath indexPathForRow:NSInteger(_rows.size() - 1)
                                                   inSection:0]]);
    }
    const CGFloat pad = 6.0; /* (Where the Outliner's row starts its tree.) */
    _drop_line.frame = CGRectMake(
        indent + pad, y - 1.5, _table.bounds.size.width - indent - 2.0 * pad, 3.0);
    [_table bringSubviewToFront:_drop_line];
  }
  else if (!_drop_lit.hidden) {
    _drop_lit.frame =
        [_table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:NSInteger(at.row) inSection:0]];
    [_table sendSubviewToBack:_drop_lit];
  }
}

- (UITableViewDropProposal *)tableView:(UITableView *)tableView
                  dropSessionDidUpdate:(id<UIDropSession>)session
              withDestinationIndexPath:(NSIndexPath *)destinationIndexPath
{
  const DropAt at = [self dropAt:[session locationInView:_table]];
  [self showDrop:at];
  return [[UITableViewDropProposal alloc]
      initWithDropOperation:at.kind == DropKind::None ? UIDropOperationForbidden :
                                                        UIDropOperationMove
                     intent:UITableViewDropIntentUnspecified];
}

- (void)tableView:(UITableView *)tableView dropSessionDidExit:(id<UIDropSession>)session
{
  [self showDrop:DropAt()];
}

- (void)tableView:(UITableView *)tableView dropSessionDidEnd:(id<UIDropSession>)session
{
  [self showDrop:DropAt()];
}

- (void)tableView:(UITableView *)tableView
    performDropWithCoordinator:(id<UITableViewDropCoordinator>)coordinator
{
  [self performDropAt:[self dropAt:[coordinator.session locationInView:_table]]];
}

/** The held row let go where `at` says (the real drop and the bench's). */
- (void)performDropAt:(DropAt)at
{
  [self showDrop:DropAt()];
  if (at.kind == DropKind::None || !_dragging) {
    return;
  }
  const RowInfo dragged = _drag_row;
  if (at.kind == DropKind::Into || at.kind == DropKind::Combine) {
    const keys::Data target = _rows[at.row].key;
    const bool combine = at.kind == DropKind::Combine;
    door::run(view3d(), [dragged, target, combine](bContext *C) {
      Main *bmain = CTX_data_main(C);
      ID *item = dragged.key.id(bmain);
      ID *onto = target.id(bmain);
      if (item == nullptr || onto == nullptr || GS(item->name) != ID_OB) {
        return;
      }
      if (combine) {
        if (GS(onto->name) == ID_OB) {
          ed::sharit_sculpt::object_combine(
              C, reinterpret_cast<Object *>(item), reinterpret_cast<Object *>(onto));
        }
      }
      else if (GS(onto->name) == ID_GR) {
        ed::sharit_sculpt::undo_push_scene_change(C, "Move to Folder", [&]() {
          item_move(C, item, reinterpret_cast<Collection *>(onto), nullptr);
          scene_changed(C);
          return true;
        });
      }
      sculpt_rail::refresh_soon();
    });
    return;
  }
  /* Between rows: before the first row from the gap on that is not the held one. */
  size_t k = at.row;
  while (k < _rows.size() && _rows[k].key == dragged.key) {
    k++;
  }
  const bool has_after = k < _rows.size();
  const keys::Data after = has_after ? _rows[k].key : keys::Data();
  const keys::Data after_parent = has_after ? _rows[k].parent : keys::Data();
  door::run(view3d(), [dragged, has_after, after, after_parent](bContext *C) {
    Main *bmain = CTX_data_main(C);
    Scene *scene = CTX_data_scene(C);
    ID *item = dragged.key.id(bmain);
    if (item == nullptr || scene == nullptr) {
      return;
    }
    Collection *root = scene->master_collection;
    Collection *parent = nullptr;
    const ID *before = nullptr;
    if (!dragged.folder) {
      parent = has_after ? collection_of(C, after_parent) : root;
      before = has_after ? after.id(bmain) : nullptr;
    }
    else {
      /* A folder moves among its own folder's rows only. */
      parent = parent_of(scene, reinterpret_cast<Collection *>(item));
      if (!has_after) {
        if (parent != root) {
          return;
        }
      }
      else {
        before = after.id(bmain);
        Collection *holder = collection_of(C, after_parent);
        while (holder != parent) {
          if (holder == nullptr || holder == root) {
            return; /* (Outside the folder's own folder.) */
          }
          before = &holder->id;
          holder = parent_of(scene, holder);
        }
      }
    }
    if (parent == nullptr || (has_after && before == nullptr) || before == item) {
      return;
    }
    ed::sharit_sculpt::undo_push_scene_change(C, "Move", [&]() {
      item_move(C, item, parent, before);
      scene_changed(C);
      return true;
    });
    sculpt_rail::refresh_soon();
  });
}

/* ---- Development: a drop made by the bench ---- */

/**
 * The bench's made touches start UIKit's lift (the system takes the touch: seen 12-03 on the
 * Outliner's rows), but a drag session after the lift follows the system's own touches only, so
 * no made touch can carry a row and let it go. This does the rest as the drag would: the row
 * named `name` held at screen point `at`, what the panel shows there, and (`drop`) let go there,
 * through the same #dropAt: and drop code. Returns what the panel showed: `line <row before or
 * end>`, `into <folder>`, `combine <object>`, `none`; empty: no such row or no panel.
 */
- (std::string)devDropRow:(const std::string &)name at:(CGPoint)at drop:(bool)drop
{
  size_t i = 0;
  while (i < _rows.size() && _rows[i].name != name) {
    i++;
  }
  if (i == _rows.size() || self.window == nil) {
    return "";
  }
  _dragging = true;
  _drag_row = _rows[i];
  const CGPoint p = [_table convertPoint:at fromView:nil];
  const DropAt where = [self dropAt:p];
  [self showDrop:where];
  std::string what = "none";
  switch (where.kind) {
    case DropKind::Line:
      what = "line " + (where.row < _rows.size() ? _rows[where.row].name : std::string("end"));
      break;
    case DropKind::Into:
      what = "into " + _rows[where.row].name;
      break;
    case DropKind::Combine:
      what = "combine " + _rows[where.row].name;
      break;
    case DropKind::None:
      break;
  }
  if (drop) {
    [self performDropAt:where];
    [self tableView:_table dragSessionDidEnd:nil];
  }
  return what;
}

/* ---- New Folder ---- */

- (void)newFolderTapped
{
  /* The folder is made at once, named "Folder" (Blender's own rule numbers a name taken), and
   * its name opens for typing in its row. */
  __weak SHSculptObjectsPanel *weak_self = self;
  door::run(view3d(), [weak_self](bContext *C) {
    const uint32_t uid = folder_new(C, "Folder");
    if (SHSculptObjectsPanel *panel = weak_self) {
      panel->_rename_soon = uid;
    }
    sculpt_rail::refresh_soon();
  });
}

@end

/** \} */

/** Development (the bench): see -[SHSculptObjectsPanel devDropRow:at:drop:]. `x`, `y`: screen
 * points. Main thread. */
std::string sculpt_objects_dev_drop(const std::string &name, double x, double y, bool drop)
{
  SHSculptObjectsPanel *panel = g_objects_panel;
  return panel ? [panel devDropRow:name at:CGPointMake(x, y) drop:drop] : std::string();
}

namespace blender::ed::sharit {
/** Nothing: called once from `sharit_editor_canvas.mm` so the linker keeps this file's panel
 * class, which the rail finds by its name (the app is not linked with -ObjC). */
void sculpt_objects_panel_keep() {}
}  // namespace blender::ed::sharit
