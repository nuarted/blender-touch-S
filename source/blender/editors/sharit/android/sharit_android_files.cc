/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- Touch on Android: Blender's file selector as a native file sheet (`SharitFiles.java`),
 * as the iPad's `sharit_files.mm` shows the system's document picker. Blender asks for a file
 * through #WM_event_add_fileselect; the hook in `wm_handler_fileselect_do` asks
 * #fileselect_native first, and what the operator wants (read from its own properties, as the
 * File Browser reads them) is shown natively: a file, several files or a folder to open; a file
 * to save (name and place); Link / Append (a .blend, then what it holds, one kind at a time).
 * The answer goes back as the File Browser's does: the operator's `filepath`, `directory`,
 * `filename` and `files` set, then Blender's own #EVT_FILESELECT_EXEC (or
 * #EVT_FILESELECT_CANCEL), so the operator runs in Blender's code and context.
 *
 * The app has all-files access, so the sheet browses real paths (no content URIs).
 *
 * - Blender -> Java: `files\t<kind>\t<title>\t<confirm>\t<folder>\t<name>\t<extension>\t
 *   <check existing 0|1>\t<extensions, comma separated>\t<icons: folder,blend,file,image,
 *   movie,sound,text,script,font,mesh>`; `files_lib\t<library path>\t<confirm>` then a line a
 *   kind (`G\t<kind>\t<name>\t<name>...`); `files_close`.
 * - Java -> Blender: `files\tpick\t<path>\t<path>...`, `files\tcancel`, `files\tlib\t<path>`,
 *   `files\tlibpick\t<library path>\t<kind>\t<name>...`.
 */

#include <algorithm>
#include <set>
#include <sstream>
#include <string>
#include <unistd.h>
#include <vector>

#include "BLI_fileops.hh"
#include "BLI_linklist.hh"
#include "BLI_listbase.hh"
#include "BLI_path_utils.hh"
#include "BLI_string.hh"

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_idtype.hh"
#include "BKE_main.hh"

#include "BLO_readfile.hh"

#include "DNA_space_types.h"
#include "DNA_windowmanager_types.h"

#include "RNA_access.hh"

#include "WM_api.hh"
#include "WM_types.hh"
#include "wm_event_system.hh"

#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"
#include "sharit_internal.hh"
#include "sharit_panel_bind.hh"

extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit {

namespace android {
std::string icon_png_name(const std::string &name);
/* `sharit_android_panels.cc`: the operator's own options as rows (`fil`). */
void files_options_show(bContext *C, wmOperator *op);
void files_options_hide();
}

namespace {

enum class Kind { OpenFile, OpenFiles, OpenFolder, Save, Library };

struct Pending {
  bool active = false;
  /** Identity only: looked up among the windows' handlers before every use (#op_alive). */
  wmOperator *op = nullptr;
  Kind kind = Kind::OpenFile;
  std::string idname;
  std::vector<std::string> extensions;
  std::string name, folder, extension;
  bool check_existing = false;
};
Pending g_pending;
std::set<const wmOperator *> g_native_ops;

const char *kind_name(const Kind kind)
{
  switch (kind) {
    case Kind::OpenFile:
      return "file";
    case Kind::OpenFiles:
      return "files";
    case Kind::OpenFolder:
      return "folder";
    case Kind::Save:
      return "save";
    case Kind::Library:
      return "library";
  }
  return "?";
}

std::string clean(std::string text)
{
  for (char &c : text) {
    if (c == '\t' || c == '\n' || c == '\r') {
      c = ' ';
    }
  }
  return text;
}

bool op_alive(bContext *C, const wmOperator *op)
{
  wmWindowManager *wm = C ? CTX_wm_manager(C) : nullptr;
  if (wm == nullptr || op == nullptr) {
    return false;
  }
  for (wmWindow &win : wm->windows) {
    for (wmEventHandler &handler : win.runtime->modalhandlers) {
      if (handler.type == WM_HANDLER_TYPE_OP) {
        const wmEventHandler_Op &op_handler = reinterpret_cast<wmEventHandler_Op &>(handler);
        if (op_handler.is_fileselect && op_handler.op == op) {
          return true;
        }
      }
    }
  }
  return false;
}

void prune(bContext *C)
{
  for (auto it = g_native_ops.begin(); it != g_native_ops.end();) {
    it = op_alive(C, *it) ? std::next(it) : g_native_ops.erase(it);
  }
}

bool flag(wmOperator *op, const char *name)
{
  PropertyRNA *prop = RNA_struct_find_property(op->ptr, name);
  return prop && RNA_property_type(prop) == PROP_BOOLEAN && RNA_property_boolean_get(op->ptr, prop);
}

void add_extensions(std::vector<std::string> &r, std::initializer_list<const char *> list)
{
  for (const char *e : list) {
    r.emplace_back(e);
  }
}

/** What the operator's filters allow, as file name extensions (the File Browser's own reading
 * of `filter_*` and `filter_glob`). Empty: any file. */
std::vector<std::string> extensions_of(wmOperator *op)
{
  std::vector<std::string> r;
  if (flag(op, "filter_blender")) {
    add_extensions(r, {"blend"});
  }
  if (flag(op, "filter_backup")) {
    add_extensions(r, {"blend1", "blend2"});
  }
  if (flag(op, "filter_image")) {
    add_extensions(r, {"png", "jpg", "jpeg", "exr", "hdr", "tif", "tiff", "tga", "bmp", "webp",
                       "jp2", "j2c", "dpx", "cin", "psd", "dds", "sgi", "rgb", "rgba", "heic",
                       "gif", "svg"});
  }
  if (flag(op, "filter_movie")) {
    add_extensions(r, {"mov", "mp4", "m4v", "avi", "mkv", "webm", "mpg", "mpeg", "mxf", "ogv",
                       "mts", "m2ts", "wmv", "flv"});
  }
  if (flag(op, "filter_sound")) {
    add_extensions(r, {"wav", "mp3", "aac", "m4a", "flac", "ogg", "oga", "aif", "aiff", "opus"});
  }
  if (flag(op, "filter_font")) {
    add_extensions(r, {"ttf", "otf", "ttc", "woff", "woff2", "pfb", "pfm"});
  }
  if (flag(op, "filter_text")) {
    add_extensions(r, {"txt", "glsl", "osl", "json", "xml", "csv", "md", "data", "pov", "inc",
                       "mcr", "ini", "cfg", "toml", "yaml", "yml"});
  }
  if (flag(op, "filter_python")) {
    add_extensions(r, {"py"});
  }
  if (flag(op, "filter_archive")) {
    add_extensions(r, {"zip"});
  }
  if (flag(op, "filter_btx")) {
    add_extensions(r, {"btx"});
  }
  if (flag(op, "filter_alembic")) {
    add_extensions(r, {"abc"});
  }
  if (flag(op, "filter_usd")) {
    add_extensions(r, {"usd", "usda", "usdc", "usdz"});
  }
  if (flag(op, "filter_obj")) {
    add_extensions(r, {"obj", "mtl", "ply", "stl", "fbx", "gltf", "glb"});
  }
  if (flag(op, "filter_volume")) {
    add_extensions(r, {"vdb"});
  }
  if (PropertyRNA *prop = RNA_struct_find_property(op->ptr, "filter_glob")) {
    if (RNA_property_type(prop) == PROP_STRING) {
      const std::string glob = RNA_property_string_get(op->ptr, prop);
      size_t at = 0;
      while (at < glob.size()) {
        size_t end = glob.find(';', at);
        end = end == std::string::npos ? glob.size() : end;
        const std::string one = glob.substr(at, end - at);
        at = end + 1;
        if (one.empty()) {
          continue;
        }
        if (one.rfind("*.", 0) != 0 || one.find_first_of("*?[", 2) != std::string::npos) {
          return {};
        }
        r.push_back(one.substr(2));
      }
    }
  }
  return r;
}

bool classify(wmOperator *op, Pending &r)
{
  const bool is_files = RNA_struct_find_property(op->ptr, "files") != nullptr;
  const bool is_filepath = RNA_struct_find_property(op->ptr, "filepath") != nullptr;
  const bool is_filename = RNA_struct_find_property(op->ptr, "filename") != nullptr;
  const bool is_directory = RNA_struct_find_property(op->ptr, "directory") != nullptr;
  int type = FILE_SPECIAL;
  if (PropertyRNA *prop = RNA_struct_find_property(op->ptr, "filemode")) {
    type = RNA_property_int_get(op->ptr, prop);
  }
  if (type == FILE_LOADLIB && is_directory && is_filename) {
    r.kind = Kind::Library;
    r.extensions = {"blend"};
    return true;
  }
  if (!ELEM(type, FILE_BLENDER, FILE_SPECIAL, FILE_UNIX)) {
    return false;
  }
  if (!(is_files || is_filepath || is_filename || is_directory)) {
    return false;
  }
  PropertyRNA *check_existing = RNA_struct_find_property(op->ptr, "check_existing");
  if (check_existing && RNA_property_type(check_existing) == PROP_BOOLEAN &&
      RNA_property_boolean_get(op->ptr, check_existing))
  {
    r.kind = Kind::Save;
    r.check_existing = true;
  }
  else if (is_directory && !is_filename && !is_filepath && !is_files) {
    r.kind = Kind::OpenFolder;
  }
  else {
    r.kind = is_files ? Kind::OpenFiles : Kind::OpenFile;
  }
  r.extensions = r.kind == Kind::OpenFolder ? std::vector<std::string>() : extensions_of(op);
  return true;
}

void answer_set(bContext *C, wmOperator *op, const Kind kind, const std::vector<std::string> &paths)
{
  Main *bmain = CTX_data_main(C);
  char dir[FILE_MAX] = "", file[FILE_MAX] = "", filepath[FILE_MAX] = "";
  if (kind == Kind::OpenFolder) {
    STRNCPY(dir, paths[0].c_str());
  }
  else {
    BLI_path_split_dir_file(paths[0].c_str(), dir, sizeof(dir), file, sizeof(file));
  }
  BLI_path_slash_ensure(dir, sizeof(dir));
  if (file[0]) {
    BLI_path_join(filepath, sizeof(filepath), dir, file);
  }
  else {
    STRNCPY(filepath, dir);
  }
  if (flag(op, "relative_path")) {
    BLI_path_rel(filepath, BKE_main_blendfile_path(bmain));
    BLI_path_rel(dir, BKE_main_blendfile_path(bmain));
  }
  set_operator_string(C, op, "filename", file);
  set_operator_string(C, op, "directory", dir);
  set_operator_string(C, op, "filepath", filepath);
  std::vector<std::string> file_names;
  for (const std::string &path : paths) {
    file_names.push_back(kind == Kind::OpenFolder ? "" : BLI_path_basename(path.c_str()));
  }
  set_operator_names(op, "files", file_names);
  set_operator_names(op, "dirs", {std::string(dir)});
}

void finish(bContext *C, const bool execute, const std::vector<std::string> &paths)
{
  if (!g_pending.active) {
    return;
  }
  const Pending pending = g_pending;
  g_pending = Pending();
  android::files_options_hide();
  if (!op_alive(C, pending.op)) {
    g_native_ops.erase(pending.op);
    trace("files: %s for %s: the operator is gone, nothing done", kind_name(pending.kind),
          pending.idname.c_str());
    return;
  }
  wmWindowManager *wm = CTX_wm_manager(C);
  if (execute && !paths.empty()) {
    answer_set(C, pending.op, pending.kind, paths);
    if (pending.op->type->check) {
      pending.op->type->check(C, pending.op);
    }
    trace("files: %s for %s: %d picked, \"%s\"", kind_name(pending.kind), pending.idname.c_str(),
          int(paths.size()), paths[0].c_str());
    WM_event_fileselect_event(wm, pending.op, EVT_FILESELECT_EXEC);
  }
  else {
    trace("files: %s for %s: cancelled", kind_name(pending.kind), pending.idname.c_str());
    WM_event_fileselect_event(wm, pending.op, EVT_FILESELECT_CANCEL);
  }
}

void library_finish(bContext *C,
                    const std::string &path,
                    const std::string &group,
                    const std::vector<std::string> &names)
{
  if (!g_pending.active || names.empty()) {
    finish(C, false, {});
    return;
  }
  const Pending pending = g_pending;
  g_pending = Pending();
  android::files_options_hide();
  if (!op_alive(C, pending.op)) {
    g_native_ops.erase(pending.op);
    return;
  }
  wmOperator *op = pending.op;
  char dir[FILE_MAX_LIBEXTRA];
  BLI_path_join(dir, sizeof(dir), path.c_str(), group.c_str());
  BLI_path_slash_ensure(dir, sizeof(dir));
  if (flag(op, "relative_path")) {
    BLI_path_rel(dir, BKE_main_blendfile_path(CTX_data_main(C)));
  }
  set_operator_string(C, op, "directory", dir);
  set_operator_string(C, op, "filename", names[0]);
  set_operator_names(op, "files", names);
  trace("files: library for %s: %s, %d of %s", pending.idname.c_str(), path.c_str(),
        int(names.size()), group.c_str());
  WM_event_fileselect_event(CTX_wm_manager(C), op, EVT_FILESELECT_EXEC);
}

/** What the .blend holds (Blender's own listing, as the File Browser's library view reads it). */
void library_show(bContext *C, const std::string &path)
{
  BlendFileReadReport reports = {};
  BlendHandle *bh = BLO_blendhandle_from_file(path.c_str(), &reports);
  if (bh == nullptr) {
    trace("files: \"%s\" can't be read as a library", path.c_str());
    GHOST_android_sharit_ui("files_close");
    finish(C, false, {});
    return;
  }
  std::ostringstream out;
  out << "files_lib\t" << clean(path) << '\t'
      << (g_pending.idname == "WM_OT_link" ? "Link" : "Append");
  LinkNode *kinds = BLO_blendhandle_get_linkable_groups(bh);
  for (LinkNode *k = kinds; k; k = k->next) {
    const char *group = static_cast<const char *>(k->link);
    const short idcode = BKE_idtype_idcode_from_name(group);
    int count = 0;
    LinkNode *list = BLO_blendhandle_get_datablock_names(bh, idcode, false, &count);
    std::vector<std::string> names;
    for (LinkNode *n = list; n; n = n->next) {
      names.emplace_back(static_cast<const char *>(n->link));
    }
    BLI_linklist_freeN(list);
    if (names.empty()) {
      continue;
    }
    std::sort(names.begin(), names.end());
    out << "\nG\t" << clean(group);
    for (const std::string &n : names) {
      out << '\t' << clean(n);
    }
  }
  BLI_linklist_freeN(kinds);
  BLO_blendhandle_close(bh);
  GHOST_android_sharit_ui(out.str().c_str());
}

std::string save_folder_of(wmOperator *op, std::string &r_name, std::string &r_ext)
{
  std::string path;
  if (PropertyRNA *prop = RNA_struct_find_property(op->ptr, "filepath")) {
    path = RNA_property_string_get(op->ptr, prop);
  }
  char dir[FILE_MAX] = "", file[FILE_MAX] = "";
  BLI_path_split_dir_file(path.c_str(), dir, sizeof(dir), file, sizeof(file));
  const char *ext = BLI_path_extension(file);
  r_ext = ext ? ext : "";
  r_name = std::string(file).substr(0, strlen(file) - r_ext.size());
  if (r_name.empty()) {
    r_name = "untitled";
  }
  BLI_path_slash_rstrip(dir);
  return (dir[0] == '/' && BLI_is_dir(dir) && BLI_access(dir, W_OK) == 0) ? std::string(dir) :
                                                                            std::string();
}

std::string start_folder_of(wmOperator *op)
{
  std::string start;
  if (PropertyRNA *prop = RNA_struct_find_property(op->ptr, "directory")) {
    if (RNA_property_type(prop) == PROP_STRING && RNA_property_is_set(op->ptr, prop)) {
      start = RNA_property_string_get(op->ptr, prop);
    }
  }
  if (start.empty()) {
    if (PropertyRNA *prop = RNA_struct_find_property(op->ptr, "filepath")) {
      if (RNA_property_type(prop) == PROP_STRING && RNA_property_is_set(op->ptr, prop)) {
        char dir[FILE_MAX] = "";
        const std::string path = RNA_property_string_get(op->ptr, prop);
        BLI_path_split_dir_part(path.c_str(), dir, sizeof(dir));
        start = dir;
      }
    }
  }
  return (!start.empty() && start[0] == '/' && BLI_is_dir(start.c_str())) ? start :
                                                                             std::string();
}

std::string confirm_of(const Pending &p, wmOperator *op)
{
  switch (p.kind) {
    case Kind::Save:
      return "Save";
    case Kind::OpenFolder:
      return "Select";
    case Kind::Library:
      return p.idname == "WM_OT_link" ? "Link" : "Append";
    default:
      break;
  }
  const std::string name = WM_operatortype_name(op->type, op->ptr);
  return name.rfind("Import", 0) == 0 ? "Import" : "Open";
}

void show(wmOperator *op)
{
  static const char *k_icons[] = {"FILE_FOLDER", "FILE_BLEND", "FILE", "FILE_IMAGE",
                                  "FILE_MOVIE",  "FILE_SOUND", "FILE_TEXT", "FILE_SCRIPT",
                                  "FILE_FONT",   "FILE_3D"};
  std::string icons;
  for (const char *icon : k_icons) {
    if (!icons.empty()) {
      icons += ',';
    }
    icons += android::icon_png_name(icon);
  }
  std::string extensions;
  for (const std::string &e : g_pending.extensions) {
    if (!extensions.empty()) {
      extensions += ',';
    }
    extensions += e;
  }
  std::ostringstream out;
  out << "files\t" << kind_name(g_pending.kind) << '\t'
      << clean(WM_operatortype_name(op->type, op->ptr)) << '\t' << confirm_of(g_pending, op)
      << '\t' << clean(g_pending.folder) << '\t' << clean(g_pending.name) << '\t'
      << clean(g_pending.extension) << '\t' << (g_pending.check_existing ? 1 : 0) << '\t'
      << clean(extensions) << '\t' << icons;
  GHOST_android_sharit_ui(out.str().c_str());
}

std::vector<std::string> split_tabs(const std::string &text)
{
  std::vector<std::string> r;
  size_t at = 0;
  while (at <= text.size()) {
    size_t end = text.find('\t', at);
    end = end == std::string::npos ? text.size() : end;
    r.push_back(text.substr(at, end - at));
    at = end + 1;
  }
  return r;
}

}  // namespace

bool fileselect_native(bContext *C, wmOperator *op)
{
  if (g_pending.active && g_pending.op != op) {
    GHOST_android_sharit_ui("files_close");
    trace("files: %s for %s: replaced by a selector for %s", kind_name(g_pending.kind),
          g_pending.idname.c_str(), op ? op->type->idname : "?");
    const wmOperator *older = g_pending.op;
    finish(C, false, {});
    if (!op_alive(C, older)) {
      g_native_ops.erase(older);
    }
  }
  prune(C);
  if (op == nullptr || !frame_active() || G.background) {
    return false;
  }
  Pending pending;
  if (!classify(op, pending)) {
    trace("files: %s: Blender's own File Browser", op->type->idname);
    return false;
  }
  pending.active = true;
  pending.op = op;
  pending.idname = op->type->idname;
  if (pending.kind == Kind::Save) {
    pending.folder = save_folder_of(op, pending.name, pending.extension);
  }
  else {
    pending.folder = start_folder_of(op);
  }
  g_pending = pending;
  g_native_ops.insert(op);
  trace("files: %s for %s (%d extensions)", kind_name(pending.kind), op->type->idname,
        int(pending.extensions.size()));
  show(op);
  android::files_options_show(C, op);
  return true;
}

bool fileselect_native_take(const wmOperator *op)
{
  return g_native_ops.erase(op) > 0;
}

namespace android {

bool files_command(bContext *C, const std::string &command)
{
  if (command.rfind("files\t", 0) != 0) {
    return false;
  }
  const std::vector<std::string> f = split_tabs(command.substr(6));
  const std::string &verb = f[0];
  if (!g_pending.active) {
    return true;
  }
  if (!op_alive(C, g_pending.op)) {
    g_native_ops.erase(g_pending.op);
    g_pending = Pending();
    android::files_options_hide();
    GHOST_android_sharit_ui("files_close");
    return true;
  }
  if (verb == "pick") {
    std::vector<std::string> paths;
    for (size_t i = 1; i < f.size(); i++) {
      if (!f[i].empty()) {
        paths.push_back(f[i]);
      }
    }
    finish(C, !paths.empty(), paths);
  }
  else if (verb == "lib" && f.size() > 1 && g_pending.kind == Kind::Library) {
    library_show(C, f[1]);
  }
  else if (verb == "libpick" && f.size() > 3 && g_pending.kind == Kind::Library) {
    std::vector<std::string> names(f.begin() + 3, f.end());
    library_finish(C, f[1], f[2], names);
  }
  else {
    finish(C, false, {});
  }
  return true;
}

}  // namespace android

}  // namespace blender::ed::sharit
