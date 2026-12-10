/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- Touch on Android: Blender's splash screen as a native welcome sheet
 * (`SharitWelcome.java`), as the iPad's `sharit_welcome.mm`. When the splash is shown stays
 * Blender's logic (start-up without a file, the S menu's Splash Screen): `WM_OT_splash` asks
 * #splash_native first.
 *
 * The sheet holds what Blender's splash does that matters: New File (the General template),
 * Choose a Template, the recent files with the thumbnails Blender saved in them, Open and
 * Recover Last Session. Every choice closes the sheet first, then runs Blender's own operator
 * with the main window in context, once.
 *
 * - Blender -> Java: `welcome\t<has last session 0|1>`, then a line a template
 *   (`T\t<id>\t<label>\t<icon png>`) and a line a recent file
 *   (`R\t<index>\t<name>\t<folder>\t<exists 0|1>\t<modified, seconds>\t<thumbnail png>`);
 *   `welcome_close` when a file load withdraws it.
 * - Java -> Blender: `welcome\tnew\t<template id>`, `welcome\trecent\t<index>`,
 *   `welcome\topen`, `welcome\trecover`, `welcome\tclose`.
 */

#include <algorithm>
#include <functional>
#include <string>
#include <vector>

#include "MEM_guardedalloc.h"

#include "BLI_fileops.hh"
#include "BLI_listbase.hh"
#include "BLI_path_utils.hh"
#include "BLI_string.hh"

#include "BLT_translation.hh"

#include "DNA_windowmanager_types.h"

#include "BKE_appdir.hh"
#include "BKE_autoexec.hh"
#include "BKE_blender.hh"
#include "BKE_blendfile.hh"
#include "BKE_callbacks.hh"
#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"

#include "BLO_readfile.hh"

#include "IMB_imbuf.hh"
#include "IMB_imbuf_types.hh"

#include "RNA_access.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"
#include "sharit_door.hh"
#include "sharit_internal.hh"

extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit::android {

/* `sharit_android_panels.cc`: Blender's icons as PNG files, and where they go. */
std::string icon_png_name(const std::string &name);
std::string icons_dir_path();
bool png_save(ImBuf *ibuf, const std::string &path);

static bool g_shown = false;
static std::vector<std::string> g_recents;

static std::string clean(std::string text)
{
  for (char &c : text) {
    if (c == '\t' || c == '\n' || c == '\r') {
      c = ' ';
    }
  }
  return text;
}

static std::string template_label(const std::string &id)
{
  if (id.empty()) {
    return IFACE_("General");
  }
  char name[FILE_MAX];
  BLI_path_to_display_name(name, sizeof(name), IFACE_(id.c_str()));
  return name;
}

/** The File menu's icon for a template (`TOPBAR_MT_file_new`), by Blender's icon name. */
static const char *template_icon(const std::string &id)
{
  if (id == "2D_Animation") {
    return "GREASEPENCIL_LAYER_GROUP";
  }
  if (id == "Sculpting") {
    return "SCULPTMODE_HLT";
  }
  if (id == "Storyboarding") {
    return "GREASEPENCIL";
  }
  if (id == "VFX") {
    return "TRACKER";
  }
  if (id == "Video_Editing") {
    return "SEQUENCE";
  }
  return "FILE_NEW";
}

/** The thumbnail Blender saved in a .blend file as a PNG in the cache ("" when it has none). */
static std::string blend_thumbnail_png(const std::string &path, const int index)
{
  const std::string dir = icons_dir_path();
  if (dir.empty()) {
    return "";
  }
  BlendThumbnail *data = BLO_thumbnail_from_file(path.c_str());
  if (data == nullptr) {
    return "";
  }
  ImBuf *ibuf = BKE_main_thumbnail_to_imbuf(nullptr, data);
  MEM_delete(data);
  if (ibuf == nullptr) {
    return "";
  }
  const std::string file = dir + "recent_" + std::to_string(index) + ".png";
  const bool saved = png_save(ibuf, file);
  IMB_freeImBuf(ibuf);
  return saved ? file : "";
}

static std::string content_message()
{
  std::vector<std::string> templates;
  ListBaseT<LinkData> list = {};
  BKE_appdir_app_templates(&list);
  for (LinkData &link : list) {
    const char *name = static_cast<const char *>(link.data);
    /* (As `TOPBAR_MT_file_new.app_template_paths`: no hidden folders, each name once.) */
    if (name && name[0] && name[0] != '.' && !(name[0] == '_' && name[1] == '_') &&
        std::find(templates.begin(), templates.end(), name) == templates.end())
    {
      templates.push_back(name);
    }
    MEM_delete(static_cast<char *>(link.data));
  }
  list.free_no_destruct();
  std::sort(templates.begin(), templates.end());

  char quit[FILE_MAX];
  BLI_path_join(quit, sizeof(quit), BKE_tempdir_base(), BLENDER_QUIT_FILE);
  std::string msg = std::string("welcome\t") + (BLI_exists(quit) ? "1" : "0");
  msg += "\nT\t\t" + clean(template_label("")) + "\t" + icon_png_name("FILE_NEW");
  for (const std::string &t : templates) {
    msg += "\nT\t" + clean(t) + "\t" + clean(template_label(t)) + "\t" +
           icon_png_name(template_icon(t));
  }
  g_recents.clear();
  for (const RecentFile &recent : G.recent_files) {
    if (recent.filepath == nullptr || recent.filepath[0] == '\0') {
      continue;
    }
    const std::string path = recent.filepath;
    const int index = int(g_recents.size());
    g_recents.push_back(path);
    BLI_stat_t status;
    const bool exists = BLI_stat(path.c_str(), &status) != -1;
    char dir[FILE_MAX];
    BLI_path_split_dir_part(path.c_str(), dir, sizeof(dir));
    msg += "\nR\t" + std::to_string(index) + "\t" + clean(BLI_path_basename(path.c_str())) +
           "\t" + clean(dir) + "\t" + (exists ? "1" : "0") + "\t" +
           std::to_string(exists ? int64_t(status.st_mtime) : int64_t(0)) + "\t" +
           (exists ? blend_thumbnail_png(path, index) : std::string());
  }
  return msg;
}

/** With the main window in context (no area, no region: the operators here are the window's). */
static void call_operator(bContext *C,
                          const char *idname,
                          const std::function<void(PointerRNA &props)> &set)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  if (wm == nullptr || wm->windows.is_empty()) {
    return;
  }
  wmOperatorType *ot = WM_operatortype_find(idname, false);
  if (ot == nullptr) {
    return;
  }
  CTX_wm_window_set(C, wm->windows.first());
  CTX_wm_area_set(C, nullptr);
  CTX_wm_region_set(C, nullptr);
  PointerRNA props = WM_operator_properties_create_ptr(ot);
  if (set) {
    set(props);
  }
  WM_operator_name_call_ptr(C, ot, wm::OpCallContext::InvokeDefault, &props, nullptr);
  WM_operator_properties_free(&props);
}

static void load_pre_cb(Main * /*bmain*/, PointerRNA ** /*pointers*/, int /*num*/, void * /*arg*/)
{
  if (g_shown) {
    g_shown = false;
    GHOST_android_sharit_ui("welcome_close");
  }
}

static void watch_once()
{
  static bCallbackFuncStore load_pre = {nullptr, nullptr, load_pre_cb, nullptr, 0};
  static bool added = false;
  if (!added) {
    added = true;
    BKE_callback_add(&load_pre, BKE_CB_EVT_LOAD_PRE);
  }
}

bool splash_native(bContext *C)
{
  if (!frame_active() || G.background || CTX_wm_window(C) == nullptr) {
    return false;
  }
  watch_once();
  g_shown = true;
  const std::string msg = content_message();
  GHOST_android_sharit_ui(msg.c_str());
  return true;
}

bool welcome_command(bContext * /*C*/, const std::string &command)
{
  if (command.rfind("welcome\t", 0) != 0) {
    return false;
  }
  const size_t tab = command.find('\t', 8);
  const std::string verb = command.substr(8, tab == std::string::npos ? std::string::npos :
                                                                        tab - 8);
  const std::string arg = tab == std::string::npos ? std::string() : command.substr(tab + 1);
  if (!g_shown) {
    return true; /* Only the first choice of a sheet does anything. */
  }
  g_shown = false;
  if (verb == "new") {
    door::run(door::Where::window(), [arg](bContext *C) {
      call_operator(C, "WM_OT_read_homefile", [&](PointerRNA &props) {
        RNA_string_set(&props, "app_template", arg.c_str());
      });
    });
  }
  else if (verb == "recent") {
    const size_t index = size_t(std::max(0, atoi(arg.c_str())));
    if (index < g_recents.size()) {
      const std::string path = g_recents[index];
      door::run(door::Where::window(), [path](bContext *C) {
        AutoExec_Params params;
        params.skip_overrides = false;
        params.canonicalize = true;
        params.strip_filename = true;
        const bool trusted = BKE_autoexec_default_trust_source(path.c_str(), params);
        call_operator(C, "WM_OT_open_mainfile", [&](PointerRNA &props) {
          RNA_string_set(&props, "filepath", path.c_str());
          RNA_boolean_set(&props, "display_file_selector", false);
          RNA_boolean_set(&props, "use_scripts", trusted);
        });
      });
    }
  }
  else if (verb == "open") {
    door::run(door::Where::window(),
              [](bContext *C) { call_operator(C, "WM_OT_open_mainfile", nullptr); });
  }
  else if (verb == "recover") {
    door::run(door::Where::window(),
              [](bContext *C) { call_operator(C, "WM_OT_recover_last_session", nullptr); });
  }
  return true;
}

}  // namespace blender::ed::sharit::android
