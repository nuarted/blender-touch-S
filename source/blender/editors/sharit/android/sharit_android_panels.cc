/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- Touch on Android: the Properties tabs as native rows. The iPad builds its UIKit cards
 * from SHARiT's panel descriptions (`sharit_panel_desc.hh`) bound to Blender's data
 * (`sharit_panel_bind.hh`); here the same descriptions and binding are read, and the visible
 * sections and rows go to Java (`SharitTouchUi.java`) as text, one line each:
 *
 *   pan  <gen> <set> <tabs> <active tab>
 *   S    <depth> <key> <title> <open> <header row id or -1> <header value>
 *   R    <id> <type> <label> <value> <flags> <extra>
 *
 * (fields separated by tabs). Java answers `p <verb> <gen> <id> <arg>`; `gen` is the hash of the
 * rows' structure (not their values), so a command meant for rows that changed is dropped.
 * Every edit runs through the door at the next tick, with the rows built again there, so no
 * pointer outlives the pass that found it.
 */

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdarg>
#include <functional>
#include <map>
#include <set>
#include <sstream>
#include <string>
#include <vector>

#include <android/log.h>

#include "DNA_light_types.h"
#include "DNA_material_types.h"
#include "DNA_modifier_types.h"
#include "DNA_node_types.h"
#include "DNA_world_types.h"
#include "DNA_object_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_windowmanager_types.h"

#include "BLI_fileops.hh"
#include "BLI_listbase.hh"
#include "BLI_listbase_iterator.hh"
#include <mutex>
#include "BLI_path_utils.hh"
#include "BLI_rect.hh"
#include "BLI_string.hh"

#include "MEM_guardedalloc.h"

#include "DNA_userdef_types.h"
#include <cctype>

#include "BKE_callbacks.hh"
#include "BKE_icons.hh"
#include "BKE_collection.hh"
#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_modifier.hh"
#include "BKE_node.hh"
#include "BKE_node_legacy_types.hh"
#include "BKE_node_runtime.hh"
#include "NOD_node_declaration.hh"
#include "NOD_shader.h"
#include "BKE_report.hh"
#include "BKE_screen.hh"
#include "BKE_wm_runtime.hh"

#include "ED_buttons.hh"
#include "ED_object.hh"
#include "IMB_imbuf.hh"
#include "IMB_imbuf_types.hh"
#include "UI_interface_icons.hh"
#include "UI_resources.hh"
#include "BPY_extern_run.hh"
#include "WM_toolsystem.hh"
#include "ED_screen.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_android.hh"
#include "ED_sharit_sculpt.hh"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "../../interface/interface_intern.hh"

#include "sharit_door.hh"
#include "sharit_internal.hh"
#include "sharit_panel_bind.hh"
#include "sharit_panel_desc.hh"
#include "sharit_layout_reader.hh"
#include "BKE_workspace.hh"
#include "BLT_translation.hh"
#include "ED_view3d.hh"

extern "C" void GHOST_android_sharit_ui(const char *message);

/* -------------------------------------------------------------------- */
/** \name What the iPad's UIKit files give the portable files
 * \{ */

namespace blender::ed::sharit {

static std::atomic<uint64_t> g_data_generation{1};

static void data_reloaded_cb(Main * /*bmain*/, PointerRNA ** /*pointers*/, int /*num_pointers*/,
                             void * /*arg*/)
{
  g_data_generation++;
}

uint64_t data_generation()
{
  static bool added = false;
  if (!added) {
    added = true;
    static bCallbackFuncStore undo_post = {nullptr, nullptr, data_reloaded_cb, nullptr, 0};
    static bCallbackFuncStore redo_post = {nullptr, nullptr, data_reloaded_cb, nullptr, 0};
    static bCallbackFuncStore load_post = {nullptr, nullptr, data_reloaded_cb, nullptr, 0};
    BKE_callback_add(&undo_post, BKE_CB_EVT_UNDO_POST);
    BKE_callback_add(&redo_post, BKE_CB_EVT_REDO_POST);
    BKE_callback_add(&load_post, BKE_CB_EVT_LOAD_POST);
  }
  return g_data_generation.load();
}

void trace(const char *fmt, ...)
{
  va_list args;
  va_start(args, fmt);
  __android_log_vprint(ANDROID_LOG_DEBUG, "sharit", fmt, args);
  va_end(args);
}

std::string documents_dir()
{
  /* Overrides of the built-in descriptions: `<files>/sharit_panels/<name>.json`. */
  const char *home = getenv("HOME");
  return home ? std::string(home) : std::string();
}

bContext *main_context()
{
  return door::context();
}

void enqueue_edit(const void *coalesce_key, std::function<void(bContext *)> run)
{
  door::run(door::Where::window(), std::move(run), coalesce_key);
}

void id_assign_refused(bContext *C, ID *owner, ID *value)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  if (wm) {
    BKE_reportf(&wm->runtime->reports,
                RPT_WARNING,
                "%s can't use %s",
                owner->name + 2,
                value->name + 2);
  }
}

void WM_ios_script_driven_mark() {}

}  // namespace blender::ed::sharit

/** \} */

namespace blender::ed::sharit::android {

/* -------------------------------------------------------------------- */
/** \name Tabs and their sets
 * \{ */

struct TabName {
  int context;
  const char *name;
};
static const TabName k_tabs[] = {
    {BCONTEXT_TOOL, "TOOL"},
    {BCONTEXT_RENDER, "RENDER"},
    {BCONTEXT_OUTPUT, "OUTPUT"},
    {BCONTEXT_VIEW_LAYER, "VIEW_LAYER"},
    {BCONTEXT_SCENE, "SCENE"},
    {BCONTEXT_WORLD, "WORLD"},
    {BCONTEXT_COMPOSITOR, "COMPOSITOR"},
    {BCONTEXT_COLLECTION, "COLLECTION"},
    {BCONTEXT_OBJECT, "OBJECT"},
    {BCONTEXT_MODIFIER, "MODIFIER"},
    {BCONTEXT_SHADERFX, "SHADERFX"},
    {BCONTEXT_PARTICLE, "PARTICLES"},
    {BCONTEXT_PHYSICS, "PHYSICS"},
    {BCONTEXT_CONSTRAINT, "CONSTRAINT"},
    {BCONTEXT_DATA, "DATA"},
    {BCONTEXT_BONE, "BONE"},
    {BCONTEXT_BONE_CONSTRAINT, "BONE_CONSTRAINT"},
    {BCONTEXT_MATERIAL, "MATERIAL"},
    {BCONTEXT_TEXTURE, "TEXTURE"},
};

/** A tab's icon (Blender's Properties editor's), by the tab's name. */
static const char *tab_icon(const std::string &name)
{
  static const std::pair<const char *, const char *> k_icons[] = {
      {"TOOL", "TOOL_SETTINGS"},  {"RENDER", "SCENE"},
      {"OUTPUT", "OUTPUT"},       {"VIEW_LAYER", "RENDERLAYERS"},
      {"SCENE", "SCENE_DATA"},    {"WORLD", "WORLD"},
      {"COLLECTION", "OUTLINER_COLLECTION"}, {"OBJECT", "OBJECT_DATA"},
      {"MODIFIER", "MODIFIER"},   {"SHADERFX", "SHADERFX"},
      {"PARTICLES", "PARTICLES"}, {"PHYSICS", "PHYSICS"},
      {"CONSTRAINT", "CONSTRAINT"}, {"DATA", "MESH_DATA"},
      {"BONE", "BONE_DATA"},      {"BONE_CONSTRAINT", "CONSTRAINT_BONE"},
      {"MATERIAL", "MATERIAL"},   {"TEXTURE", "TEXTURE"},
      {"COMPOSITOR", "NODE_COMPOSITING"},
  };
  for (const auto &i : k_icons) {
    if (name == i.first) {
      return i.second;
    }
  }
  return "";
}

static const char *tab_name(const int context)
{
  for (const TabName &t : k_tabs) {
    if (t.context == context) {
      return t.name;
    }
  }
  return nullptr;
}

static int tab_from_name(const std::string &name)
{
  for (const TabName &t : k_tabs) {
    if (name == t.name) {
      return t.context;
    }
  }
  return -1;
}

static bool set_exists(const char *name)
{
  return name && !panel_set_get(name)->sections.empty();
}

static const char *tool_set(bContext *C)
{
  const Object *ob = CTX_data_active_object(C);
  const Object *obedit = (ob && (ob->mode & OB_MODE_EDIT)) ? ob : nullptr;
  const int mode = ob ? CTX_data_mode_enum_ex(obedit, ob, eObjectMode(ob->mode)) :
                        int(CTX_MODE_OBJECT);
  static const std::pair<int, const char *> modes[] = {
      {CTX_MODE_OBJECT, "properties_tool_object"},
      {CTX_MODE_EDIT_MESH, "properties_tool_edit_mesh"},
      {CTX_MODE_EDIT_ARMATURE, "properties_tool_edit_armature"},
      {CTX_MODE_POSE, "properties_tool_pose"},
      {CTX_MODE_EDIT_CURVES, "properties_tool_edit_curves"},
      {CTX_MODE_SCULPT_CURVES, "properties_tool_sculpt_curves"},
      {CTX_MODE_EDIT_GREASE_PENCIL, "properties_tool_edit_grease_pencil"},
      {CTX_MODE_PAINT_GREASE_PENCIL, "properties_tool_paint_grease_pencil"},
      {CTX_MODE_SCULPT_GREASE_PENCIL, "properties_tool_sculpt_grease_pencil"},
      {CTX_MODE_WEIGHT_GREASE_PENCIL, "properties_tool_weight_grease_pencil"},
      {CTX_MODE_VERTEX_GREASE_PENCIL, "properties_tool_vertex_grease_pencil"},
      {CTX_MODE_EDIT_CURVE, "properties_tool_edit_curve"},
      {CTX_MODE_EDIT_SURFACE, "properties_tool_edit_surface"},
      {CTX_MODE_EDIT_TEXT, "properties_tool_edit_text"},
      {CTX_MODE_EDIT_METABALL, "properties_tool_edit_metaball"},
      {CTX_MODE_EDIT_LATTICE, "properties_tool_edit_lattice"},
      {CTX_MODE_EDIT_POINTCLOUD, "properties_tool_edit_pointcloud"},
      {CTX_MODE_PARTICLE, "properties_tool_particle"},
      {CTX_MODE_SCULPT, "properties_tool_sculpt"},
      {CTX_MODE_PAINT_VERTEX, "properties_tool_vertex_paint"},
      {CTX_MODE_PAINT_WEIGHT, "properties_tool_weight_paint"},
      {CTX_MODE_PAINT_TEXTURE, "properties_tool_texture_paint"},
  };
  for (const auto &m : modes) {
    if (mode == m.first) {
      return set_exists(m.second) ? m.second : nullptr;
    }
  }
  return nullptr;
}

static const char *tab_set(bContext *C, const int tab)
{
  const Object *ob = CTX_data_active_object(C);
  switch (tab) {
    case BCONTEXT_TOOL:
      return tool_set(C);
    case BCONTEXT_DATA: {
      if (ob == nullptr) {
        return nullptr;
      }
      switch (ob->type) {
        case OB_MESH:
          return "properties_data_mesh";
        case OB_CAMERA:
          return "properties_data_camera";
        case OB_LAMP:
          return "properties_data_light";
        case OB_CURVES_LEGACY:
        case OB_FONT:
        case OB_SURF:
          return "properties_data_curve";
        case OB_ARMATURE:
          return "properties_data_armature";
        case OB_GREASE_PENCIL:
          return "properties_data_grease_pencil";
        default: {
          const char *set = ob->type == OB_EMPTY      ? "properties_data_empty" :
                            ob->type == OB_LATTICE    ? "properties_data_lattice" :
                            ob->type == OB_SPEAKER    ? "properties_data_speaker" :
                            ob->type == OB_LIGHTPROBE ? "properties_data_lightprobe" :
                            ob->type == OB_CURVES     ? "properties_data_curves" :
                            ob->type == OB_POINTCLOUD ? "properties_data_pointcloud" :
                            ob->type == OB_VOLUME     ? "properties_data_volume" :
                            ob->type == OB_MBALL      ? "properties_data_metaball" :
                                                        nullptr;
          return set_exists(set) ? set : nullptr;
        }
      }
    }
    case BCONTEXT_MATERIAL:
      if (ob == nullptr) {
        return nullptr;
      }
      return ob->type == OB_GREASE_PENCIL ? "properties_material_gpencil" : "properties_material";
    case BCONTEXT_OBJECT:
      return ob ? "properties_object" : nullptr;
    case BCONTEXT_MODIFIER:
      return ob ? "properties_modifiers" : nullptr;
    case BCONTEXT_CONSTRAINT:
      return ob ? "properties_constraints" : nullptr;
    case BCONTEXT_BONE_CONSTRAINT:
      return "properties_bone_constraints";
    case BCONTEXT_BONE:
      return "properties_bone";
    case BCONTEXT_COLLECTION:
      return "properties_collection";
    case BCONTEXT_TEXTURE:
      return "properties_texture";
    case BCONTEXT_SHADERFX:
      return ob ? "properties_shaderfx" : nullptr;
    case BCONTEXT_SCENE:
      return "properties_scene";
    case BCONTEXT_VIEW_LAYER:
      return "properties_view_layer";
    case BCONTEXT_OUTPUT:
      return "properties_output";
    case BCONTEXT_PARTICLE:
      return ob ? "properties_particles" : nullptr;
    case BCONTEXT_PHYSICS:
      return ob ? "properties_physics" : nullptr;
    case BCONTEXT_WORLD:
      return "properties_world";
    case BCONTEXT_RENDER:
      return "properties_render";
    case BCONTEXT_COMPOSITOR:
      return set_exists("properties_compositor") ? "properties_compositor" : nullptr;
    default:
      return nullptr;
  }
}

/** The screen's Properties editor (the tabs follow it, as the iPad's dock follows Blender's). */
static SpaceProperties *find_properties(wmWindow *win, ScrArea **r_area)
{
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (screen == nullptr) {
    return nullptr;
  }
  for (ScrArea &area : screen->areabase) {
    if (area.spacetype == SPACE_PROPERTIES) {
      if (r_area) {
        *r_area = &area;
      }
      return reinterpret_cast<SpaceProperties *>(area.spacedata.first());
    }
  }
  return nullptr;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Blender's icons as PNG files for Java
 * \{ */

/** The app's cache folder, given by Java (`p icons`): where the icons are written. */
static std::string g_icons_base;

static std::string icons_dir()
{
  static std::string dir;
  if (dir.empty() && !g_icons_base.empty()) {
    const char *home = getenv("HOME");
    dir = (g_icons_base.empty() ? std::string(home ? home : "/tmp") : g_icons_base) +
          "/sharit_icons/";
    /* Icon ids belong to a build: start clean once per run. */
    if (BLI_exists(dir.c_str())) {
      BLI_delete(dir.c_str(), true, true);
    }
    BLI_dir_create_recursive(dir.c_str());
  }
  return dir;
}

static bool save_png(ImBuf *ibuf, const std::string &path)
{
  ibuf->ftype = IMB_FTYPE_PNG;
  ibuf->color_mode = ImColorMode::RGBA;
  return IMB_save_image(ibuf, path.c_str(), ImBufFlags::ByteData);
}

/** One of Blender's own icons (by name, "SHADING_SOLID") as a white PNG; "" for none. */
static std::string icon_png(const std::string &name)
{
  if (name.empty() || name == "NONE") {
    return "";
  }
  static std::map<std::string, std::string> cache;
  if (auto it = cache.find(name); it != cache.end()) {
    return it->second;
  }
  std::string path;
  if (icons_dir().empty()) {
    return path;
  }
  const int id = icon_id(name);
  if (id > 0) {
    /* (The S mark keeps its own orange: a colour icon.) */
    const bool multicolor = name == "SHARIT_MARK";
    if (ImBuf *ibuf = ui::svg_icon_bitmap(uint(id), 64.0f, multicolor)) {
      const std::string file = icons_dir() + "b_" + name + ".png";
      if (save_png(ibuf, file)) {
        path = file;
      }
      else {
        trace("icons: %s not written to %s", name.c_str(), file.c_str());
      }
      IMB_freeImBuf(ibuf);
    }
    else {
      trace("icons: %s (%d) has no bitmap", name.c_str(), id);
    }
  }
  else {
    trace("icons: no icon named %s", name.c_str());
  }
  cache[name] = path;
  return path;
}

/* For the other parts (`sharit_android_welcome.cc`). */
std::string icon_png_name(const std::string &name)
{
  return icon_png(name);
}
std::string icons_dir_path()
{
  return icons_dir();
}
bool png_save(ImBuf *ibuf, const std::string &path)
{
  return save_png(ibuf, path);
}

/** One of Blender's icons by its number (an Outliner row's) as a PNG; "" for none. */
std::string icon_png_id(const int icon)
{
  if (icon <= 0) {
    return "";
  }
  static std::map<int, std::string> cache;
  if (auto it = cache.find(icon); it != cache.end()) {
    return it->second;
  }
  std::string path;
  if (icons_dir().empty()) {
    return path;
  }
  if (ImBuf *ibuf = ui::svg_icon_bitmap(uint(icon), 64.0f, false)) {
    const std::string file = icons_dir() + "i_" + std::to_string(icon) + ".png";
    if (save_png(ibuf, file)) {
      path = file;
    }
    IMB_freeImBuf(ibuf);
  }
  cache[icon] = path;
  return path;
}

/** A tool's toolbar icon (a geometry icon) as a PNG, by the tool's id. */
static std::string tool_icon_png(const int icon, const std::string &idname)
{
  static std::map<std::string, std::string> cache;
  if (auto it = cache.find(idname); it != cache.end()) {
    return it->second;
  }
  std::string path;
  if (icons_dir().empty()) {
    return path;
  }
  Icon *ic = icon ? BKE_icon_get(icon) : nullptr;
  if (ic && ic->obj_type == ICON_DATA_GEOM && ic->obj) {
    if (ImBuf *ibuf = BKE_icon_geom_rasterize(static_cast<const Icon_Geom *>(ic->obj), 96, 96)) {
      std::string safe = idname;
      for (char &c : safe) {
        if (!isalnum(uchar(c))) {
          c = '_';
        }
      }
      const std::string file = icons_dir() + "t_" + safe + ".png";
      if (ibuf->byte_buffer.data && save_png(ibuf, file)) {
        path = file;
      }
      IMB_freeImBuf(ibuf);
    }
  }
  cache[idname] = path;
  return path;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Rows
 * \{ */

enum class Type : char {
  Bool = 'B',
  Number = 'N',
  Enum = 'E',
  Text = 'T',
  Pointer = 'P',
  Operator = 'O',
  Label = 'L',
  Gap = '-',
  ListItem = 'I',
  Info = 'i',
  /** A color (RGB or RGBA): a swatch that opens the color picker (the iPad's SKColorPicker). */
  Color = 'C',
};

struct Row {
  Type type = Type::Label;
  Binding b;
  int index = -1;
  PropInfo info;
  double factor = 1.0;
  /* Operator rows. */
  std::string op;
  std::vector<std::pair<std::string, std::string>> op_props;
  std::string ctx_name;
  PointerRNA ctx_ptr = {};
  /* An enum's value set by a button of a row of toggles (`expand`). */
  int enum_value = 0;
  /* A list item: its index and the int property holding the active one. */
  int item = -1;
  Binding active;
  /* A data-block picker's New, Open and Unlink operators (`template_ID`'s). */
  std::string id_new, id_open, id_unlink;
  /* A name picked from a collection (`prop_search`: a vertex group, a UV map, a bone). */
  Binding search;
};

struct Built {
  std::string set;
  std::vector<Row> rows;
  std::string structure;
  std::string message;
  uint64_t gen = 0;
};

static std::map<std::string, bool> g_open;
static int g_tab = BCONTEXT_OBJECT;

static std::string clean(std::string s)
{
  for (char &c : s) {
    if (c == '\t' || c == '\n' || c == '\x1e' || c == '\x1f') {
      c = ' ';
    }
  }
  return s;
}

static std::string num(const double v)
{
  char buf[64];
  SNPRINTF(buf, "%.9g", v);
  return buf;
}

class Builder {
 public:
  Builder(bContext *C, Built &out) : C_(C), out_(out) {}

  void build(const PanelSetDesc &desc, const Roots &roots)
  {
    roots_ = &roots;
    PointerRNA root = resolve_data(roots, desc.root);
    if (root.data == nullptr) {
      info("Nothing to show here");
      return;
    }
    for (const SectionDesc &section : desc.sections) {
      section_build(section, root, 0, "", {});
    }
  }

 private:
  bContext *C_;
  Built &out_;
  const Roots *roots_ = nullptr;
  std::ostringstream msg_;
  int groups_ = 0;
  /** The section the rows being built are in (a node view's panels are its sub-sections). */
  int row_depth_ = 0;
  std::string row_key_;
  /** Toggles for the end of the next value rows (`trailing`: the lock of each of Location's
   * axes), one taken by each row. */
  std::vector<std::pair<Binding, const TrailingDesc *>> trail_;
  size_t trail_next_ = 0;
  /** The data of the row being built (a `search` path is relative to it). */
  PointerRNA row_data_ = {};

 public:
  std::string message() const
  {
    return msg_.str();
  }

 private:
  struct Ctx {
    std::string name;
    PointerRNA ptr = {};
    int each_index = -1;
  };

  int add(Row row, const std::string &label, const std::string &value, const std::string &flags,
          const std::string &extra)
  {
    const int id = int(out_.rows.size());
    const char type = char(row.type);
    out_.rows.push_back(std::move(row));
    out_.structure += type;
    out_.structure += label;
    out_.structure += '|';
    msg_ << "R\t" << id << '\t' << type << '\t' << clean(label) << '\t' << clean(value) << '\t'
         << flags << '\t' << extra << '\n';
    return id;
  }

  void info(const std::string &text)
  {
    Row row;
    row.type = Type::Info;
    add(std::move(row), text, "", "", "");
  }

  struct ItemHeader {
    std::string icon;
    int name_id = -1;
    /** `label\x1ficon\x1frow id` entries, `\x1e` between; "-" a separator. */
    std::string menu;
    std::vector<std::pair<std::string, std::string>> toggles;
  };

  /** An operator row of an item's ⋯ menu: not a line of its own (Java lists it). */
  int menu_op(const char *op,
              std::vector<std::pair<std::string, std::string>> props,
              const char *ctx_name,
              const PointerRNA &ptr)
  {
    Row row;
    row.type = Type::Operator;
    row.op = op;
    row.op_props = std::move(props);
    row.ctx_name = ctx_name;
    row.ctx_ptr = ptr;
    const int id = int(out_.rows.size());
    out_.rows.push_back(std::move(row));
    out_.structure += 'm';
    return id;
  }

  ItemHeader item_header(const std::string &kind, const PointerRNA &data, const Ctx & /*ctx*/)
  {
    ItemHeader h;
    PointerRNA ptr = data;
    Object *ob = (data.owner_id && GS(data.owner_id->name) == ID_OB) ?
                     reinterpret_cast<Object *>(data.owner_id) :
                     nullptr;
    /* The type's icon (the enum item's). */
    if (PropertyRNA *type_prop = RNA_struct_find_property(&ptr, "type")) {
      const EnumPropertyItem *items = nullptr;
      bool free_items = false;
      RNA_property_enum_items(C_, &ptr, type_prop, &items, nullptr, &free_items);
      const int value = RNA_property_enum_get(&ptr, type_prop);
      for (const EnumPropertyItem *it = items; it && it->identifier; it++) {
        if (it->value == value && it->icon) {
          h.icon = icon_png_id(it->icon);
          break;
        }
      }
      if (free_items) {
        MEM_delete(const_cast<EnumPropertyItem *>(items));
      }
    }
    /* The name, renamed by a tap. */
    {
      const Binding b = resolve_property(*roots_, data, "name", -1);
      if (b.valid()) {
        Row row;
        row.type = Type::Text;
        row.b = b;
        row.info = prop_info(C_, b);
        h.name_id = int(out_.rows.size());
        out_.rows.push_back(std::move(row));
      }
    }
    char name_buf[128] = "";
    RNA_string_get(&ptr, "name", name_buf);
    const std::string quoted = "'" + std::string(name_buf) + "'";
    auto entry = [&](const char *label, const char *icon, const int id) {
      if (!h.menu.empty()) {
        h.menu += '\x1e';
      }
      h.menu += std::string(label) + '\x1f' + icon_png(icon ? icon : "") + '\x1f' +
                std::to_string(id);
    };
    if (kind == "modifier") {
      ModifierData *md = static_cast<ModifierData *>(data.data);
      const ModifierTypeInfo *mti = BKE_modifier_get_info(ModifierType(md->type));
      Scene *scene = CTX_data_scene(C_);
      if (mti == nullptr || ob == nullptr) {
        return h;
      }
      if (ob->type == OB_MESH && scene) {
        int last_cage_index;
        BKE_modifiers_get_cage_index(scene, ob, &last_cage_index, false);
        int index = 0;
        for (const ModifierData *m = md->prev; m; m = m->prev) {
          index++;
        }
        if (BKE_modifier_supports_cage(scene, md) && index <= last_cage_index) {
          h.toggles.emplace_back("show_on_cage", "MESH_DATA");
        }
      }
      if (!ELEM(md->type, eModifierType_Collision, eModifierType_Surface)) {
        if (ob->type != OB_EMPTY && (mti->flags & eModifierTypeFlag_SupportsEditmode) != 0) {
          h.toggles.emplace_back("show_in_editmode", "EDITMODE_HLT");
        }
        h.toggles.emplace_back("show_viewport", "RESTRICT_VIEW_OFF");
        h.toggles.emplace_back("show_render", "RESTRICT_RENDER_OFF");
      }
      const std::pair<std::string, std::string> mod = {"modifier", quoted};
      entry("Apply", "CHECKMARK", menu_op("OBJECT_OT_modifier_apply", {mod}, "modifier", data));
      if (BKE_modifier_is_same_topology(md) && !BKE_modifier_is_non_geometrical(md)) {
        entry("Apply as Shape Key",
              "SHAPEKEY_DATA",
              menu_op("OBJECT_OT_modifier_apply_as_shapekey",
                      {mod, {"keep_modifier", "False"}},
                      "modifier",
                      data));
        entry("Save as Shape Key",
              "",
              menu_op("OBJECT_OT_modifier_apply_as_shapekey",
                      {mod, {"keep_modifier", "True"}},
                      "modifier",
                      data));
      }
      if (!ELEM(md->type,
                eModifierType_Fluidsim,
                eModifierType_Softbody,
                eModifierType_ParticleSystem,
                eModifierType_Cloth,
                eModifierType_Fluid))
      {
        entry("Duplicate", "DUPLICATE", menu_op("OBJECT_OT_modifier_copy", {mod}, "modifier", data));
      }
      entry("Copy to Selected",
            "",
            menu_op("OBJECT_OT_modifier_copy_to_selected", {mod}, "modifier", data));
      if (md->prev) {
        entry("Move to First",
              "TRIA_UP",
              menu_op("OBJECT_OT_modifier_move_to_index", {mod, {"index", "0"}}, "modifier", data));
      }
      if (md->next) {
        entry("Move to Last",
              "TRIA_DOWN",
              menu_op("OBJECT_OT_modifier_move_to_index",
                      {mod, {"index", std::to_string(int(ob->modifiers.count()) - 1)}},
                      "modifier",
                      data));
      }
      h.menu += "\x1e-";
      entry("Delete", "TRASH", menu_op("OBJECT_OT_modifier_remove", {mod}, "modifier", data));
    }
    else {
      /* A constraint (Blender's `draw_constraint_header`): enabled, then its menu. */
      h.toggles.emplace_back("enabled", "HIDE_OFF");
      const bool bone = ob && BLI_findindex(&ob->constraints, data.data) == -1;
      const std::pair<std::string, std::string> con = {"constraint", quoted};
      const std::pair<std::string, std::string> owner = {"owner", bone ? "'BONE'" : "'OBJECT'"};
      entry("Apply", "CHECKMARK", menu_op("CONSTRAINT_OT_apply", {con, owner}, "constraint", data));
      entry("Duplicate", "DUPLICATE", menu_op("CONSTRAINT_OT_copy", {con, owner}, "constraint", data));
      entry("Copy to Selected",
            "",
            menu_op("CONSTRAINT_OT_copy_to_selected", {con, owner}, "constraint", data));
      entry("Move to First",
            "TRIA_UP",
            menu_op("CONSTRAINT_OT_move_to_index", {con, owner, {"index", "0"}}, "constraint", data));
      h.menu += "\x1e-";
      entry("Delete", "TRASH", menu_op("CONSTRAINT_OT_delete", {con, owner}, "constraint", data));
    }
    return h;
  }

  void section_build(const SectionDesc &section,
                     const PointerRNA &parent_data,
                     const int depth,
                     const std::string &item_key,
                     const Ctx &parent_ctx)
  {
    PointerRNA data = section.data.empty() ? parent_data : resolve_data(*roots_, section.data);
    if (data.data == nullptr) {
      return;
    }
    if (!section.each.empty()) {
      std::vector<PointerRNA> items;
      if (section.each == "users_collection" && RNA_struct_is_a(data.type, RNA_Object)) {
        const Object *ob = static_cast<const Object *>(data.data);
        Main *bmain = CTX_data_main(C_);
        for (Collection &collection : bmain->collections) {
          if (BKE_collection_has_object(&collection, ob)) {
            items.push_back(RNA_id_pointer_create(&collection.id));
          }
        }
      }
      else {
        const Binding each = resolve_property(*roots_, data, section.each, -1);
        if (!each.valid() || RNA_property_type(each.prop) != PROP_COLLECTION) {
          return;
        }
        PointerRNA owner = each.ptr;
        CollectionPropertyIterator iter{};
        for (RNA_property_collection_begin(&owner, each.prop, &iter); iter.valid;
             RNA_property_collection_next(&iter))
        {
          items.push_back(iter.ptr);
        }
        RNA_property_collection_end(&iter);
      }
      for (int i = 0; i < int(items.size()); i++) {
        PointerRNA &item = items[i];
        RnaResolver resolver(*roots_, item);
        if (!section.when.evaluate(resolver)) {
          continue;
        }
        char buf[256];
        int len = 0;
        std::string title;
        if (char *name = RNA_struct_name_get_alloc(&item, buf, int(sizeof(buf)), &len)) {
          title = name;
          if (name != buf) {
            MEM_delete(name);
          }
        }
        Ctx ctx;
        ctx.name = section.each_context;
        ctx.ptr = item;
        ctx.each_index = i;
        section_body(section, item, depth, title.empty() ? section.title : title, title, ctx);
      }
      return;
    }
    RnaResolver resolver(*roots_, data);
    if (!section.when.evaluate(resolver)) {
      return;
    }
    Ctx ctx = parent_ctx;
    if (!section.each_context.empty()) {
      ctx.name = section.each_context;
      ctx.ptr = data;
    }
    section_body(section, data, depth, section.title, item_key, ctx);
  }

  void section_body(const SectionDesc &section,
                    const PointerRNA &data,
                    const int depth,
                    const std::string &title,
                    const std::string &item_key,
                    const Ctx &ctx)
  {
    const std::string key = section.id + "/" + item_key;
    bool open = !section.default_closed;
    if (auto it = g_open.find(key); it != g_open.end()) {
      open = it->second;
    }
    if (section.hide_header) {
      open = true;
    }
    int header_id = -1;
    std::string header_value;
    if (!section.header_prop.empty()) {
      Binding b = resolve_property(*roots_, data, section.header_prop, -1);
      if (b.valid() && RNA_property_type(b.prop) == PROP_BOOLEAN) {
        Row row;
        row.type = Type::Bool;
        row.b = b;
        row.info = prop_info(C_, b);
        header_value = get_bool(b, -1) ? "1" : "0";
        if (!section.header_operator.empty()) {
          row.type = Type::Operator;
          row.op = section.header_operator;
        }
        header_id = int(out_.rows.size());
        out_.rows.push_back(std::move(row));
      }
    }
    out_.structure += "S" + key + (open ? "1" : "0") + "|";
    if (depth == 0) {
      /* Top-level sections in order (the header's groups: left, center, right). */
      msg_ << "G\t" << groups_++ << '\n';
    }
    /* A modifier's or constraint's own header (the iPad's `sk_modifierHeader`): the type icon,
     * the name (a tap renames), the ⋯ menu; its show toggles are the card's first row. */
    ItemHeader ih;
    if (section.header == "modifier" || section.header == "constraint") {
      ih = item_header(section.header, data, ctx);
    }
    if (!section.hide_header) {
      msg_ << "S\t" << depth << '\t' << clean(key) << '\t' << clean(title) << '\t'
           << (open ? 1 : 0) << '\t' << header_id << '\t' << header_value << '\t' << ih.icon
           << '\t' << ih.name_id << '\t' << ih.menu << '\n';
    }
    if (!open) {
      return;
    }
    bool first_toggle = true;
    for (const auto &t : ih.toggles) {
      const Binding b = resolve_property(*roots_, data, t.first, -1);
      if (!b.valid()) {
        continue;
      }
      Row row;
      row.type = Type::Bool;
      row.b = b;
      row.info = prop_info(C_, b);
      add(std::move(row), "", get_bool(b, -1) ? "1" : "0", first_toggle ? "gk" : "jk",
          icon_png(t.second));
      first_toggle = false;
    }
    RnaResolver resolver(*roots_, data);
    for (const RowDesc &rd : section.rows) {
      if (!rd.when.evaluate(resolver)) {
        continue;
      }
      row_depth_ = depth;
      row_key_ = key;
      std::string flags;
      if (!rd.active.empty() && !rd.active.evaluate(resolver)) {
        flags += 'd';
      }
      if (!rd.enabled.empty() && !rd.enabled.evaluate(resolver)) {
        flags += 'x';
      }
      row_build(rd, data, flags, ctx);
    }
    for (const SectionDesc &child : section.children) {
      section_build(child, data, depth + 1, item_key, ctx);
    }
  }

  void row_build(const RowDesc &rd, const PointerRNA &data, const std::string &flags, const Ctx &ctx)
  {
    row_data_ = data;
    switch (rd.kind) {
      case RowKind::Curve:
      case RowKind::Ramp:
      case RowKind::Palette:
      case RowKind::Categories:
      case RowKind::BlenderButton: {
        /* Not native on Android yet: said, instead of a row that does nothing. */
        const char *what = rd.kind == RowKind::Curve   ? "Curve" :
                           rd.kind == RowKind::Ramp    ? "Color Ramp" :
                           rd.kind == RowKind::Palette ? "Palette" :
                                                         nullptr;
        if (what) {
          Row row;
          row.type = Type::Info;
          add(std::move(row),
              (rd.text.empty() || rd.text == "-" ? std::string(what) : rd.text + " (" + what + ")") +
                  ": not in Touch on Android yet",
              "", "d", "");
        }
        return;
      }
      case RowKind::Separator: {
        Row row;
        row.type = Type::Gap;
        add(std::move(row), "", "", "", "");
        return;
      }
      case RowKind::Label: {
        Row row;
        row.type = Type::Label;
        add(std::move(row), rd.text == "-" ? "" : rd.text, "", flags, "");
        return;
      }
      case RowKind::Operator:
        op_row(rd, rd.op, rd.text, rd.op_props, data, flags, ctx);
        return;
      case RowKind::Buttons: {
        /* Side by side on one line (Blender's `row.operator(...)` several times), `columns`
         * to a line. */
        int n = 0;
        const int columns = rd.columns > 0 ? rd.columns : 4;
        for (const RowDesc &button : rd.segments) {
          RnaResolver resolver(*roots_, data);
          if (button.when.evaluate(resolver)) {
            std::string f = flags;
            if (!button.enabled.empty() && !button.enabled.evaluate(resolver)) {
              f += 'x';
            }
            if (op_row(button, button.op, button.text, button.op_props, data,
                       f + (n % columns == 0 ? "g" : "j"), ctx))
            {
              n++;
            }
          }
        }
        return;
      }
      case RowKind::Auto: {
        if (rd.prop == "last_operator") {
          last_operator_rows(rd, flags);
          return;
        }
        if (StringRef(rd.prop).startswith("node_view:")) {
          node_view_rows(rd, data, flags);
          return;
        }
        PointerRNA ptr = data;
        if (!rd.prop.empty()) {
          ptr = resolve_data(*roots_, rd.prop);
          if (ptr.data == nullptr) {
            const Binding b = resolve_property(*roots_, data, rd.prop, -1);
            if (b.valid() && RNA_property_type(b.prop) == PROP_POINTER) {
              PointerRNA owner = b.ptr;
              ptr = RNA_property_pointer_get(&owner, b.prop);
            }
          }
        }
        if (ptr.data == nullptr) {
          return;
        }
        PropertyRNA *iterprop = RNA_struct_iterator_property(ptr.type);
        RNA_PROP_BEGIN (&ptr, itemptr, iterprop) {
          PropertyRNA *prop = static_cast<PropertyRNA *>(itemptr.data);
          const char *id = RNA_property_identifier(prop);
          if (STREQ(id, "rna_type") || (RNA_property_flag(prop) & PROP_HIDDEN) ||
              RNA_property_type(prop) == PROP_COLLECTION)
          {
            continue;
          }
          /* An operator's file: the file sheet's own (as the File Browser leaves them out). */
          if (RNA_struct_is_a(ptr.type, RNA_OperatorProperties) &&
              (STREQ(id, "filepath") || STREQ(id, "directory") || STREQ(id, "filename")))
          {
            continue;
          }
          Binding b;
          b.ptr = ptr;
          b.prop = prop;
          prop_rows(b, "", flags, rd);
        }
        RNA_PROP_END;
        return;
      }
      case RowKind::List:
        list_rows(rd, data, flags);
        return;
      case RowKind::IconToggles: {
        /* -=S=- (editors, 12-09) A label with Blender's icon toggles at its end (Selectability &
         * Visibility: a type's pointer and eye), as the iPad's `sk_buildIconTogglesRow:`: one
         * line, the label, then each toggle with its on or off icon; shown on while the value is
         * off where `invert`, dimmed while its `active` boolean is off. */
        bool first = true;
        for (const TrailingDesc &td : rd.trailing) {
          const Binding b = resolve_property(*roots_, data, td.prop, -1);
          if (!b.valid()) {
            continue;
          }
          const bool value = get_bool(b, -1);
          const bool on = value != td.invert;
          std::string f = flags + (first ? "gk" : "jk");
          if (!td.active.empty()) {
            const bool negate = td.active.rfind("not ", 0) == 0;
            const Binding a = resolve_property(
                *roots_, data, negate ? td.active.substr(4) : td.active, -1);
            if (a.valid() && get_bool(a, -1) == negate) {
              f += 'd';
            }
          }
          Row row;
          row.type = Type::Bool;
          row.b = b;
          row.info = prop_info(C_, b);
          const std::string &icon = value ? td.icon_on : td.icon_off;
          add(std::move(row),
              "",
              on ? "1" : "0",
              f,
              (first ? clean(rd.text) : std::string()) + "\x1e" + icon_png(icon));
          first = false;
        }
        return;
      }
      case RowKind::Property:
      case RowKind::IDPicker:
      default: {
        if (rd.prop.empty()) {
          if (!rd.text.empty()) {
            Row row;
            row.type = Type::Label;
            add(std::move(row), rd.text, "", flags, "");
          }
          return;
        }
        Binding b = resolve_property(*roots_, data, rd.prop, rd.index);
        if (!b.valid()) {
          return;
        }
        if (!rd.leading.empty()) {
          Binding lead = resolve_property(*roots_, data, rd.leading, -1);
          if (lead.valid()) {
            prop_rows(lead, "", flags, rd);
          }
        }
        if (rd.toggle && !rd.with.empty() && !rd.labels.empty()) {
          /* Toggles side by side on one line (`"with": [...], "labels": [...], "toggle"`:
           * the overlays' X, Y, Z axes): the first carries the line's title. */
          std::vector<Binding> all = {b};
          for (const std::string &other : rd.with) {
            all.push_back(resolve_property(*roots_, data, other, -1));
          }
          for (size_t i = 0; i < all.size(); i++) {
            if (!all[i].valid()) {
              continue;
            }
            PropInfo info = prop_info(C_, all[i]);
            Row row;
            row.type = Type::Bool;
            row.b = all[i];
            row.index = all[i].index;
            row.info = info;
            std::string f = flags + (i == 0 ? "g" : "j");
            if (!info.editable) {
              f += 'x';
            }
            add(std::move(row),
                i < rd.labels.size() ? rd.labels[i] : info.name,
                get_bool(all[i], all[i].index) ? "1" : "0",
                f,
                i == 0 ? clean(rd.text.empty() ? info.name : rd.text) : "");
          }
          return;
        }
        /* The toggles at the rows' ends (Location's locks, a vertex group's Invert): a boolean
         * array gives one to each of the value's rows. */
        trail_.clear();
        trail_next_ = 0;
        for (const TrailingDesc &td : rd.trailing) {
          if (!td.op.empty() || td.enum_on != -1 || !td.enum_on_id.empty()) {
            continue;
          }
          Binding t = resolve_property(*roots_, data, td.prop, td.index);
          if (!t.valid() || RNA_property_type(t.prop) != PROP_BOOLEAN) {
            continue;
          }
          const int len = t.index < 0 ? RNA_property_array_length(&t.ptr, t.prop) : 0;
          if (len > 0) {
            for (int i = 0; i < len; i++) {
              Binding ti = t;
              ti.index = i;
              trail_.emplace_back(ti, &td);
            }
          }
          else {
            trail_.emplace_back(t, &td);
          }
        }
        prop_rows(b, rd.text, flags, rd);
        trail_.clear();
        for (const std::string &other : rd.with) {
          Binding w = resolve_property(*roots_, data, other, -1);
          if (w.valid()) {
            prop_rows(w, "", flags, rd);
          }
        }
        return;
      }
    }
  }

  /** Adjust Last Operation: the redo operator's settings (as Blender's redo panel draws them,
   * only those its `poll_property` lets through, asked where the operator ran). */
  void last_operator_rows(const RowDesc &rd, const std::string &flags)
  {
    wmOperator *op = WM_operator_last_redo(C_);
    if (op == nullptr || op->ptr == nullptr) {
      info("Nothing to adjust");
      return;
    }
    Row title;
    title.type = Type::Label;
    add(std::move(title), WM_operatortype_name(op->type, op->ptr), "", flags, "");
    std::vector<PropertyRNA *> props;
    {
      const door::Scope scope(C_, door::Where::last_operator());
      const bool can_poll = op->type->poll_property && CTX_wm_area(C_) && CTX_wm_region(C_);
      PointerRNA ptr = *op->ptr;
      RNA_STRUCT_BEGIN (&ptr, prop) {
        if ((RNA_property_flag(prop) & PROP_HIDDEN) ||
            STREQ(RNA_property_identifier(prop), "rna_type") ||
            RNA_property_type(prop) == PROP_COLLECTION)
        {
          continue;
        }
        if (can_poll && !op->type->poll_property(C_, op, prop)) {
          continue;
        }
        props.push_back(prop);
      }
      RNA_STRUCT_END;
    }
    if (props.empty()) {
      info("Nothing to adjust");
    }
    for (PropertyRNA *prop : props) {
      Binding b;
      b.ptr = *op->ptr;
      b.prop = prop;
      prop_rows(b, "", flags, rd);
    }
  }

  bool op_row(const RowDesc &rd,
              const std::string &op,
              const std::string &text,
              const std::vector<std::pair<std::string, std::string>> &props,
              const PointerRNA &data,
              const std::string &flags,
              const Ctx &ctx)
  {
    wmOperatorType *ot = op.empty() ? nullptr : WM_operatortype_find(op.c_str(), true);
    if (ot == nullptr) {
      return false;
    }
    Row row;
    row.type = Type::Operator;
    row.op = op;
    row.op_props = props;
    for (auto &prop : row.op_props) {
      std::string v = prop.second;
      if (v.size() > 2 && (v.front() == '\'' || v.front() == '"')) {
        v = v.substr(1, v.size() - 2);
      }
      if (v == "@each_index") {
        prop.second = std::to_string(std::max(ctx.each_index, 0));
      }
      else if (StringRef(v).startswith("@data:")) {
        PointerRNA owner = data;
        PropertyRNA *p = owner.data ? RNA_struct_find_property(&owner, v.c_str() + 6) : nullptr;
        if (p && RNA_property_type(p) == PROP_INT) {
          prop.second = std::to_string(RNA_property_int_get(&owner, p));
        }
      }
    }
    row.ctx_name = ctx.name;
    row.ctx_ptr = ctx.ptr;
    const std::string label = text.empty() ? std::string(WM_operatortype_name(ot, nullptr)) :
                              text == "-"  ? std::string() :
                                             text;
    /* Blender's `depress=`: the button shown pressed (the select modes, X-Ray). */
    std::string value;
    if (!rd.depress.empty()) {
      RnaResolver resolver(*roots_, data);
      value = rd.depress.evaluate(resolver) ? "1" : "0";
    }
    add(std::move(row), label, value, flags, icon_png(rd.icon));
    return true;
  }

  /** The toggle at the end of the row just added, if the description gives one (`trailing`). */
  void trail_add(const std::string &flags)
  {
    if (trail_next_ >= trail_.size()) {
      return;
    }
    const Binding &t = trail_[trail_next_].first;
    const TrailingDesc &td = *trail_[trail_next_].second;
    trail_next_++;
    PropInfo info = prop_info(C_, t);
    const bool value = get_bool(t, t.index);
    std::string icon = value ? td.icon_on : td.icon_off;
    if (icon.empty()) {
      const bool lock = StringRef(RNA_property_identifier(t.prop)).startswith("lock");
      icon = lock ? (value ? "LOCKED" : "UNLOCKED") : info.icon;
    }
    Row row;
    row.type = Type::Bool;
    row.b = t;
    row.index = t.index;
    row.info = info;
    std::string f = flags + "t";
    if (!info.editable) {
      f += 'x';
    }
    add(std::move(row), "", (value != td.invert) ? "1" : "0", f, icon_png(icon));
  }

  /** A material's, world's or light's shader as Blender's Surface, Volume and Displacement
   * panels show it (`template_node_view`; the iPad's `sk_addNodeViewRowsTo:`): the node linked
   * to the output's input by name, then its inputs in the node's order: the socket's own value
   * where nothing is linked, "<input>: <node>" where a node is; the node's own panels
   * (Principled BSDF's Subsurface, Specular...) as foldable sub-sections. */
  void node_view_rows(const RowDesc &rd, const PointerRNA &data, const std::string &flags)
  {
    const std::string input_name = rd.prop.substr(strlen("node_view:"));
    bNodeTree *ntree = nullptr;
    if (data.data && RNA_struct_is_a(data.type, RNA_Material)) {
      ntree = static_cast<Material *>(data.data)->nodetree;
    }
    else if (data.data && RNA_struct_is_a(data.type, RNA_World)) {
      ntree = static_cast<World *>(data.data)->nodetree;
    }
    else if (data.data && RNA_struct_is_a(data.type, RNA_Light)) {
      ntree = static_cast<Light *>(data.data)->nodetree;
    }
    const int target = roots_->engine == "CYCLES" ? SHD_OUTPUT_CYCLES : SHD_OUTPUT_EEVEE;
    bNode *output = ntree ? ntreeShaderOutputNode(ntree, target) : nullptr;
    if (output == nullptr) {
      info("No output node");
      return;
    }
    ntree->ensure_topology_cache();
    const bNodeSocket *input = nullptr;
    for (const bNodeSocket *s : output->input_sockets()) {
      if (s->is_available() && input_name == s->name) {
        input = s;
        break;
      }
    }
    if (input == nullptr) {
      info("Incompatible output node");
      return;
    }
    if (!input->is_directly_linked()) {
      info("None");
      return;
    }
    const bNode &node = input->directly_linked_sockets()[0]->owner_node();
    {
      Row row;
      row.type = Type::Label;
      add(std::move(row), bke::node_label(*ntree, node), "", flags, "");
    }
    const int depth = row_depth_;
    const std::string base_key = row_key_;
    const nodes::PanelDeclaration *shown = nullptr;
    bool shown_open = true;
    RowDesc auto_rd;
    for (const bNodeSocket *socket : node.input_sockets()) {
      if (!socket->is_available() || !socket->is_visible()) {
        continue;
      }
      const nodes::SocketDeclaration *sd = socket->runtime->declaration;
      PointerRNA sock_ptr = RNA_pointer_create_discrete(
          &ntree->id, RNA_NodeSocket, const_cast<bNodeSocket *>(socket));
      const bool linked = socket->is_directly_linked();
      PropertyRNA *value_prop = RNA_struct_find_property(&sock_ptr, "default_value");
      if (!linked && ((sd && sd->hide_value) || value_prop == nullptr)) {
        continue;
      }
      /* The node's own panel this input is in (the outermost one: one level of sections). */
      const nodes::PanelDeclaration *panel = sd ? sd->parent : nullptr;
      while (panel && panel->parent_panel) {
        panel = panel->parent_panel;
      }
      if (panel != shown) {
        shown = panel;
        shown_open = true;
        if (panel) {
          const std::string key = base_key + "/nd/" + std::string(panel->name.c_str());
          shown_open = !panel->default_collapsed;
          if (auto it = g_open.find(key); it != g_open.end()) {
            shown_open = it->second;
          }
          out_.structure += "S" + key + (shown_open ? "1" : "0") + "|";
          msg_ << "S\t" << (depth + 1) << '\t' << clean(key) << '\t'
               << clean(panel->name.c_str()) << '\t' << (shown_open ? 1 : 0)
               << "\t-1\t\t\t-1\t\n";
        }
      }
      if (!shown_open) {
        continue;
      }
      if (linked) {
        const bNode &from = socket->directly_linked_sockets()[0]->owner_node();
        Row row;
        row.type = Type::Label;
        add(std::move(row), std::string(socket->name) + ": " + bke::node_label(*ntree, from),
            "", flags, "");
        continue;
      }
      Binding b;
      b.ptr = sock_ptr;
      b.prop = value_prop;
      prop_rows(b, socket->name, flags, auto_rd);
    }
  }

  void list_rows(const RowDesc &rd, const PointerRNA &data, const std::string &flags)
  {
    const Binding coll = resolve_property(*roots_, data, rd.prop, -1);
    if (!coll.valid() || RNA_property_type(coll.prop) != PROP_COLLECTION) {
      return;
    }
    Binding active;
    int active_index = -1;
    if (!rd.list.active.empty()) {
      active = resolve_property(*roots_, data, rd.list.active, -1);
      if (active.valid() && RNA_property_type(active.prop) == PROP_INT) {
        active_index = RNA_property_int_get(&active.ptr, active.prop);
      }
    }
    PointerRNA owner = coll.ptr;
    CollectionPropertyIterator iter{};
    int i = 0;
    for (RNA_property_collection_begin(&owner, coll.prop, &iter); iter.valid;
         RNA_property_collection_next(&iter), i++)
    {
      PointerRNA item = iter.ptr;
      if (!rd.list.item_when.empty()) {
        RnaResolver resolver(*roots_, item);
        if (!rd.list.item_when.evaluate(resolver)) {
          continue;
        }
      }
      char buf[256];
      int len = 0;
      std::string name = "#" + std::to_string(i);
      if (char *n = RNA_struct_name_get_alloc(&item, buf, int(sizeof(buf)), &len)) {
        name = n;
        if (n != buf) {
          MEM_delete(n);
        }
      }
      Row row;
      row.type = Type::ListItem;
      row.item = i;
      row.active = active;
      /* (An item without a name: a material slot with no material.) */
      add(std::move(row), name.empty() ? std::string("(empty)") : name,
          i == active_index ? "1" : "0", flags, icon_png(rd.icon));
    }
    RNA_property_collection_end(&iter);
    /* Blender's buttons beside the list, on one line: add, remove, move up and down, and the
     * specials menu. */
    int n = 0;
    const auto button = [&](const std::string &op,
                            const std::vector<std::pair<std::string, std::string>> &props,
                            const char *label) {
      if (op.empty()) {
        return;
      }
      RowDesc b;
      if (op_row(b, op, label, props, data, flags + (n == 0 ? "g" : "j"), Ctx())) {
        n++;
      }
    };
    button(rd.list.add, rd.list.add_props, "+");
    button(rd.list.remove, rd.list.remove_props, "\xe2\x88\x92");
    if (!rd.list.move.empty() && i > 1) {
      button(rd.list.move, {{rd.list.move_prop, "'UP'"}}, "\xe2\x96\xb2");
      button(rd.list.move, {{rd.list.move_prop, "'DOWN'"}}, "\xe2\x96\xbc");
    }
    if (!rd.list.menu.empty()) {
      button("wm.call_menu", {{"name", "'" + rd.list.menu + "'"}}, "\xe2\x8b\xaf");
    }
  }

  void prop_rows(Binding b, const std::string &text, const std::string &flags0, const RowDesc &rd)
  {
    PropInfo info = prop_info(C_, b);
    std::string label = text == "-" ? std::string() : text.empty() ? info.name : text;
    std::string flags = flags0;
    if (!info.editable) {
      flags += 'x';
    }
    const double factor = display_factor(C_, info);
    switch (info.kind) {
      case ValueKind::Bool: {
        if (info.array_length > 0 && b.index < 0) {
          for (int i = 0; i < info.array_length; i++) {
            Row row;
            row.type = Type::Bool;
            row.b = b;
            row.index = i;
            row.info = info;
            const char axis[] = "XYZW";
            const std::string sub = rd.labels.size() > size_t(i) ? rd.labels[i] :
                                    i < 4 ? std::string(1, axis[i]) :
                                            std::to_string(i);
            add(std::move(row),
                i == 0 ? label + " " + sub : sub,
                get_bool(b, i) ? "1" : "0",
                flags + "h",
                "");
          }
          return;
        }
        Row row;
        row.type = Type::Bool;
        row.b = b;
        row.index = b.index;
        row.info = info;
        add(std::move(row),
            label,
            get_bool(b, b.index) ? "1" : "0",
            flags,
            icon_png(rd.icon.empty() ? info.icon : rd.icon));
        return;
      }
      case ValueKind::Int:
      case ValueKind::Float: {
        double hmin = info.hard_min, hmax = info.hard_max, smin = info.soft_min,
               smax = info.soft_max;
        prop_range_now(b, &hmin, &hmax, &smin, &smax);
        const bool is_int = info.kind == ValueKind::Int;
        const double step = is_int ? 1.0 : info.step * 0.01 * factor;
        const auto one = [&](const int index, const std::string &l) {
          Row row;
          row.type = Type::Number;
          row.b = b;
          row.index = index;
          row.info = info;
          row.factor = factor;
          const double v = get_number(b, index);
          std::string extra = num(v * factor) + ";" + num(step) + ";" + num(smin * factor) + ";" +
                              num(smax * factor) + ";" + num(hmin * factor) + ";" +
                              num(hmax * factor) + ";" + (is_int ? "1" : "0") + ";" +
                              ((rd.slider || info.subtype == PROP_FACTOR ||
                                info.subtype == PROP_PERCENTAGE) ?
                                   "1" :
                                   "0");
          add(std::move(row), l, format_number(C_, b, info, v), flags, extra);
          trail_add(flags0);
        };
        if (info.is_color && !is_int && ELEM(info.array_length, 3, 4) && b.index < 0) {
          /* One swatch for the color, its value in display space (a scene-linear color through
           * the sRGB curve, as Blender's swatch shows it): `#rrggbb[aa]`, and in `extra`
           * `r;g;b;a;<has alpha>;<linear>`. */
          Row row;
          row.type = Type::Color;
          row.b = b;
          row.info = info;
          const bool linear = info.subtype == PROP_COLOR;
          float c[4] = {0.0f, 0.0f, 0.0f, 1.0f};
          for (int i = 0; i < info.array_length; i++) {
            c[i] = float(get_number(b, i));
          }
          if (linear) {
            for (int i = 0; i < 3; i++) {
              const float v = std::max(c[i], 0.0f);
              c[i] = v <= 0.0031308f ? v * 12.92f : 1.055f * std::pow(v, 1.0f / 2.4f) - 0.055f;
            }
          }
          char hex[16];
          const auto byte = [](const float v) {
            return int(std::lround(std::clamp(v, 0.0f, 1.0f) * 255.0f));
          };
          if (info.array_length == 4) {
            snprintf(hex, sizeof(hex), "#%02X%02X%02X%02X", byte(c[0]), byte(c[1]), byte(c[2]),
                     byte(c[3]));
          }
          else {
            snprintf(hex, sizeof(hex), "#%02X%02X%02X", byte(c[0]), byte(c[1]), byte(c[2]));
          }
          const std::string extra = num(c[0]) + ";" + num(c[1]) + ";" + num(c[2]) + ";" +
                                    num(c[3]) + ";" + (info.array_length == 4 ? "1" : "0") + ";" +
                                    (linear ? "1" : "0");
          add(std::move(row), label, hex, flags, extra);
          return;
        }
        if (info.array_length > 0 && b.index < 0) {
          const char *names_xyz[] = {"X", "Y", "Z", "W"};
          const char *names_rgb[] = {"R", "G", "B", "A"};
          for (int i = 0; i < info.array_length; i++) {
            const std::string sub = i < 4 ? (info.is_color ? names_rgb[i] : names_xyz[i]) :
                                            std::to_string(i);
            one(i, i == 0 ? label + " " + sub : sub);
          }
        }
        else {
          one(b.index, label);
        }
        return;
      }
      case ValueKind::Enum: {
        Row row;
        row.type = Type::Enum;
        row.b = b;
        row.info = info;
        const int value = get_enum(b);
        std::string current, items;
        /* The object's mode lists only the modes this object can enter (as Blender's own menu). */
        const bool object_mode = RNA_struct_is_a(b.ptr.type, RNA_Object) &&
                                 STREQ(RNA_property_identifier(b.prop), "mode");
        std::set<int> seen_modes;
        for (const EnumItemInfo &item : info.items) {
          if (item.separator) {
            continue;
          }
          if (object_mode && !seen_modes.insert(item.value).second) {
            continue;
          }
          if (object_mode && item.value != value &&
              !ed::object::mode_compat_test(static_cast<const Object *>(b.ptr.data),
                                            eObjectMode(item.value)))
          {
            continue;
          }
          if (item.value == value) {
            current = item.name;
          }
          if (!items.empty()) {
            items += '\x1e';
          }
          items += clean(item.identifier) + '\x1f' + clean(item.name) + '\x1f' + icon_png(item.icon);
        }
        /* The object's mode: read-only in RNA, set by Blender's operator (`object.mode_set`). */
        std::string enum_flags = flags;
        if (RNA_struct_is_a(b.ptr.type, RNA_Object) && STREQ(RNA_property_identifier(b.prop), "mode")) {
          enum_flags.erase(std::remove(enum_flags.begin(), enum_flags.end(), 'x'), enum_flags.end());
        }
        add(std::move(row), label, current, enum_flags + (rd.expand ? "e" : ""), items);
        if (!rd.expand) {
          trail_add(flags0);
        }
        return;
      }
      case ValueKind::EnumFlag: {
        const int value = RNA_property_enum_get(&b.ptr, b.prop);
        for (const EnumItemInfo &item : info.items) {
          if (item.separator) {
            continue;
          }
          Row row;
          row.type = Type::Bool;
          row.b = b;
          row.info = info;
          row.enum_value = item.value;
          add(std::move(row), item.name, (value & item.value) ? "1" : "0", flags + "f", "");
        }
        return;
      }
      case ValueKind::String: {
        Row row;
        row.type = Type::Text;
        row.b = b;
        row.info = info;
        std::string extra;
        if (!rd.search.empty() && row_data_.data) {
          const Binding found = resolve_property(*roots_, row_data_, rd.search, -1);
          if (found.valid() && RNA_property_type(found.prop) == PROP_COLLECTION) {
            row.search = found;
            extra = "S";
          }
        }
        add(std::move(row), label, get_string(b), flags, extra);
        trail_add(flags0);
        return;
      }
      case ValueKind::Pointer: {
        Row row;
        row.type = Type::Pointer;
        row.b = b;
        row.info = info;
        /* The picker's New, Open and Unlink (`template_ID`'s), where their operators exist. */
        std::string extra;
        const auto op_known = [](const std::string &op) {
          return !op.empty() && WM_operatortype_find(op.c_str(), true) != nullptr;
        };
        if (op_known(rd.id_new)) {
          row.id_new = rd.id_new;
          extra += 'N';
        }
        if (op_known(rd.id_open)) {
          row.id_open = rd.id_open;
          extra += 'O';
        }
        if (op_known(rd.id_unlink)) {
          row.id_unlink = rd.id_unlink;
        }
        const PointerRNA p = get_pointer(b);
        add(std::move(row), label, p.data ? pointer_name(p) : std::string(), flags, extra);
        trail_add(flags0);
        return;
      }
      default:
        return;
    }
  }
};

/* -------------------------------------------------------------------- */
/** \name Hosts: the Properties sheet and the 3D view's floating header
 * \{ */

enum Host {
  HOST_PROPERTIES = 0,
  HOST_HEADER = 1,
  HOST_POPOVER = 2,
  HOST_PREFS = 3,
  /** A file sheet's options: the operator's own properties (`sharit_android_files.cc`). */
  HOST_FILES = 4,
  /** The drawer editor's described header, in its pane bar (`sharit_android_editors.cc`). */
  HOST_DRAWER = 5,
  HOST_NUM
};
/** The drawer editor's type while its pane bar shows its header (#HOST_DRAWER), else 0. */
static short g_drawer_spacetype = 0;
/** The file sheet's operator properties, the `node` root of #HOST_FILES. */
static PointerRNA g_files_node = {};
/** The Preferences sheet's section set (`prefs_<section>`), shown by #HOST_PREFS. */
static std::string g_prefs_set;
/** The native popover's panel set (`popover_overlays`...), shown by #HOST_POPOVER. */
static std::string g_popover_set;
/** The rows' `node` root for an operator's dialog (its properties); none for a header popover. */
static PointerRNA g_popover_node = {};
void popover_host_set(const std::string &set);
void popover_node_set(const PointerRNA &ptr)
{
  g_popover_node = ptr;
}

struct HostState {
  bool shown = false;
  uint64_t gen = 0;
  std::string sent;
  std::chrono::steady_clock::time_point last;
};
static HostState g_hosts[HOST_NUM];

/** The 3D view's header as Classic Touch's floating groups have it (`sharit_touch_layout.mm`):
 * the mode and Blender's menus for it on the left; orientation, pivot, snapping and proportional
 * editing in the middle; overlays, X-ray and shading on the right. */
static const char *k_header_view3d = R"JSON({
  "root": "scene", "needs": "",
  "sections": [
    {"id": "top_left", "hide_header": true, "rows": [
      {"menu": "TOPBAR_MT_blender", "text": "-=S=-", "icon": "SHARIT_MARK"},
      {"menu": "TOPBAR_MT_file_new", "text": "New", "icon": "FILE_NEW"},
      {"operator": "wm.open_mainfile", "text": "Open", "icon": "FILE_FOLDER"},
      {"operator": "wm.save_mainfile", "text": "Save", "icon": "FILE_TICK"},
      {"operator": "sharit.import_any", "text": "Import", "icon": "IMPORT"},
      {"menu": "TOPBAR_MT_file_export", "text": "Export", "icon": "EXPORT"}
    ]},
    {"id": "top_menus", "hide_header": true, "rows": [
      {"menu": "TOPBAR_MT_file", "text": "File"},
      {"menu": "TOPBAR_MT_edit", "text": "Edit"},
      {"menu": "TOPBAR_MT_render", "text": "Render"},
      {"menu": "TOPBAR_MT_window", "text": "Window"},
      {"menu": "TOPBAR_MT_help", "text": "Help"}
    ]},
    {"id": "top_centre", "hide_header": true, "rows": [
      {"prop": "window.workspace", "text": "Workspace"}
    ]},
    {"id": "top_right", "hide_header": true, "rows": [
      {"prop": "window.scene", "text": "Scene", "icon": "SCENE_DATA"},
      {"menu": "TOPBAR_MT_render", "text": "Render", "icon": "RENDER_STILL"},
      {"menu": "TOPBAR_MT_help", "text": "Help", "icon": "HELP"},
      {"operator": "screen.userpref_show", "text": "Preferences", "icon": "PREFERENCES"}
    ]},
    {"id": "mode", "hide_header": true, "rows": [
      {"prop": "object.mode", "text": "Mode", "when": "object"},
      {"menu": "VIEW3D_MT_editor_menus", "text": "View, Select, Add, Object", "icon": "COLLAPSEMENU"}
    ]},
    {"id": "mode_group", "hide_header": true, "rows": [
      {"kind": "operator", "operator": "mesh.select_mode", "text": "Vertex", "icon": "VERTEXSEL", "props": {"type": "VERT"}, "depress": "scene.tool_settings.mesh_select_mode[0]", "when": "object and object.mode == 'EDIT' and object.type == 'MESH'"},
      {"kind": "operator", "operator": "mesh.select_mode", "text": "Edge", "icon": "EDGESEL", "props": {"type": "EDGE"}, "depress": "scene.tool_settings.mesh_select_mode[1]", "when": "object and object.mode == 'EDIT' and object.type == 'MESH'"},
      {"kind": "operator", "operator": "mesh.select_mode", "text": "Face", "icon": "FACESEL", "props": {"type": "FACE"}, "depress": "scene.tool_settings.mesh_select_mode[2]", "when": "object and object.mode == 'EDIT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Mesh Options", "icon": "DOWNARROW_HLT", "props": {"name": "VIEW3D_PT_tools_meshedit_options", "keep_open": true}, "when": "object and object.mode == 'EDIT' and object.type == 'MESH'"},
      {"kind": "operator", "operator": "grease_pencil.set_selection_mode", "text": "Point", "icon": "GP_SELECT_POINTS", "props": {"mode": "POINT"}, "depress": "scene.tool_settings.gpencil_selectmode_edit == 'POINT'", "when": "object and object.mode == 'EDIT' and object.type == 'GREASEPENCIL'"},
      {"kind": "operator", "operator": "grease_pencil.set_selection_mode", "text": "Stroke", "icon": "GP_SELECT_STROKES", "props": {"mode": "STROKE"}, "depress": "scene.tool_settings.gpencil_selectmode_edit == 'STROKE'", "when": "object and object.mode == 'EDIT' and object.type == 'GREASEPENCIL'"},
      {"kind": "operator", "operator": "grease_pencil.set_selection_mode", "text": "Segment", "icon": "GP_SELECT_BETWEEN_STROKES", "props": {"mode": "SEGMENT"}, "depress": "scene.tool_settings.gpencil_selectmode_edit == 'SEGMENT'", "when": "object and object.mode == 'EDIT' and object.type == 'GREASEPENCIL'"},
      {"prop": "tool_settings.sculpt.unified_paint_settings.size", "text": "Radius", "slider": false, "when": "object and object.mode == 'SCULPT' and object.type == 'MESH' and (not tool_settings.sculpt.brush or tool_settings.sculpt.brush.use_unified_size)"},
      {"prop": "tool_settings.sculpt.brush.size", "text": "Radius", "slider": false, "when": "object and object.mode == 'SCULPT' and object.type == 'MESH' and tool_settings.sculpt.brush and not tool_settings.sculpt.brush.use_unified_size"},
      {"prop": "tool_settings.sculpt.unified_paint_settings.strength", "text": "Strength", "slider": true, "when": "object and object.mode == 'SCULPT' and object.type == 'MESH' and (not tool_settings.sculpt.brush or tool_settings.sculpt.brush.use_unified_strength)"},
      {"prop": "tool_settings.sculpt.brush.strength", "text": "Strength", "slider": true, "when": "object and object.mode == 'SCULPT' and object.type == 'MESH' and tool_settings.sculpt.brush and not tool_settings.sculpt.brush.use_unified_strength"},
      {"prop": "tool_settings.vertex_paint.unified_paint_settings.size", "text": "Radius", "slider": false, "when": "object and object.mode == 'VERTEX_PAINT' and object.type == 'MESH' and (not tool_settings.vertex_paint.brush or tool_settings.vertex_paint.brush.use_unified_size)"},
      {"prop": "tool_settings.vertex_paint.brush.size", "text": "Radius", "slider": false, "when": "object and object.mode == 'VERTEX_PAINT' and object.type == 'MESH' and tool_settings.vertex_paint.brush and not tool_settings.vertex_paint.brush.use_unified_size"},
      {"prop": "tool_settings.vertex_paint.unified_paint_settings.strength", "text": "Strength", "slider": true, "when": "object and object.mode == 'VERTEX_PAINT' and object.type == 'MESH' and (not tool_settings.vertex_paint.brush or tool_settings.vertex_paint.brush.use_unified_strength)"},
      {"prop": "tool_settings.vertex_paint.brush.strength", "text": "Strength", "slider": true, "when": "object and object.mode == 'VERTEX_PAINT' and object.type == 'MESH' and tool_settings.vertex_paint.brush and not tool_settings.vertex_paint.brush.use_unified_strength"},
      {"prop": "tool_settings.weight_paint.unified_paint_settings.size", "text": "Radius", "slider": false, "when": "object and object.mode == 'WEIGHT_PAINT' and object.type == 'MESH' and (not tool_settings.weight_paint.brush or tool_settings.weight_paint.brush.use_unified_size)"},
      {"prop": "tool_settings.weight_paint.brush.size", "text": "Radius", "slider": false, "when": "object and object.mode == 'WEIGHT_PAINT' and object.type == 'MESH' and tool_settings.weight_paint.brush and not tool_settings.weight_paint.brush.use_unified_size"},
      {"prop": "tool_settings.weight_paint.unified_paint_settings.strength", "text": "Strength", "slider": true, "when": "object and object.mode == 'WEIGHT_PAINT' and object.type == 'MESH' and (not tool_settings.weight_paint.brush or tool_settings.weight_paint.brush.use_unified_strength)"},
      {"prop": "tool_settings.weight_paint.brush.strength", "text": "Strength", "slider": true, "when": "object and object.mode == 'WEIGHT_PAINT' and object.type == 'MESH' and tool_settings.weight_paint.brush and not tool_settings.weight_paint.brush.use_unified_strength"},
      {"prop": "tool_settings.image_paint.unified_paint_settings.size", "text": "Radius", "slider": false, "when": "object and object.mode == 'TEXTURE_PAINT' and (not tool_settings.image_paint.brush or tool_settings.image_paint.brush.use_unified_size)"},
      {"prop": "tool_settings.image_paint.brush.size", "text": "Radius", "slider": false, "when": "object and object.mode == 'TEXTURE_PAINT' and tool_settings.image_paint.brush and not tool_settings.image_paint.brush.use_unified_size"},
      {"prop": "tool_settings.image_paint.unified_paint_settings.strength", "text": "Strength", "slider": true, "when": "object and object.mode == 'TEXTURE_PAINT' and (not tool_settings.image_paint.brush or tool_settings.image_paint.brush.use_unified_strength)"},
      {"prop": "tool_settings.image_paint.brush.strength", "text": "Strength", "slider": true, "when": "object and object.mode == 'TEXTURE_PAINT' and tool_settings.image_paint.brush and not tool_settings.image_paint.brush.use_unified_strength"},
      {"prop": "tool_settings.curves_sculpt.unified_paint_settings.size", "text": "Radius", "slider": false, "when": "object and object.type == 'CURVES' and object.mode == 'SCULPT_CURVES' and (not tool_settings.curves_sculpt.brush or tool_settings.curves_sculpt.brush.use_unified_size)"},
      {"prop": "tool_settings.curves_sculpt.brush.size", "text": "Radius", "slider": false, "when": "object and object.type == 'CURVES' and object.mode == 'SCULPT_CURVES' and tool_settings.curves_sculpt.brush and not tool_settings.curves_sculpt.brush.use_unified_size"},
      {"prop": "tool_settings.curves_sculpt.unified_paint_settings.strength", "text": "Strength", "slider": true, "when": "object and object.type == 'CURVES' and object.mode == 'SCULPT_CURVES' and (not tool_settings.curves_sculpt.brush or tool_settings.curves_sculpt.brush.use_unified_strength)"},
      {"prop": "tool_settings.curves_sculpt.brush.strength", "text": "Strength", "slider": true, "when": "object and object.type == 'CURVES' and object.mode == 'SCULPT_CURVES' and tool_settings.curves_sculpt.brush and not tool_settings.curves_sculpt.brush.use_unified_strength"},
      {"prop": "tool_settings.gpencil_paint.unified_paint_settings.size", "text": "Radius", "slider": false, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'PAINT_GREASE_PENCIL' and (not tool_settings.gpencil_paint.brush or tool_settings.gpencil_paint.brush.use_unified_size)"},
      {"prop": "tool_settings.gpencil_paint.brush.size", "text": "Radius", "slider": false, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'PAINT_GREASE_PENCIL' and tool_settings.gpencil_paint.brush and not tool_settings.gpencil_paint.brush.use_unified_size"},
      {"prop": "tool_settings.gpencil_paint.unified_paint_settings.strength", "text": "Strength", "slider": true, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'PAINT_GREASE_PENCIL' and (not tool_settings.gpencil_paint.brush or tool_settings.gpencil_paint.brush.use_unified_strength)"},
      {"prop": "tool_settings.gpencil_paint.brush.strength", "text": "Strength", "slider": true, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'PAINT_GREASE_PENCIL' and tool_settings.gpencil_paint.brush and not tool_settings.gpencil_paint.brush.use_unified_strength"},
      {"prop": "tool_settings.gpencil_sculpt_paint.unified_paint_settings.size", "text": "Radius", "slider": false, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'SCULPT_GREASE_PENCIL' and (not tool_settings.gpencil_sculpt_paint.brush or tool_settings.gpencil_sculpt_paint.brush.use_unified_size)"},
      {"prop": "tool_settings.gpencil_sculpt_paint.brush.size", "text": "Radius", "slider": false, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'SCULPT_GREASE_PENCIL' and tool_settings.gpencil_sculpt_paint.brush and not tool_settings.gpencil_sculpt_paint.brush.use_unified_size"},
      {"prop": "tool_settings.gpencil_sculpt_paint.unified_paint_settings.strength", "text": "Strength", "slider": true, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'SCULPT_GREASE_PENCIL' and (not tool_settings.gpencil_sculpt_paint.brush or tool_settings.gpencil_sculpt_paint.brush.use_unified_strength)"},
      {"prop": "tool_settings.gpencil_sculpt_paint.brush.strength", "text": "Strength", "slider": true, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'SCULPT_GREASE_PENCIL' and tool_settings.gpencil_sculpt_paint.brush and not tool_settings.gpencil_sculpt_paint.brush.use_unified_strength"},
      {"prop": "tool_settings.gpencil_weight_paint.unified_paint_settings.size", "text": "Radius", "slider": false, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'WEIGHT_GREASE_PENCIL' and (not tool_settings.gpencil_weight_paint.brush or tool_settings.gpencil_weight_paint.brush.use_unified_size)"},
      {"prop": "tool_settings.gpencil_weight_paint.brush.size", "text": "Radius", "slider": false, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'WEIGHT_GREASE_PENCIL' and tool_settings.gpencil_weight_paint.brush and not tool_settings.gpencil_weight_paint.brush.use_unified_size"},
      {"prop": "tool_settings.gpencil_weight_paint.unified_paint_settings.strength", "text": "Strength", "slider": true, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'WEIGHT_GREASE_PENCIL' and (not tool_settings.gpencil_weight_paint.brush or tool_settings.gpencil_weight_paint.brush.use_unified_strength)"},
      {"prop": "tool_settings.gpencil_weight_paint.brush.strength", "text": "Strength", "slider": true, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'WEIGHT_GREASE_PENCIL' and tool_settings.gpencil_weight_paint.brush and not tool_settings.gpencil_weight_paint.brush.use_unified_strength"},
      {"prop": "tool_settings.gpencil_vertex_paint.unified_paint_settings.size", "text": "Radius", "slider": false, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'VERTEX_GREASE_PENCIL' and (not tool_settings.gpencil_vertex_paint.brush or tool_settings.gpencil_vertex_paint.brush.use_unified_size)"},
      {"prop": "tool_settings.gpencil_vertex_paint.brush.size", "text": "Radius", "slider": false, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'VERTEX_GREASE_PENCIL' and tool_settings.gpencil_vertex_paint.brush and not tool_settings.gpencil_vertex_paint.brush.use_unified_size"},
      {"prop": "tool_settings.gpencil_vertex_paint.unified_paint_settings.strength", "text": "Strength", "slider": true, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'VERTEX_GREASE_PENCIL' and (not tool_settings.gpencil_vertex_paint.brush or tool_settings.gpencil_vertex_paint.brush.use_unified_strength)"},
      {"prop": "tool_settings.gpencil_vertex_paint.brush.strength", "text": "Strength", "slider": true, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'VERTEX_GREASE_PENCIL' and tool_settings.gpencil_vertex_paint.brush and not tool_settings.gpencil_vertex_paint.brush.use_unified_strength"},
      {"prop": "tool_settings.sculpt.brush.hardness", "text": "Hardness", "slider": true, "when": "object and object.mode == 'SCULPT' and object.type == 'MESH' and tool_settings.sculpt.brush"}
    ]},
    {"id": "mode_opts", "hide_header": true, "rows": [
      {"operator": "wm.call_panel", "text": "Color Attributes", "icon": "GROUP_VCOL", "props": {"name": "VIEW3D_PT_slots_color_attributes", "keep_open": true}, "when": "object and object.mode == 'SCULPT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Sculpt Snapping", "icon": "SNAP_INCREMENT", "props": {"name": "VIEW3D_PT_sculpt_snapping", "keep_open": true}, "when": "object and object.mode == 'SCULPT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Auto-Masking", "icon": "MOD_MASK", "props": {"name": "VIEW3D_PT_mesh_paint_automasking", "keep_open": true}, "when": "object and object.mode == 'SCULPT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Dyntopo", "icon": "MESH_ICOSPHERE", "props": {"name": "VIEW3D_PT_sculpt_dyntopo", "keep_open": true}, "when": "object and object.mode == 'SCULPT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Remesh", "icon": "MOD_REMESH", "props": {"name": "VIEW3D_PT_sculpt_voxel_remesh", "keep_open": true}, "when": "object and object.mode == 'SCULPT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Sculpt Options", "icon": "OPTIONS", "props": {"name": "VIEW3D_PT_sculpt_options", "keep_open": true}, "when": "object and object.mode == 'SCULPT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Color Attributes", "icon": "GROUP_VCOL", "props": {"name": "VIEW3D_PT_slots_color_attributes", "keep_open": true}, "when": "object and object.mode == 'VERTEX_PAINT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Auto-Masking", "icon": "MOD_MASK", "props": {"name": "VIEW3D_PT_mesh_paint_automasking", "keep_open": true}, "when": "object and object.mode == 'VERTEX_PAINT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Symmetry", "icon": "MOD_MIRROR", "props": {"name": "VIEW3D_PT_tools_vertexpaint_symmetry_for_topbar", "keep_open": true}, "when": "object and object.mode == 'VERTEX_PAINT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Vertex Groups", "icon": "GROUP_VERTEX", "props": {"name": "VIEW3D_PT_slots_vertex_groups", "keep_open": true}, "when": "object and object.mode == 'WEIGHT_PAINT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Sculpt Snapping", "icon": "SNAP_INCREMENT", "props": {"name": "VIEW3D_PT_sculpt_snapping", "keep_open": true}, "when": "object and object.mode == 'WEIGHT_PAINT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Auto-Masking", "icon": "MOD_MASK", "props": {"name": "VIEW3D_PT_mesh_paint_automasking", "keep_open": true}, "when": "object and object.mode == 'WEIGHT_PAINT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Symmetry", "icon": "MOD_MIRROR", "props": {"name": "VIEW3D_PT_tools_weightpaint_symmetry_for_topbar", "keep_open": true}, "when": "object and object.mode == 'WEIGHT_PAINT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Weight Paint Options", "icon": "OPTIONS", "props": {"name": "VIEW3D_PT_tools_weightpaint_options", "keep_open": true}, "when": "object and object.mode == 'WEIGHT_PAINT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Texture Slots", "icon": "IMAGE_DATA", "props": {"name": "VIEW3D_PT_slots_projectpaint", "keep_open": true}, "when": "object and object.mode == 'TEXTURE_PAINT'"},
      {"operator": "wm.call_panel", "text": "Texture Masking", "icon": "MOD_MASK", "props": {"name": "VIEW3D_PT_mask", "keep_open": true}, "when": "object and object.mode == 'TEXTURE_PAINT'"},
      {"operator": "wm.call_panel", "text": "Symmetry", "icon": "MOD_MIRROR", "props": {"name": "VIEW3D_PT_tools_imagepaint_symmetry_for_topbar", "keep_open": true}, "when": "object and object.mode == 'TEXTURE_PAINT'"},
      {"operator": "wm.call_panel", "text": "Texture Paint Options", "icon": "OPTIONS", "props": {"name": "VIEW3D_PT_tools_imagepaint_options", "keep_open": true}, "when": "object and object.mode == 'TEXTURE_PAINT'"},
      {"operator": "wm.call_panel", "text": "Stroke Placement", "icon": "OBJECT_ORIGIN", "props": {"name": "VIEW3D_PT_grease_pencil_origin", "keep_open": true}, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'PAINT_GREASE_PENCIL'"},
      {"operator": "wm.call_panel", "text": "Drawing Plane", "icon": "VIEW_ORTHO", "props": {"name": "VIEW3D_PT_grease_pencil_lock", "keep_open": true}, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'PAINT_GREASE_PENCIL'"},
      {"operator": "wm.call_panel", "text": "Layers", "icon": "RENDERLAYERS", "props": {"name": "TOPBAR_PT_grease_pencil_layers", "keep_open": true}, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'PAINT_GREASE_PENCIL'"},
      {"operator": "wm.call_panel", "text": "Guides", "icon": "GRID", "props": {"name": "VIEW3D_PT_grease_pencil_guide", "keep_open": true}, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'PAINT_GREASE_PENCIL'"},
      {"operator": "wm.call_panel", "text": "Drawing Plane", "icon": "VIEW_ORTHO", "props": {"name": "VIEW3D_PT_grease_pencil_lock", "keep_open": true}, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'SCULPT_GREASE_PENCIL'"},
      {"operator": "wm.call_panel", "text": "Layers", "icon": "RENDERLAYERS", "props": {"name": "TOPBAR_PT_grease_pencil_layers", "keep_open": true}, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'SCULPT_GREASE_PENCIL'"},
      {"operator": "wm.call_panel", "text": "Auto-Masking", "icon": "MOD_MASK", "props": {"name": "VIEW3D_PT_grease_pencil_sculpt_automasking", "keep_open": true}, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'SCULPT_GREASE_PENCIL'"},
      {"operator": "wm.call_panel", "text": "Vertex Groups", "icon": "GROUP_VERTEX", "props": {"name": "VIEW3D_PT_slots_vertex_groups", "keep_open": true}, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'WEIGHT_GREASE_PENCIL'"},
      {"operator": "wm.call_panel", "text": "Layers", "icon": "RENDERLAYERS", "props": {"name": "TOPBAR_PT_grease_pencil_layers", "keep_open": true}, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'WEIGHT_GREASE_PENCIL'"},
      {"operator": "wm.call_panel", "text": "Layers", "icon": "RENDERLAYERS", "props": {"name": "TOPBAR_PT_grease_pencil_layers", "keep_open": true}, "when": "object and object.type == 'GREASEPENCIL' and object.mode == 'VERTEX_GREASE_PENCIL'"}
    ]},
    {"id": "transform", "hide_header": true, "rows": [
      {"prop": "transform_orientation_slots[0].type", "text": "Transform Orientation", "when": "not object or object.mode in {'OBJECT', 'EDIT', 'POSE'}"},
      {"prop": "tool_settings.transform_pivot_point", "text": "Pivot Point", "when": "not object or object.mode in {'OBJECT', 'EDIT', 'POSE'}"},
      {"prop": "tool_settings.use_snap", "text": "Snap", "icon": "SNAP_OFF", "when": "not object or object.mode in {'OBJECT', 'EDIT', 'POSE', 'PARTICLE_EDIT'}"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "VIEW3D_PT_snapping", "keep_open": true}, "when": "not object or object.mode in {'OBJECT', 'EDIT', 'POSE', 'PARTICLE_EDIT'}"},
      {"prop": "tool_settings.use_proportional_edit_objects", "text": "Proportional Editing", "icon": "PROP_OFF", "when": "not object or object.mode == 'OBJECT'"},
      {"prop": "tool_settings.use_proportional_edit", "text": "Proportional Editing", "icon": "PROP_OFF", "when": "object and object.mode in {'EDIT', 'PARTICLE_EDIT'} and object.type != 'ARMATURE'"},
      {"prop": "tool_settings.proportional_edit_falloff", "text": "@hold", "when": "not object or object.mode in {'OBJECT', 'PARTICLE_EDIT'} or (object.mode == 'EDIT' and object.type != 'ARMATURE')"}
    ]},
    {"id": "view", "hide_header": true, "rows": [
      {"operator": "wm.call_panel", "text": "Selectability & Visibility", "icon": "HIDE_OFF", "props": {"name": "VIEW3D_PT_object_type_visibility", "keep_open": true}},
      {"prop": "space.show_gizmo", "text": "Show Gizmo", "icon": "GIZMO"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "VIEW3D_PT_gizmo_display", "keep_open": true}},
      {"prop": "space.overlay.show_overlays", "text": "Show Overlays", "icon": "OVERLAY"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "VIEW3D_PT_overlay", "keep_open": true}},
      {"operator": "wm.call_panel", "text": "Mode Overlays", "icon": "EDITMODE_HLT", "props": {"name": "VIEW3D_PT_overlay_edit_mesh", "keep_open": true}, "when": "object and object.mode == 'EDIT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Mode Overlays", "icon": "EDITMODE_HLT", "props": {"name": "VIEW3D_PT_overlay_edit_curve", "keep_open": true}, "when": "object and object.mode == 'EDIT' and object.type in {'CURVE', 'SURFACE'}"},
      {"operator": "wm.call_panel", "text": "Mode Overlays", "icon": "EDITMODE_HLT", "props": {"name": "VIEW3D_PT_overlay_edit_curves", "keep_open": true}, "when": "object and object.mode == 'EDIT' and object.type == 'CURVES'"},
      {"operator": "wm.call_panel", "text": "Mode Overlays", "icon": "SCULPTMODE_HLT", "props": {"name": "VIEW3D_PT_overlay_sculpt", "keep_open": true}, "when": "object and object.mode == 'SCULPT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Mode Overlays", "icon": "SCULPTMODE_HLT", "props": {"name": "VIEW3D_PT_overlay_sculpt_curves", "keep_open": true}, "when": "object and object.type == 'CURVES' and object.mode == 'SCULPT_CURVES'"},
      {"operator": "wm.call_panel", "text": "Mode Overlays", "icon": "WPAINT_HLT", "props": {"name": "VIEW3D_PT_overlay_weight_paint", "keep_open": true}, "when": "object and object.mode == 'WEIGHT_PAINT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Mode Overlays", "icon": "TPAINT_HLT", "props": {"name": "VIEW3D_PT_overlay_texture_paint", "keep_open": true}, "when": "object and object.mode == 'TEXTURE_PAINT'"},
      {"operator": "wm.call_panel", "text": "Mode Overlays", "icon": "VPAINT_HLT", "props": {"name": "VIEW3D_PT_overlay_vertex_paint", "keep_open": true}, "when": "object and object.mode == 'VERTEX_PAINT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "Mode Overlays", "icon": "POSE_HLT", "props": {"name": "VIEW3D_PT_overlay_bones", "keep_open": true}, "when": "object and object.mode == 'POSE'"},
      {"operator": "wm.call_panel", "text": "Mode Overlays", "icon": "OUTLINER_DATA_GREASEPENCIL", "props": {"name": "VIEW3D_PT_overlay_grease_pencil_options", "keep_open": true}, "when": "object and object.type == 'GREASEPENCIL' and object.mode != 'OBJECT'"},
      {"kind": "operator", "operator": "view3d.toggle_xray", "text": "Toggle X-Ray", "icon": "XRAY", "depress": "(space.shading.type == 'WIREFRAME' and space.shading.show_xray_wireframe) or (space.shading.type != 'WIREFRAME' and space.shading.show_xray)"},
      {"prop": "space.shading.type", "text": "Shading"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "VIEW3D_PT_shading", "keep_open": true}}
    ]},
    {"id": "undo", "hide_header": true, "rows": [
      {"operator": "ed.undo", "text": "Undo", "icon": "LOOP_BACK"},
      {"operator": "ed.redo", "text": "Redo", "icon": "LOOP_FORWARDS"}
    ]},
    {"id": "right_top", "hide_header": true, "rows": [
      {"kind": "operator", "operator": "wm.context_toggle", "text": "Symmetry", "icon": "MOD_MIRROR", "props": {"data_path": "'@symmetry_tap'"}, "depress": "object.data.use_mirror_x or object.data.use_mirror_y or object.data.use_mirror_z", "when": "object and object.mode == 'SCULPT' and object.type == 'MESH'"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "VIEW3D_PT_sculpt_symmetry_for_topbar", "keep_open": true}, "when": "object and object.mode == 'SCULPT' and object.type == 'MESH'"}
    ]}
  ]
})JSON";

/* Other main editors' headers (the iPad's described headers, `sharit_header.mm` and
 * `sharit_header_builtin.cc`, in the Android header's own row forms): the 3D view's description
 * with its middle groups (mode, mode_group, mode_opts, transform, view) replaced by the editor's,
 * the top row, undo and the right column kept. Always five sections, in this order (the Java
 * layout places a group by its index). */
static const char *k_middle_image = R"JSON(
    {"id": "mode", "hide_header": true, "rows": [
      {"prop": "space.ui_mode", "text": "Mode", "when": "space.mode != 'UV'"},
      {"menu": "IMAGE_MT_editor_menus", "text": "View, Image, UV", "icon": "COLLAPSEMENU"}
    ]},
    {"id": "mode_group", "hide_header": true, "rows": [
      {"prop": "tool_settings.use_uv_select_sync", "text": "UV Sync Selection", "icon": "UV_SYNC_SELECT", "when": "space.show_uvedit"},
      {"kind": "operator", "operator": "uv.select_mode", "text": "Vertex", "icon": "UV_VERTEXSEL", "props": {"type": "VERTEX"}, "depress": "tool_settings.uv_select_mode == 'VERTEX'", "when": "space.show_uvedit and not tool_settings.use_uv_select_sync"},
      {"kind": "operator", "operator": "uv.select_mode", "text": "Edge", "icon": "UV_EDGESEL", "props": {"type": "EDGE"}, "depress": "tool_settings.uv_select_mode == 'EDGE'", "when": "space.show_uvedit and not tool_settings.use_uv_select_sync"},
      {"kind": "operator", "operator": "uv.select_mode", "text": "Face", "icon": "UV_FACESEL", "props": {"type": "FACE"}, "depress": "tool_settings.uv_select_mode == 'FACE'", "when": "space.show_uvedit and not tool_settings.use_uv_select_sync"},
      {"kind": "operator", "operator": "mesh.select_mode", "text": "Vertex", "icon": "VERTEXSEL", "props": {"type": "VERT"}, "depress": "tool_settings.mesh_select_mode[0]", "when": "space.show_uvedit and tool_settings.use_uv_select_sync"},
      {"kind": "operator", "operator": "mesh.select_mode", "text": "Edge", "icon": "EDGESEL", "props": {"type": "EDGE"}, "depress": "tool_settings.mesh_select_mode[1]", "when": "space.show_uvedit and tool_settings.use_uv_select_sync"},
      {"kind": "operator", "operator": "mesh.select_mode", "text": "Face", "icon": "FACESEL", "props": {"type": "FACE"}, "depress": "tool_settings.mesh_select_mode[2]", "when": "space.show_uvedit and tool_settings.use_uv_select_sync"},
      {"prop": "tool_settings.use_uv_select_island", "text": "Island Selection", "icon": "UV_ISLANDSEL", "when": "space.show_uvedit"}
    ]},
    {"id": "mode_opts", "hide_header": true, "rows": [
      {"prop": "space.image", "text": "Image", "icon": "IMAGE_DATA"},
      {"operator": "image.new", "text": "New Image", "icon": "ADD"},
      {"operator": "image.open", "text": "Open Image", "icon": "FILE_FOLDER"},
      {"prop": "space.use_image_pin", "text": "Pin", "icon": "PINNED", "when": "not space.show_render"}
    ]},
    {"id": "transform", "hide_header": true, "rows": [
      {"prop": "space.pivot_point", "text": "Pivot Point", "when": "space.show_uvedit or space.show_maskedit"},
      {"prop": "tool_settings.use_snap_uv", "text": "Snap", "icon": "SNAP_OFF", "when": "space.show_uvedit"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "IMAGE_PT_snapping", "keep_open": true}, "when": "space.show_uvedit"},
      {"prop": "tool_settings.use_proportional_edit", "text": "Proportional Editing", "icon": "PROP_OFF", "when": "space.show_uvedit"},
      {"prop": "tool_settings.proportional_edit_falloff", "text": "@hold", "when": "space.show_uvedit"}
    ]},
    {"id": "view", "hide_header": true, "rows": [
      {"prop": "space.show_gizmo", "text": "Show Gizmo", "icon": "GIZMO"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "IMAGE_PT_gizmo_display", "keep_open": true}},
      {"prop": "space.overlay.show_overlays", "text": "Show Overlays", "icon": "OVERLAY"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "IMAGE_PT_overlay", "keep_open": true}},
      {"prop": "space.display_channels", "text": "Display Channels"}
    ]},
)JSON";

static const char *k_playback_rows = R"JSON(
      {"prop": "tool_settings.use_keyframe_insert_auto", "text": "Auto Keying", "icon": "RECORD_OFF"},
      {"operator": "screen.frame_jump", "text": "Jump to Start", "icon": "REW", "props": {"end": false}},
      {"operator": "screen.keyframe_jump", "text": "Previous Keyframe", "icon": "PREV_KEYFRAME", "props": {"next": false}},
      {"operator": "screen.animation_play", "text": "Play Backwards", "icon": "PLAY_REVERSE", "props": {"reverse": true}},
      {"operator": "screen.animation_play", "text": "Play", "icon": "PLAY"},
      {"operator": "screen.keyframe_jump", "text": "Next Keyframe", "icon": "NEXT_KEYFRAME", "props": {"next": true}},
      {"operator": "screen.frame_jump", "text": "Jump to End", "icon": "FF", "props": {"end": true}}
)JSON";

static const char *k_middle_dopesheet = R"JSON(
    {"id": "mode", "hide_header": true, "rows": [
      {"prop": "space.ui_mode", "text": "Mode", "when": "space.mode != 'TIMELINE'"},
      {"menu": "DOPESHEET_MT_editor_menus", "text": "View, Select, Marker, Channel, Key", "icon": "COLLAPSEMENU"}
    ]},
    {"id": "mode_group", "hide_header": true, "rows": [
@PLAYBACK@,
      {"prop": "frame_current", "text": "Frame", "slider": false}
    ]},
    {"id": "mode_opts", "hide_header": true, "rows": [
      {"prop": "use_preview_range", "text": "Preview Range", "icon": "PREVIEW_RANGE"},
      {"prop": "frame_start", "text": "Start", "slider": false, "when": "not use_preview_range"},
      {"prop": "frame_end", "text": "End", "slider": false, "when": "not use_preview_range"},
      {"prop": "frame_preview_start", "text": "Start", "slider": false, "when": "use_preview_range"},
      {"prop": "frame_preview_end", "text": "End", "slider": false, "when": "use_preview_range"}
    ]},
    {"id": "transform", "hide_header": true, "rows": [
      {"prop": "tool_settings.use_snap_anim", "text": "Snap", "icon": "SNAP_OFF"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "DOPESHEET_PT_snapping", "keep_open": true}},
      {"prop": "tool_settings.use_proportional_action", "text": "Proportional Editing", "icon": "PROP_OFF", "when": "space.mode != 'TIMELINE'"},
      {"prop": "tool_settings.proportional_edit_falloff", "text": "@hold", "when": "space.mode != 'TIMELINE'"}
    ]},
    {"id": "view", "hide_header": true, "rows": [
      {"prop": "space.dopesheet.show_only_selected", "text": "Only Show Selected", "icon": "RESTRICT_SELECT_OFF", "when": "space.mode != 'TIMELINE'"},
      {"prop": "space.dopesheet.show_hidden", "text": "Show Hidden", "icon": "OBJECT_HIDDEN", "when": "space.mode != 'TIMELINE'"},
      {"operator": "wm.call_panel", "text": "Filters", "icon": "FILTER", "props": {"name": "DOPESHEET_PT_filters", "keep_open": true}, "when": "space.mode != 'TIMELINE'"},
      {"prop": "space.show_overlays", "text": "Show Overlays", "icon": "OVERLAY"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "DOPESHEET_PT_overlay", "keep_open": true}}
    ]},
)JSON";

static const char *k_middle_graph = R"JSON(
    {"id": "mode", "hide_header": true, "rows": [
      {"prop": "space.mode", "text": "Mode"},
      {"menu": "GRAPH_MT_editor_menus", "text": "View, Select, Marker, Channel, Key", "icon": "COLLAPSEMENU"}
    ]},
    {"id": "mode_group", "hide_header": true, "rows": [
@PLAYBACK@
    ]},
    {"id": "mode_opts", "hide_header": true, "rows": [
      {"prop": "space.use_normalization", "text": "Normalize", "icon": "NORMALIZE_FCURVES"},
      {"prop": "space.use_auto_normalization", "text": "Auto", "when": "space.use_normalization"}
    ]},
    {"id": "transform", "hide_header": true, "rows": [
      {"prop": "space.pivot_point", "text": "Pivot Point"},
      {"prop": "tool_settings.use_snap_anim", "text": "Snap", "icon": "SNAP_OFF"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "GRAPH_PT_snapping", "keep_open": true}},
      {"prop": "tool_settings.use_proportional_fcurve", "text": "Proportional Editing", "icon": "PROP_OFF"},
      {"prop": "tool_settings.proportional_edit_falloff", "text": "@hold"}
    ]},
    {"id": "view", "hide_header": true, "rows": [
      {"prop": "space.dopesheet.show_only_selected", "text": "Only Show Selected", "icon": "RESTRICT_SELECT_OFF"},
      {"prop": "space.dopesheet.show_hidden", "text": "Show Hidden", "icon": "OBJECT_HIDDEN"},
      {"operator": "wm.call_panel", "text": "Filters", "icon": "FILTER", "props": {"name": "GRAPH_PT_filters", "keep_open": true}}
    ]},
)JSON";

static const char *k_middle_nla = R"JSON(
    {"id": "mode", "hide_header": true, "rows": [
      {"menu": "NLA_MT_editor_menus", "text": "View, Select, Marker, Add, Track, Strip", "icon": "COLLAPSEMENU"}
    ]},
    {"id": "mode_group", "hide_header": true, "rows": [
@PLAYBACK@
    ]},
    {"id": "mode_opts", "hide_header": true, "rows": [
    ]},
    {"id": "transform", "hide_header": true, "rows": [
      {"prop": "tool_settings.use_snap_anim", "text": "Snap", "icon": "SNAP_OFF"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "NLA_PT_snapping", "keep_open": true}}
    ]},
    {"id": "view", "hide_header": true, "rows": [
      {"prop": "space.dopesheet.show_only_selected", "text": "Only Show Selected", "icon": "RESTRICT_SELECT_OFF"},
      {"prop": "space.dopesheet.show_hidden", "text": "Show Hidden", "icon": "OBJECT_HIDDEN"},
      {"operator": "wm.call_panel", "text": "Filters", "icon": "FILTER", "props": {"name": "NLA_PT_filters", "keep_open": true}}
    ]},
)JSON";

static const char *k_middle_node = R"JSON(
    {"id": "mode", "hide_header": true, "rows": [
      {"prop": "space.tree_type", "text": "Node Tree Type"},
      {"menu": "NODE_MT_editor_menus", "text": "View, Select, Add, Node", "icon": "COLLAPSEMENU"}
    ]},
    {"id": "mode_group", "hide_header": true, "rows": [
      {"prop": "space.shader_type", "text": "Shader Type", "when": "space.tree_type == 'ShaderNodeTree'"},
      {"prop": "space.texture_type", "text": "Texture Type", "when": "space.tree_type == 'TextureNodeTree'"},
      {"prop": "space.geometry_nodes_type", "text": "Geometry Nodes Type", "when": "space.tree_type == 'GeometryNodeTree'"}
    ]},
    {"id": "mode_opts", "hide_header": true, "rows": [
      {"prop": "object.active_material", "text": "Material", "icon": "MATERIAL", "when": "space.tree_type == 'ShaderNodeTree' and space.shader_type == 'OBJECT' and object"},
      {"prop": "world", "text": "World", "icon": "WORLD", "when": "space.tree_type == 'ShaderNodeTree' and space.shader_type == 'WORLD'"},
      {"prop": "space.node_tree", "text": "Node Tree", "icon": "NODETREE", "when": "space.tree_type != 'ShaderNodeTree'"},
      {"prop": "space.pin", "text": "Pin", "icon": "PINNED"}
    ]},
    {"id": "transform", "hide_header": true, "rows": [
      {"prop": "tool_settings.use_snap_node", "text": "Snap", "icon": "SNAP_OFF"}
    ]},
    {"id": "view", "hide_header": true, "rows": [
      {"prop": "space.show_gizmo", "text": "Show Gizmo", "icon": "GIZMO"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "NODE_PT_gizmo_display", "keep_open": true}},
      {"prop": "space.overlay.show_overlays", "text": "Show Overlays", "icon": "OVERLAY"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "NODE_PT_overlay", "keep_open": true}}
    ]},
)JSON";

static const char *k_middle_sequencer = R"JSON(
    {"id": "mode", "hide_header": true, "rows": [
      {"prop": "space.view_type", "text": "View Type"},
      {"menu": "SEQUENCER_MT_editor_menus", "text": "View, Select, Marker, Add, Strip", "icon": "COLLAPSEMENU"}
    ]},
    {"id": "mode_group", "hide_header": true, "rows": [
@PLAYBACK@
    ]},
    {"id": "mode_opts", "hide_header": true, "rows": [
      {"prop": "space.display_mode", "text": "Display Mode", "when": "space.view_type != 'SEQUENCER'"},
      {"prop": "space.preview_channels", "text": "Channels", "when": "space.view_type != 'SEQUENCER'"}
    ]},
    {"id": "transform", "hide_header": true, "rows": [
      {"prop": "tool_settings.use_snap_sequencer", "text": "Snap", "icon": "SNAP_OFF"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "SEQUENCER_PT_snapping", "keep_open": true}}
    ]},
    {"id": "view", "hide_header": true, "rows": [
      {"prop": "space.show_gizmo", "text": "Show Gizmo", "icon": "GIZMO", "when": "space.view_type != 'SEQUENCER'"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "SEQUENCER_PT_gizmo_display", "keep_open": true}, "when": "space.view_type != 'SEQUENCER'"},
      {"prop": "space.show_overlays", "text": "Show Overlays", "icon": "OVERLAY"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "SEQUENCER_PT_overlay", "keep_open": true}}
    ]},
)JSON";

static const char *k_middle_clip = R"JSON(
    {"id": "mode", "hide_header": true, "rows": [
      {"prop": "space.mode", "text": "Mode"},
      {"menu": "CLIP_MT_tracking_editor_menus", "text": "View, Clip, Track, Reconstruction", "icon": "COLLAPSEMENU", "when": "space.mode == 'TRACKING'"},
      {"menu": "CLIP_MT_masking_editor_menus", "text": "View, Select, Clip, Add, Mask", "icon": "COLLAPSEMENU", "when": "space.mode == 'MASK'"}
    ]},
    {"id": "mode_group", "hide_header": true, "rows": [
@PLAYBACK@
    ]},
    {"id": "mode_opts", "hide_header": true, "rows": [
      {"prop": "space.clip", "text": "Clip", "icon": "SEQUENCE"},
      {"operator": "clip.open", "text": "Open Clip", "icon": "FILE_FOLDER"},
      {"prop": "space.mask", "text": "Mask", "icon": "MOD_MASK", "when": "space.mode == 'MASK'"}
    ]},
    {"id": "transform", "hide_header": true, "rows": [
      {"prop": "space.pivot_point", "text": "Pivot Point"}
    ]},
    {"id": "view", "hide_header": true, "rows": [
      {"prop": "space.show_gizmo", "text": "Show Gizmo", "icon": "GIZMO"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "CLIP_PT_gizmo_display", "keep_open": true}},
      {"prop": "space.overlay.show_overlays", "text": "Show Overlays", "icon": "OVERLAY"},
      {"operator": "wm.call_panel", "text": "@hold", "props": {"name": "CLIP_PT_overlay", "keep_open": true}}
    ]},
)JSON";

static const char *k_middle_text = R"JSON(
    {"id": "mode", "hide_header": true, "rows": [
      {"menu": "TEXT_MT_editor_menus", "text": "View, Text, Edit, Select, Format", "icon": "COLLAPSEMENU"}
    ]},
    {"id": "mode_group", "hide_header": true, "rows": [
      {"prop": "space.text", "text": "Text", "icon": "TEXT"},
      {"operator": "text.new", "text": "New Text", "icon": "ADD"},
      {"operator": "text.open", "text": "Open Text", "icon": "FILE_FOLDER"}
    ]},
    {"id": "mode_opts", "hide_header": true, "rows": [
      {"operator": "text.run_script", "text": "Run Script", "icon": "PLAY", "when": "space.text"}
    ]},
    {"id": "transform", "hide_header": true, "rows": [
    ]},
    {"id": "view", "hide_header": true, "rows": [
      {"prop": "space.show_line_numbers", "text": "Line Numbers", "icon": "LINENUMBERS_ON"},
      {"prop": "space.show_word_wrap", "text": "Word Wrap", "icon": "WORDWRAP_ON"},
      {"prop": "space.show_syntax_highlight", "text": "Syntax Highlight", "icon": "SYNTAX_ON"}
    ]},
)JSON";

static const char *k_middle_console = R"JSON(
    {"id": "mode", "hide_header": true, "rows": [
      {"menu": "CONSOLE_MT_editor_menus", "text": "View, Console", "icon": "COLLAPSEMENU"}
    ]},
    {"id": "mode_group", "hide_header": true, "rows": []},
    {"id": "mode_opts", "hide_header": true, "rows": []},
    {"id": "transform", "hide_header": true, "rows": []},
    {"id": "view", "hide_header": true, "rows": []},
)JSON";

static const char *k_middle_info = R"JSON(
    {"id": "mode", "hide_header": true, "rows": [
      {"menu": "INFO_MT_editor_menus", "text": "View, Info", "icon": "COLLAPSEMENU"}
    ]},
    {"id": "mode_group", "hide_header": true, "rows": []},
    {"id": "mode_opts", "hide_header": true, "rows": []},
    {"id": "transform", "hide_header": true, "rows": []},
    {"id": "view", "hide_header": true, "rows": []},
)JSON";

static const char *k_middle_spreadsheet = R"JSON(
    {"id": "mode", "hide_header": true, "rows": [
      {"menu": "SPREADSHEET_MT_editor_menus", "text": "View", "icon": "COLLAPSEMENU"}
    ]},
    {"id": "mode_group", "hide_header": true, "rows": [
      {"prop": "space.object_eval_state", "text": "Evaluation"}
    ]},
    {"id": "mode_opts", "hide_header": true, "rows": [
      {"prop": "space.show_only_selected", "text": "Selected Only", "icon": "RESTRICT_SELECT_OFF"}
    ]},
    {"id": "transform", "hide_header": true, "rows": []},
    {"id": "view", "hide_header": true, "rows": []},
)JSON";

/** The middle groups of the main editor's header, or null for the 3D view's own. */
static const char *header_middle(const short spacetype)
{
  switch (spacetype) {
    case SPACE_IMAGE:
      return k_middle_image;
    case SPACE_ACTION:
      return k_middle_dopesheet;
    case SPACE_GRAPH:
      return k_middle_graph;
    case SPACE_NLA:
      return k_middle_nla;
    case SPACE_NODE:
      return k_middle_node;
    case SPACE_SEQ:
      return k_middle_sequencer;
    case SPACE_CLIP:
      return k_middle_clip;
    case SPACE_TEXT:
      return k_middle_text;
    case SPACE_CONSOLE:
      return k_middle_console;
    case SPACE_INFO:
      return k_middle_info;
    case SPACE_SPREADSHEET:
      return k_middle_spreadsheet;
    default:
      return nullptr;
  }
}

/** The window's main editor's type (the frame's main area), 0 without one. */
static short main_spacetype(bContext *C)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  wmWindow *win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  ScrArea *area = screen ? frame_main_area(screen) : nullptr;
  return area ? area->spacetype : 0;
}

/** The header's set for the main editor: the 3D view's, or the 3D view's with the editor's
 * middle (registered once per editor). */
static const char *header_set_name(const short spacetype)
{
  const char *middle = header_middle(spacetype);
  if (middle == nullptr) {
    return "android_header_view3d";
  }
  static std::map<short, std::string> names;
  auto it = names.find(spacetype);
  if (it != names.end()) {
    return it->second.c_str();
  }
  const std::string view3d = k_header_view3d;
  const size_t mode_at = view3d.find("{\"id\": \"mode\"");
  const size_t undo_at = view3d.find("{\"id\": \"undo\"");
  std::string mid = middle;
  const size_t playback = mid.find("@PLAYBACK@");
  if (playback != std::string::npos) {
    mid.replace(playback, 10, k_playback_rows);
  }
  const std::string json = view3d.substr(0, mode_at) + mid + view3d.substr(undo_at);
  const std::string name = "android_header_" + std::to_string(spacetype);
  panel_set_register(name.c_str(), json.c_str());
  return (names[spacetype] = name).c_str();
}

/** The drawer's header set for an editor: its middle groups alone (registered once). */
static const char *drawer_set_name(const short spacetype)
{
  const char *middle = header_middle(spacetype);
  if (middle == nullptr) {
    return nullptr;
  }
  static std::map<short, std::string> names;
  auto it = names.find(spacetype);
  if (it != names.end()) {
    return it->second.c_str();
  }
  std::string mid = middle;
  const size_t playback = mid.find("@PLAYBACK@");
  if (playback != std::string::npos) {
    mid.replace(playback, 10, k_playback_rows);
  }
  const size_t last = mid.find_last_of(',');
  if (last != std::string::npos) {
    mid.erase(last, 1); /* The fragment's trailing comma. */
  }
  const std::string json = "{\n  \"root\": \"scene\", \"needs\": \"\",\n  \"sections\": [" +
                           mid + "]\n}";
  const std::string name = "android_drawer_" + std::to_string(spacetype);
  panel_set_register(name.c_str(), json.c_str());
  return (names[spacetype] = name).c_str();
}

bool drawer_header_set(const short spacetype)
{
  const short st = header_middle(spacetype) != nullptr ? spacetype : short(0);
  HostState &h = g_hosts[HOST_DRAWER];
  if (st != g_drawer_spacetype || h.shown != (st != 0)) {
    g_drawer_spacetype = st;
    h.shown = st != 0;
    h.sent.clear();
  }
  return st != 0;
}

static Host host_of_gen(const uint64_t gen)
{
  if (gen != 0 && gen == g_hosts[HOST_DRAWER].gen) {
    return HOST_DRAWER;
  }
  if (gen != 0 && gen == g_hosts[HOST_HEADER].gen) {
    return HOST_HEADER;
  }
  if (gen != 0 && gen == g_hosts[HOST_POPOVER].gen) {
    return HOST_POPOVER;
  }
  if (gen != 0 && gen == g_hosts[HOST_PREFS].gen) {
    return HOST_PREFS;
  }
  if (gen != 0 && gen == g_hosts[HOST_FILES].gen) {
    return HOST_FILES;
  }
  return HOST_PROPERTIES;
}

/** Builds a host's rows, in the context #where_for sets. */
/* -------------------------------------------------------------------- */
/** \name The 3D view's sidebar, native (-=S=- 1.04, interface 12-09)
 *
 * The main 3D view's sidebar categories in the dock: Blender's own (Item, Tool, View...) as the
 * rail's Sidebar strip, the add-ons' behind one More button; a category's panels read by the
 * layout reader (`sharit_layout_reader.cc`), as the iPad's `sidebar_category_read`.
 * \{ */

static std::string g_sidebar; /* The category shown, or empty: a Properties tab. */
static constexpr const char *k_sidebar_set = "sharit_sidebar";

static ARegion *main_sidebar(bContext *C, wmWindow **r_win, ScrArea **r_area)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  wmWindow *win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  ScrArea *area = screen ? frame_main_area(screen) : nullptr;
  if (area == nullptr || area->spacetype != SPACE_VIEW3D) {
    return nullptr;
  }
  ARegion *region = BKE_area_find_region_type(area, RGN_TYPE_UI);
  if (region == nullptr || region->runtime->type == nullptr) {
    return nullptr;
  }
  *r_win = win;
  *r_area = area;
  return region;
}

static bool sidebar_panel_in_mode(const bContext *C, const PanelType &pt)
{
  if (pt.context[0] == '\0') {
    return true;
  }
  for (const char *c : ED_view3d_buttons_contexts(C)) {
    if (c && STREQ(c, pt.context)) {
      return true;
    }
  }
  return false;
}

static bool sidebar_panel_shown(bContext *C, PanelType &pt)
{
  if (pt.parent != nullptr || pt.category[0] == '\0' || (pt.flag & PANEL_TYPE_INSTANCED)) {
    return false;
  }
  if (!sidebar_panel_in_mode(C, pt)) {
    return false;
  }
  const WorkSpace *workspace = CTX_wm_workspace(C);
  if (pt.owner_id[0] && workspace && !BKE_workspace_owner_id_check(workspace, pt.owner_id)) {
    return false;
  }
  return !(pt.draw && pt.poll && !pt.poll(C, &pt));
}

/** The categories shown now, in Blender's order: with a panel of Blender's own, and the add-ons'
 * alone (#view3d_sidebar_categories). */
static void sidebar_categories(bContext *C,
                               std::vector<std::string> &r_own,
                               std::vector<std::string> &r_addons)
{
  wmWindow *win;
  ScrArea *area;
  ARegion *region = main_sidebar(C, &win, &area);
  if (region == nullptr) {
    return;
  }
  std::vector<std::pair<std::string, bool>> found;
  {
    const door::Scope scope(C, door::Where::region_of(win, area, region));
    if (!scope.ok()) {
      return;
    }
    for (PanelType &pt : region->runtime->type->paneltypes) {
      if (!sidebar_panel_shown(C, pt)) {
        continue;
      }
      auto it = std::find_if(found.begin(), found.end(), [&](const auto &f) {
        return f.first == pt.category;
      });
      if (it == found.end()) {
        found.emplace_back(pt.category, pt.owner_id[0] == '\0');
      }
      else if (pt.owner_id[0] == '\0') {
        it->second = true;
      }
    }
  }
  for (const auto &[category, own] : found) {
    (own ? r_own : r_addons).push_back(category);
  }
}

/** The category's panels as sections, registered as #k_sidebar_set; a panel the reader can't
 * read whole is named, nothing Blender-drawn (`view3d_sidebar_view`). */
static void sidebar_set_build(bContext *C, const std::string &category)
{
  std::string sections;
  wmWindow *win;
  ScrArea *area;
  ARegion *region = main_sidebar(C, &win, &area);
  if (region != nullptr) {
    const door::Scope scope(C, door::Where::region_of(win, area, region));
    if (scope.ok()) {
      ui::panel_category_active_set(region, category.c_str());
      for (PanelType &pt : region->runtime->type->paneltypes) {
        if (!STREQ(pt.category, category.c_str()) || !sidebar_panel_shown(C, pt)) {
          continue;
        }
        const ed::sharit::ReadPanel read = ed::sharit::layout_reader_read_panel(
            C, &pt, region->winx > 100 ? region->winx : 500);
        std::string section;
        if (!read.whole) {
          section = "{\"id\": " + ed::sharit::layout_reader_json_string(pt.idname) +
                    ", \"title\": " +
                    ed::sharit::layout_reader_json_string(
                        CTX_IFACE_(pt.translation_context, pt.label)) +
                    ", \"rows\": [{\"label\": \"Not shown here yet\"}]}";
        }
        else {
          section = read.section_json;
        }
        if (!section.empty()) {
          sections += (sections.empty() ? "" : ", ") + section;
        }
      }
    }
  }
  static std::string last;
  const std::string json = "{\"root\": \"scene\", \"needs\": \"\", \"sections\": [" + sections +
                           "]}";
  if (json != last) {
    last = json;
    panel_set_register(k_sidebar_set, json);
  }
}

/** \} */

static void build(bContext *C, Built &out, const Host host)
{
  out = Built();
  std::ostringstream head;
  const char *set = nullptr;
  std::string tabs;
  if (host == HOST_HEADER) {
    static bool registered = false;
    if (!registered) {
      registered = true;
      panel_set_register("android_header_view3d", k_header_view3d);
    }
    /* Another main editor: its described header in place of Blender's (hidden by the frame). */
    const short spacetype = main_spacetype(C);
    set = header_set_name(spacetype);
    frame_main_header_native_set(header_middle(spacetype) != nullptr);
  }
  else if (host == HOST_DRAWER) {
    set = drawer_set_name(g_drawer_spacetype);
  }
  else if (host == HOST_POPOVER) {
    set = g_popover_set.empty() ? nullptr : g_popover_set.c_str();
  }
  else if (host == HOST_PREFS) {
    set = g_prefs_set.empty() ? nullptr : g_prefs_set.c_str();
  }
  else if (host == HOST_FILES) {
    static bool registered = false;
    if (!registered) {
      registered = true;
      /* (The iPad's Save sheet's set, `sharit_files.mm`.) */
      panel_set_register("sharit_file_options", R"JSON({
  "root": "node", "needs": "",
  "sections": [
    {"id": "SHARIT_PT_file_options", "hide_header": true, "rows": [{"auto": ""}]}
  ]
})JSON");
    }
    set = g_files_node.data ? "sharit_file_options" : nullptr;
  }
  else {
    set = tab_set(C, g_tab);
    /* The tabs Blender's Properties editor offers now (its own list, in its order), as the
     * iPad's rail reads them. */
    wmWindowManager *wm = CTX_wm_manager(C);
    wmWindow *win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
    SpaceProperties *sbuts = find_properties(win, nullptr);
    auto tab_add = [&](const int context) {
      const char *name = tab_name(context);
      if (name == nullptr || tab_set(C, context) == nullptr) {
        return;
      }
      if (!tabs.empty()) {
        tabs += ',';
      }
      tabs += name;
    };
    if (sbuts) {
      for (const eSpaceButtons_Context t : ED_buttons_tabs_list(sbuts)) {
        if (int(t) >= 0) {
          tab_add(int(t));
        }
      }
    }
    else {
      for (const TabName &t : k_tabs) {
        tab_add(t.context);
      }
    }
    /* -=S=- 1.04: the 3D view's sidebar categories ("SB:"), the add-ons' after More. */
    std::vector<std::string> own, addons;
    sidebar_categories(C, own, addons);
    bool shown = false;
    for (const std::string &c : own) {
      tabs += (tabs.empty() ? "SB:" : ",SB:") + c;
      shown |= c == g_sidebar;
    }
    for (const std::string &c : addons) {
      tabs += (tabs.empty() ? "SB+:" : ",SB+:") + c;
      shown |= c == g_sidebar;
    }
    if (!shown) {
      g_sidebar.clear();
    }
    if (!g_sidebar.empty()) {
      sidebar_set_build(C, g_sidebar);
      set = k_sidebar_set;
    }
  }
  py_data_new_refresh();
  Builder builder(C, out);
  if (set) {
    out.set = set;
    std::shared_ptr<const PanelSetDesc> desc = panel_set_get(set);
    for (const std::string &w : desc->warnings) {
      trace("panels %s: %s", set, w.c_str());
    }
    Roots roots = roots_from_context(C);
    if (host == HOST_POPOVER && g_popover_node.data) {
      roots.node = g_popover_node;
    }
    if (host == HOST_FILES) {
      roots.node = g_files_node;
    }
    builder.build(*desc, roots);
  }
  out.gen = std::hash<std::string>()(std::string(set ? set : "") + out.structure);
  if (out.gen == 0) {
    out.gen = 1;
  }
  if (host == HOST_HEADER) {
    head << "hdr\t" << out.gen << '\n';
  }
  else if (host == HOST_DRAWER) {
    head << "dhd\t" << out.gen << '\t' << g_drawer_spacetype << '\n';
  }
  else if (host == HOST_POPOVER) {
    head << "pop\t" << out.gen << '\t' << g_popover_set << '\n';
  }
  else if (host == HOST_PREFS) {
    head << "prf\t" << out.gen << '\t' << g_prefs_set << '\n';
  }
  else if (host == HOST_FILES) {
    head << "fil\t" << out.gen << '\n';
  }
  else {
    /* The tabs' icons, in the tabs' order (the Data tab's is the object's kind of data). */
    std::string icons;
    {
      const SpaceProperties *sbuts = CTX_wm_space_properties(C);
      size_t at = 0;
      while (at < tabs.size()) {
        const size_t comma = std::min(tabs.find(',', at), tabs.size());
        const std::string name = tabs.substr(at, comma - at);
        at = comma + 1;
        if (at > name.size() + 1) {
          icons += ','; /* (Every tab but the first.) */
        }
        if (name.compare(0, 2, "SB") == 0) {
          icons += icon_png("MENU_PANEL");
        }
        else if (name == "DATA" && sbuts && sbuts->dataicon > 0) {
          icons += icon_png_id(sbuts->dataicon);
        }
        else {
          icons += icon_png(tab_icon(name));
        }
      }
    }
    head << "pan\t" << out.gen << '\t' << (set ? set : "") << '\t' << tabs << '\t'
         << (!g_sidebar.empty() ? "SB:" + g_sidebar :
             std::string(tab_name(g_tab) ? tab_name(g_tab) : ""))
         << '\t' << icons << '\n';
  }
  out.message = head.str() + builder.message();
}

static door::Where where_for(bContext *C, const Host host)
{
  if (host == HOST_PROPERTIES && !g_sidebar.empty()) {
    /* (A sidebar category's rows run where Blender runs them: the 3D view's sidebar.) */
    wmWindow *win;
    ScrArea *area;
    if (ARegion *region = main_sidebar(C, &win, &area)) {
      return door::Where::region_of(win, area, region);
    }
  }
  if (host == HOST_PROPERTIES) {
    wmWindowManager *wm = CTX_wm_manager(C);
    wmWindow *win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
    if (find_properties(win, nullptr)) {
      return door::Where::editor(SPACE_PROPERTIES);
    }
  }
  if (host == HOST_DRAWER) {
    return door::Where::editor(g_drawer_spacetype, door::Role::Drawer);
  }
  if (host == HOST_HEADER) {
    const short spacetype = main_spacetype(C);
    if (header_middle(spacetype) != nullptr) {
      return door::Where::main_view(spacetype);
    }
  }
  return door::Where::main_view(SPACE_VIEW3D);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Edits
 * \{ */

static void edit(bContext *C,
                 const uint64_t gen,
                 const int id,
                 std::function<void(bContext *, Row &)> fn,
                 const void *coalesce = nullptr)
{
  const Host host = host_of_gen(gen);
  door::run(
      where_for(C, host),
      [gen, id, fn, host](bContext *C) {
        Built built;
        build(C, built, host);
        if (built.gen != gen || id < 0 || id >= int(built.rows.size())) {
          trace("panels: an edit for rows that changed, dropped");
          return;
        }
        fn(C, built.rows[id]);
        g_hosts[host].sent.clear(); /* Send the values again at once. */
      },
      coalesce);
}

/** Puts Blender's cursor at `xy` ("x,y", window pixels from the top left) so a menu or popover
 * opens there (under the native button), as Blender opens them at the cursor. */
static void cursor_at(bContext *C, const std::string &xy)
{
  const size_t comma = xy.find(',');
  wmWindow *win = CTX_wm_window(C);
  if (comma == std::string::npos || win == nullptr) {
    return;
  }
  const int x = std::atoi(xy.c_str());
  const int y = std::atoi(xy.c_str() + comma + 1);
  const int height = WM_window_native_pixel_y(win);
  win->runtime->eventstate->xy[0] = x;
  win->runtime->eventstate->xy[1] = height - y;
}

void prefs_open(bContext *C);

static void run_operator(bContext *C, Row &row, const std::string &xy = "")
{
  /* -=S=- 1.04 (12-09): the Symmetry button's tap switches the mesh's mirror (X, or the axes a
   * tap last switched off); its hold opens the Symmetry popover (the row after it). */
  if (row.op == "wm.context_toggle") {
    for (const auto &prop : row.op_props) {
      if (prop.first == "data_path" && prop.second.find("@symmetry_tap") != std::string::npos) {
        Object *ob = CTX_data_active_object(C);
        if (ob && ob->type == OB_MESH && ob->data) {
          PointerRNA mptr = RNA_id_pointer_create(static_cast<ID *>(ob->data));
          const bool any = RNA_boolean_get(&mptr, "use_mirror_x") ||
                           RNA_boolean_get(&mptr, "use_mirror_y") ||
                           RNA_boolean_get(&mptr, "use_mirror_z");
          ed::sharit_sculpt::symmetry_tap(C, ob, !any);
        }
        return;
      }
    }
  }
  wmOperatorType *ot = WM_operatortype_find(row.op.c_str(), true);
  if (ot == nullptr) {
    return;
  }
  if (STREQ(ot->idname, "SCREEN_OT_userpref_show") && frame_active()) {
    /* Touch's Preferences: the native sheet (the iPad's `sharit_preferences.mm`). */
    prefs_open(C);
    return;
  }
  cursor_at(C, xy);
  Vector<std::unique_ptr<bContextStore>> stores;
  if (!row.ctx_name.empty() && row.ctx_ptr.data) {
    CTX_store_set(C, CTX_store_add(stores, row.ctx_name, &row.ctx_ptr));
  }
  door::operator_call(C, ot, true, row.op_props);
  CTX_store_set(C, nullptr);
}

/* -------------------------------------------------------------------- */
/** \name The tool column
 * \{ */

static bool g_tools_shown = false;
static std::string g_tools_sent;
static std::chrono::steady_clock::time_point g_tools_last;

/** The main 3D view's tools for its mode, as Blender's toolbar lists them
 * (`VIEW3D_PT_tools_active.tools_from_context`, as the iPad's tool column reads them). */
/** The tool panel of the main editor's kind (its tools, Blender's toolbar's), or null. */
static const char *tools_panel(const short spacetype)
{
  switch (spacetype) {
    case SPACE_VIEW3D:
      return "VIEW3D_PT_tools_active";
    case SPACE_IMAGE:
      return "IMAGE_PT_tools_active";
    case SPACE_NODE:
      return "NODE_PT_tools_active";
    case SPACE_SEQ:
      return "SEQUENCER_PT_tools_active";
    default:
      return nullptr;
  }
}

static std::string tools_message(bContext *C, const short spacetype)
{
  const char *panel = tools_panel(spacetype);
  if (panel == nullptr) {
    /* No tools for this editor: the column empty. */
    return std::string("tools\t") + CTX_data_mode_string(C) + "\t\n";
  }
  std::string expr_text =
      "(lambda T, H, ctx: '\\n'.join("
      "'-' if g is None else '\\n'.join("
      "'%d\\t%s\\t%s\\t%d' % (i, t.idname, t.label, "
      "(H._icon_value_from_icon_handle(t.icon) if t.icon else 0)) "
      "for t in (g if type(g) in (tuple, list) else (g,)) if hasattr(t, 'idname')) "
      "for i, g in enumerate(T.tools_from_context(ctx))))("
      "__import__('bl_ui.space_toolsystem_toolbar').space_toolsystem_toolbar."
      "@PANEL@, "
      "__import__('bl_ui.space_toolsystem_common').space_toolsystem_common."
      "ToolSelectPanelHelper, __import__('bpy').context)";
  expr_text.replace(expr_text.find("@PANEL@"), 7, panel);
  const char *expr = expr_text.c_str();
  char *result = nullptr;
  if (!BPY_run_string_as_string(C, nullptr, expr, nullptr, &result) || result == nullptr) {
    return "";
  }
  const std::string text = result;
  MEM_delete(result);
  const bToolRef *tref = WM_toolsystem_ref_from_context(C);
  std::string msg = std::string("tools\t") + CTX_data_mode_string(C) + "\t" +
                    (tref ? tref->idname : "") + "\n";
  size_t at = 0;
  while (at < text.size()) {
    const size_t end = std::min(text.find('\n', at), text.size());
    const std::string line = text.substr(at, end - at);
    at = end + 1;
    if (line == "-") {
      msg += "-\n";
      continue;
    }
    const size_t a = line.find('\t'), b = line.find('\t', a + 1), c = line.find('\t', b + 1);
    if (a == std::string::npos || b == std::string::npos || c == std::string::npos) {
      continue;
    }
    const std::string idname = line.substr(a + 1, b - a - 1);
    const int icon = std::atoi(line.c_str() + c + 1);
    msg += line.substr(0, c) + "\t" + tool_icon_png(icon, idname) + "\n";
  }
  return msg;
}

static void tools_tick(bContext *C)
{
  if (!g_tools_shown) {
    return;
  }
  const auto now = std::chrono::steady_clock::now();
  if (!g_tools_sent.empty() && now - g_tools_last < std::chrono::milliseconds(250)) {
    return;
  }
  g_tools_last = now;
  const short spacetype = main_spacetype(C);
  const short where = tools_panel(spacetype) ? spacetype : short(SPACE_VIEW3D);
  door::read(door::Where::main_view(where), [spacetype](bContext *C) {
    const std::string msg = tools_message(C, spacetype);
    if (!msg.empty() && msg != g_tools_sent) {
      g_tools_sent = msg;
      GHOST_android_sharit_ui(msg.c_str());
    }
  });
}

/** \} */

static void reports_send(bContext *C);

bool panels_command(bContext *C, const std::string &command)
{
  if (command.size() < 2 || command[0] != 'p' || command[1] != '\t') {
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
  const std::string &verb = f[0];
  const uint64_t gen = f.size() > 1 ? std::strtoull(f[1].c_str(), nullptr, 10) : 0;
  const int id = f.size() > 2 ? std::atoi(f[2].c_str()) : -1;
  const std::string arg = f.size() > 3 ? f[3] : std::string();

  if (verb == "show" || verb == "header" || verb == "tools") {
    /* `p show|header|tools 0 -1 <0 or 1>`: a host shown or hidden. */
    const bool on = arg != "0";
    if (verb == "tools") {
      g_tools_shown = on;
      g_tools_sent.clear();
      return true;
    }
    HostState &h = g_hosts[verb == "show" ? HOST_PROPERTIES : HOST_HEADER];
    h.shown = on;
    h.sent.clear();
    return true;
  }
  if (verb == "icons") {
    g_icons_base = arg;
    return true;
  }
  if (verb == "popover") {
    /* `p popover 0 -1 <set>`: a native card Java opened itself (Adjust Last Operation); no set:
     * closed. */
    popover_host_set(arg);
    return true;
  }
  if (verb == "reports") {
    reports_send(C);
    return true;
  }
  if (verb == "jobcancel") {
    door::run(door::Where::main_view(SPACE_VIEW3D),
              [](bContext *C) { ui::running_job_native_cancel(C); });
    return true;
  }
  if (verb == "iconreq") {
    /* `p iconreq 0 -1 NAME,NAME`: Blender's icons by name for Java's own buttons. */
    std::string msg = "icon";
    size_t at = 0;
    while (at <= arg.size()) {
      const size_t comma = std::min(arg.find(',', at), arg.size());
      const std::string name = arg.substr(at, comma - at);
      at = comma + 1;
      if (!name.empty()) {
        msg += "\t" + name + "=" + icon_png(name);
      }
    }
    GHOST_android_sharit_ui(msg.c_str());
    return true;
  }
  if (verb == "tool") {
    /* `p tool 0 -1 <idname>`: the tool picked in the column. */
    const short spacetype = main_spacetype(C);
    door::run(door::Where::main_view(tools_panel(spacetype) ? spacetype : short(SPACE_VIEW3D)),
              [arg](bContext *C) {
      WM_toolsystem_ref_set_by_id(C, arg.c_str());
      g_tools_sent.clear();
      g_hosts[HOST_PROPERTIES].sent.clear();
    });
    return true;
  }
  if (verb == "tab") {
    if (arg.compare(0, 3, "SB:") == 0 || arg.compare(0, 4, "SB+:") == 0) {
      g_sidebar = arg.substr(arg.find(':') + 1);
      g_hosts[HOST_PROPERTIES].sent.clear();
      return true;
    }
    const int tab = tab_from_name(arg);
    if (tab >= 0) {
      g_sidebar.clear();
      g_tab = tab;
      /* Blender's Properties editor follows, as its own tab bar would. */
      wmWindowManager *wm = CTX_wm_manager(C);
      wmWindow *win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
      ScrArea *area = nullptr;
      if (SpaceProperties *sbuts = find_properties(win, &area)) {
        for (const eSpaceButtons_Context t : ED_buttons_tabs_list(sbuts)) {
          if (int(t) == tab) {
            sbuts->mainb = sbuts->mainbuser = eSpaceButtons_Context(tab);
            ED_area_tag_redraw(area);
          }
        }
      }
    }
    g_hosts[HOST_PROPERTIES].sent.clear();
    return true;
  }
  if (verb == "fold") {
    /* `p fold <gen> -1 <key> <open>` */
    const std::string open = f.size() > 4 ? f[4] : "1";
    g_open[arg] = open == "1";
    g_hosts[HOST_PROPERTIES].sent.clear();
    return true;
  }
  if (verb == "set") {
    /* A number dragged or a switch flipped (no undo step yet: `end` makes it). */
    const double value = std::atof(arg.c_str());
    static int coalesce;
    edit(
        C,
        gen,
        id,
        [value](bContext *C, Row &row) {
          if (row.type == Type::Number) {
            set_number(C, row.b, row.index, value / (row.factor != 0.0 ? row.factor : 1.0));
          }
        },
        &coalesce);
    return true;
  }
  if (verb == "color") {
    /* `r,g,b[,a]` in display space from the color picker (no undo step yet: `end` makes it). */
    float c[4] = {0.0f, 0.0f, 0.0f, 1.0f};
    int n = 0;
    {
      std::istringstream parts(arg);
      std::string part;
      while (n < 4 && std::getline(parts, part, ',')) {
        c[n++] = float(std::atof(part.c_str()));
      }
    }
    static int coalesce;
    edit(
        C,
        gen,
        id,
        [c, n](bContext *C, Row &row) {
          if (row.type != Type::Color) {
            return;
          }
          const bool linear = row.info.subtype == PROP_COLOR;
          for (int i = 0; i < std::min(n, row.info.array_length); i++) {
            float v = c[i];
            if (linear && i < 3) {
              v = v <= 0.04045f ? v / 12.92f : std::pow((v + 0.055f) / 1.055f, 2.4f);
            }
            set_number(C, row.b, i, v);
          }
        },
        &coalesce);
    return true;
  }
  if (verb == "end") {
    edit(C, gen, id, [](bContext *C, Row &row) { finish_edit(C, row.b, row.index); });
    return true;
  }
  if (verb == "toggle") {
    edit(C, gen, id, [](bContext *C, Row &row) {
      if (row.type == Type::Operator) {
        run_operator(C, row);
        return;
      }
      if (row.type != Type::Bool) {
        return;
      }
      if (row.enum_value) {
        PointerRNA ptr = row.b.ptr;
        const int v = RNA_property_enum_get(&ptr, row.b.prop) ^ row.enum_value;
        set_enum(C, row.b, v);
      }
      else {
        set_bool(C, row.b, row.index, !get_bool(row.b, row.index));
      }
      finish_edit(C, row.b, row.index);
    });
    return true;
  }
  if (verb == "text") {
    edit(C, gen, id, [arg](bContext *C, Row &row) {
      if (row.type == Type::Number) {
        double v = 0.0;
        if (parse_number(C, row.info, arg, &v)) {
          set_number(C, row.b, row.index, v);
          finish_edit(C, row.b, row.index);
        }
      }
      else if (row.type == Type::Text) {
        set_string(C, row.b, arg);
        finish_edit(C, row.b, -1);
      }
    });
    return true;
  }
  if (verb == "enum") {
    edit(C, gen, id, [arg](bContext *C, Row &row) {
      if (row.type != Type::Enum) {
        return;
      }
      if (RNA_struct_is_a(row.b.ptr.type, RNA_Object) &&
          STREQ(RNA_property_identifier(row.b.prop), "mode"))
      {
        wmOperatorType *ot = WM_operatortype_find("OBJECT_OT_mode_set", false);
        door::operator_call(C, ot, false, {{"mode", "'" + arg + "'"}});
        return;
      }
      for (const EnumItemInfo &item : row.info.items) {
        if (!item.separator && item.identifier == arg) {
          set_enum(C, row.b, item.value);
          finish_edit(C, row.b, -1);
          return;
        }
      }
    });
    return true;
  }
  if (verb == "op") {
    /* `p op <gen> <id> [x,y]`: with the button's place, a menu opens under it. */
    edit(C, gen, id, [arg](bContext *C, Row &row) {
      if (row.type == Type::Operator) {
        run_operator(C, row, arg);
      }
    });
    return true;
  }
  if (verb == "item") {
    edit(C, gen, id, [](bContext *C, Row &row) {
      if (row.type == Type::ListItem && row.active.valid()) {
        PointerRNA ptr = row.active.ptr;
        RNA_property_int_set(&ptr, row.active.prop, row.item);
        RNA_property_update(C, &ptr, row.active.prop);
        finish_edit(C, row.active, -1);
      }
    });
    return true;
  }
  if (verb == "pick") {
    /* The candidates of a pointer row, for Java's menu. */
    edit(C, gen, id, [id](bContext *C, Row &row) {
      std::string msg = "pick\t" + std::to_string(id) + "\t";
      int n = 0;
      if (row.type == Type::Text && row.search.valid()) {
        /* The names of the collection a `prop_search` picks from. */
        PointerRNA owner = row.search.ptr;
        CollectionPropertyIterator iter{};
        for (RNA_property_collection_begin(&owner, row.search.prop, &iter); iter.valid;
             RNA_property_collection_next(&iter))
        {
          char buf[256];
          int len = 0;
          if (char *name = RNA_struct_name_get_alloc(&iter.ptr, buf, int(sizeof(buf)), &len)) {
            if (n++) {
              msg += '\x1e';
            }
            msg += clean(name);
            if (name != buf) {
              MEM_delete(name);
            }
          }
        }
        RNA_property_collection_end(&iter);
        GHOST_android_sharit_ui(msg.c_str());
        return;
      }
      if (row.type != Type::Pointer) {
        return;
      }
      for (const auto &c : pointer_candidates(C, row.b, PointerRNA(), nullptr)) {
        if (n++) {
          msg += '\x1e';
        }
        msg += clean(c.first);
      }
      GHOST_android_sharit_ui(msg.c_str());
    });
    return true;
  }
  if (verb == "ptr") {
    /* `p ptr <gen> <id> <candidate index or -1 for none>` */
    const int index = std::atoi(arg.c_str());
    edit(C, gen, id, [index](bContext *C, Row &row) {
      if (row.type == Type::Text && row.search.valid()) {
        std::string picked;
        if (index >= 0) {
          PointerRNA owner = row.search.ptr;
          CollectionPropertyIterator iter{};
          int i = 0;
          for (RNA_property_collection_begin(&owner, row.search.prop, &iter); iter.valid;
               RNA_property_collection_next(&iter))
          {
            char buf[256];
            int len = 0;
            if (char *name = RNA_struct_name_get_alloc(&iter.ptr, buf, int(sizeof(buf)), &len)) {
              if (i++ == index) {
                picked = name;
              }
              if (name != buf) {
                MEM_delete(name);
              }
            }
          }
          RNA_property_collection_end(&iter);
          if (picked.empty()) {
            return;
          }
        }
        set_string(C, row.b, picked);
        finish_edit(C, row.b, -1);
        return;
      }
      if (row.type != Type::Pointer) {
        return;
      }
      if (index == -2 && !row.id_new.empty()) {
        /* New: Blender's operator (`material.new`: a new one, or a copy of the one shown), then
         * what it made assigned to the picker's property (the iPad's `sk_idNew:`). */
        wmOperatorType *ot = WM_operatortype_find(row.id_new.c_str(), true);
        PointerRNA owner = row.b.ptr;
        StructRNA *type = RNA_property_pointer_type(&owner, row.b.prop);
        const short code = type ? RNA_type_to_ID_code(type) : 0;
        ListBaseT<ID> *lb = code ? which_libbase(CTX_data_main(C), code) : nullptr;
        if (ot == nullptr || lb == nullptr) {
          return;
        }
        std::set<const ID *> before;
        for (ID &id : *lb) {
          before.insert(&id);
        }
        door::operator_call(C, ot, false);
        ID *made = nullptr;
        for (ID &id : *lb) {
          if (!before.count(&id)) {
            made = &id;
          }
        }
        if (made && set_pointer(C, row.b, RNA_id_pointer_create(made))) {
          finish_edit(C, row.b, -1);
        }
        return;
      }
      if (index == -3 && !row.id_open.empty()) {
        Row open;
        open.type = Type::Operator;
        open.op = row.id_open;
        run_operator(C, open);
        return;
      }
      if (index == -1 && !row.id_unlink.empty()) {
        Row unlink;
        unlink.type = Type::Operator;
        unlink.op = row.id_unlink;
        run_operator(C, unlink);
        return;
      }
      PointerRNA value = {};
      if (index >= 0) {
        const auto candidates = pointer_candidates(C, row.b, PointerRNA(), nullptr);
        if (index >= int(candidates.size())) {
          return;
        }
        value = candidates[index].second;
      }
      if (set_pointer(C, row.b, value)) {
        finish_edit(C, row.b, -1);
      }
    });
    return true;
  }
  return true;
}

/** \} */

/** The native panel set for one of Blender's popover panels (S's own, `sharit_touch_layout.mm`),
 * or null: Blender's own popover. */
const char *popover_native_set(const char *panel)
{
  static const std::pair<const char *, const char *> k_sets[] = {
      {"VIEW3D_PT_slots_projectpaint", "popover_texture_slots"},
      {"VIEW3D_PT_mask", "popover_texture_masking"},
      {"VIEW3D_PT_shading", "popover_shading"},
      {"VIEW3D_PT_tools_meshedit_options", "popover_mesh_options"},
      {"VIEW3D_PT_snapping", "popover_snapping"},
      {"VIEW3D_PT_proportional_edit", "popover_proportional"},
      {"VIEW3D_PT_mesh_paint_automasking", "popover_automasking"},
      {"VIEW3D_PT_sculpt_snapping", "popover_sculpt_snapping"},
      {"VIEW3D_PT_sculpt_symmetry_for_topbar", "popover_sculpt_symmetry"},
      {"VIEW3D_PT_sculpt_dyntopo", "popover_sculpt_dyntopo"},
      {"VIEW3D_PT_sculpt_voxel_remesh", "popover_sculpt_remesh"},
      {"VIEW3D_PT_sculpt_options", "popover_sculpt_options"},
      {"VIEW3D_PT_tools_vertexpaint_symmetry_for_topbar", "popover_vertex_symmetry"},
      {"VIEW3D_PT_tools_weightpaint_symmetry_for_topbar", "popover_weight_symmetry"},
      {"VIEW3D_PT_tools_imagepaint_symmetry_for_topbar", "popover_texture_symmetry"},
      {"VIEW3D_PT_tools_weightpaint_options", "popover_weight_options"},
      {"VIEW3D_PT_tools_imagepaint_options", "popover_texture_options"},
      {"VIEW3D_PT_gizmo_display", "popover_gizmos"},
      {"VIEW3D_PT_overlay", "popover_overlays"},
      {"VIEW3D_PT_overlay_edit_mesh", "popover_overlay_edit_mesh"},
      {"VIEW3D_PT_overlay_sculpt", "popover_overlay_sculpt"},
      {"VIEW3D_PT_overlay_weight_paint", "popover_overlay_weight_paint"},
      {"VIEW3D_PT_overlay_texture_paint", "popover_overlay_texture_paint"},
      {"VIEW3D_PT_overlay_vertex_paint", "popover_overlay_vertex_paint"},
      {"VIEW3D_PT_overlay_bones", "popover_overlay_bones"},
      {"VIEW3D_PT_overlay_edit_curve", "popover_overlay_edit_curve"},
      {"VIEW3D_PT_overlay_edit_curves", "popover_overlay_edit_curves"},
      {"VIEW3D_PT_overlay_sculpt_curves", "popover_overlay_sculpt_curves"},
      {"VIEW3D_PT_overlay_grease_pencil_options", "popover_overlay_grease_pencil"},
  };
  for (const auto &e : k_sets) {
    if (STREQ(panel, e.first)) {
      return e.second;
    }
  }
  return nullptr;
}

/** Whether Blender's redo panel would show now (`interface_region_hud.cc`'s poll), and the
 * operator's name. */
static bool redo_wanted(bContext *C, std::string &r_name)
{
  wmOperator *op = WM_operator_last_redo(C);
  if (op == nullptr || op->ptr == nullptr) {
    return false;
  }
  const door::Scope scope(C, door::Where::last_operator());
  if (CTX_wm_area(C) == nullptr || CTX_wm_region(C) == nullptr) {
    return false;
  }
  if (!(WM_operator_repeat_check(C, op) && WM_operator_ui_poll(op->type, op->ptr) &&
        WM_operator_poll(C, op->type)))
  {
    return false;
  }
  r_name = WM_operatortype_name(op->type, op->ptr);
  return true;
}

/* -------------------------------------------------------------------- */
/** \name The status row (the iPad's `status_feed`): the report capsule and the running job
 * \{ */

static int report_kind(const Report &report)
{
  return (report.type & RPT_ERROR_ALL) ? 2 : (report.type & RPT_WARNING_ALL) ? 1 : 0;
}

/** An error's text waits on the row until its capsule is tapped (`p reports`). */
static bool g_error_unread = false;
static const Report *g_error_seen = nullptr;
static std::string g_error_seen_text, g_error_text;

/** `status\t<kind>\t<report>\t<job 0|1>\t<job name>\t<progress 0-1000>\t<active>\t<can cancel>`:
 * the report as long as Blender's own banner would show it (an unread error until tapped), and
 * the job the status bar would show. */
static void status_tick(bContext *C)
{
  static std::string told;
  static auto last = std::chrono::steady_clock::now();
  const auto now = std::chrono::steady_clock::now();
  if (now - last < std::chrono::milliseconds(200)) {
    return;
  }
  last = now;
  std::string report_text, job_name;
  int kind = 0;
  float progress = 0.0f;
  bool job = false, active = false, can_cancel = false;
  if (frame_active()) {
    if (ReportList *reports = CTX_wm_reports(C)) {
      const Report *report = BKE_reports_last_displayable(reports);
      const ReportTimerInfo *rti = reports->reporttimer ? static_cast<const ReportTimerInfo *>(
                                                              reports->reporttimer->customdata) :
                                                          nullptr;
      if (report && report->message && report->type == RPT_ERROR &&
          (report != g_error_seen || g_error_seen_text != report->message))
      {
        g_error_seen = report;
        g_error_seen_text = report->message;
        g_error_text = report->message;
        g_error_unread = true;
      }
      if (report && report->message && rti && rti->widthfac != 0.0f) {
        report_text = report->message;
        kind = report_kind(*report);
      }
      else if (g_error_unread) {
        report_text = g_error_text;
        kind = 2;
      }
    }
    job = ui::running_job_native(C, job_name, progress, active, can_cancel);
  }
  char numbers[96];
  snprintf(numbers,
           sizeof(numbers),
           "\t%d\t%d\t%d\t%d",
           job ? 1 : 0,
           int(progress * 1000.0f),
           active ? 1 : 0,
           can_cancel ? 1 : 0);
  const std::string msg = "status\t" + std::to_string(kind) + "\t" + clean(report_text) +
                          numbers + "\t" + clean(job_name);
  if (msg != told) {
    told = msg;
    GHOST_android_sharit_ui(msg.c_str());
  }
}

/** The recent reports, newest first (the iPad's `status_reports_show`): `reports` then
 * `<kind>\t<message>` lines; the waiting error has been looked at. */
static void reports_send(bContext *C)
{
  g_error_unread = false;
  std::string msg = "reports";
  if (ReportList *reports = CTX_wm_reports(C)) {
    std::scoped_lock lock(*reports->lock);
    int n = 0;
    for (Report &report : reports->list.items_reversed()) {
      if (!ELEM(report.type, RPT_ERROR, RPT_WARNING, RPT_INFO) || report.message == nullptr) {
        continue;
      }
      msg += "\n" + std::to_string(report_kind(report)) + "\t" + clean(report.message);
      if (++n >= 30) {
        break;
      }
    }
  }
  GHOST_android_sharit_ui(msg.c_str());
}

/** \} */

/** Tells Java whether to offer Adjust Last Operation (`redo\t<name>`; no name: none). */
static void redo_tick(bContext *C)
{
  static std::string sent = "-";
  static auto last = std::chrono::steady_clock::now();
  const auto now = std::chrono::steady_clock::now();
  if (now - last < std::chrono::milliseconds(300)) {
    return;
  }
  last = now;
  std::string name;
  if (!frame_active() || !redo_wanted(C, name)) {
    name.clear();
  }
  const std::string msg = "redo\t" + clean(name);
  if (msg != sent) {
    sent = msg;
    GHOST_android_sharit_ui(msg.c_str());
  }
}

/** The native popover's set; empty: none shown. */
void files_options_show(bContext *C, wmOperator *op)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  g_files_node = op ? RNA_pointer_create_discrete(&wm->id, op->ptr->type, op->ptr->data) :
                      PointerRNA();
  HostState &h = g_hosts[HOST_FILES];
  h.shown = op != nullptr;
  h.sent.clear();
  h.gen = 0;
}

void files_options_hide()
{
  g_files_node = {};
  HostState &h = g_hosts[HOST_FILES];
  h.shown = false;
  h.sent.clear();
  h.gen = 0;
}

void popover_host_set(const std::string &set)
{
  g_popover_set = set;
  if (set.empty()) {
    g_popover_node = {};
  }
  HostState &h = g_hosts[HOST_POPOVER];
  h.shown = !set.empty();
  h.sent.clear();
  h.gen = 0;
}

/* -------------------------------------------------------------------- */
/** \name Preferences (the iPad's `sharit_preferences.mm`)
 *
 * A sheet: Blender's sections in a sidebar (the items of `Preferences.active_section`, Blender's
 * names, icons, order and groups), the chosen section's panels as native rows (the panel
 * engine's `prefs_<section>` sets), Save while the preferences are not saved by themselves, a
 * menu with Auto-Save, Revert and Load Factory Preferences, and Done.
 *
 * - Blender -> Java: `prefs_open\t<active>` and a line a section
 *   (`<identifier>\t<name>\t<icon png>\t<group start 0|1>`); `prefs_state\t<auto-save>\t<unsaved>`;
 *   the rows as `prf\t<gen>\t<set>` (as a popover's).
 * - Java -> Blender: `prefs\tsection\t<identifier>`, `prefs\tclose`, `prefs\tsave`,
 *   `prefs\tautosave\t<0|1>`, `prefs\trevert`, `prefs\tfactory`.
 * \{ */

static std::string g_prefs_state_sent;

static bool prefs_section_native(const std::string &id)
{
  static const char *native[] = {"INTERFACE", "VIEWPORT", "EDITING", "ANIMATION", "INPUT",
                                 "SYSTEM", "SAVE_LOAD", "FILE_PATHS", "THEMES", "LIGHTS",
                                 "DONATE", "NAVIGATION", "ASSETS", "ADDONS", "EXTENSIONS"};
  for (const char *n : native) {
    if (id == n) {
      return true;
    }
  }
  return false;
}

static std::string prefs_section_set_name(const std::string &id)
{
  std::string set = "prefs_";
  for (const char c : id) {
    set += char(tolower(c));
  }
  return set;
}

static void prefs_section_show(bContext *C, const std::string &id)
{
  PointerRNA prefs = RNA_pointer_create_discrete(nullptr, RNA_Preferences, &U);
  PropertyRNA *prop = RNA_struct_find_property(&prefs, "active_section");
  int value = 0;
  if (prop && RNA_property_enum_value(C, &prefs, prop, id.c_str(), &value)) {
    RNA_property_enum_set(&prefs, prop, value);
    RNA_property_update(C, &prefs, prop);
  }
  g_prefs_set = prefs_section_native(id) ? prefs_section_set_name(id) : std::string();
  HostState &h = g_hosts[HOST_PREFS];
  h.shown = true;
  h.sent.clear();
  h.gen = 0;
}

void prefs_open(bContext *C)
{
  PointerRNA prefs = RNA_pointer_create_discrete(nullptr, RNA_Preferences, &U);
  PropertyRNA *prop = RNA_struct_find_property(&prefs, "active_section");
  if (prop == nullptr) {
    return;
  }
  const EnumPropertyItem *items = nullptr;
  int total = 0;
  bool free = false;
  RNA_property_enum_items(C, &prefs, prop, &items, &total, &free);
  const int current = RNA_property_enum_get(&prefs, prop);
  std::string active, first, lines;
  bool gap = false;
  for (int i = 0; i < total; i++) {
    const EnumPropertyItem &item = items[i];
    if (item.identifier == nullptr || item.identifier[0] == '\0') {
      gap = true; /* (A separator.) */
      continue;
    }
    if (STREQ(item.identifier, "EXPERIMENTAL") && !(U.flag & USER_DEVELOPER_UI)) {
      continue;
    }
    /* (As the iPad's: the Keymap goes with the keyboard work; Touch leaves it out.) */
    if (STREQ(item.identifier, "KEYMAP")) {
      continue;
    }
    const std::string id = item.identifier;
    if (!prefs_section_native(id)) {
      continue;
    }
    if (first.empty()) {
      first = id;
    }
    if (item.value == current) {
      active = id;
    }
    lines += "\n" + id + "\t" + clean(item.name ? item.name : item.identifier) + "\t" +
             (item.icon ? icon_png_id(item.icon) : std::string()) + "\t" +
             ((gap && !lines.empty()) ? "1" : "0");
    gap = false;
  }
  if (free) {
    MEM_delete(const_cast<EnumPropertyItem *>(items));
  }
  if (active.empty()) {
    active = first;
  }
  g_prefs_state_sent.clear();
  const std::string msg = "prefs_open\t" + active + lines;
  GHOST_android_sharit_ui(msg.c_str());
  prefs_section_show(C, active);
}

static void prefs_state_tick()
{
  if (!g_hosts[HOST_PREFS].shown) {
    return;
  }
  const bool autosave = (U.pref_flag & USER_PREF_FLAG_SAVE) != 0;
  const bool dirty = U.runtime.is_dirty != 0;
  const std::string msg = std::string("prefs_state\t") + (autosave ? "1" : "0") + "\t" +
                          (dirty ? "1" : "0");
  if (msg != g_prefs_state_sent) {
    g_prefs_state_sent = msg;
    GHOST_android_sharit_ui(msg.c_str());
  }
}

static void prefs_operator(const char *idname, const bool invoke)
{
  door::run(door::Where::window(), [idname, invoke](bContext *C) {
    if (wmOperatorType *ot = WM_operatortype_find(idname, true)) {
      door::operator_call(C, ot, invoke);
    }
  });
}

bool prefs_command(bContext *C, const std::string &command)
{
  if (command.rfind("prefs\t", 0) != 0) {
    return false;
  }
  const size_t tab = command.find('\t', 6);
  const std::string verb = command.substr(6, tab == std::string::npos ? std::string::npos :
                                                                        tab - 6);
  const std::string arg = tab == std::string::npos ? std::string() : command.substr(tab + 1);
  if (verb == "open") {
    prefs_open(C);
  }
  else if (verb == "section") {
    door::run(door::Where::window(), [arg](bContext *C) { prefs_section_show(C, arg); });
  }
  else if (verb == "close") {
    HostState &h = g_hosts[HOST_PREFS];
    h.shown = false;
    h.sent.clear();
    h.gen = 0;
    g_prefs_set.clear();
    /* Unsaved preferences are saved on closing while auto-save is on, as Blender's window. */
    if ((U.pref_flag & USER_PREF_FLAG_SAVE) && U.runtime.is_dirty) {
      prefs_operator("WM_OT_save_userpref", false);
    }
  }
  else if (verb == "save") {
    prefs_operator("WM_OT_save_userpref", false);
  }
  else if (verb == "autosave") {
    const bool on = arg == "1";
    door::run(door::Where::window(), [on](bContext *C) {
      Binding b;
      b.ptr = RNA_pointer_create_discrete(nullptr, RNA_Preferences, &U);
      b.prop = RNA_struct_find_property(&b.ptr, "use_preferences_save");
      if (b.valid()) {
        set_bool(C, b, -1, on);
      }
    });
  }
  else if (verb == "revert") {
    prefs_operator("WM_OT_read_userpref", true);
  }
  else if (verb == "factory") {
    prefs_operator("WM_OT_read_factory_userpref", true);
  }
  return true;
}

/** \} */

/* The dock's Properties part, in window pixels from the top left, for the native sheet to sit
 * over (`dock\t<x>\t<y>\t<w>\t<h>`, all 0 when the part is closed). */
static void dock_tick(bContext *C)
{
  static std::string sent;
  wmWindowManager *wm = CTX_wm_manager(C);
  wmWindow *win = CTX_wm_window(C);
  if (win == nullptr && wm != nullptr) {
    win = wm->windows.first();
  }
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (screen == nullptr) {
    return;
  }
  const int height = WM_window_native_pixel_y(win);
  auto part = [&](const short spacetype) {
    int x = 0, y = 0, w = 0, h = 0;
    if (frame_active() && frame_dock_part_open(spacetype)) {
      ED_screen_areas_iter (win, screen, area) {
        if (area->spacetype == spacetype && frame_area_rounded(area)) {
          x = area->totrct.xmin;
          w = BLI_rcti_size_x(&area->totrct) + 1;
          h = BLI_rcti_size_y(&area->totrct) + 1;
          y = height - area->totrct.ymax - 1;
          break;
        }
      }
    }
    return std::to_string(x) + "\t" + std::to_string(y) + "\t" + std::to_string(w) + "\t" +
           std::to_string(h);
  };
  const std::string now = "dock\t" + part(SPACE_PROPERTIES) + "\t" + part(SPACE_OUTLINER);
  if (now != sent) {
    sent = now;
    GHOST_android_sharit_ui(now.c_str());
  }
}

/** The open drawer's top above the window's bottom (`drawertop\t<dp>`, 0 with none open): the
 * puck keeps above it, as the iPad's (#k_above_drawer, `sk_refreshDrawerRoom`). */
static void drawer_top_tick()
{
  static int sent = -1;
  const int now = int(frame_drawer_top_pt() + 0.5f);
  if (now != sent) {
    sent = now;
    const std::string msg = "drawertop\t" + std::to_string(now);
    GHOST_android_sharit_ui(msg.c_str());
  }
}

/** The file's name for the top row (`file\t<name>`): "Untitled" before a save, " •" while it has
 * unsaved changes, as the iPad's label. */
static void file_tick(bContext *C)
{
  static std::string sent;
  Main *bmain = CTX_data_main(C);
  if (bmain == nullptr) {
    return;
  }
  const char *path = BKE_main_blendfile_path(bmain);
  std::string name = (path && path[0]) ? std::string(BLI_path_basename(path)) : "Untitled";
  wmWindowManager *wm = CTX_wm_manager(C);
  if (wm && !wm->file_saved) {
    name += " \u2022";
  }
  const std::string msg = "file\t" + clean(name);
  if (msg != sent) {
    sent = msg;
    GHOST_android_sharit_ui(msg.c_str());
  }
}

void panels_tick(bContext *C)
{
  door::context_set(C);
  door::drain(C);
  for (int i = 0; i < HOST_NUM; i++) {
    HostState &h = g_hosts[i];
    if (!h.shown) {
      continue;
    }
    const auto now = std::chrono::steady_clock::now();
    if (!h.sent.empty() && now - h.last < std::chrono::milliseconds(150)) {
      continue;
    }
    h.last = now;
    const Host host = Host(i);
    door::read(where_for(C, host), [host](bContext *C) {
      Built built;
      build(C, built, host);
      HostState &h = g_hosts[host];
      h.gen = built.gen;
      if (built.message != h.sent) {
        h.sent = built.message;
        GHOST_android_sharit_ui(built.message.c_str());
      }
    });
  }
  prefs_state_tick();
  tools_tick(C);
  dock_tick(C);
  drawer_top_tick();
  redo_tick(C);
  status_tick(C);
  file_tick(C);
}

}  // namespace blender::ed::sharit::android

/* -------------------------------------------------------------------- */
/** \name The iPad's pieces not on Android (yet)
 * \{ */

/* The door wakes the iPad's run loop after queuing an edit: Android's loop polls every tick. */
extern "C" void GHOST_iosPerfWake() {}
extern "C" void GHOST_iosSetEditorPickUp(bool /*on*/) {}

namespace blender::ed::sharit {

/* The frame asks the iPad's GHOST to let an editor be picked up (drag to rearrange): none here. */
const char *prefs_themes_json()
{
  return "{\"name\": \"preferences_themes\", \"root\": \"preferences\", \"sections\": []}";
}
/* (`outliner_area_mode_native`: `sharit_android_outliner.cc`.) */
bool operator_confirm_showing()
{
  return false;
}

}  // namespace blender::ed::sharit

/** \} */
