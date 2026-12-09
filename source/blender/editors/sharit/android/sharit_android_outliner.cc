/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * -=S=- Touch on Android: the native Outliner (as `sharit_outliner.mm` on the iPad). Blender
 * builds the Outliner's tree as always; its rows are read here and drawn by the Java list
 * (`SharitOutliner.java`) over the dock's Outliner, which Blender leaves blank.
 *
 * Blender -> Java: `ol` and one line per visible row:
 *   `<depth>\t<flags>\t<icon png>\t<name>\t<key>`
 * flags: c children, o open, s selected, a active, e has an eye, h hidden, l linked.
 * The key names the row's element (each level's type, number and data-block or name), to find
 * it again when Java answers.
 *
 * Java -> Blender: `o\tselect\t<key>\t<extend>`, `o\topen\t<key>`, `o\teye\t<key>`,
 * `o\trename\t<key>\t<name>`, `o\tdelete\t<key>`.
 */

#include <cstdio>
#include <string>
#include <vector>

#include "DNA_layer_types.h"
#include "DNA_object_types.h"
#include "DNA_outliner_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"

#include "BLI_listbase.hh"
#include "BLI_string.hh"

#include "BKE_context.hh"
#include "BKE_layer.hh"
#include "BKE_lib_id.hh"
#include "BKE_main.hh"

#include "DEG_depsgraph.hh"
#include "DEG_depsgraph_build.hh"

#include "ED_outliner.hh"
#include "ED_screen.hh"
#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "../../space_outliner/outliner_intern.hh"
#include "../../space_outliner/tree/tree_element.hh"

#include "sharit_door.hh"
#include "sharit_internal.hh"

extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit::android {

/* `sharit_android_panels.cc`. */
std::string icon_png_id(int icon);

using namespace blender::ed::outliner;

static bool g_outliner_on = true;
static std::string g_sent;

/** One level of a row's key. */
static std::string key_level(const TreeElement &te)
{
  const TreeStoreElem *tselem = TREESTORE(&te);
  char buf[64];
  if (TSE_IS_REAL_ID(tselem) && tselem->id != nullptr) {
    /* (The pointer is compared only, never read through.) */
    SNPRINTF(buf, "%d:%d:%p", int(tselem->type), int(tselem->nr), (void *)tselem->id);
    return buf;
  }
  SNPRINTF(buf, "%d:%d:", int(tselem->type), int(tselem->nr));
  std::string out = buf;
  for (const char *c = te.name ? te.name : ""; *c; c++) {
    out += (*c == '/' || *c == '\t' || *c == '\n') ? '_' : *c;
  }
  return out;
}

static void flatten(SpaceOutliner *so,
                    ViewLayer *view_layer,
                    Scene *scene,
                    ListBaseT<TreeElement> &lb,
                    const int depth,
                    const std::string &parent_key,
                    std::string &out)
{
  for (TreeElement &te : lb) {
    TreeStoreElem *tselem = TREESTORE(&te);
    const std::string key = parent_key + (parent_key.empty() ? "" : "/") + key_level(te);
    const bool children = !BLI_listbase_is_empty(&te.subtree);
    const bool open = children && TSELEM_OPEN(tselem, so);
    std::string flags;
    if (children) {
      flags += 'c';
    }
    if (open) {
      flags += 'o';
    }
    if (tselem->flag & TSE_SELECTED) {
      flags += 's';
    }
    if (tselem->flag & TSE_ACTIVE) {
      flags += 'a';
    }
    if (TSE_IS_REAL_ID(tselem) && tselem->id && ID_IS_LINKED(tselem->id)) {
      flags += 'l';
    }
    if (so->outlinevis == SO_VIEW_LAYER) {
      if (tselem->type == TSE_LAYER_COLLECTION) {
        const LayerCollection *lc = static_cast<const LayerCollection *>(te.directdata);
        if (lc) {
          flags += 'e';
          if (lc->flag & LAYER_COLLECTION_HIDE) {
            flags += 'h';
          }
        }
      }
      else if (tselem->type == TSE_SOME_ID && te.idcode == ID_OB && tselem->id) {
        Object *ob = reinterpret_cast<Object *>(tselem->id);
        if (Base *base = BKE_view_layer_base_find(view_layer, ob)) {
          flags += 'e';
          if (base->flag & BASE_HIDDEN) {
            flags += 'h';
          }
        }
      }
    }
    const TreeElementIcon icon = tree_element_get_icon(tselem, &te);
    std::string name = te.name ? te.name : "";
    for (char &c : name) {
      if (c == '\t' || c == '\n') {
        c = ' ';
      }
    }
    out += "\n" + std::to_string(depth) + "\t" + flags + "\t" + icon_png_id(icon.icon) + "\t" +
           name + "\t" + key;
    if (open) {
      flatten(so, view_layer, scene, te.subtree, depth + 1, key, out);
    }
  }
}

/** The tree's element by a row's key; null: gone. */
static TreeElement *element_by_key(SpaceOutliner *so, const std::string &key)
{
  ListBaseT<TreeElement> *level = &so->runtime->tree;
  TreeElement *found = nullptr;
  size_t start = 0;
  while (start <= key.size()) {
    size_t slash = std::string::npos;
    /* A level's name may hold no '/', a pointer none either: split on each '/'. */
    slash = key.find('/', start);
    const std::string part = key.substr(start, slash == std::string::npos ? std::string::npos :
                                                                            slash - start);
    found = nullptr;
    for (TreeElement &te : *level) {
      if (key_level(te) == part) {
        found = &te;
        break;
      }
    }
    if (found == nullptr || slash == std::string::npos) {
      break;
    }
    level = &found->subtree;
    start = slash + 1;
  }
  return found;
}

bool outliner_region_draw(const bContext *C_const, ARegion *region)
{
  if (!g_outliner_on || !frame_active()) {
    return false;
  }
  bContext *C = const_cast<bContext *>(C_const);
  SpaceOutliner *so = CTX_wm_space_outliner(C);
  ScrArea *area = CTX_wm_area(C);
  if (so == nullptr || area == nullptr || !frame_area_rounded(area) ||
      !ELEM(so->outlinevis, SO_VIEW_LAYER, SO_SCENES, SO_LIBRARIES))
  {
    return false;
  }
  Main *bmain = CTX_data_main(C);
  TreeViewContext tvc;
  outliner_viewcontext_init(C, &tvc);
  outliner_build_tree(bmain, tvc.workspace, tvc.scene, tvc.view_layer, so, region);
  outliner_set_coordinates(region, so);
  if (ED_outliner_select_sync_is_dirty(C)) {
    ED_outliner_select_sync_flag_outliners(C);
  }
  if ((so->flag & SO_SYNC_SELECT) && so->outlinevis != SO_LIBRARIES) {
    short idcode = 0;
    outliner_sync_selection(C, tvc, so, idcode);
  }
  std::string out = "ol\t" + std::to_string(int(so->outlinevis));
  flatten(so, tvc.view_layer, tvc.scene, so->runtime->tree, 0, "", out);
  if (out != g_sent) {
    g_sent = out;
    GHOST_android_sharit_ui(out.c_str());
  }
  return true;
}

/** Forget what was sent (Java's list was put away): the next draw sends the rows again. */
void outliner_resend()
{
  g_sent.clear();
}

static void tag_outliners(bContext *C)
{
  WM_main_add_notifier(NC_SPACE | ND_SPACE_OUTLINER, nullptr);
  WM_main_add_notifier(NC_SCENE | ND_OB_SELECT, CTX_data_scene(C));
}

bool outliner_command(bContext *C, const std::string &command)
{
  if (command.size() < 2 || command[0] != 'o' || command[1] != '\t') {
    return false;
  }
  std::vector<std::string> f;
  size_t start = 2;
  while (true) {
    const size_t tab = command.find('\t', start);
    f.push_back(command.substr(start, tab == std::string::npos ? std::string::npos : tab - start));
    if (tab == std::string::npos) {
      break;
    }
    start = tab + 1;
  }
  const std::string verb = f[0];
  if (verb == "resend") {
    outliner_resend();
    /* The tree's selection from the scene's (the list shows what the 3D view has selected). */
    ED_outliner_select_sync_from_all_tag(C);
    WM_main_add_notifier(NC_SPACE | ND_SPACE_OUTLINER, nullptr);
    return true;
  }
  if (f.size() < 2) {
    return true;
  }
  const std::string key = f[1];
  const std::string arg = f.size() > 2 ? f[2] : "";
  door::run(door::Where::editor(SPACE_OUTLINER), [verb, key, arg](bContext *C) {
    SpaceOutliner *so = CTX_wm_space_outliner(C);
    if (so == nullptr) {
      return;
    }
    TreeElement *te = element_by_key(so, key);
    if (te == nullptr) {
      return;
    }
    TreeStoreElem *tselem = TREESTORE(te);
    Scene *scene = CTX_data_scene(C);
    ViewLayer *view_layer = CTX_data_view_layer(C);
    if (verb == "select") {
      const bool extend = arg == "1";
      const bool already = (tselem->flag & TSE_ACTIVE) && (tselem->flag & TSE_SELECTED);
      const bool select = !extend || !already;
      const short flag = OL_ITEM_ACTIVATE | (select ? OL_ITEM_SELECT : OL_ITEM_DESELECT) |
                         OL_ITEM_SELECT_DATA | (extend ? OL_ITEM_EXTEND : 0);
      outliner_item_select(C, so, te, flag);
      ED_outliner_select_sync_from_outliner(C, so);
      door::undo_push(C, "Outliner Selection Change");
    }
    else if (verb == "open") {
      if (tselem->flag & TSE_CLOSED) {
        tselem->flag &= ~TSE_CLOSED;
      }
      else {
        tselem->flag |= TSE_CLOSED;
      }
    }
    else if (verb == "eye") {
      if (tselem->type == TSE_LAYER_COLLECTION) {
        LayerCollection *lc = static_cast<LayerCollection *>(te->directdata);
        if (lc) {
          lc->flag ^= LAYER_COLLECTION_HIDE;
          BKE_view_layer_need_resync_tag(view_layer);
        }
      }
      else if (tselem->type == TSE_SOME_ID && te->idcode == ID_OB && tselem->id) {
        BKE_view_layer_synced_ensure(*CTX_data_main(C), scene, view_layer);
        if (Base *base = BKE_view_layer_base_find(view_layer,
                                                  reinterpret_cast<Object *>(tselem->id)))
        {
          base->flag ^= BASE_HIDDEN;
        }
      }
      DEG_id_tag_update(&scene->id, ID_RECALC_BASE_FLAGS);
      DEG_relations_tag_update(CTX_data_main(C));
      WM_main_add_notifier(NC_SCENE | ND_OB_VISIBLE, scene);
      door::undo_push(C, "Hide");
    }
    else if (verb == "rename") {
      if (TSE_IS_REAL_ID(tselem) && tselem->id && !arg.empty() && !ID_IS_LINKED(tselem->id)) {
        BKE_libblock_rename(*CTX_data_main(C), *tselem->id, arg);
        WM_main_add_notifier(NC_ID | NA_RENAME, nullptr);
        door::undo_push(C, "Rename");
      }
    }
    else if (verb == "delete") {
      outliner_item_select(C, so, te, OL_ITEM_ACTIVATE | OL_ITEM_SELECT | OL_ITEM_SELECT_DATA);
      ED_outliner_select_sync_from_outliner(C, so);
      WM_operator_name_call(C, "OUTLINER_OT_delete", wm::OpCallContext::InvokeDefault, nullptr,
                            nullptr);
    }
    tag_outliners(C);
    if (ARegion *region = CTX_wm_region(C)) {
      ED_region_tag_redraw(region);
    }
  });
  return true;
}

}  // namespace blender::ed::sharit::android

namespace blender::ed::sharit {

/* The frame hides Blender's header over a native Outliner. */
bool outliner_area_mode_native(const ScrArea *area)
{
  if (!android::g_outliner_on || area == nullptr || area->spacetype != SPACE_OUTLINER) {
    return false;
  }
  const SpaceOutliner *so = reinterpret_cast<const SpaceOutliner *>(area->spacedata.first());
  return so && ELEM(so->outlinevis, SO_VIEW_LAYER, SO_SCENES, SO_LIBRARIES);
}

}  // namespace blender::ed::sharit
