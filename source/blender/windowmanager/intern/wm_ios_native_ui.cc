/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup wm
 *
 * Native iOS interface (Preferences > Interface > Interface Style > Native iOS), Blender's half.
 *
 * GHOST draws the UIKit controls over the main window (`GHOST_NativeUIIOS.mm`). Every main loop
 * iteration this
 *
 * - turns the controls on or off to match the Interface Style preference, hiding Blender's own
 *   top bar, status bar and 3D Viewport regions (Focus Mode) and setting up the 3D Viewport's
 *   canvas (no grid or axes, a sculpting matcap) while they are on,
 * - runs the controls' commands (operators, workspace, brush values, multires...),
 * - tells the controls what to show (workspace, brush values, subdivision panel, the current
 *   brush or tool for the sculpt pie...) whenever that changes,
 * - drives the 3D Viewport with a game controller (orbit, frame the selection, D-pad modifier
 *   keys).
 *
 * The sculpt pie's palettes live on the native side; Blender only activates the brush or tool
 * picked and reports the current one.
 */

#ifdef WITH_APPLE_CROSSPLATFORM

#  include <algorithm>
#  include <dirent.h>
#  include <sys/stat.h>
#  include <thread>
#  include <unistd.h>
#  include <fstream>
#  include <cctype>
#  include <cmath>
#  include <optional>
#  include <sstream>
#  include <cstring>
#  include <string>
#  include <string_view>
#  include <vector>

/* SHARiT (editors, 12-06): the script runner's gate reads the app's own profile and signature. */
#  include <CoreFoundation/CoreFoundation.h>
#  include <mach-o/dyld.h>
#  include <mach-o/loader.h>

#  include "wm_ios_script_runner_gate.hh"

#  include "DNA_brush_types.h"
#  include "DNA_image_types.h"
#  include "DNA_modifier_types.h"
#  include "DNA_object_types.h"
#  include "DNA_scene_types.h"
#  include "DNA_screen_types.h"
#  include "DNA_space_types.h"
#  include "DNA_userdef_types.h"
#  include "DNA_view3d_types.h"
#  include "DNA_windowmanager_types.h"
#  include "DNA_workspace_types.h"

#  include "BLI_array.hh"
#  include "BLI_function_ref.hh"
#  include "BLI_listbase.hh"
#  include "BLI_map.hh"
#  include "BLI_math_matrix.hh"
#  include "BLI_math_matrix_c.hh"
#  include "BLI_math_rotation_c.hh"
#  include "BLI_math_vector.hh"
#  include "BLI_math_vector_c.hh"
#  include "BLI_path_utils.hh"
#  include "BLI_serialize.hh"
#  include "BLI_string.hh"
#  include "BLI_fileops.hh"
#  include "BLI_fileops_types.hh"
#  include "BLI_time.hh"

#  include "BKE_subdiv_ccg.hh"
#  include "BKE_appdir.hh"
#  include "BKE_blendfile.hh"
#  include "BKE_brush.hh"
#  include "BKE_context.hh"
#  include "BKE_editmesh.hh"
#  include "BKE_global.hh"
#  include "BKE_layer.hh"
#  include "BKE_collection.hh"
#  include "BKE_lib_id.hh"
#  include "BKE_main.hh"
#  include "BKE_modifier.hh"
#  include "BKE_multires.hh"
#  include "BKE_object.hh"
#  include "BKE_paint.hh"
#  include "BKE_report.hh"
#  include "BKE_sculpt_timing.hh"
#  include "BKE_image.hh"
#  include "BKE_undo_system.hh"
#  include "BKE_screen.hh"
#  include "BKE_workspace.hh"

#  include "RNA_access.hh"
#  include "RNA_define.hh"
#  include "RNA_enum_types.hh"
#  include "RNA_path.hh"
#  include "RNA_prototypes.hh"

#  include "DEG_depsgraph.hh"
#  include "DEG_depsgraph_build.hh"
#  include "DEG_depsgraph_query.hh"

#  include "ED_mesh.hh"
#  include "ED_screen.hh"
#  include "ED_screen_types.hh"
#  include "ED_sharit_sculpt.hh"
#  include "ED_sharit_sculpt_rail.hh"
#  include "UI_interface_icons.hh"
#  include "UI_resources.hh"

#  include "IMB_imbuf.hh"
#  include "IMB_imbuf_types.hh"
#  include "ED_undo.hh"
#  include "ED_view3d.hh"
#  include "ED_sharit_dev_bench.hh"
#  include "ED_sharit_frame.hh"
#  include "ED_image.hh"
#  include "ED_transform.hh"
#  include "WM_keymap.hh"
#  include "ED_util.hh"

#  include "BLO_writefile.hh"

#  ifdef WITH_PYTHON
#    include "BPY_extern_run.hh"
#  endif

#  include "WM_api.hh"
#  include "WM_toolsystem.hh"

#  include "../wm_event_system.hh"
#  include "../wm_window.hh"
#  include "WM_types.hh"

#  include "GHOST_Types.hh"

#  include "bmesh.hh"

namespace blender {

namespace serialize = io::serialize;

/* -------------------------------------------------------------------- */
/** \name Helpers
 * \{ */

/** The main window: the native controls only ever sit over the first one. */
static wmWindow *main_window(wmWindowManager *wm)
{
  return wm ? wm->windows.first() : nullptr;
}

struct ViewTarget {
  ScrArea *area = nullptr;
  ARegion *region = nullptr;
};

/** The largest 3D Viewport in a window. */
static ViewTarget target_view(wmWindow *win)
{
  ViewTarget best;
  int best_size = -1;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (screen == nullptr) {
    return best;
  }
  for (ScrArea &area_ref : screen->areabase) {
    ScrArea *area = &area_ref;
    if (area->spacetype != SPACE_VIEW3D) {
      continue;
    }
    ARegion *region = BKE_area_find_region_type(area, RGN_TYPE_WINDOW);
    const int size = area->winx * area->winy;
    if (region && size > best_size) {
      best_size = size;
      best = {area, region};
    }
  }
  return best;
}

/** The area showing a render result (Native iOS shows renders in place). */
static ViewTarget render_view(wmWindow *win)
{
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (screen == nullptr) {
    return {};
  }
  for (ScrArea &area_ref : screen->areabase) {
    ScrArea *area = &area_ref;
    if (area->spacetype != SPACE_IMAGE) {
      continue;
    }
    const SpaceImage *sima = area->spacedata.first_as<SpaceImage>();
    if (sima && sima->image && sima->image->type == IMA_TYPE_R_RESULT) {
      if (ARegion *region = BKE_area_find_region_type(area, RGN_TYPE_WINDOW)) {
        return {area, region};
      }
    }
  }
  return {};
}

/** Runs code with a window / area / region as the context, as an operator in it would see. */
class ContextOverride {
  bContext *C_;
  wmWindow *win_;
  ScrArea *area_;
  ARegion *region_;

 public:
  ContextOverride(bContext *C, wmWindow *win, ScrArea *area, ARegion *region)
      : C_(C), win_(CTX_wm_window(C)), area_(CTX_wm_area(C)), region_(CTX_wm_region(C))
  {
    CTX_wm_window_set(C, win);
    CTX_wm_area_set(C, area);
    CTX_wm_region_set(C, region);
  }
  ~ContextOverride()
  {
    CTX_wm_window_set(C_, win_);
    CTX_wm_area_set(C_, area_);
    CTX_wm_region_set(C_, region_);
  }
};

static Object *active_object(wmWindow *win)
{
  Scene *scene = WM_window_get_active_scene(win);
  ViewLayer *view_layer = WM_window_get_active_view_layer(win);
  if (scene == nullptr || view_layer == nullptr) {
    return nullptr;
  }
  BKE_view_layer_synced_ensure(*G_MAIN, scene, view_layer);
  return BKE_view_layer_active_object_get(view_layer);
}

/** Calls an operator ("wm.read_homefile" or "WM_OT_read_homefile"), setting its properties. */
template<typename SetProps>
static wmOperatorStatus call_operator(bContext *C,
                                      const char *idname,
                                      const wm::OpCallContext context,
                                      SetProps set_props)
{
  char bl_idname[OP_MAX_TYPENAME];
  if (strchr(idname, '.')) {
    WM_operator_bl_idname(bl_idname, idname);
  }
  else {
    STRNCPY(bl_idname, idname);
  }
  wmOperatorType *ot = WM_operatortype_find(bl_idname, true);
  if (ot == nullptr) {
    return OPERATOR_CANCELLED;
  }
  PointerRNA props = WM_operator_properties_create_ptr(ot);
  set_props(props);
  const wmOperatorStatus status = WM_operator_name_call_ptr(C, ot, context, &props, nullptr);
  WM_operator_properties_free(&props);
  return status;
}

static wmOperatorStatus call_operator(bContext *C,
                                      const char *idname,
                                      const wm::OpCallContext context)
{
  return call_operator(C, idname, context, [](PointerRNA & /*props*/) {});
}

static bool operator_poll(bContext *C, const char *bl_idname)
{
  wmOperatorType *ot = WM_operatortype_find(bl_idname, true);
  return ot && WM_operator_poll(C, ot);
}

static std::string enum_identifier(const EnumPropertyItem *items, const int value)
{
  const char *identifier = nullptr;
  RNA_enum_identifier(items, value, &identifier);
  return identifier ? identifier : "";
}

static double json_number(const serialize::DictionaryValue &dict,
                          const StringRef key,
                          const double fallback)
{
  if (const std::optional<double> value = dict.lookup_double(key)) {
    return *value;
  }
  if (const std::optional<int64_t> value = dict.lookup_int(key)) {
    return double(*value);
  }
  return fallback;
}

/** The active mesh's symmetry axes (sculpt and edit mode mirror by them), as RNA. */
static bool mesh_symmetry_ptr(Object *ob, PointerRNA &r_ptr)
{
  if (ob == nullptr || ob->type != OB_MESH || ob->data == nullptr) {
    return false;
  }
  r_ptr = RNA_id_pointer_create(static_cast<ID *>(ob->data));
  return true;
}

/** The scene's default transform orientation slot (what the transform tools use). */
static bool orientation_slot(Scene *scene, PointerRNA &r_slot)
{
  PointerRNA scene_ptr = RNA_id_pointer_create(&scene->id);
  PropertyRNA *slots = RNA_struct_find_property(&scene_ptr, "transform_orientation_slots");
  return slots && RNA_property_collection_lookup_int(&scene_ptr, slots, 0, &r_slot);
}

static std::string json_string(const serialize::DictionaryValue &dict, const StringRef key)
{
  const std::optional<StringRefNull> value = dict.lookup_str(key);
  return value ? std::string(*value) : std::string();
}

static std::string to_json(const serialize::Value &value)
{
  std::ostringstream stream;
  serialize::JsonFormatter formatter;
  formatter.serialize(stream, value);
  return stream.str();
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Session State
 * \{ */

/** A 3D Viewport's own setting, kept while the native canvas replaces it. */
struct CanvasSetting {
  const char *path;
  /** What the native canvas uses: a boolean, or an enum identifier. */
  bool value_bool;
  const char *value_enum;
};

/**
 * Each 3D Viewport while the native interface is on: no grid, axes, text, stats or navigation
 * gizmo, the theme's background (see the native Viewport Background settings) and a sculpting
 * matcap (Blender's own neutral clay). Light before studio light: which studio lights exist
 * depends on the light type.
 */
static const CanvasSetting canvas_settings[] = {
    {"show_gizmo_navigate", false, nullptr},
    {"overlay.show_floor", false, nullptr},
    {"overlay.show_axis_x", false, nullptr},
    {"overlay.show_axis_y", false, nullptr},
    {"overlay.show_axis_z", false, nullptr},
    {"overlay.show_ortho_grid", false, nullptr},
    {"overlay.show_text", false, nullptr},
    {"overlay.show_stats", false, nullptr},
    {"shading.background_type", false, "THEME"},
    {"shading.type", false, "SOLID"},
    {"shading.light", false, "MATCAP"},
    {"shading.studio_light", false, "clay_studio.exr"},
    /* A plain gray (the Brush & Material sheet) under the matcap: white hides the shading. */
    {"shading.color_type", false, "SINGLE"},
    {"overlay.show_cursor", false, nullptr},
    /* Rigs with many parented pieces would fill the view with relationship lines. */
    {"overlay.show_relationship_lines", false, nullptr},
};

/** A canvas setting's value in a workspace: Modeling shows the grid (the floor and its X / Y). */
static bool canvas_bool(const CanvasSetting &setting, const WorkSpace *workspace)
{
  if (workspace && STREQ(workspace->id.name + 2, "Modeling") &&
      (STREQ(setting.path, "overlay.show_floor") || STREQ(setting.path, "overlay.show_axis_x") ||
       STREQ(setting.path, "overlay.show_axis_y")))
  {
    return true;
  }
  return setting.value_bool;
}
constexpr int canvas_settings_num = ARRAY_SIZE(canvas_settings);

struct NativeUIState {
  /** The recovery offer was answered (or there was none) this launch. */
  bool recovery_answered = false;
  /** The offer's dialog was put up this launch. */
  bool recovery_offered = false;
  /** This launch wrote the recovery copy (so it is this session's work, not an older one's). */
  bool recovery_written = false;
  /** When a development script or check last drove the app (0: never this launch). */
  double script_time = 0.0;
  /** The native controls are showing (nullopt: not decided yet this session). */
  std::optional<bool> enabled;
  /** Hidden while another Blender window (Preferences, file browser) is open. */
  bool hidden_for_window = false;
  /** Focus Mode was turned on by us (turned off again on Classic). */
  bool entered_focus = false;
  /** The interface style whose preferences are loaded (Classic and SHARiT keep their own). */
  std::optional<int> prefs_style;
  /** A switch confirmed in another window (Preferences): run from the main window next tick. */
  std::optional<int> switch_pending;
  /** Windows to close next tick (Esc in a panel), by id. */
  std::vector<int> close_soon;
  /** A Preferences window was open last tick (closing it saves the preferences). */
  bool prefs_window_open = false;
  /** Classic needs its layout checked (start, a file opened, or a switch from native). */
  bool classic_repair_pending = true;
  /** Classic Desktop: the factory startup's Layout sizes to set once it is laid out. */
  bool desktop_sizes_pending = false;
  /** Classic Touch: the factory startup's 3D views start with the navigation gizmos off. */
  bool touch_gizmo_pending = false;
  /** Render display type to restore on Classic (-1: none kept). */
  int render_display = -1;
  /** Splash setting to restore on Classic (-1: none kept). */
  int splash_disabled = -1;
  /** 3D Viewport -> its own canvas settings (as RNA values: booleans or enum values). */
  Map<const View3D *, Array<int>> canvas_backup;
  /** 3D Viewport -> its own solid single color (the canvas uses the sculpt material gray). */
  Map<const View3D *, float3> single_color_backup;
  /** Last state sent to the controls. */
  std::string last_state_json;
  double last_state_time = 0.0;
  /** -=S=- (12-09) The Symmetry button's last tap that was run (the button's own count), and the
   * turns of the loop since: the controls hear of it ("symmetry_tap") once the loop has gone
   * round again after the turn that set the mesh, and take the next tap from then. */
  int symmetry_tap = 0;
  int symmetry_tap_turns = 0;
  /** After a workspace was picked: put the object in that workspace's mode. */
  std::string workspace_mode_pending;
  /** The pending workspace switch is the launch one: it ends in Object Mode. */
  bool workspace_mode_object = false;
  double workspace_mode_time = 0.0;
  /** The config directory was passed to the native side. */
  bool config_dir_sent = false;
  /** Every file opens in the Sculpting workspace (-=S=-, the user, 12-06: "only sculpting
   * interface in S" for now). */
  bool startup_workspace_pending = true;
  /** A tool was committed (the squeeze or L3, decision 41; the knife's confirm too): once its
   * operation is done, the selection tool last used. */
  bool knife_exit_pending = false;
  double knife_exit_time = 0.0;
  /** The selection tool last active in Object or Edit Mode (decision 41's "back to selection"). */
  std::string last_selection_tool = "builtin.select_box";
  /** Touch: the pie system was told it stands alone (without the SHARiT style's controls). */
  bool pie_alone = false;
};

static NativeUIState g_ui;

/* -------------------------------------------------------------------- */
/** \name iPad App Life-Cycle
 *
 * iOS can end a backgrounded app at any time, so leaving SHARiT with unsaved changes writes a
 * recovery copy (in the config directory, which iOS doesn't clear), offered on the next launch.
 * A memory warning frees what can be made again (spare GPU buffers, image textures), and a second
 * one soon after trims old undo steps, rather than being ended by iOS.
 * \{ */

/** Spare Metal buffers go at the next pool update (`mtl_memory.mm`). */
extern "C" void GPU_ios_memory_pressure();
/** The main loop is at its idle rate (`GHOST_SystemIOS.mm`). */
extern "C" bool GHOST_iosIsIdle();
/* The pie system alone, for Touch (`GHOST_NativeUIIOS.mm`). */
extern "C" void GHOST_iosPieSystemSet(bool on);
/* A picture of Blender's for the native menus, by name: RGBA, rows from the top
 * (`GHOST_NativeUIIOS.mm`). */
extern "C" void GHOST_iosNativeUISetImage(
    const char *name, const unsigned char *rgba, int width, int height, double scale);

/**
 * -=S=- (sculpt, 12-09; the master: "one Save picture in the whole app"): the native File menu's
 * Save shows the floppy disk Touch shows. The system has none, so Blender's own icon code draws
 * it once from the one SVG (`sharit_save.svg`, through `ICON_FILE_TICK`) and the native bar keeps
 * the image.
 */
/** Blender's SVG icon `icon`, `points` square, to the native side as the template `name`. */
static void native_image_send(const char *name, const int icon, const double points)
{
  const double scale = 3.0;
  ImBuf *ibuf = ui::svg_icon_bitmap(icon, float(points * scale), false);
  if (ibuf && ibuf->byte_buffer.data && ibuf->x > 0 && ibuf->y > 0) {
    const int w = ibuf->x, h = ibuf->y;
    Array<uchar> rows(size_t(w) * size_t(h) * 4);
    for (int y = 0; y < h; y++) {
      /* (An image buffer's rows go from the bottom.) */
      memcpy(rows.data() + size_t(y) * w * 4,
             ibuf->byte_buffer.data + size_t(h - 1 - y) * w * 4,
             size_t(w) * 4);
    }
    GHOST_iosNativeUISetImage(name, rows.data(), w, h, scale);
  }
  if (ibuf) {
    IMB_freeImBuf(ibuf);
  }
}

static void native_images_send()
{
  static bool sent = false;
  if (sent) {
    return;
  }
  sent = true;
  /* (The glyph is 10.5 of the icon's 16 units: 28 points of icon, 18 of glyph, a menu's size.) */
  native_image_send("save", ICON_FILE_TICK, 28.0);
  /* (-=S=- 12-09: the Mask, for the pie, whose largest discs show their picture at about 40
   * points: drawn at 64 so it is never enlarged.) */
  native_image_send("mask", ICON_SHARIT_MASK, 64.0);
}

static std::string recovery_dir()
{
  const std::optional<std::string> config = BKE_appdir_folder_id_create(BLENDER_USER_CONFIG,
                                                                        nullptr);
  return config ? *config + "/recovery" : std::string();
}

static std::string recovery_blend_path()
{
  const std::string dir = recovery_dir();
  return dir.empty() ? dir : dir + "/recovery.blend";
}

/** The recovered file's original path and when it was written (one line each). */
static std::string recovery_info_path()
{
  const std::string dir = recovery_dir();
  return dir.empty() ? dir : dir + "/recovery.txt";
}

/** The copy answered with "Not Now": when it was written (asked again only for a newer one). */
static std::string recovery_later_path()
{
  const std::string dir = recovery_dir();
  return dir.empty() ? dir : dir + "/later.txt";
}

/** When the recovery copy was written (0: none, or not known). */
static int64_t recovery_written_time()
{
  const std::string path = recovery_blend_path();
  if (path.empty() || !BLI_exists(path.c_str())) {
    return 0;
  }
  std::ifstream info(recovery_info_path());
  std::string original;
  int64_t written = 0;
  std::getline(info, original);
  info >> written;
  return written > 0 ? written : 1;
}

static void recovery_delete()
{
  for (const std::string &path :
       {recovery_blend_path(), recovery_info_path(), recovery_later_path()})
  {
    if (!path.empty() && BLI_exists(path.c_str())) {
      BLI_delete(path.c_str(), false, false);
    }
  }
}

/** "Not Now": the copy stays (File > Recover), and isn't offered again. */
static void recovery_later()
{
  const std::string path = recovery_later_path();
  if (!path.empty()) {
    std::ofstream later(path, std::ios::trunc);
    later << recovery_written_time() << "\n";
  }
}

/** A copy from an earlier session that this one is about to replace is kept beside it (one). */
static void recovery_keep_earlier()
{
  const std::string dir = recovery_dir();
  if (dir.empty() || recovery_written_time() == 0) {
    return;
  }
  BLI_rename_overwrite(recovery_blend_path().c_str(), (dir + "/earlier.blend").c_str());
  BLI_rename_overwrite(recovery_info_path().c_str(), (dir + "/earlier.txt").c_str());
}

static void lifecycle_log(const std::string &line);

bool WM_ios_recent_files_rebase()
{
  std::string home = getenv("HOME") ? getenv("HOME") : "";
  while (home.size() > 1 && home.back() == '/') {
    home.pop_back();
  }
  const size_t home_slash = home.rfind('/');
  if (home.empty() || home_slash == std::string::npos || home_slash == 0) {
    return false;
  }
  /* The folder that holds the app's data containers, as the path may spell it: on the iPad
   * `/private/var/mobile/Containers/Data/Application/` (also recorded without `/private`), each
   * container a `<UUID>` folder there. -=S=- (12-05): taken from the present home rather than
   * written out, so the same code serves the Mac's bench copies (their home is
   * `~/Library/Containers/<bundle>/Data`), where a check makes an old container's path. */
  const std::string parent = home.substr(0, home_slash + 1);
  std::vector<std::string> roots = {parent};
  if (parent.compare(0, 9, "/private/") == 0) {
    roots.push_back(parent.substr(8));
  }
  else {
    roots.push_back("/private" + parent);
  }
  int rebased = 0, dropped = 0;
  std::vector<std::string> seen;
  for (RecentFile &recent : G.recent_files.items_mutable()) {
    std::string path = recent.filepath ? recent.filepath : "";
    /* Only entries under a data container of an app, and not the present one (no file is
     * looked at for any other entry: Blender doesn't check its recent files when it reads them,
     * for slow drives). */
    for (const std::string &root : roots) {
      if (path.compare(0, root.size(), root) != 0) {
        continue;
      }
      const size_t slash = path.find('/', root.size());
      if (slash != std::string::npos) {
        const std::string here = home + path.substr(slash);
        if (here != path && !BLI_exists(path.c_str()) && BLI_exists(here.c_str())) {
          MEM_delete(recent.filepath);
          recent.filepath = BLI_strdup(here.c_str());
          path = here;
          rebased++;
        }
      }
      break;
    }
    if (std::find(seen.begin(), seen.end(), path) != seen.end()) {
      /* The same file a second time now (it was opened under several containers): the newer
       * entry, the first, stays. */
      MEM_delete(recent.filepath);
      BLI_freelinkN(&G.recent_files, &recent);
      dropped++;
      continue;
    }
    seen.push_back(path);
  }
  if (rebased || dropped) {
    lifecycle_log("recent files: " + std::to_string(rebased) +
                  " found under this install's container, " + std::to_string(dropped) +
                  " doubles dropped");
  }
  return rebased || dropped;
}

void WM_ios_script_driven_mark();
void WM_ios_script_driven_mark()
{
  g_ui.script_time = BLI_time_now_seconds();
}

/** Nothing but development scripts and checks used the app since launch or since a person last
 * touched it: what is unsaved is a test's, not work to offer back. */
static bool script_driven()
{
  return g_ui.script_time > 0.0 && WM_ios_touch_last_input_time() <= g_ui.script_time;
}

/**
 * A modal operator in the middle of changing data (its idname), if any: one that pushes undo or
 * blocks (a stroke, a transform). Ones that only watch, like the pre-selection highlight
 * that runs all the time, don't stop a save.
 */
static const char *modal_operator_running(wmWindowManager *wm)
{
  for (wmWindow &win : wm->windows) {
    for (wmEventHandler &handler_base : win.runtime->modalhandlers) {
      if (handler_base.type == WM_HANDLER_TYPE_OP) {
        if (wmOperator *op = reinterpret_cast<wmEventHandler_Op *>(&handler_base)->op) {
          if (op->type->flag & (OPTYPE_UNDO | OPTYPE_UNDO_GROUPED | OPTYPE_BLOCKING)) {
            return op->type->idname;
          }
        }
      }
    }
  }
  return nullptr;
}

/** A line in `Documents/lifecycle.log`: what leaving the app and memory warnings did. */
static void lifecycle_log(const std::string &line)
{
  char dir[FILE_MAX];
  if (!BKE_appdir_folder_documents(dir)) {
    return;
  }
  char path[FILE_MAX];
  BLI_path_join(path, sizeof(path), dir, "lifecycle.log");
  std::ofstream log(path, std::ios::app);
  const time_t t = time(nullptr);
  char when[32];
  strftime(when, sizeof(when), "%H:%M:%S", localtime(&t));
  log << when << " " << line << "\n";
}

/* -------------------------------------------------------------------- */
/** \name Sound and the iPad's audio session (plan decision 36, step A4)
 *
 * The system can take the sound away while the timeline plays: a call, Siri or another app's
 * audio interrupts it, headphones are pulled out, -=S=- leaves the screen. As Apple's audio
 * session guide asks of playback apps, the timeline then stops (as Pause: the frame stays), so
 * its frames don't run on without sound; after an interruption it plays on only when it was
 * playing and the system says it should resume (`AVAudioSessionInterruptionOptionShouldResume`).
 * \{ */

/** What `GHOST_SystemIOS.mm` passes on from the audio session's notifications. */
enum {
  WM_IOS_AUDIO_INTERRUPTION_BEGAN = 1,
  /** `value`: whether the system says to resume. */
  WM_IOS_AUDIO_INTERRUPTION_ENDED = 2,
  /** The device it played through is gone (`AVAudioSessionRouteChangeReasonOldDeviceUnavailable`). */
  WM_IOS_AUDIO_ROUTE_LOST = 3,
  WM_IOS_AUDIO_SERVICES_RESET = 4,
};

static struct {
  /** The timeline was stopped by an interruption and plays on when the system says so. */
  bool resume = false;
  int sync = -1;
  int mode = 1;
} g_audio_pause;

/** The window whose screen plays (not a scrub), or null. */
static wmWindow *audio_playing_window(wmWindowManager *wm)
{
  bScreen *screen = ED_screen_animation_no_scrub(wm);
  if (screen == nullptr) {
    return nullptr;
  }
  for (wmWindow &win : wm->windows) {
    if (WM_window_get_active_screen(&win) == screen) {
      return &win;
    }
  }
  return nullptr;
}

/** Runs `fn` with `win` as the context's window (and no area or region), as a press of Play in
 * that window's timeline would. */
static void audio_in_window(bContext *C, wmWindow *win, FunctionRef<void()> fn)
{
  wmWindow *prev_win = CTX_wm_window(C);
  ScrArea *prev_area = CTX_wm_area(C);
  ARegion *prev_region = CTX_wm_region(C);
  CTX_wm_window_set(C, win);
  CTX_wm_area_set(C, nullptr);
  CTX_wm_region_set(C, nullptr);
  fn();
  CTX_wm_window_set(C, prev_win);
  CTX_wm_area_set(C, prev_area);
  CTX_wm_region_set(C, prev_region);
}

/** Stops the timeline's playback where it is; false when nothing played. Notes how it played
 * (forward or back, with or without Sync) for a resume. */
static bool audio_pause_playback(bContext *C, const char *why)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  wmWindow *win = wm ? audio_playing_window(wm) : nullptr;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (screen == nullptr || screen->animtimer == nullptr) {
    return false;
  }
  if (const ScreenAnimData *sad = static_cast<const ScreenAnimData *>(
          screen->animtimer->customdata))
  {
    g_audio_pause.mode = (sad->flag & ANIMPLAY_FLAG_REVERSE) ? -1 : 1;
    g_audio_pause.sync = (sad->flag & ANIMPLAY_FLAG_SYNC) ?
                             1 :
                             ((sad->flag & ANIMPLAY_FLAG_NO_SYNC) ? 0 : -1);
  }
  /* (Play toggles: while playing it stops, the frame kept.) */
  audio_in_window(C, win, [&]() { ED_screen_animation_play(C, 0, 0); });
  lifecycle_log(std::string("audio: playback stopped: ") + why);
  return true;
}

void WM_ios_audio_event(bContext *C, const int kind, const int value)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  if (wm == nullptr) {
    return;
  }
  switch (kind) {
    case WM_IOS_AUDIO_INTERRUPTION_BEGAN:
      g_audio_pause.resume = audio_pause_playback(C, "interrupted");
      break;
    case WM_IOS_AUDIO_INTERRUPTION_ENDED: {
      const bool should_resume = value != 0;
      if (g_audio_pause.resume && should_resume && audio_playing_window(wm) == nullptr &&
          !BLI_listbase_is_empty(&wm->windows))
      {
        wmWindow *win = CTX_wm_window(C) ? CTX_wm_window(C) : wm->windows.first();
        audio_in_window(C, win, [&]() {
          ED_screen_animation_play(C, g_audio_pause.sync, g_audio_pause.mode);
        });
        lifecycle_log("audio: interruption ended: playback resumed");
      }
      else {
        lifecycle_log(should_resume ? "audio: interruption ended (nothing to resume)" :
                                      "audio: interruption ended, not to resume");
      }
      g_audio_pause.resume = false;
      break;
    }
    case WM_IOS_AUDIO_ROUTE_LOST:
      /* The headphones (or AirPods, a speaker) it played through are gone: no sound jumps to
       * the iPad's speaker. */
      audio_pause_playback(C, "the audio route was lost");
      g_audio_pause.resume = false;
      break;
    case WM_IOS_AUDIO_SERVICES_RESET:
      /* The system's audio server started again: every audio object of the app is gone. Blender
       * opens its sound device again, as when the Audio Device preference changes. */
      audio_pause_playback(C, "the audio services were reset");
      g_audio_pause.resume = false;
      ED_reset_audio_device(C);
      lifecycle_log("audio: sound device opened again");
      break;
    default:
      break;
  }
}

/** \} */

void WM_ios_app_entered_background(bContext *C)
{
  /* No sound plays in the background (-=S=- has no background audio): the timeline stops, and
   * the audio session is released at once (`CoreAudioSessionIOS.mm`), so other apps' audio
   * comes back. Nothing resumes on return. */
  audio_pause_playback(C, "the app left the screen");
  g_audio_pause.resume = false;
  /* iOS ends apps without a quit, so save changed preferences here as Blender does on quit. */
  if ((U.pref_flag & USER_PREF_FLAG_SAVE) && (G.f & G_FLAG_USERPREF_NO_SAVE_ON_EXIT) == 0 &&
      U.runtime.is_dirty)
  {
    if (BKE_blendfile_userdef_write_all(nullptr)) {
      U.runtime.is_dirty = false;
      lifecycle_log("background: preferences saved");
    }
  }
  Main *bmain = CTX_data_main(C);
  wmWindowManager *wm = CTX_wm_manager(C);
  if (bmain == nullptr || wm == nullptr) {
    lifecycle_log("background: no main or window manager");
    return;
  }
  if (wm->file_saved) {
    /* Nothing unsaved: this session's own recovery copy would only mislead. A copy from an
     * earlier session (answered "Not Now") stays. */
    lifecycle_log("background: nothing unsaved");
    if (g_ui.recovery_written) {
      recovery_delete();
      g_ui.recovery_written = false;
    }
    return;
  }
  if (script_driven()) {
    lifecycle_log("background: no recovery copy, only scripts used the app");
    return;
  }
  if (const char *op = modal_operator_running(wm)) {
    /* Mid-operation the data may not be in a state to write (as Blender's own auto-save). */
    lifecycle_log(std::string("background: not written, an operation is running: ") + op);
    return;
  }
  const std::string dir = recovery_dir();
  if (dir.empty()) {
    lifecycle_log("background: no config directory");
    return;
  }
  BLI_dir_create_recursive(dir.c_str());
  const double start = BLI_time_now_seconds();
  ED_editors_flush_edits(bmain);
  ED_image_internal_autosave_flush(bmain);

  /* Written beside, then moved over the last one, so a write cut short never loses it. */
  const std::string path = recovery_blend_path();
  const std::string temp = path + ".writing";
  ReportList reports;
  BKE_reports_init(&reports, RPT_STORE);
  const int fileflags = G.fileflags | G_FILE_RECOVER_WRITE | G_FILE_COMPRESS;
  BlendFileWriteParams params{};
  const bool written = BLO_write_file(bmain, temp.c_str(), fileflags, &params, &reports);
  BKE_reports_free(&reports);
  if (!written) {
    lifecycle_log("background: writing the recovery copy failed");
    BLI_delete(temp.c_str(), false, false);
    return;
  }
  if (!g_ui.recovery_written) {
    recovery_keep_earlier();
  }
  BLI_rename_overwrite(temp.c_str(), path.c_str());
  g_ui.recovery_written = true;
  std::ofstream info(recovery_info_path(), std::ios::trunc);
  info << BKE_main_blendfile_path(bmain) << "\n" << int64_t(time(nullptr)) << "\n";
  info.close();
  char line[128];
  SNPRINTF(line, "background: recovery copy written in %.2f s", BLI_time_now_seconds() - start);
  lifecycle_log(line);
}

/** Development memory report: the undo steps' memory. */
int64_t WM_ios_undo_memory(bContext *C)
{
  int64_t total = 0;
  if (wmWindowManager *wm = CTX_wm_manager(C)) {
    if (UndoStack *ustack = wm->runtime->undo_stack) {
      for (const UndoStep &step : ustack->steps) {
        total += int64_t(step.data_size);
      }
    }
  }
  return total;
}

void WM_ios_app_memory_warning(bContext *C)
{
  static double last_warning = -1000.0;
  const double now = BLI_time_now_seconds();
  const bool again = now - last_warning < 30.0;
  last_warning = now;

  lifecycle_log(again ? "memory warning (again): spare GPU memory, image textures, old undo steps" :
                        "memory warning: spare GPU memory, image textures");
  GPU_ios_memory_pressure();
  if (Main *bmain = CTX_data_main(C)) {
    BKE_image_free_all_textures(bmain);
  }
  /* Multires limit positions kept between strokes (refilled when next needed). */
  BKE_subdiv_ccg_limit_positions_free_all();
  if (again) {
    /* Still short of memory: keep the most recent undo steps only. */
    if (wmWindowManager *wm = CTX_wm_manager(C)) {
      if (UndoStack *ustack = wm->runtime->undo_stack) {
        BKE_undosys_stack_limit_steps_and_memory(ustack, 10, 0);
      }
    }
  }
  WM_main_add_notifier(NC_WINDOW, nullptr);
}

/** The recovery copy on offer this launch: its file's name and when it was written. */
static bool recovery_offer(std::string &r_name, std::string &r_when)
{
  const std::string path = recovery_blend_path();
  if (path.empty() || !BLI_exists(path.c_str())) {
    return false;
  }
  {
    std::ifstream later(recovery_later_path());
    int64_t answered = 0;
    if ((later >> answered) && answered == recovery_written_time()) {
      return false;
    }
  }
  std::ifstream info(recovery_info_path());
  std::string original;
  int64_t written = 0;
  std::getline(info, original);
  info >> written;
  r_name = original.empty() ? std::string("Untitled") : std::string(BLI_path_basename(original.c_str()));
  char when[64] = "";
  if (written > 0) {
    const time_t t = time_t(written);
    strftime(when, sizeof(when), "%b %e, %l:%M %p", localtime(&t));
  }
  r_when = when;
  return true;
}

/** The on-screen keyboard's bar (`GHOST_WindowIOS.mm`) and the iPad's orientation
 * (`GHOST_NativeUIIOS.mm`), for the development request below. */
extern "C" void GHOST_iosKeyboardBarState(double r_state[6]);
extern "C" void GHOST_iosKeyboardDev(const char *text);
extern "C" bool GHOST_iosDevRotate();
extern "C" void GHOST_iosCommitTextEntry(void);
extern "C" void GHOST_iosCancelTextEntry(void);

/**
 * Development: `Documents/keyboard_bar_request` holding `state`, `type:<text>` (typed as the
 * keyboard types), `hide` (the keyboard's hide key), `commit` (a touch outside the field, in
 * another window or on a native control: twice, as two touches would; the entry applies once),
 * `cancel` (the bar's Cancel: the entry ends and the value stays as it was),
 * `move:<part>` (the pointer to that part of the window's height, from the top) or `rotate` (the
 * other orientation). What
 * the keyboard and its bar are doing goes to `Documents/run/keyboard_bar.txt`.
 */
static void keyboard_bar_dev_tick(wmWindowManager *wm)
{
  static double next_check = 0.0;
  const double now = BLI_time_now_seconds();
  if (now < next_check) {
    return;
  }
  next_check = now + 0.5;
  char documents[FILE_MAX], request[FILE_MAX], report[FILE_MAX];
  if (!BKE_appdir_folder_documents(documents)) {
    return;
  }
  BLI_path_join(request, sizeof(request), documents, "keyboard_bar_request");
  if (!BLI_exists(request)) {
    return;
  }
  std::string what;
  {
    std::ifstream in(request);
    std::getline(in, what);
  }
  BLI_delete(request, false, false);
  WM_ios_script_driven_mark();
  std::string did;
  if (what.rfind("type:", 0) == 0) {
    GHOST_iosKeyboardDev(what.substr(5).c_str());
    did = "typed, ";
  }
  else if (what == "hide") {
    GHOST_iosKeyboardDev(nullptr);
    did = "hidden, ";
  }
  else if (what == "commit") {
    GHOST_iosCommitTextEntry();
    GHOST_iosCommitTextEntry();
    did = "committed, ";
  }
  else if (what == "cancel") {
    GHOST_iosCancelTextEntry();
    did = "cancelled, ";
  }
  else if (what.rfind("move:", 0) == 0) {
    /* The pointer to the middle of the window's width, that part of its height from the top
     * (popups open where the pointer is). */
    if (wmWindow *win = main_window(wm)) {
      const float part = float(atof(what.substr(5).c_str()));
      wmEvent event = *win->runtime->eventstate;
      event.type = MOUSEMOVE;
      event.val = KM_NOTHING;
      event.flag = eWM_EventFlag(0);
      copy_v2_v2_int(event.prev_xy, event.xy);
      event.xy[0] = WM_window_native_pixel_x(win) / 2;
      event.xy[1] = int(float(WM_window_native_pixel_y(win)) * (1.0f - part));
      WM_event_add(win, &event);
      copy_v2_v2_int(win->runtime->eventstate->xy, event.xy);
      did = "moved, ";
    }
  }
  else if (what == "rotate") {
    did = GHOST_iosDevRotate() ? "rotation asked, " : "rotation not possible, ";
  }
  double state[6] = {0.0};
  GHOST_iosKeyboardBarState(state);
  BLI_path_join(report, sizeof(report), documents, "run", "keyboard_bar.txt");
  std::ofstream out(report, std::ios::trunc);
  out << did << "bar " << (state[0] > 0.5 ? "on" : "off") << ", field " << int(state[1])
      << ", keys " << int(state[2]) << ", docked " << int(state[3]) << ", typing "
      << int(state[4]) << ", height " << int(state[5]) << ", style "
      << int(U.interface_style.style) << "\n";
}

/** Opens the recovery copy (as Blender's Recover Auto Save). Every window is new afterwards. */
static void recovery_open(bContext *C)
{
  const std::string path = recovery_blend_path();
  if (path.empty() || !BLI_exists(path.c_str())) {
    return;
  }
  /* Blender notes every file it reads in Recent Files, unless the read is nested in another
   * operator (`WM_file_read`: the window manager's `op_undo_depth`). This copy is deleted below:
   * noted, it stays in the list as a file that isn't there (work that had no file of its own
   * comes back under the copy's own path, and that is what Blender notes). So the read is
   * marked nested for its length; Blender carries the depth over to a window manager the load
   * makes, so it is taken back from whichever is current afterwards. */
  if (wmWindowManager *wm = CTX_wm_manager(C)) {
    wm->op_undo_depth++;
  }
  call_operator(C, "WM_OT_recover_auto_save", wm::OpCallContext::ExecDefault, [&](PointerRNA &props) {
    RNA_string_set(&props, "filepath", path.c_str());
  });
  if (wmWindowManager *wm = CTX_wm_manager(C)) {
    if (wm->op_undo_depth > 0) {
      wm->op_undo_depth--;
    }
  }
  /* Work that had no file of its own is untitled again, as it was: left under the copy's path, a
   * Save would write into the recovery folder, where the next copy goes. */
  if (Main *bmain = CTX_data_main(C)) {
    if (BLI_path_cmp(bmain->filepath, path.c_str()) == 0) {
      bmain->filepath[0] = '\0';
    }
  }
  /* What it held is open now (unsaved): the next time SHARiT goes away writes a new one. */
  recovery_delete();
  g_ui.recovery_written = false;
}

/** The offer's dialog, in every interface (`GHOST_NativeUIIOS.mm`). The answer: 0 none yet,
 * 1 Recover, 2 Not Now, 3 Delete Copy. */
extern "C" void GHOST_iosRecoveryOffer(const char *name, const char *when);
extern "C" int GHOST_iosRecoveryAnswer();
extern "C" bool GHOST_iosRecoveryDismiss();
extern "C" int GHOST_iosRecoveryShown();

/**
 * Each tick: unsaved work from a session iOS ended is offered once a launch, unless that copy was
 * answered with "Not Now" before. Development: the file `Documents/recovery_not_now_request`
 * presses "Not Now" (what happened goes to `Documents/run/recovery_not_now.txt`); holding the
 * word `ask`, it forgets a "Not Now" so the dialog comes again (the copy is never touched).
 * Returns true when a file was loaded (every window is new).
 */
static bool recovery_tick(bContext *C, wmWindowManager *wm)
{
  if (!g_ui.recovery_answered && !g_ui.recovery_offered && main_window(wm)) {
    std::string name, when;
    if (recovery_offer(name, when)) {
      g_ui.recovery_offered = true;
      GHOST_iosRecoveryOffer(name.c_str(), when.c_str());
      lifecycle_log("recovery: offered (" + when + ")");
    }
    else {
      g_ui.recovery_answered = true;
    }
  }
  static double next_check = 0.0;
  const double now = BLI_time_now_seconds();
  if (now >= next_check) {
    next_check = now + 0.5;
    char documents[FILE_MAX];
    if (BKE_appdir_folder_documents(documents)) {
      char request[FILE_MAX], report[FILE_MAX];
      BLI_path_join(request, sizeof(request), documents, "recovery_not_now_request");
      if (BLI_exists(request)) {
        std::string what;
        {
          std::ifstream in(request);
          in >> what;
        }
        BLI_delete(request, false, false);
        WM_ios_script_driven_mark();
        BLI_path_join(report, sizeof(report), documents, "run", "recovery_not_now.txt");
        std::ofstream out(report, std::ios::trunc);
        if (what == "state") {
          /* Development: only says what is on screen. */
          const int shown = GHOST_iosRecoveryShown();
          out << (shown == 2 ? "dialog showing" : shown == 1 ? "window without its dialog" :
                                                               "no dialog")
              << "\n";
          return false;
        }
        const bool up = GHOST_iosRecoveryDismiss();
        if (what == "ask") {
          /* Development: the answer forgotten (the copy untouched), so the dialog comes again. */
          BLI_delete(recovery_later_path().c_str(), false, false);
          g_ui.recovery_answered = false;
          g_ui.recovery_offered = false;
          out << "asking again";
        }
        else if (what == "recover") {
          /* Development: "Recover", only for a copy a test made (its recorded name says so);
           * never the user's. */
          std::ifstream info(recovery_info_path());
          std::string original;
          std::getline(info, original);
          info.close();
          if (original == "SHARiT recovery test") {
            out << "recovered the test copy\n";
            out.close();
            g_ui.recovery_answered = true;
            lifecycle_log("recovery: Recover (development request, a test copy)");
            recovery_open(C);
            return true;
          }
          out << "refused: not a test copy";
        }
        else {
          if (up) {
            g_ui.recovery_answered = true;
            recovery_later();
            lifecycle_log("recovery: Not Now (development request)");
          }
          out << (up ? "pressed Not Now" : "no dialog");
        }
        out << ", copy " << (recovery_written_time() ? "kept" : "none") << ", written "
            << recovery_written_time() << "\n";
      }
    }
  }
  if (g_ui.recovery_offered && !g_ui.recovery_answered) {
    const int answer = GHOST_iosRecoveryAnswer();
    if (answer == 0) {
      return false;
    }
    g_ui.recovery_answered = true;
    if (answer == 1) {
      lifecycle_log("recovery: Recover");
      recovery_open(C);
      return true;
    }
    if (answer == 2) {
      lifecycle_log("recovery: Not Now");
      recovery_later();
    }
    else {
      lifecycle_log("recovery: Delete Copy");
      recovery_delete();
    }
  }
  return false;
}

/** \} */

/** \} */

/* -------------------------------------------------------------------- */
/** \name Showing and Hiding Blender's Interface
 * \{ */

static void enter_focus(bContext *C, wmWindow *win)
{
  bScreen *screen = WM_window_get_active_screen(win);
  if (screen == nullptr) {
    return;
  }
  if (screen->state == SCREENFULL) {
    /* Kept from before (a file saved in the native interface): ours to leave on Classic. */
    g_ui.entered_focus = true;
    return;
  }
  const ViewTarget target = target_view(win);
  if (target.area == nullptr) {
    return;
  }
  ContextOverride override(C, win, target.area, target.region);
  call_operator(C, "SCREEN_OT_screen_full_area", wm::OpCallContext::ExecDefault, [](PointerRNA &p) {
    RNA_boolean_set(&p, "use_hide_panels", true);
  });
  g_ui.entered_focus = true;
}

static void leave_focus(bContext *C, wmWindow *win)
{
  if (!g_ui.entered_focus) {
    return;
  }
  g_ui.entered_focus = false;
  bScreen *screen = WM_window_get_active_screen(win);
  if (screen == nullptr || screen->state != SCREENFULL) {
    return;
  }
  const ViewTarget target = target_view(win);
  if (target.area == nullptr) {
    return;
  }
  ContextOverride override(C, win, target.area, target.region);
  call_operator(C, "SCREEN_OT_back_to_previous", wm::OpCallContext::ExecDefault);
}

/**
 * Classic shows Blender's whole layout. The native interface works in a full-screen 3D Viewport
 * (top bar, status bar, header and tool bar hidden), and a file saved then keeps that state: each
 * later round of full screen saved the hidden regions again. Leave any full screen, and show the
 * top bar, the status bar and each 3D Viewport's header and tool bar.
 */
static void classic_repair_layout(bContext *C, wmWindow *win)
{
  bScreen *screen = WM_window_get_active_screen(win);
  if (screen == nullptr) {
    return;
  }
  if (screen->state == SCREENFULL) {
    if (ScrArea *area = screen->areabase.first()) {
      ContextOverride override(C, win, area, BKE_area_find_region_type(area, RGN_TYPE_WINDOW));
      call_operator(C, "SCREEN_OT_back_to_previous", wm::OpCallContext::ExecDefault);
    }
    screen = WM_window_get_active_screen(win);
    if (screen == nullptr || screen->state == SCREENFULL) {
      return;
    }
  }
  g_ui.entered_focus = false;
  for (ScrArea &glob_area : win->global_areas.areabase) {
    glob_area.global->flag &= ~GLOBAL_AREA_IS_HIDDEN;
  }
  for (ScrArea &area : screen->areabase) {
    if (area.spacetype != SPACE_VIEW3D) {
      continue;
    }
    for (ARegion &region : area.regionbase) {
      if (ELEM(region.regiontype, RGN_TYPE_HEADER, RGN_TYPE_TOOLS) &&
          (region.flag & RGN_FLAG_HIDDEN))
      {
        region.flag &= ~RGN_FLAG_HIDDEN;
        ContextOverride override(C, win, &area, &region);
        ED_region_visibility_change_update(C, &area, &region);
      }
    }
  }
  screen->do_refresh = true;
  WM_event_add_notifier(C, NC_SCREEN | NA_EDITED, nullptr);
}

/**
 * Classic Desktop: the factory startup's Layout workspace with the sizes the user picked (sign-off
 * hand test, "make sure the desktop mode starts by default with the current spacing ... this
 * would be a good size to me"): the Outliner and Properties column 22.1 % of the window's width,
 * the Outliner 30.5 % of that column's height, the Timeline 11.9 % of the editors' height.
 * Moved with Blender's own edge move, once the screen is laid out; nothing is saved.
 * Returns false while the screen isn't laid out yet (asked again next tick).
 */
static bool desktop_layout_sizes(bContext *C, wmWindow *win)
{
  bScreen *screen = WM_window_get_active_screen(win);
  WorkSpace *ws = WM_window_get_active_workspace(win);
  if (screen == nullptr || ws == nullptr || screen->state != SCREENNORMAL) {
    return true;
  }
  if (!STREQ(ws->id.name + 2, "Layout")) {
    return true; /* Only the Layout workspace has this arrangement in the factory file. */
  }
  ScrArea *view = nullptr, *outliner = nullptr, *properties = nullptr, *timeline = nullptr;
  for (ScrArea &area : screen->areabase) {
    if (area.winx <= 1 || area.winy <= 1) {
      return false; /* Not laid out yet. */
    }
    switch (area.spacetype) {
      case SPACE_VIEW3D:
        if (view == nullptr || area.winx * area.winy > view->winx * view->winy) {
          view = &area;
        }
        break;
      case SPACE_OUTLINER:
        outliner = outliner ? outliner : &area;
        break;
      case SPACE_PROPERTIES:
        properties = properties ? properties : &area;
        break;
      case SPACE_ACTION:
      case SPACE_GRAPH:
        timeline = timeline ? timeline : &area;
        break;
      default:
        break;
    }
  }
  if (!view || !outliner || !properties) {
    return true;
  }
  ScrArea *view_area = view;
  ARegion *view_region = BKE_area_find_region_type(view_area, RGN_TYPE_WINDOW);
  auto move = [&](const int x, const int y, const int delta) {
    if (abs(delta) < 2) {
      return;
    }
    ContextOverride override(C, win, view_area, view_region);
    call_operator(C, "SCREEN_OT_area_move", wm::OpCallContext::ExecDefault, [&](PointerRNA &p) {
      RNA_int_set(&p, "x", x);
      RNA_int_set(&p, "y", y);
      RNA_int_set(&p, "delta", delta);
    });
  };
  const int win_w = WM_window_native_pixel_x(win);
  /* The column's left edge (the edge between the 3D view and the Outliner and Properties). */
  {
    const int edge = outliner->totrct.xmin;
    const int target = int(float(win_w) * (1.0f - 0.221f));
    move(edge, (outliner->totrct.ymin + outliner->totrct.ymax) / 2, target - edge);
  }
  /* The edge between the Outliner (above) and Properties. */
  {
    const int top = outliner->totrct.ymax, bottom = properties->totrct.ymin;
    const int edge = outliner->totrct.ymin;
    const int target = top - int(float(top - bottom) * 0.305f);
    move((outliner->totrct.xmin + outliner->totrct.xmax) / 2, edge, target - edge);
  }
  /* The edge between the 3D view and the Timeline under it. */
  if (timeline && timeline->totrct.xmax <= view->totrct.xmax + 2) {
    const int top = view->totrct.ymax, bottom = timeline->totrct.ymin;
    const int edge = timeline->totrct.ymax;
    const int target = bottom + int(float(top - bottom) * 0.119f);
    move((timeline->totrct.xmin + timeline->totrct.xmax) / 2, edge, target - edge);
  }
  lifecycle_log("classic desktop: the factory startup's Layout sizes set");
  return true;
}

static void canvas_spaces(wmWindow *win, FunctionRef<void(bScreen &, View3D &)> fn)
{
  bScreen *screen = WM_window_get_active_screen(win);
  if (screen == nullptr) {
    return;
  }
  for (ScrArea &area : screen->areabase) {
    if (area.spacetype == SPACE_VIEW3D) {
      fn(*screen, *area.spacedata.first_as<View3D>());
    }
  }
}

static bool canvas_property(bScreen &screen,
                            View3D &v3d,
                            const char *path,
                            PointerRNA &r_ptr,
                            PropertyRNA *&r_prop)
{
  PointerRNA space_ptr = RNA_pointer_create_discrete(&screen.id, RNA_SpaceView3D, &v3d);
  return RNA_path_resolve_property(&space_ptr, path, &r_ptr, &r_prop);
}

static void apply_canvas(bContext *C, wmWindow *win)
{
  canvas_spaces(win, [&](bScreen &screen, View3D &v3d) {
    /* No asset shelf (the sculpt pie picks brushes). Read-only outside the modes that have one. */
    {
      PointerRNA space_ptr = RNA_pointer_create_discrete(&screen.id, RNA_SpaceView3D, &v3d);
      PropertyRNA *prop = RNA_struct_find_property(&space_ptr, "show_region_asset_shelf");
      if (prop && RNA_property_editable(&space_ptr, prop) &&
          RNA_property_boolean_get(&space_ptr, prop))
      {
        RNA_property_boolean_set(&space_ptr, prop, false);
        RNA_property_update(C, &space_ptr, prop);
      }
    }
    /* The sculpt material gray: kept in step with the Brush & Material sheet. */
    {
      WMIOSSculptLook look;
      WM_ios_sculpt_look(&look);
      float3 &color = *reinterpret_cast<float3 *>(v3d.shading.single_color);
      g_ui.single_color_backup.add(&v3d, color);
      const float3 wanted(look.material_gray);
      if (color != wanted) {
        color = wanted;
        WM_main_add_notifier(NC_SPACE | ND_SPACE_VIEW3D, nullptr);
      }
    }
    if (g_ui.canvas_backup.contains(&v3d)) {
      return;
    }
    /* Keep the space's own settings first, so a failure part way can't lose them. */
    Array<int> kept(canvas_settings_num, -1);
    for (int i = 0; i < canvas_settings_num; i++) {
      PointerRNA ptr;
      PropertyRNA *prop;
      if (!canvas_property(screen, v3d, canvas_settings[i].path, ptr, prop)) {
        continue;
      }
      kept[i] = canvas_settings[i].value_enum ? RNA_property_enum_get(&ptr, prop) :
                                                int(RNA_property_boolean_get(&ptr, prop));
    }
    g_ui.canvas_backup.add(&v3d, kept);
    for (int i = 0; i < canvas_settings_num; i++) {
      PointerRNA ptr;
      PropertyRNA *prop;
      if (!canvas_property(screen, v3d, canvas_settings[i].path, ptr, prop)) {
        continue;
      }
      if (canvas_settings[i].value_enum) {
        int value;
        if (RNA_property_enum_value(C, &ptr, prop, canvas_settings[i].value_enum, &value)) {
          RNA_property_enum_set(&ptr, prop, value);
        }
      }
      else {
        RNA_property_boolean_set(
            &ptr, prop, canvas_bool(canvas_settings[i], WM_window_get_active_workspace(win)));
      }
      RNA_property_update(C, &ptr, prop);
    }
  });
}

static void restore_canvas(bContext *C, wmWindow *win)
{
  canvas_spaces(win, [&](bScreen &screen, View3D &v3d) {
    if (const float3 *color = g_ui.single_color_backup.lookup_ptr(&v3d)) {
      copy_v3_v3(v3d.shading.single_color, *color);
    }
    const Array<int> *kept = g_ui.canvas_backup.lookup_ptr(&v3d);
    if (kept == nullptr) {
      return;
    }
    for (int i = 0; i < canvas_settings_num; i++) {
      PointerRNA ptr;
      PropertyRNA *prop;
      if ((*kept)[i] == -1 || !canvas_property(screen, v3d, canvas_settings[i].path, ptr, prop)) {
        continue;
      }
      if (canvas_settings[i].value_enum) {
        RNA_property_enum_set(&ptr, prop, (*kept)[i]);
      }
      else {
        RNA_property_boolean_set(&ptr, prop, (*kept)[i] != 0);
      }
      RNA_property_update(C, &ptr, prop);
    }
  });
  g_ui.canvas_backup.clear();
  g_ui.single_color_backup.clear();
}

static void set_enabled(bContext *C, wmWindow *win, const bool enabled)
{
  if (g_ui.enabled == enabled) {
    return;
  }
  const bool was_enabled = g_ui.enabled.value_or(false);
  g_ui.last_state_json.clear();
  g_ui.hidden_for_window = false;
  if (enabled) {
    /* Renders show in the current area, not a separate window over the controls. */
    if (U.render_display_type != USER_RENDER_DISPLAY_AREA) {
      g_ui.render_display = U.render_display_type;
      U.render_display_type = USER_RENDER_DISPLAY_AREA;
    }
    /* Straight into the native interface. */
    if ((U.uiflag & USER_SPLASH_DISABLE) == 0) {
      g_ui.splash_disabled = 0;
      U.uiflag |= USER_SPLASH_DISABLE;
    }
    if (win) {
      enter_focus(C, win);
    }
  }
  else if (was_enabled) {
    /* Switching back to Classic (a Classic start has nothing to undo). */
    if (U.render_display_type == USER_RENDER_DISPLAY_AREA) {
      U.render_display_type = g_ui.render_display != -1 ?
                                  eUserpref_RenderDisplayType(g_ui.render_display) :
                                  USER_RENDER_DISPLAY_WINDOW;
    }
    g_ui.render_display = -1;
    if (g_ui.splash_disabled == 0) {
      U.uiflag &= ~USER_SPLASH_DISABLE;
    }
    g_ui.splash_disabled = -1;
    if (win) {
      leave_focus(C, win);
      restore_canvas(C, win);
    }
    g_ui.classic_repair_pending = true;
  }
  /* Last, so the launch cover lifts only once Blender's own interface is hidden. */
  WM_ios_native_ui_set_enabled(enabled);
  g_ui.enabled = enabled;
  WM_main_add_notifier(NC_WINDOW, nullptr);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name State (Blender -> Native)
 * \{ */

/** (-=S=- sculpt, 12-09, the user: "also make a pie menu for grease pencil") The name of Grease
 * Pencil's pie for the object's mode (the native side has the palettes and a file of the
 * user's changes for each, `GHOST_NativeUIIOS.mm` #pie_gpencil_defaults), or null: no pie. */
static const char *gpencil_pie_context(const Object *ob)
{
  if (ob == nullptr || ob->type != OB_GREASE_PENCIL) {
    return nullptr;
  }
  switch (ob->mode) {
    case OB_MODE_PAINT_GREASE_PENCIL:
      return "gpencil_draw";
    default:
      return nullptr;
  }
}

static Paint *active_paint(wmWindow *win, Object *ob)
{
  if (ob == nullptr || !((ob->mode & OB_MODE_ALL_PAINT) || gpencil_pie_context(ob))) {
    return nullptr;
  }
  Main *bmain = G_MAIN;
  return BKE_paint_get_active(
      *bmain, WM_window_get_active_scene(win), WM_window_get_active_view_layer(win));
}

static MultiresModifierData *multires_modifier(Object *ob)
{
  if (ob == nullptr || ob->type != OB_MESH) {
    return nullptr;
  }
  return reinterpret_cast<MultiresModifierData *>(
      BKE_modifiers_findby_type(ob, eModifierType_Multires));
}

static void add_slider(serialize::ArrayValue &sliders,
                       const char *key,
                       const char *label,
                       const char *unit,
                       const double value,
                       const double min,
                       const double max)
{
  std::shared_ptr<serialize::DictionaryValue> slider = sliders.append_dict();
  slider->append_str("key", key);
  slider->append_str("label", label);
  slider->append_str("unit", unit);
  slider->append_double("value", value);
  slider->append_double("min", min);
  slider->append_double("max", max);
}

static void add_button(serialize::ArrayValue &items,
                       const char *key,
                       const char *label,
                       const char *symbol,
                       FunctionRef<void(serialize::DictionaryValue &)> extra = nullptr)
{
  std::shared_ptr<serialize::DictionaryValue> button = items.append_dict();
  button->append_str("type", "button");
  button->append_str("key", key);
  button->append_str("label", label);
  button->append_str("symbol", symbol);
  if (extra) {
    extra(*button);
  }
}

/** The active sculpt brush (as a brush asset) or non-brush tool, for the sculpt pie. */
static void add_current_entry(bContext *C, serialize::DictionaryValue &state, Paint *paint)
{
  const bToolRef *tref = WM_toolsystem_ref_from_context(C);
  const StringRefNull tool_id = tref ? StringRefNull(tref->idname) : StringRefNull("");
  if (!tool_id.is_empty() && tool_id != "builtin.brush" && !tool_id.startswith("builtin_brush."))
  {
    std::shared_ptr<serialize::DictionaryValue> entry = state.append_dict("current_entry");
    entry->append_str("kind", "tool");
    entry->append_str("idname", tool_id);
    return;
  }
  const Brush *brush = paint ? BKE_paint_brush(paint) : nullptr;
  const AssetWeakReference *ref = paint ? paint->brush_asset_reference : nullptr;
  if (brush == nullptr || ref == nullptr || ref->relative_asset_identifier == nullptr) {
    return;
  }
  std::shared_ptr<serialize::DictionaryValue> entry = state.append_dict("current_entry");
  entry->append_str("kind", "brush");
  entry->append_str("name", brush->id.name + 2);
  entry->append_str("library_type",
                    enum_identifier(rna_enum_asset_library_type_items, ref->asset_library_type));
  entry->append_str("library_id",
                    ref->asset_library_identifier ? ref->asset_library_identifier : "");
  entry->append_str("relative", ref->relative_asset_identifier);
}

static bool knife_running(wmWindow *win);
static bool commit_wanted(bContext *C, wmWindow *win, const ViewTarget &target);

static std::string build_state(bContext *C, wmWindow *win, const ViewTarget &target)
{
  Main *bmain = CTX_data_main(C);
  serialize::DictionaryValue state;

  const char *filepath = BKE_main_blendfile_path(bmain);
  state.append_str("file", filepath[0] ? BLI_path_basename(filepath) : "Untitled");
  state.append_str("filepath", filepath);
  /* -=S=- (sculpt, 12-10): what one finger does (decision 44), for what opens at the hand: in
   * Fingers the pie and the quick meters open where the finger last was. */
  state.append_str("work_with",
                   U.interface_style.work_with == USER_WORK_WITH_PENCIL ? "PENCIL" : "FINGERS");
  WorkSpace *workspace = WM_window_get_active_workspace(win);
  state.append_str("workspace", workspace ? workspace->id.name + 2 : "");
  std::shared_ptr<serialize::ArrayValue> workspaces = state.append_array("workspaces");
  {
    /* -=S=- (the user, 12-06): "only sculpting interface in S" for now. The switcher offers
     * Sculpting alone (shown as its name, not a menu), or the workspace showing when the file has
     * no Sculpting. */
    const bool has_sculpting = BKE_libblock_find_name(bmain, ID_WS, "Sculpting") != nullptr;
    workspaces->append_str(has_sculpting ? "Sculpting" :
                                           (workspace ? workspace->id.name + 2 : ""));
  }
  /* The left tool palette is off (the sculpt pie picks tools). */
  state.append_array("tools");
  state.append_str("active_tool", "");
  state.append_bool("show_brushes", false);

  if (target.area == nullptr) {
    /* No 3D Viewport: a render is showing (or another editor fills the window). */
    state.append_bool("render_view", render_view(win).area != nullptr);
    state.append_array("sliders");
    state.append_bool("can_undo", false);
    state.append_bool("can_redo", false);
    return to_json(state);
  }

  ContextOverride override(C, win, target.area, target.region);
  Object *ob = active_object(win);
  const int mode = ob ? ob->mode : OB_MODE_OBJECT;
  state.append_str("mode", enum_identifier(rna_enum_object_mode_items, mode));
  /* The mode menu is hidden (the workspace sets the mode), only the current mode is listed. */
  {
    std::shared_ptr<serialize::ArrayValue> modes = state.append_array("modes");
    std::shared_ptr<serialize::ArrayValue> item = modes->append_array();
    item->append_str(enum_identifier(rna_enum_object_mode_items, mode));
    item->append_str(enum_identifier(rna_enum_object_mode_items, mode));
    item->append_str("cube");
  }

  /* Brush values for the quick meters (L1 Size, L2 Falloff, both Strength). */
  Paint *paint = active_paint(win, ob);
  std::shared_ptr<serialize::ArrayValue> sliders = state.append_array("sliders");
  if (Brush *brush = paint ? BKE_paint_brush(paint) : nullptr) {
    /* What a meter sweeps is the soft range of Blender's own property (what the brush may hold,
     * the hard range, is #brush_value_set's). Size: the meter has always swept to 500 pixels,
     * half of Blender's soft range; that stays, a full sweep would be twice as fast. */
    using ed::sharit_sculpt::BrushValue;
    ed::sharit_sculpt::BrushValueRange size, strength, falloff;
    if (gpencil_pie_context(ob)) {
      /* (-=S=- sculpt, 12-09) Grease Pencil: Size and Strength, the two Blender itself shows
       * first for these brushes (`brush_basic_grease_pencil_paint_settings`) and the two its
       * radial control changes there (F and Shift F, `_template_paint_radial_control`); no
       * third (the master's ruling: L2 alone does nothing). Size is the brush's size in pixels,
       * as the radial control's; a brush that draws at a size kept in the scene has that size
       * follow by the same ratio (#ed::sharit_sculpt::brush_value_set). */
      if (ed::sharit_sculpt::brush_value_range(C, BrushValue::Size, &size) &&
          ed::sharit_sculpt::brush_value_range(C, BrushValue::Strength, &strength))
      {
        /* (A brush may hold more than the meter's 500: Blender's Airbrush is 670 across. The
         * meter then sweeps to what the brush holds, so its first move does not throw the size
         * back to 500.) */
        const double size_now = BKE_brush_size_get(paint, brush);
        add_slider(*sliders, "size", "Size", "px", size_now, size.soft_min,
                   std::max(std::min(size.soft_max, 500.0), size_now));
        add_slider(*sliders, "strength", "Strength", "%", BKE_brush_alpha_get(paint, brush),
                   strength.soft_min, strength.soft_max);
      }
    }
    else if (ed::sharit_sculpt::brush_value_range(C, BrushValue::Size, &size) &&
             ed::sharit_sculpt::brush_value_range(C, BrushValue::Strength, &strength) &&
             ed::sharit_sculpt::brush_value_range(C, BrushValue::Falloff, &falloff))
    {
      add_slider(*sliders, "size", "Size", "px", BKE_brush_size_get(paint, brush), size.soft_min,
                 std::min(size.soft_max, 500.0));
      add_slider(*sliders, "strength", "Strength", "%", BKE_brush_alpha_get(paint, brush),
                 strength.soft_min, strength.soft_max);
      /* Falloff: how soft the brush edge is (100% fully soft, 0% a hard edge). */
      add_slider(*sliders, "falloff", "Falloff", "%", 1.0 - brush->hardness, falloff.soft_min,
                 falloff.soft_max);
    }
  }

  /* The subdivision panel (Sculpt Mode), top to bottom: Divide (it never moves), the level slider,
   * Reconstruct, then Delete Higher / Lower. */
  std::shared_ptr<serialize::ArrayValue> panel = state.append_array("panel");
  /* While the sculpting rail shows (`sharit_sculpt_rail.mm`), its Divide panel has these
   * controls: the older panel stays empty, and so hidden. */
  if (mode == OB_MODE_SCULPT && ob && ob->type == OB_MESH && !ed::sharit::sculpt_rail_shown()) {
    /* Bold icons only (the labels stay for VoiceOver and tooltips), both about 23 points tall. */
    add_button(*panel, "multires_divide", "Divide", "divide", [](serialize::DictionaryValue &b) {
      b.append_bool("icon_only", true);
      b.append_int("symbol_size", 30);
    });
    MultiresModifierData *mmd = multires_modifier(ob);
    const bool has_levels = mmd && mmd->totlvl > 0;
    if (has_levels) {
      std::shared_ptr<serialize::DictionaryValue> slider = panel->append_dict();
      slider->append_str("type", "slider");
      slider->append_str("key", "subdiv");
      slider->append_str("label", "Multires Level");
      /* Icons and numbers only on the native interface: the label is for VoiceOver. */
      slider->append_bool("hide_label", true);
      slider->append_str("unit", "level");
      slider->append_double("value", mmd->sculptlvl);
      slider->append_double("min", 0.0);
      slider->append_double("max", mmd->totlvl);
    }
    add_button(*panel,
               "multires_reconstruct",
               "Reconstruct",
               "arrow.triangle.2.circlepath",
               [](serialize::DictionaryValue &b) { b.append_bool("icon_only", true); });
    if (has_levels) {
      /* At the bottom: delete the levels above / below the current one. */
      std::shared_ptr<serialize::DictionaryValue> row = panel->append_dict();
      row->append_str("type", "row");
      std::shared_ptr<serialize::ArrayValue> items = row->append_array("items");
      const bool higher = mmd->sculptlvl < mmd->totlvl, lower = mmd->sculptlvl > 0;
      add_button(*items, "multires_delete_higher", "Delete Higher", "trash", [&](auto &b) {
        b.append_str("badge", "arrow.up");
        b.append_bool("destructive", true);
        b.append_bool("enabled", higher);
      });
      add_button(*items, "multires_delete_lower", "Delete Lower", "trash", [&](auto &b) {
        b.append_str("badge", "arrow.down");
        b.append_bool("destructive", true);
        b.append_bool("enabled", lower);
      });
    }
  }

  /* The pies (their palettes are native): Sculpt Mode's and Edit Mesh's, with the current entry. */
  const bool edit_mesh = ob && ob->type == OB_MESH && (ob->mode & OB_MODE_EDIT);
  state.append_bool("sculpt", mode == OB_MODE_SCULPT);
  state.append_bool("edit_mesh", edit_mesh);
  /* The knife is cutting: the Pencil squeeze ends the cut line, L3 finishes. */
  state.append_bool("knife", edit_mesh && knife_running(win));
  /* Decision 41: a squeeze or L3 commits the tool (else the pie, as before). */
  state.append_bool("commit", commit_wanted(C, win, target));
  const char *gpencil_pie = gpencil_pie_context(ob);
  state.append_str("pie_context",
                   mode == OB_MODE_SCULPT ? "sculpt" :
                   edit_mesh             ? "edit_mesh" :
                   gpencil_pie           ? gpencil_pie :
                                           "");
  state.append_str("mode_name", enum_identifier(rna_enum_object_mode_items, mode));
  if (mode == OB_MODE_SCULPT || gpencil_pie) {
    add_current_entry(C, state, paint);
  }
  else if (edit_mesh) {
    const ToolSettings *ts = CTX_data_tool_settings(C);
    const short select_mode = ts ? ts->selectmode : SCE_SELECT_VERTEX;
    state.append_str("select_mode",
                     select_mode == SCE_SELECT_VERTEX ? "VERT" :
                     select_mode == SCE_SELECT_EDGE   ? "EDGE" :
                     select_mode == SCE_SELECT_FACE   ? "FACE" :
                                                        "MULTI");
    state.append_bool("proportional", ts && (ts->proportional_edit & PROP_EDIT_USE));
    add_current_entry(C, state, nullptr);
  }

  /* The active mesh's symmetry axes (the top bar's button by the orientation). */
  {
    PointerRNA sym_ptr;
    if (mesh_symmetry_ptr(CTX_data_active_object(C), sym_ptr)) {
      std::string axes;
      for (const char *axis : {"x", "y", "z"}) {
        if (RNA_boolean_get(&sym_ptr, (std::string("use_mirror_") + axis).c_str())) {
          axes += char(std::toupper(axis[0]));
        }
      }
      state.append_str("symmetry", axes);
    }
    if (g_ui.symmetry_tap != 0 && g_ui.symmetry_tap_turns >= 2) {
      state.append_int("symmetry_tap", g_ui.symmetry_tap);
    }
  }

  /* The recovery copy kept from a session iOS ended (the File menu's "Recover Unsaved Work"). */
  if (g_ui.recovery_answered) {
    if (const int64_t written = recovery_written_time()) {
      char when[64] = "Unsaved work";
      if (written > 1) {
        const time_t t = time_t(written);
        strftime(when, sizeof(when), "%b %e, %l:%M %p", localtime(&t));
      }
      state.append_str("recovery_copy", when);
    }
  }

  /* The transform orientation (the top bar's button by the gear, always there). */
  if (Scene *scene_orient = CTX_data_scene(C)) {
    PointerRNA slot;
    if (orientation_slot(scene_orient, slot)) {
      const int type = RNA_enum_get(&slot, "type");
      const char *identifier = nullptr;
      PropertyRNA *prop = RNA_struct_find_property(&slot, "type");
      RNA_property_enum_identifier(C, &slot, prop, type, &identifier);
      state.append_str("orientation", identifier ? identifier : "GLOBAL");
    }
  }

  state.append_bool("can_undo", operator_poll(C, "ED_OT_undo"));
  state.append_bool("can_redo", operator_poll(C, "ED_OT_redo"));
  return to_json(state);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Commands (Native -> Blender)
 * \{ */

/** Loading a file frees every window, screen and area: nothing from before may be used after. */
static bool is_file_load_operator(const StringRef id)
{
  return ELEM(id,
              "wm.read_homefile",
              "wm.open_mainfile",
              "wm.revert_mainfile",
              "wm.recover_last_session");
}

static void set_mode(bContext *C, const char *mode)
{
  call_operator(C, "OBJECT_OT_mode_set", wm::OpCallContext::ExecRegionWin, [&](PointerRNA &p) {
    RNA_enum_set_identifier(C, &p, "mode", mode);
  });
}

static void set_tool(bContext *C, Object *ob, const char *idname)
{
  ed::sharit_sculpt::tool_set(C, ob, idname);
}

/** The knife's cut is under way (its modal operator runs in the window). */
static const wmOperator *knife_operator(wmWindow *win)
{
  for (wmEventHandler &handler : win->runtime->modalhandlers) {
    if (handler.type != WM_HANDLER_TYPE_OP) {
      continue;
    }
    const wmOperator *op = reinterpret_cast<wmEventHandler_Op &>(handler).op;
    if (op && op->type && STREQ(op->type->idname, "MESH_OT_knife_tool")) {
      return op;
    }
  }
  return nullptr;
}

static bool knife_running(wmWindow *win)
{
  return knife_operator(win) != nullptr;
}

/* -------------------------------------------------------------------- */
/** \name Committing a tool (decision 41)
 *
 * The user, 12-06: "L3 and Squeeze should both be able to commit any modeling tool ... commit
 * the tool and exit and go back to selection mode". In Touch, outside Sculpt Mode: a running
 * tool operation is confirmed as Blender's Enter does (Enter is the confirm of the Transform,
 * Bevel and Knife modal keymaps, `blender_default.py`, and of the inset and loop cut modals,
 * `editmesh_inset.cc`, `editmesh_loopcut.cc`); then, or when a tool is merely active, the
 * selection tool last used. With a selection tool active and nothing running, the pie as before.
 * \{ */

static bool is_selection_tool(const char *idname)
{
  return STREQ(idname, "builtin.select") || STREQ(idname, "builtin.select_box") ||
         STREQ(idname, "builtin.select_circle") || STREQ(idname, "builtin.select_lasso");
}

/** A tool's operation running in the window (an undoable modal operator: transform, extrude,
 * bevel, inset, loop cut and slide, the knife...; not the view's navigation). */
static const wmOperator *tool_operation(wmWindow *win)
{
  for (wmEventHandler &handler : win->runtime->modalhandlers) {
    if (handler.type != WM_HANDLER_TYPE_OP) {
      continue;
    }
    const wmOperator *op = reinterpret_cast<wmEventHandler_Op &>(handler).op;
    if (op && op->type && (op->type->flag & OPTYPE_UNDO)) {
      return op;
    }
  }
  return nullptr;
}

/** Whether a squeeze or L3 commits now (else they open the pie or the picker as before). */
static bool commit_wanted(bContext *C, wmWindow *win, const ViewTarget &target)
{
  Object *ob = active_object(win);
  if (ob && !ELEM(ob->mode, OB_MODE_OBJECT, OB_MODE_EDIT)) {
    /* (-=S=- sculpt, 12-09) Grease Pencil's Draw Mode: a shape of the pie's Shapes palette
     * (Line, Box, Circle...) stays open to changes after the Pencil lifts, until it is
     * confirmed (`grease_pencil_primitive.cc`: Enter, "Primitive Tool Modal Map"). There is no
     * Enter on the glass, so the squeeze and L3 confirm it, as they do a modeling tool's
     * operation; the tool stays (there is no selection tool to go back to here). */
    if (gpencil_pie_context(ob)) {
      const wmOperator *op = tool_operation(win);
      return op && StringRef(op->type->idname).startswith("GREASE_PENCIL_OT_primitive_");
    }
    return false; /* Sculpt Mode keeps its squeeze and L3 (and the paint modes theirs). */
  }
  if (tool_operation(win)) {
    return true;
  }
  if (target.area == nullptr) {
    return false;
  }
  ContextOverride override(C, win, target.area, target.region);
  const bToolRef *tref = WM_toolsystem_ref_from_context(C);
  return tref && !is_selection_tool(tref->idname);
}

/** \} */

/** A key or button pressed and released, as if typed or clicked where the Pencil is. */
static void send_press(wmWindow *win, const short type)
{
  wmEvent event = *win->runtime->eventstate;
  event.type = wmEventType(type);
  event.flag = eWM_EventFlag(0);
  event.modifier = wmEventModifierFlag(0);
  event.val = KM_PRESS;
  WM_event_add(win, &event);
  event.val = KM_RELEASE;
  WM_event_add(win, &event);
}

/** Runs a pie's operator entry (`idname`, with `props`) where the Pencil is, as a click would. */
static void run_entry_operator(bContext *C, const serialize::DictionaryValue &entry)
{
  const std::string idname = json_string(entry, "idname");
  if (idname.empty()) {
    return;
  }
  const serialize::DictionaryValue *props = entry.lookup_dict("props");
  call_operator(C, idname.c_str(), wm::OpCallContext::InvokeDefault, [&](PointerRNA &p) {
    if (props == nullptr) {
      return;
    }
    for (const serialize::DictionaryValue::Item &item : props->elements()) {
      const std::string &key = item.first;
      PropertyRNA *prop = RNA_struct_find_property(&p, key.c_str());
      if (prop == nullptr) {
        continue;
      }
      switch (RNA_property_type(prop)) {
        case PROP_ENUM:
          if (const std::optional<StringRefNull> value = props->lookup_str(key)) {
            RNA_enum_set_identifier(C, &p, key.c_str(), value->c_str());
          }
          break;
        case PROP_BOOLEAN:
          if (const std::optional<bool> value = props->lookup_bool(key)) {
            RNA_property_boolean_set(&p, prop, *value);
          }
          break;
        case PROP_INT:
          RNA_property_int_set(&p, prop, int(json_number(*props, key, 0.0)));
          break;
        case PROP_FLOAT:
          RNA_property_float_set(&p, prop, float(json_number(*props, key, 0.0)));
          break;
        case PROP_STRING:
          if (const std::optional<StringRefNull> value = props->lookup_str(key)) {
            RNA_property_string_set(&p, prop, value->c_str());
          }
          break;
        default:
          break;
      }
    }
  });
}

/** Edit Mesh's select mode (VERT, EDGE, FACE), going into Edit Mode from Object Mode first. */
static void set_select_mode(bContext *C, Object *ob, const char *type)
{
  if (ob == nullptr || ob->type != OB_MESH) {
    return;
  }
  if (!(ob->mode & OB_MODE_EDIT)) {
    if (ob->mode != OB_MODE_OBJECT) {
      return; /* Sculpt and the paint modes keep their own use of the buttons. */
    }
    set_mode(C, "EDIT");
    if (!(ob->mode & OB_MODE_EDIT)) {
      return;
    }
  }
  /* Exec, not invoke: invoke reads Shift / Ctrl (the D-pad may hold them) as extend / expand. */
  call_operator(C, "MESH_OT_select_mode", wm::OpCallContext::ExecRegionWin, [&](PointerRNA &p) {
    RNA_enum_set_identifier(C, &p, "type", type);
    RNA_boolean_set(&p, "use_extend", false);
    RNA_boolean_set(&p, "use_expand", false);
  });
}

/** Proportional editing on / off (Edit Mode's, or Object Mode's). */
static void toggle_proportional(bContext *C, Object *ob)
{
  Scene *scene = CTX_data_scene(C);
  if (scene == nullptr || scene->toolsettings == nullptr) {
    return;
  }
  PointerRNA ptr = RNA_pointer_create_discrete(&scene->id, RNA_ToolSettings, scene->toolsettings);
  const char *name = (ob && (ob->mode & OB_MODE_EDIT)) ? "use_proportional_edit" :
                                                         "use_proportional_edit_objects";
  PropertyRNA *prop = RNA_struct_find_property(&ptr, name);
  if (prop) {
    RNA_property_boolean_set(&ptr, prop, !RNA_property_boolean_get(&ptr, prop));
    RNA_property_update(C, &ptr, prop);
  }
  WM_main_add_notifier(NC_SPACE | ND_SPACE_VIEW3D, nullptr);
}

/** Activates a pie entry: a brush asset, a tool, or an operator. */
static void activate_entry(bContext *C, Object *ob, const serialize::DictionaryValue &entry)
{
  if (json_string(entry, "kind") == "op") {
    run_entry_operator(C, entry);
    return;
  }
  if (json_string(entry, "kind") == "tool") {
    const std::string idname = json_string(entry, "idname");
    if (!idname.empty()) {
      set_tool(C, ob, idname.c_str());
    }
    return;
  }
  const std::string library_type = json_string(entry, "library_type");
  const std::string library_id = json_string(entry, "library_id");
  const std::string relative = json_string(entry, "relative");
  if (relative.empty()) {
    return;
  }
  ed::sharit_sculpt::brush_asset_activate(
      C, library_type.c_str(), library_id.c_str(), relative.c_str());
}

/* The sculpting actions themselves (Multires, the brush's values, symmetry, the tool before)
 * are in `sculpt_paint/sharit_sculpt_actions.cc`: Touch's controls call the same ones. */

/** \return true when nothing from before (windows, areas) may be used any more. */
static bool run_command(bContext *C,
                        wmWindow *win,
                        const ViewTarget &target,
                        const serialize::DictionaryValue &command)
{
  const std::string cmd = json_string(command, "cmd");

  if (cmd == "classic") {
    PointerRNA prefs = RNA_pointer_create_discrete(nullptr, RNA_PreferencesView, &U);
    PropertyRNA *prop = RNA_struct_find_property(&prefs, "interface_style");
    RNA_property_enum_set(&prefs, prop, USER_INTERFACE_STYLE_CLASSIC);
    RNA_property_update(C, &prefs, prop);
    return false;
  }
  if (cmd == "interface") {
    /* Confirmed in SHARiT's gear menu (Interface): switch and restart, from the main window. */
    const std::string value = json_string(command, "value");
    const int to = value == "CLASSIC" ? USER_INTERFACE_STYLE_CLASSIC :
                   value == "TOUCH"   ? USER_INTERFACE_STYLE_TOUCH :
                                        USER_INTERFACE_STYLE_NATIVE_IOS;
    CTX_wm_window_set(C, win);
    CTX_wm_area_set(C, nullptr);
    CTX_wm_region_set(C, nullptr);
    call_operator(C, "WM_OT_ios_switch_interface", wm::OpCallContext::ExecDefault,
                  [to](PointerRNA &props) { RNA_enum_set(&props, "style", to); });
    return true; /* The file may have been reopened. */
  }
  if (cmd == "render_close") {
    const ViewTarget render = render_view(win);
    if (render.area) {
      ContextOverride override(C, win, render.area, render.region);
      call_operator(C, "RENDER_OT_view_cancel", wm::OpCallContext::ExecDefault);
    }
    return false;
  }
  if (target.area == nullptr) {
    return false;
  }
  if (cmd == "workspace") {
    const std::string name = json_string(command, "value");
    WorkSpace *workspace = reinterpret_cast<WorkSpace *>(
        BKE_libblock_find_name(CTX_data_main(C), ID_WS, name.c_str()));
    if (workspace) {
      {
        /* The window in the context: a switch frees the old screen's popups, which writes the
         * window's status bar (crashed without one). */
        wmWindow *prev_win = CTX_wm_window(C);
        CTX_wm_window_set(C, win);
        WM_window_set_active_workspace(C, win, workspace);
        CTX_wm_window_set(C, prev_win);
      }
      /* The workspace decides the mode (Sculpting: Sculpt Mode), also when picking the one
       * already showing; the new screen settles first, see #apply_workspace_mode. */
      g_ui.workspace_mode_pending = name;
      g_ui.workspace_mode_time = BLI_time_now_seconds();
    }
    return true;
  }

  ContextOverride override(C, win, target.area, target.region);
  Object *ob = active_object(win);

  if (cmd == "op") {
    const std::string id = json_string(command, "id");
    call_operator(C, id.c_str(), wm::OpCallContext::InvokeDefault);
    return is_file_load_operator(id);
  }
  /* Files picked in the iOS Files picker (iCloud Drive). */
  if (cmd == "open_file") {
    const std::string path = json_string(command, "path");
    if (!path.empty()) {
      call_operator(C, "WM_OT_open_mainfile", wm::OpCallContext::ExecDefault, [&](PointerRNA &p) {
        RNA_string_set(&p, "filepath", path.c_str());
      });
    }
    return true;
  }
  if (cmd == "save_as") {
    const std::string path = json_string(command, "path");
    if (!path.empty()) {
      call_operator(
          C, "WM_OT_save_as_mainfile", wm::OpCallContext::ExecDefault, [&](PointerRNA &p) {
            RNA_string_set(&p, "filepath", path.c_str());
            RNA_boolean_set(&p, "check_existing", false);
          });
    }
    return false;
  }
  if (cmd == "activate") {
    if (const serialize::DictionaryValue *entry = command.lookup_dict("entry")) {
      activate_entry(C, ob, *entry);
    }
  }
  else if (cmd == "mode") {
    if (ob) {
      set_mode(C, json_string(command, "value").c_str());
    }
  }
  else if (cmd == "tool") {
    set_tool(C, ob, json_string(command, "value").c_str());
  }
  else if (cmd == "select_mode") {
    set_select_mode(C, ob, json_string(command, "value").c_str());
  }
  else if (cmd == "proportional") {
    toggle_proportional(C, ob);
  }
  else if (cmd == "recovery_open") {
    /* The File menu's "Recover Unsaved Work". */
    recovery_open(C);
    return true;
  }
  else if (cmd == "symmetry") {
    const std::string axis = json_string(command, "axis");
    if (axis.size() == 1) {
      ed::sharit_sculpt::symmetry_toggle(C, ob, axis[0]);
    }
  }
  else if (cmd == "symmetry_tap") {
    /* -=S=- (12-09): a tap on the Symmetry button switches the mesh's mirror. */
    ed::sharit_sculpt::symmetry_tap(C, ob, json_number(command, "on", 0.0) != 0.0);
    g_ui.symmetry_tap = int(json_number(command, "tap", 0.0));
    g_ui.symmetry_tap_turns = 0;
  }
  else if (cmd == "orientation") {
    PointerRNA slot;
    Scene *scene_orient = CTX_data_scene(C);
    if (scene_orient && orientation_slot(scene_orient, slot)) {
      const std::string value = json_string(command, "value");
      PropertyRNA *prop = RNA_struct_find_property(&slot, "type");
      int type = 0;
      if (prop && RNA_property_enum_value(C, &slot, prop, value.c_str(), &type)) {
        RNA_property_enum_set(&slot, prop, type);
        RNA_property_update(C, &slot, prop);
        WM_event_add_notifier(C, NC_SCENE | ND_TRANSFORM, scene_orient);
      }
    }
  }
  else if (cmd == "knife") {
    if (const wmOperator *knife = knife_operator(win)) {
      std::string action = json_string(command, "action");
      if (action == "squeeze") {
        /* -=S=- (the user, 12-06): the Pencil's squeeze ends the line being drawn, as Blender's
         * right click; with no line being drawn it confirms, as the Joy-Con's L3 does (a right
         * click then left the knife without the cut: Blender's NEW_CUT exits when nothing was
         * cut yet, `editmesh_knife.cc`). */
        action = EDBM_knife_is_drawing_cut(knife) ? "new_cut" : "confirm";
      }
      if (action == "confirm") {
        /* Enter: the cut is made and the knife ends; then back to the tool before it. */
        send_press(win, EVT_RETKEY);
        g_ui.knife_exit_pending = true;
        g_ui.knife_exit_time = BLI_time_now_seconds();
      }
      else {
        /* Right click: this cut line ends, the knife keeps cutting (a new line next). */
        send_press(win, RIGHTMOUSE);
      }
    }
  }
  else if (cmd == "commit") {
    /* Decision 41: the running operation confirmed as Enter does; then (in the tick, once it
     * finished) the selection tool last used. With nothing running, that tool at once. */
    if (tool_operation(win)) {
      send_press(win, EVT_RETKEY);
    }
    g_ui.knife_exit_pending = true;
    g_ui.knife_exit_time = BLI_time_now_seconds();
  }
  else if (cmd == "tool_previous") {
    ed::sharit_sculpt::tool_previous(C, ob);
  }
  else if (cmd == "object_sculpt" || cmd == "object_duplicate_and_sculpt" ||
           cmd == "object_combine" || cmd == "object_eye" || cmd == "object_delete" ||
           cmd == "object_separate")
  {
    /* The Objects panel's actions (`ED_sharit_sculpt.hh`), by the objects' names: the route the
     * tests take to them until the panel (`sharit_sculpt_objects.mm`) calls them itself. */
    Main *bmain = CTX_data_main(C);
    auto named = [&](const char *key) {
      return reinterpret_cast<Object *>(
          BKE_libblock_find_name(bmain, ID_OB, json_string(command, key).c_str()));
    };
    if (cmd == "object_sculpt") {
      ed::sharit_sculpt::object_sculpt(C, named("name"));
    }
    else if (cmd == "object_duplicate_and_sculpt") {
      ed::sharit_sculpt::object_duplicate_and_sculpt(C, named("name"));
    }
    else if (cmd == "object_combine") {
      ed::sharit_sculpt::object_combine(C, named("name"), named("into"));
    }
    else if (cmd == "object_delete") {
      ed::sharit_sculpt::object_delete(C, named("name"), named("next"));
    }
    else if (cmd == "object_separate") {
      ed::sharit_sculpt::object_separate(C, named("name"), {});
    }
    else {
      ed::sharit_sculpt::object_eye_set(C, named("name"), json_number(command, "shown", 1.0) != 0.0);
    }
  }
  else if (cmd == "scene_change_new_collection") {
    /* `undo_push_scene_change` as one tap's action uses it (a New Folder): the tests' route. */
    const std::string name = json_string(command, "name");
    ed::sharit_sculpt::undo_push_scene_change(C, "New Folder", [&]() {
      Main *bmain = CTX_data_main(C);
      Scene *scene = CTX_data_scene(C);
      Collection *made = BKE_collection_add(bmain, scene->master_collection, name.c_str());
      DEG_relations_tag_update(bmain);
      WM_main_add_notifier(NC_SCENE | ND_LAYER, nullptr);
      return made != nullptr;
    });
  }
  else if (cmd == "multires_divide") {
    ed::sharit_sculpt::multires_divide(C, ob);
  }
  else if (cmd == "multires_delete_higher") {
    ed::sharit_sculpt::multires_delete_higher(C, ob);
  }
  else if (cmd == "multires_delete_lower") {
    ed::sharit_sculpt::multires_delete_lower(C, ob);
  }
  else if (cmd == "multires_reconstruct") {
    ed::sharit_sculpt::multires_reconstruct(C, ob);
  }
  else if (cmd == "slider") {
    const std::string key = json_string(command, "key");
    const double value = json_number(command, "value", 0.0);
    if (key == "subdiv") {
      ed::sharit_sculpt::multires_set_level(C, ob, int(std::lround(value)));
    }
    else {
      using ed::sharit_sculpt::BrushValue;
      if (key == "size") {
        ed::sharit_sculpt::brush_value_set(C, BrushValue::Size, value);
      }
      else if (key == "strength") {
        ed::sharit_sculpt::brush_value_set(C, BrushValue::Strength, value);
      }
      else if (key == "falloff") {
        ed::sharit_sculpt::brush_value_set(C, BrushValue::Falloff, value);
      }
    }
  }
  else if (cmd == "render") {
    call_operator(C, "RENDER_OT_render", wm::OpCallContext::InvokeDefault);
  }
  else if (cmd == "preferences") {
    call_operator(C, "SCREEN_OT_userpref_show", wm::OpCallContext::InvokeDefault);
  }
  return false;
}

/** After a workspace was picked: the active object goes into the workspace's mode. */
static void apply_workspace_mode(bContext *C, wmWindow *win, const ViewTarget &target)
{
  if (g_ui.workspace_mode_pending.empty()) {
    return;
  }
  WorkSpace *workspace = WM_window_get_active_workspace(win);
  if (workspace == nullptr || g_ui.workspace_mode_pending != workspace->id.name + 2) {
    if (BLI_time_now_seconds() - g_ui.workspace_mode_time > 2.0) {
      g_ui.workspace_mode_pending.clear(); /* The switch didn't happen. */
      g_ui.workspace_mode_object = false;
    }
    return;
  }
  g_ui.workspace_mode_pending.clear();
  /* A launch in the Modeling workspace starts in Object Mode (switching to Modeling entered its
   * Edit Mode); picking a workspace later goes into that workspace's mode. */
  const eObjectMode object_mode = g_ui.workspace_mode_object ? OB_MODE_OBJECT :
                                                               eObjectMode(workspace->object_mode);
  g_ui.workspace_mode_object = false;
  Object *ob = active_object(win);
  if (ob == nullptr || target.area == nullptr || ob->mode == object_mode) {
    return;
  }
  ContextOverride override(C, win, target.area, target.region);
  const std::string mode = enum_identifier(rna_enum_object_mode_items, object_mode);
  if (!mode.empty()) {
    set_mode(C, mode.c_str());
  }
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Gamepad Navigation
 *
 * A connected game controller drives the largest 3D Viewport (settings: Preferences >
 * Navigation > Gamepad):
 *
 * - Left stick: orbit around the selection, like a third-person game camera.
 * - Select (-): frame the selection (View Selected, or View All with nothing selected).
 * - D-pad up / right / down: hold Shift (smooth) / Ctrl (invert) / Alt.
 *
 * While the native interface uses the controller (the sculpt pie or a quick meter is up) the
 * view stays put.
 * \{ */

struct GamepadNavState {
  double last_time = -1.0;
  bool prev_select = false;
  bool orbiting = false;
  std::optional<float3> pivot;
  bool modifiers[3] = {false, false, false};
  /** Edit Mesh's component asked for by L1 / L2 (0 none, 1 vertex, 2 edge, 3 face). */
  int component = 0;
  bool prev_left = false;
  /** (editors, 12-07) D-pad left as the puck's Quick Menu key: when it went down, and whether its
   * hold opened the mode's pie (then the stick points in it, and letting go or A picks). */
  double left_down_at = 0.0;
  bool left_pie = false;
  bool prev_a = false;
};

/** L1: vertex, L1 + L2: edge, L2: face (0: neither held). */
static int gamepad_component(const wmGamepadState &pad)
{
  const bool l1 = (pad.buttons & GHOST_kGamepadButtonLeftShoulder) != 0;
  const bool l2 = pad.left_trigger > 0.5f;
  return (l1 && l2) ? 2 : (l1 ? 1 : (l2 ? 3 : 0));
}
static GamepadNavState g_pad;

static void gamepad_set_modifiers(const bool shift, const bool ctrl, const bool alt)
{
  if (g_pad.modifiers[0] == shift && g_pad.modifiers[1] == ctrl && g_pad.modifiers[2] == alt) {
    return;
  }
  g_pad.modifiers[0] = shift;
  g_pad.modifiers[1] = ctrl;
  g_pad.modifiers[2] = alt;
  WM_gamepad_set_modifier_keys(shift, ctrl, alt);
}

struct GamepadTarget {
  wmWindow *win = nullptr;
  ViewTarget view;
};

/** The 3D Viewport to drive: the largest one across all windows. */
static GamepadTarget gamepad_target(wmWindowManager *wm)
{
  GamepadTarget best;
  int best_size = -1;
  for (wmWindow &win : wm->windows) {
    const ViewTarget view = target_view(&win);
    if (view.area && view.area->winx * view.area->winy > best_size) {
      best_size = view.area->winx * view.area->winy;
      best = {&win, view};
    }
  }
  return best;
}

/** World-space center of the current selection, or nullopt when nothing is selected. */
static std::optional<float3> selection_center(wmWindow *win)
{
  Scene *scene = WM_window_get_active_scene(win);
  ViewLayer *view_layer = WM_window_get_active_view_layer(win);
  if (scene == nullptr || view_layer == nullptr) {
    return std::nullopt;
  }
  BKE_view_layer_synced_ensure(*G_MAIN, scene, view_layer);
  Object *obact = BKE_view_layer_active_object_get(view_layer);

  if (obact && obact->mode == OB_MODE_EDIT && obact->type == OB_MESH) {
    if (BMEditMesh *em = BKE_editmesh_from_object(obact)) {
      float3 sum(0.0f);
      int count = 0;
      BMIter iter;
      BMVert *v;
      BM_ITER_MESH (v, &iter, em->bm, BM_VERTS_OF_MESH) {
        if (BM_elem_flag_test(v, BM_ELEM_SELECT) && !BM_elem_flag_test(v, BM_ELEM_HIDDEN)) {
          sum += float3(v->co);
          count++;
        }
      }
      if (count > 0) {
        return math::transform_point(obact->object_to_world(), sum / float(count));
      }
    }
    return obact->object_to_world().location();
  }

  float3 sum(0.0f);
  int count = 0;
  for (Base &base : *BKE_view_layer_object_bases_get(view_layer)) {
    if (!(base.flag & BASE_SELECTED) || !(base.flag & BASE_ENABLED_AND_VISIBLE_IN_DEFAULT_VIEWPORT))
    {
      continue;
    }
    Object *ob = base.object;
    float3 center = ob->object_to_world().location();
    if (const std::optional<Bounds<float3>> bounds = BKE_object_boundbox_get(ob)) {
      center = math::transform_point(ob->object_to_world(), math::midpoint(bounds->min, bounds->max));
    }
    sum += center;
    count++;
  }
  if (count == 0) {
    return std::nullopt;
  }
  return sum / float(count);
}

static void leave_camera_and_side_views(bContext *C, PointerRNA &rv3d_ptr)
{
  RegionView3D *rv3d = static_cast<RegionView3D *>(rv3d_ptr.data);
  if (rv3d->persp == RV3D_CAMOB) {
    rv3d->persp = RV3D_PERSP;
  }
  if (RNA_boolean_get(&rv3d_ptr, "is_orthographic_side_view")) {
    RNA_boolean_set(&rv3d_ptr, "is_orthographic_side_view", false);
    if (U.uiflag & USER_AUTOPERSP) {
      rv3d->persp = RV3D_PERSP;
    }
  }
  UNUSED_VARS(C);
}

/** Radial dead zone and a gentle response curve: (x, y) in [-1, 1]. */
static float2 stick_response(const float x, const float y, const float deadzone)
{
  const float magnitude = std::hypot(x, y);
  if (magnitude <= deadzone) {
    return float2(0.0f);
  }
  const float scaled = std::pow(
      std::min(1.0f, (magnitude - deadzone) / std::max(1e-6f, 1.0f - deadzone)), 1.5f);
  return float2(x / magnitude * scaled, y / magnitude * scaled);
}

static void gamepad_orbit(wmWindow *win, PointerRNA &rv3d_ptr, const float2 stick, const float dt)
{
  const GamepadNavigation &settings = U.gamepad_navigation;
  float3 location;
  float4 quat;
  RNA_float_get_array(&rv3d_ptr, "view_location", location);
  RNA_float_get_array(&rv3d_ptr, "view_rotation", quat);

  if (!g_pad.orbiting) {
    /* A new stick gesture: lock the pivot onto the current selection. */
    g_pad.orbiting = true;
    g_pad.pivot = (settings.flag & USER_GAMEPAD_NAV_ORBIT_SELECTION) ? selection_center(win) :
                                                                       std::nullopt;
  }
  const float3 pivot = g_pad.pivot.value_or(location);

  const float speed = DEG2RADF(settings.orbit_speed) * dt;
  const float yaw = -stick.x * speed * ((settings.flag & USER_GAMEPAD_NAV_INVERT_X) ? -1.0f : 1.0f);
  float pitch = stick.y * speed * ((settings.flag & USER_GAMEPAD_NAV_INVERT_Y) ? -1.0f : 1.0f);

  float rot[3][3];
  quat_to_mat3(rot, quat);

  /* Keep the camera from flipping over the top / bottom, like a game camera. */
  float3 forward;
  mul_v3_m3v3(forward, rot, float3(0.0f, 0.0f, -1.0f));
  const float elevation = std::asin(std::clamp(forward.z, -1.0f, 1.0f));
  const float limit = DEG2RADF(89.0f);
  pitch = std::clamp(elevation + pitch, -limit, limit) - elevation;

  float3 right;
  mul_v3_m3v3(right, rot, float3(1.0f, 0.0f, 0.0f));
  normalize_v3(right);
  float rot_yaw[3][3], rot_pitch[3][3], turn[3][3];
  axis_angle_normalized_to_mat3(rot_yaw, float3(0.0f, 0.0f, 1.0f), yaw);
  axis_angle_normalized_to_mat3(rot_pitch, right, pitch);
  mul_m3_m3m3(turn, rot_yaw, rot_pitch);

  float new_rot[3][3];
  mul_m3_m3m3(new_rot, turn, rot);
  float4 new_quat;
  mat3_normalized_to_quat(new_quat, new_rot);
  normalize_qt(new_quat);

  float3 offset = location - pivot;
  mul_m3_v3(turn, offset);
  const float3 new_location = pivot + offset;

  RNA_float_set_array(&rv3d_ptr, "view_rotation", new_quat);
  RNA_float_set_array(&rv3d_ptr, "view_location", new_location);
}

/**
 * -=S=- (12-09, decision 45): where the view's rotation is the navigation gizmo's alone
 * (#ED_view3d_rotation_gizmo_only) the stick does not orbit, it pans, so it does not go dead: the
 * view moves the way the stick is pushed (what is drawn goes the other way), the view's shorter
 * side in a second at full tilt. Through the camera the camera's frame moves and the view stays
 * the camera's, as a finger's pan there (#view3d_touch_navigate).
 */
static void gamepad_pan(ARegion *region,
                        const View3D *v3d,
                        RegionView3D *rv3d,
                        const float2 stick,
                        const float dt)
{
  const float speed = 1.0f * float(std::min(region->winx, region->winy)) * dt;
  const float move[2] = {stick.x * speed, stick.y * speed};
  if (rv3d->persp == RV3D_CAMOB) {
    if (!ED_view3d_camera_lock_check(v3d, rv3d)) {
      ED_view3d_camera_view_pan(region, move);
    }
    return;
  }
  const float delta[2] = {-move[0], -move[1]};
  float view_location[3], dvec[3];
  negate_v3_v3(view_location, rv3d->ofs);
  const float zfac = ED_view3d_calc_zfac(rv3d, view_location);
  ED_view3d_win_to_delta(region, delta, zfac, dvec, true);
  add_v3_v3(rv3d->ofs, dvec);
}

static void gamepad_tick(bContext *C, wmWindowManager *wm)
{
  wmGamepadState pad;
  const bool have_pad = WM_gamepad_state_get(&pad) && pad.connected;
  /* (-=S=- editors, 12-07) Touch's puck and its on-screen controller light up what the controller
   * holds, each turn, from the state read here (the user: "So if I'm doing instructional
   * tutorials, the viewer can see what I'm pressing when I'm pressing it"). */
  ed::sharit::touch_pad_mirror(have_pad,
                               have_pad ? pad.buttons : 0u,
                               have_pad ? pad.left_x : 0.0f,
                               have_pad ? pad.left_y : 0.0f,
                               have_pad ? pad.left_trigger : 0.0f);
  if (!have_pad) {
    gamepad_set_modifiers(false, false, false);
    g_pad.last_time = -1.0;
    g_pad.orbiting = false;
    g_pad.pivot.reset();
    /* (editors, 12-07) Nothing held any more: Touch's on-screen controller is a controller only
     * while a finger is on it, so it goes with the last button's lift; the next press is a press
     * (L1 after L1 picks vertex again). */
    g_pad.component = 0;
    g_pad.prev_left = false;
    g_pad.prev_a = false;
    g_pad.left_pie = false;
    return;
  }
  const double now = BLI_time_now_seconds();
  const float dt = g_pad.last_time < 0.0 ? 0.0f : float(std::min(0.1, now - g_pad.last_time));
  g_pad.last_time = now;

  const GamepadNavigation &settings = U.gamepad_navigation;
  const bool select = (pad.buttons & GHOST_kGamepadButtonSelect) != 0;
  if (!(settings.flag & USER_GAMEPAD_NAV_ENABLED)) {
    gamepad_set_modifiers(false, false, false);
    g_pad.prev_select = select;
    return;
  }

  /* D-pad: the puck's four, where the puck has them (-=S=- editors, 12-07, the user: "the top
   * should be Shift, the right should be Control, the bottom should be Alt, and then the left
   * still stay quick menu"): Up = Shift (smooth), Right = Ctrl (invert), Down = Alt; Left opens
   * the Quick Menu (below). */
  gamepad_set_modifiers((pad.buttons & GHOST_kGamepadButtonUp) != 0,
                        (pad.buttons & GHOST_kGamepadButtonRight) != 0,
                        (pad.buttons & GHOST_kGamepadButtonDown) != 0);

  /* (editors, 12-07) D-pad left works as the puck's Quick Menu key (the user: "they both work the
   * same"): a press let go before the puck's hold time (0.35 s, `SKPuck` #k_hold_time) opens the
   * Quick Menu, as the key's tap; held, the mode's pie opens where the puck's hold opens it, the
   * left stick points in it as the finger drags, and letting go of D-pad left picks the entry
   * pointed at (at the centre, none), as the finger's lift; A picks too (the sculpt pie's own
   * confirm). Touch only (the pie and the menu are Touch's); meanwhile the view stays put. */
  {
    const bool left = (pad.buttons & GHOST_kGamepadButtonLeft) != 0;
    const bool a = (pad.buttons & GHOST_kGamepadButtonA) != 0;
    constexpr double k_quick_hold = 0.35;
    if (left && !g_pad.prev_left) {
      g_pad.left_down_at = now;
    }
    if (left && !g_pad.left_pie && now - g_pad.left_down_at >= k_quick_hold) {
      g_pad.left_pie = ed::sharit::touch_quick_pie_open();
    }
    if (g_pad.left_pie) {
      const bool pick = !left || (a && !g_pad.prev_a);
      if (pick && std::hypot(pad.left_x, pad.left_y) < 0.3f) {
        /* Let go at the middle: nothing picked, the pie closed. */
        ed::sharit::touch_quick_pie_cancel(C);
      }
      else {
        ed::sharit::touch_quick_pie_point(pad.left_x, pad.left_y, pick);
      }
      if (pick) {
        g_pad.left_pie = false;
        g_pad.left_down_at = -1.0; /* (Its release was the pick: no Quick Menu after it.) */
      }
      g_pad.prev_left = left;
      g_pad.prev_a = a;
      g_pad.orbiting = false;
      g_pad.pivot.reset();
      return;
    }
    if (!left && g_pad.prev_left && g_pad.left_down_at >= 0.0 &&
        now - g_pad.left_down_at < k_quick_hold)
    {
      /* Quick Favorites, as the puck's key's tap: Touch's own path (native); else Blender's. */
      if (!ed::sharit::touch_quick_menu_open()) {
        const GamepadTarget quick = gamepad_target(wm);
        if (quick.view.area) {
          ContextOverride override(C, quick.win, quick.view.area, quick.view.region);
          call_operator(C, "WM_OT_call_menu", wm::OpCallContext::InvokeDefault, [](PointerRNA &p) {
            RNA_string_set(&p, "name", "SCREEN_MT_user_menu");
          });
        }
      }
    }
    g_pad.prev_left = left;
    g_pad.prev_a = a;
  }

  /* The sculpt pie or a quick meter has the controller: don't move the view meanwhile. */
  if (WM_ios_native_ui_is_modal()) {
    /* L1 / L2 belong to the pie meanwhile (its palettes): no component switch after it. */
    g_pad.component = gamepad_component(pad);
    g_pad.prev_select = select;
    g_pad.orbiting = false;
    g_pad.pivot.reset();
    g_pad.last_time = -1.0;
    return;
  }

  const GamepadTarget target = gamepad_target(wm);
  if (target.view.area == nullptr) {
    return;
  }
  RegionView3D *rv3d = static_cast<RegionView3D *>(target.view.region->regiondata);
  bScreen *screen = WM_window_get_active_screen(target.win);
  if (rv3d == nullptr || screen == nullptr) {
    return;
  }
  PointerRNA rv3d_ptr = RNA_pointer_create_discrete(&screen->id, RNA_RegionView3D, rv3d);

  /* Modeling: L1 vertex, L1 + L2 edge, L2 face, following the held buttons as they change (like
   * the sculpt meters). (D-pad left: the puck's Quick Menu key, above.) */
  {
    Object *ob = active_object(target.win);
    const bool modeling = ob && ob->type == OB_MESH &&
                          ELEM(ob->mode, OB_MODE_EDIT, OB_MODE_OBJECT);
    const int wanted = gamepad_component(pad);
    if (modeling && wanted != 0 && wanted != g_pad.component) {
      ContextOverride override(C, target.win, target.view.area, target.view.region);
      set_select_mode(C, ob, wanted == 1 ? "VERT" : (wanted == 2 ? "EDGE" : "FACE"));
    }
    g_pad.component = wanted;
  }

  /* Frame the selection on the Select (-) button press. */
  if (select && !g_pad.prev_select) {
    leave_camera_and_side_views(C, rv3d_ptr);
    const bool has_selection = selection_center(target.win).has_value();
    ContextOverride override(C, target.win, target.view.area, target.view.region);
    if (has_selection) {
      call_operator(C, "VIEW3D_OT_view_selected", wm::OpCallContext::InvokeDefault);
    }
    else {
      call_operator(C, "VIEW3D_OT_view_all", wm::OpCallContext::InvokeDefault, [](PointerRNA &p) {
        RNA_boolean_set(&p, "center", false);
      });
    }
  }
  g_pad.prev_select = select;

  /* Orbit with the left stick. */
  const float2 stick = stick_response(pad.left_x, pad.left_y, settings.deadzone);
  if (stick.x != 0.0f || stick.y != 0.0f) {
    if (ED_view3d_rotation_gizmo_only(rv3d)) {
      /* -=S=- (12-09, decision 45): rotation by the gizmo only: the stick pans. */
      gamepad_pan(target.view.region,
                  target.view.area->spacedata.first_as<View3D>(),
                  rv3d,
                  stick,
                  dt);
    }
    else {
      leave_camera_and_side_views(C, rv3d_ptr);
      gamepad_orbit(target.win, rv3d_ptr, stick, dt);
    }
    ED_region_tag_redraw(target.view.region);
  }
  else {
    g_pad.orbiting = false;
    g_pad.pivot.reset();
  }
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Restoring the Theme
 *
 * The first native interface (a Python script) wrote SBrush colors into the theme and kept the
 * theme's own values in `<config>/ios_native_look_backup.json`. Those colors now apply while the
 * native interface is on without touching the theme, so the theme gets its values back once.
 * \{ */

/**
 * SHARiT's Liquid Glass theme is the factory theme on iOS (#BKE_theme_ios_liquid_glass). Give it
 * once to preferences made before it existed; a marker in the config directory remembers that,
 * so a theme picked later in Preferences stays.
 */
/* -------------------------------------------------------------------- */
/** \name Separate Preferences for Classic and SHARiT
 *
 * Classic is Blender's own interface and keeps Blender's own preferences, starting from its
 * factory settings; SHARiT's interface keeps its own. `userpref.blend` always holds the set in
 * use (a launch then switches to Touch's, 12-07, #preferences_follow_style); the other waits beside it
 * as `userpref_classic.blend` or `userpref_sharit.blend`. Switching style swaps them through
 * Blender's own preferences loading, which also enables and disables add-ons.
 * \{ */

static std::string preferences_set_path(const int style)
{
  const std::optional<std::string> dir = BKE_appdir_folder_id_create(BLENDER_USER_CONFIG,
                                                                     nullptr);
  if (!dir) {
    return "";
  }
  char path[FILE_MAX];
  BLI_path_join(path,
                sizeof(path),
                dir->c_str(),
                style == USER_INTERFACE_STYLE_CLASSIC ? "userpref_classic.blend" :
                style == USER_INTERFACE_STYLE_TOUCH   ? "userpref_touch.blend" :
                                                        "userpref_sharit.blend");
  return path;
}

static void preferences_swap(bContext *C, const int from, const int to)
{
  const std::optional<std::string> dir = BKE_appdir_folder_id_create(BLENDER_USER_CONFIG,
                                                                     nullptr);
  const std::string keep_path = preferences_set_path(from);
  const std::string load_path = preferences_set_path(to);
  if (!dir || keep_path.empty() || load_path.empty()) {
    return;
  }
  char active_path[FILE_MAX];
  BLI_path_join(active_path, sizeof(active_path), dir->c_str(), BLENDER_USERPREF_FILE);

  /* The set being left, as it was (with its own style), under its own name. */
  U.interface_style.style = eUserDef_InterfaceStyle(from);
  BKE_blendfile_userdef_write(keep_path.c_str(), nullptr);

  if (BLI_exists(load_path.c_str())) {
    BLI_copy(load_path.c_str(), active_path);
    call_operator(C, "WM_OT_read_userpref", wm::OpCallContext::ExecDefault);
  }
  else {
    /* First time in this style: Blender's factory preferences. */
    call_operator(C, "WM_OT_read_factory_userpref", wm::OpCallContext::ExecDefault);
    G.f &= ~G_FLAG_USERPREF_NO_SAVE_ON_EXIT;
  }
  U.interface_style.style = eUserDef_InterfaceStyle(to);
  if (BKE_blendfile_userdef_write_all(nullptr)) {
    BKE_blendfile_userdef_write(load_path.c_str(), nullptr);
    U.runtime.is_dirty = false;
  }
  lifecycle_log(to == USER_INTERFACE_STYLE_CLASSIC ? "preferences: Classic Desktop's set loaded" :
                to == USER_INTERFACE_STYLE_TOUCH   ? "preferences: Classic Touch's set loaded" :
                                                     "preferences: SHARiT's set loaded");
  WM_main_add_notifier(NC_WINDOW, nullptr);
}

/* -------------------------------------------------------------------- */
/** \name Switching interface: a restart inside the app (the user, 2026-11-18)
 *
 * Changing the interface (SHARiT, Classic) asks first, saves the file, loads that interface's
 * preferences and reopens the file, so the new interface starts fresh, as after a relaunch, and
 * only one interface is ever loaded. iOS doesn't let an app relaunch itself, so this is the
 * restart. A script changing the style (test harnesses) switches directly, without asking.
 * \{ */

/** The interface the user chose last (a number, in the config directory; written, no longer read:
 * every launch starts in Touch, #preferences_follow_style). */
static std::string interface_choice_path()
{
  const std::optional<std::string> dir = BKE_appdir_folder_id_create(BLENDER_USER_CONFIG,
                                                                     nullptr);
  return dir ? *dir + "/interface_choice.txt" : std::string();
}

/** -=S=- (interface, 12-10) #WM_ios_startup_interface_get: `startup_interface.txt` in the config
 * directory (Library/Application Support on iOS: kept by app and TestFlight updates), the style's
 * number. None, or anything but Desktop: Touch. */
static std::string startup_interface_path()
{
  const std::optional<std::string> dir = BKE_appdir_folder_id_create(BLENDER_USER_CONFIG,
                                                                     nullptr);
  return dir ? *dir + "/startup_interface.txt" : std::string();
}

int WM_ios_startup_interface_get()
{
  const std::string path = startup_interface_path();
  if (path.empty()) {
    return USER_INTERFACE_STYLE_TOUCH;
  }
  std::ifstream in(path);
  int style = 0;
  /* (A failed read leaves 0, Desktop's number: only a number read whole picks Desktop.) */
  if (!(in >> style)) {
    return USER_INTERFACE_STYLE_TOUCH;
  }
  return style == USER_INTERFACE_STYLE_CLASSIC ? USER_INTERFACE_STYLE_CLASSIC :
                                                 USER_INTERFACE_STYLE_TOUCH;
}

void WM_ios_startup_interface_set(const int style)
{
  const std::string path = startup_interface_path();
  if (path.empty()) {
    return;
  }
  std::ofstream out(path, std::ios::trunc);
  /* (As a number: the style's enum is a char, which a stream writes as a byte.) */
  out << int(style == USER_INTERFACE_STYLE_CLASSIC ? USER_INTERFACE_STYLE_CLASSIC :
                                                     USER_INTERFACE_STYLE_TOUCH)
      << "\n";
  lifecycle_log(std::string("startup interface: ") +
                (style == USER_INTERFACE_STYLE_CLASSIC ? "Desktop" : "Touch"));
}

static void interface_choice_write(const int style)
{
  const std::string path = interface_choice_path();
  if (!path.empty()) {
    std::ofstream out(path, std::ios::trunc);
    out << style << "\n";
  }
}

static const char *interface_name(const int style)
{
  switch (style) {
    case USER_INTERFACE_STYLE_NATIVE_IOS:
      return "-=S=-";
    case USER_INTERFACE_STYLE_TOUCH:
      return "Touch";
    default:
      return "Desktop";
  }
}

static wmOperatorStatus ios_switch_interface_exec(bContext *C, wmOperator *op)
{
  const int to = RNA_enum_get(op->ptr, "style");
  const int from = g_ui.prefs_style ? *g_ui.prefs_style : int(U.interface_style.style);
  if (to == from) {
    return OPERATOR_CANCELLED;
  }
  /* Confirmed in another window (Preferences, where the choice was made): the restart reopens
   * the file and its windows, so it runs from the main window, next tick, with Preferences
   * closed first (see #interface_switch_pending_run). */
  wmWindow *win = CTX_wm_window(C);
  if (win && win != main_window(CTX_wm_manager(C))) {
    g_ui.switch_pending = to;
    WM_main_add_notifier(NC_WINDOW, nullptr);
    return OPERATOR_FINISHED;
  }
  Main *bmain = CTX_data_main(C);
  wmWindowManager *wm = CTX_wm_manager(C);
  const bool has_path = BKE_main_blendfile_path(bmain)[0] != '\0';
  /* Save the work first. A file that was never saved isn't reopened, so it keeps its changes. */
  if (has_path && !wm->file_saved) {
    call_operator(C, "WM_OT_save_mainfile", wm::OpCallContext::ExecDefault);
  }
  /* The new interface's preferences. */
  preferences_swap(C, from, to);
  g_ui.prefs_style = int(U.interface_style.style);
  /* Reopen the file: the interface is built again from it, fresh. */
  if (has_path) {
    call_operator(C, "WM_OT_revert_mainfile", wm::OpCallContext::ExecDefault);
  }
  else if (wm->file_saved) {
    /* -=S=- (interface, 12-10) The startup file as it came up, never saved and unchanged: read
     * again too, so the new interface is built fresh from it as from a saved file. (A tester:
     * launch, switch to Desktop: a crash; open a saved file first, then switch: fine. The saved
     * file was the one reopened.) A changed unsaved file keeps its changes, as before. */
    call_operator(C, "WM_OT_read_homefile", wm::OpCallContext::ExecDefault);
  }
  if (!script_driven()) {
    interface_choice_write(to);
  }
  lifecycle_log(to == USER_INTERFACE_STYLE_NATIVE_IOS ? "interface restarted in SHARiT" :
                to == USER_INTERFACE_STYLE_TOUCH      ? "interface restarted in Classic Touch" :
                                                         "interface restarted in Classic Desktop");
  return OPERATOR_FINISHED;
}

static wmOperatorStatus ios_switch_interface_invoke(bContext *C,
                                                    wmOperator *op,
                                                    const wmEvent * /*event*/)
{
  const int to = RNA_enum_get(op->ptr, "style");
  const int from = g_ui.prefs_style ? *g_ui.prefs_style : int(U.interface_style.style);
  if (to == from) {
    return OPERATOR_CANCELLED; /* Already this interface: nothing to ask. */
  }
  char title[96], message[256];
  SNPRINTF(title, "Switch to %s?", interface_name(to));
  SNPRINTF(message,
           "Your file is saved and the interface restarts in %s.",
           interface_name(to));
  return WM_operator_confirm_ex(
      C, op, title, message, "Save and Restart", ui::AlertIcon::Question, false);
}

void WM_OT_ios_switch_interface(wmOperatorType *ot)
{
  ot->name = "Switch Interface";
  ot->idname = "WM_OT_ios_switch_interface";
  ot->description = "Save the file and restart the interface in another style";
  ot->invoke = ios_switch_interface_invoke;
  ot->exec = ios_switch_interface_exec;
  static const EnumPropertyItem styles[] = {
      {USER_INTERFACE_STYLE_CLASSIC, "CLASSIC", 0, "Desktop", ""},
      {USER_INTERFACE_STYLE_TOUCH, "TOUCH", 0, "Touch", ""},
      {USER_INTERFACE_STYLE_NATIVE_IOS, "NATIVE_IOS", 0, "-=S=-", ""},
      {0, nullptr, 0, nullptr, nullptr},
  };
  RNA_def_enum(ot->srna, "style", styles, USER_INTERFACE_STYLE_NATIVE_IOS, "Style", "");
}

/** Put the style back as it was (through RNA, so its font update runs too). */
static void interface_style_set(bContext *C, const int style)
{
  PointerRNA view_ptr = RNA_pointer_create_discrete(nullptr, RNA_PreferencesView, &U);
  PropertyRNA *prop = RNA_struct_find_property(&view_ptr, "interface_style");
  if (prop) {
    RNA_property_enum_set(&view_ptr, prop, style);
    RNA_property_update(C, &view_ptr, prop);
  }
}

/** A window other than the main one showing Preferences (iOS opens it as a window of its own,
 * over the main one), with its Preferences area and that area's main region. */
static wmWindow *preferences_window(wmWindowManager *wm, ScrArea **r_area, ARegion **r_region)
{
  wmWindow *main = main_window(wm);
  for (wmWindow &win : wm->windows) {
    bScreen *screen = WM_window_get_active_screen(&win);
    if (&win == main || screen == nullptr) {
      continue;
    }
    for (ScrArea &area : screen->areabase) {
      if (area.spacetype == SPACE_USERPREF) {
        *r_area = &area;
        *r_region = BKE_area_find_region_type(&area, RGN_TYPE_WINDOW);
        return &win;
      }
    }
  }
  return nullptr;
}

/** A person chose another interface: ask in the window they chose it in (the Preferences
 * window, over the main one; else the main window), so the confirmation is where they look. */
static void interface_switch_ask(bContext *C, const int to)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  ScrArea *area = nullptr;
  ARegion *region = nullptr;
  wmWindow *win = preferences_window(wm, &area, &region);
  if (win == nullptr) {
    win = main_window(wm);
    const ViewTarget view = target_view(win);
    area = view.area;
    region = view.region;
  }
  if (win == nullptr) {
    return;
  }
  ContextOverride override(C, win, area, region);
  call_operator(C, "WM_OT_ios_switch_interface", wm::OpCallContext::InvokeDefault,
                [to](PointerRNA &props) { RNA_enum_set(&props, "style", to); });
}

/** Each tick: a switch confirmed in the Preferences window runs now, from the main window, once
 * the other windows (Preferences) are closed. \return true when it ran: the file may have been
 * reopened, so nothing from before (the window manager, windows, areas) may be used. */
static bool interface_switch_pending_run(bContext *C, wmWindowManager *wm)
{
  if (!g_ui.switch_pending) {
    return false;
  }
  const int to = *g_ui.switch_pending;
  g_ui.switch_pending.reset();
  wmWindow *main = main_window(wm);
  if (main == nullptr) {
    return false;
  }
  CTX_wm_window_set(C, main);
  CTX_wm_area_set(C, nullptr);
  CTX_wm_region_set(C, nullptr);
  CTX_wm_region_popup_set(C, nullptr);
  for (wmWindow *win = wm->windows.last(); win;) {
    wmWindow *prev = win->prev;
    if (win != main && WM_window_is_temp_screen(win)) {
      wm_window_close(C, wm, win);
    }
    win = prev;
  }
  /* No context put back afterwards: reopening the file replaces the windows. */
  call_operator(C, "WM_OT_ios_switch_interface", wm::OpCallContext::ExecDefault,
                [to](PointerRNA &props) { RNA_enum_set(&props, "style", to); });
  return true;
}

/** \} */

void WM_ios_lifecycle_log(const char *line)
{
  if (line) {
    lifecycle_log(line);
  }
}

void WM_ios_window_close_soon(wmWindow *win)
{
  if (win) {
    g_ui.close_soon.push_back(win->winid);
  }
}

/** Each tick: windows Esc closes (a panel's), through Blender's close request. */
static void windows_close_soon(bContext *C, wmWindowManager *wm)
{
  if (g_ui.close_soon.empty()) {
    return;
  }
  const std::vector<int> ids = std::move(g_ui.close_soon);
  g_ui.close_soon.clear();
  for (const int id : ids) {
    for (wmWindow &win : wm->windows) {
      if (win.winid == id && &win != main_window(wm)) {
        wm_window_close_request(C, wm, &win);
        break;
      }
    }
  }
}

/** Each tick: Preferences closed (its panel's Done, Esc): its changes are saved then, as Blender
 * saves them at quit with auto-save on (an iPad app is rarely quit, mostly suspended). */
static void preferences_save_on_close(wmWindowManager *wm)
{
  ScrArea *area = nullptr;
  ARegion *region = nullptr;
  const bool open = preferences_window(wm, &area, &region) != nullptr;
  const bool closed = g_ui.prefs_window_open && !open;
  g_ui.prefs_window_open = open;
  /* Blender's own condition at quit (see `WM_exit_ex`). */
  if (!closed || !(U.pref_flag & USER_PREF_FLAG_SAVE) ||
      (G.f & G_FLAG_USERPREF_NO_SAVE_ON_EXIT) || !U.runtime.is_dirty)
  {
    return;
  }
  if (BKE_blendfile_userdef_write_all(nullptr)) {
    /* This interface's own set too (see #preferences_swap). */
    const std::string path = preferences_set_path(int(U.interface_style.style));
    if (!path.empty()) {
      BKE_blendfile_userdef_write(path.c_str(), nullptr);
    }
    U.runtime.is_dirty = false;
    lifecycle_log("preferences: saved as Preferences closed");
  }
}

/** Each tick: a style change loads that style's preferences. */
static void preferences_follow_style(bContext *C)
{
  const int style = U.interface_style.style;
  if (!g_ui.prefs_style) {
    g_ui.prefs_style = style;
    /* The preferences from before they were separate are SHARiT's. Started in Classic: Classic
     * gets Blender's own. */
    if (style == USER_INTERFACE_STYLE_CLASSIC &&
        !BLI_exists(preferences_set_path(USER_INTERFACE_STYLE_CLASSIC).c_str()) &&
        !BLI_exists(preferences_set_path(USER_INTERFACE_STYLE_NATIVE_IOS).c_str()))
    {
      preferences_swap(C, USER_INTERFACE_STYLE_NATIVE_IOS, USER_INTERFACE_STYLE_CLASSIC);
      g_ui.prefs_style = int(U.interface_style.style);
    }
    /* (-=S=- editors, 12-07) Every launch starts in Touch, whatever interface was used last (the
     * user: "Touch should be default start interface every time ... no matter what, you save the
     * file as it always starts in touch. And if they want to go to another interface, they
     * can"). The interface left last keeps its own preferences beside Touch's (the switch, as a
     * person's switch does), so switching to it in the session finds them; a file holds no
     * style, so opening or saving one never changes it. */
    /* -=S=- (interface, 12-10) Or Desktop, every launch, once a person picks it as the Startup
     * Interface (a tester: "I'd love for Blender to launch in desktop mode by default"); Touch
     * until then. */
    const int start = WM_ios_startup_interface_get();
    if (*g_ui.prefs_style != start) {
      const int left = *g_ui.prefs_style;
      preferences_swap(C, left, start);
      g_ui.prefs_style = int(U.interface_style.style);
      lifecycle_log(std::string("launch: ") + interface_name(start) +
                    ", the start interface (" + interface_name(left) + " was used last)");
    }
    interface_choice_write(start);
    return;
  }
  if (*g_ui.prefs_style == style) {
    return;
  }
  /* Changed by a person (in Preferences, within a moment of a press: a touch or a click): ask,
   * then restart. Changed by a script: switch at once. A press, not any pointer event: one that
   * only moved (a hover, Blender's own cursor warp) made a script's switch look like a person's
   * (11-29: set back to Touch by a test, the style was put back and the question asked, and the
   * file load that followed closed the question: the app stayed in Desktop, about 1 in 300).
   * And a press made before the script began does not make the script's change a person's. */
  const double press = WM_ios_touch_last_press_time();
  if (BLI_time_now_seconds() - press < 1.5 && press > g_ui.script_time) {
    const int to = style;
    lifecycle_log(std::string("interface style: chosen by a person (") + interface_name(to) +
                  "): asked first");
    interface_style_set(C, *g_ui.prefs_style);
    /* The confirmation opens where the choice was made (the Preferences window, which covers
     * the main one: asked there, it was out of sight, and the choice seemed to bounce back). */
    interface_switch_ask(C, to);
    return;
  }
  lifecycle_log(std::string("interface style: set by a script (") + interface_name(style) +
                "): switched at once");
  preferences_swap(C, *g_ui.prefs_style, style);
  g_ui.prefs_style = int(U.interface_style.style);
}

/** \} */

/**
 * A smaller starting interface (Preferences > Interface > Resolution Scale 0.85), once: Blender's
 * 1.0 left too little room on the iPad. Later changes in Preferences stay.
 */
static void apply_ui_scale_once(bContext *C)
{
  const std::optional<std::string> dir = BKE_appdir_folder_id_create(BLENDER_USER_CONFIG,
                                                                     nullptr);
  if (!dir) {
    return;
  }
  char marker[FILE_MAX];
  BLI_path_join(marker, sizeof(marker), dir->c_str(), "sharit_ui_scale_2");
  if (BLI_exists(marker)) {
    return;
  }
  if (U.ui_scale > 0.99f) {
    /* Through RNA, so fonts, widgets and windows update as when it is changed in Preferences. */
    PointerRNA view_ptr = RNA_pointer_create_discrete(nullptr, RNA_PreferencesView, &U);
    PropertyRNA *prop = RNA_struct_find_property(&view_ptr, "ui_scale");
    if (prop == nullptr) {
      return;
    }
    RNA_property_float_set(&view_ptr, prop, 0.85f);
    RNA_property_update(C, &view_ptr, prop);
    U.runtime.is_dirty = true;
    /* Saved now: iOS ends the app without a quit, when Blender would save them. */
    if (!BKE_blendfile_userdef_write_all(nullptr)) {
      return;
    }
    U.runtime.is_dirty = false;
  }
  std::ofstream(marker) << "SHARiT set the starting interface scale.\n";
}

static void apply_liquid_glass_theme_once()
{
  const std::optional<std::string> dir = BKE_appdir_folder_id_create(BLENDER_USER_CONFIG,
                                                                     nullptr);
  bTheme *btheme = U.themes.first();
  if (!dir || btheme == nullptr) {
    return;
  }
  char marker[FILE_MAX];
  BLI_path_join(marker, sizeof(marker), dir->c_str(), "sharit_liquid_glass_theme_4");
  if (BLI_exists(marker)) {
    return;
  }
  BKE_theme_ios_liquid_glass(btheme);
  /* Saved now: iOS ends the app without a quit, when Blender would save them. */
  if (!BKE_blendfile_userdef_write_all(nullptr)) {
    U.runtime.is_dirty = true;
    return;
  }
  std::ofstream(marker) << "SHARiT's Liquid Glass theme was applied to these preferences.\n";
  WM_main_add_notifier(NC_WINDOW, nullptr);
}

/**
 * Classic: show Blender's area corner handles (Preferences > Interface > Editors > Corner
 * Handles), once per Classic preferences set. On a touch screen they show where an editor's
 * corner is: touch and hold there, then drag, to split, join or move the editor. The user can
 * turn them off again.
 */
static void classic_corner_handles_once()
{
  static bool done = false;
  if (done) {
    return;
  }
  const std::optional<std::string> dir = BKE_appdir_folder_id_create(BLENDER_USER_CONFIG,
                                                                     nullptr);
  if (!dir) {
    return;
  }
  char marker[FILE_MAX];
  BLI_path_join(marker, sizeof(marker), dir->c_str(), "sharit_classic_corner_handles_1");
  if (BLI_exists(marker)) {
    done = true;
    return;
  }
  U.uiflag |= USER_AREA_CORNER_HANDLE;
  U.runtime.is_dirty = true;
  /* Saved now: iOS ends the app without a quit, when Blender would save them. */
  if (!BKE_blendfile_userdef_write_all(nullptr)) {
    return;
  }
  U.runtime.is_dirty = false;
  std::ofstream(marker) << "SHARiT turned on Classic's area corner handles.\n";
  done = true;
  WM_main_add_notifier(NC_SCREEN | NA_EDITED, nullptr);
}

static void restore_theme_from_python_backup()
{
  const std::optional<std::string> dir = BKE_appdir_folder_id(BLENDER_USER_CONFIG, nullptr);
  if (!dir) {
    return;
  }
  char path[FILE_MAX];
  BLI_path_join(path, sizeof(path), dir->c_str(), "ios_native_look_backup.json");
  if (!BLI_exists(path)) {
    return;
  }
  const std::shared_ptr<serialize::Value> root = serialize::read_json_file(path);
  const serialize::DictionaryValue *backup = root ? root->as_dictionary_value() : nullptr;
  bTheme *btheme = U.themes.first();
  if (backup && btheme) {
    if (const serialize::DictionaryValue *theme = backup->lookup_dict("theme")) {
      PointerRNA theme_ptr = RNA_pointer_create_discrete(nullptr, RNA_Theme, btheme);
      for (const serialize::DictionaryValue::Item &item : theme->elements()) {
        PointerRNA ptr;
        PropertyRNA *prop;
        if (!RNA_path_resolve_property(&theme_ptr, item.first.c_str(), &ptr, &prop)) {
          continue;
        }
        const serialize::Value &value = *item.second;
        if (const serialize::ArrayValue *array = value.as_array_value()) {
          /* A color: as many components as kept (RGB into RGBA keeps the alpha). */
          float color[4] = {0.0f, 0.0f, 0.0f, 1.0f};
          RNA_property_float_get_array(&ptr, prop, color);
          const int len = std::min<int>(RNA_property_array_length(&ptr, prop), 4);
          int i = 0;
          for (const std::shared_ptr<serialize::Value> &element : array->elements()) {
            if (i >= len) {
              break;
            }
            if (const serialize::DoubleValue *d = element->as_double_value()) {
              color[i] = float(d->value());
            }
            else if (const serialize::IntValue *n = element->as_int_value()) {
              color[i] = float(n->value());
            }
            i++;
          }
          RNA_property_float_set_array(&ptr, prop, color);
        }
        else if (const serialize::DoubleValue *d = value.as_double_value()) {
          RNA_property_float_set(&ptr, prop, float(d->value()));
        }
        else if (const serialize::StringValue *str = value.as_string_value()) {
          int enum_value;
          if (RNA_property_enum_value(nullptr, &ptr, prop, str->value().c_str(), &enum_value)) {
            RNA_property_enum_set(&ptr, prop, enum_value);
          }
        }
      }
    }
    if (const std::optional<bool> show_splash = backup->lookup_bool("show_splash")) {
      SET_FLAG_FROM_TEST(U.uiflag, !*show_splash, USER_SPLASH_DISABLE);
    }
    U.runtime.is_dirty = true;
  }
  BLI_delete(path, false, false);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Main Loop
 * \{ */

static void native_ui_tick(bContext *C, wmWindowManager *wm)
{
  if (!g_ui.config_dir_sent) {
    g_ui.config_dir_sent = true;
    restore_theme_from_python_backup();
    apply_liquid_glass_theme_once();
    apply_ui_scale_once(C);
    ED_mesh_ios_highlight_register();
    /* The sculpt pie's palettes are kept in Blender's config directory (`ios_sculpt_pie.json`). */
    if (const std::optional<std::string> dir = BKE_appdir_folder_id_create(BLENDER_USER_CONFIG,
                                                                           nullptr))
    {
      WM_ios_native_ui_set_config_dir(dir->c_str());
    }
  }

  if (interface_switch_pending_run(C, wm)) {
    return; /* The interface restarted: the next tick starts from the new windows. */
  }
  if (recovery_tick(C, wm)) {
    return; /* A file was loaded: the next tick starts from the new windows. */
  }
  keyboard_bar_dev_tick(wm);
  windows_close_soon(C, wm);
  preferences_save_on_close(wm);
  preferences_follow_style(C);

  wmWindow *win = main_window(wm);
  const bool want = U.interface_style.style == USER_INTERFACE_STYLE_NATIVE_IOS;
  set_enabled(C, win, want);
  /* Touch has the pie system too (the pie, the quick meters, the controller), without the
   * SHARiT style's controls: the same native code, told here that it stands alone. Touch keeps
   * its own interface, so nothing below that arranges Blender's for the style runs for it. */
  const bool pie_alone = U.interface_style.style == USER_INTERFACE_STYLE_TOUCH;
  if (pie_alone != g_ui.pie_alone) {
    g_ui.pie_alone = pie_alone;
    g_ui.last_state_json.clear();
    GHOST_iosPieSystemSet(pie_alone);
  }
  if (!want && !g_ui.classic_repair_pending) {
    classic_corner_handles_once();
  }
  if (!want && win && !g_ui.classic_repair_pending && g_ui.desktop_sizes_pending &&
      U.interface_style.style == USER_INTERFACE_STYLE_CLASSIC)
  {
    if (desktop_layout_sizes(C, win)) {
      g_ui.desktop_sizes_pending = false;
    }
  }
  /* (-=S=- editors, 12-07) Applied once Touch is the style: since every launch starts in Touch,
   * the launch's file is loaded before its first turn switches to Touch, so the file's load
   * can't wait on the style. */
  if (g_ui.touch_gizmo_pending && U.interface_style.style == USER_INTERFACE_STYLE_TOUCH) {
    g_ui.touch_gizmo_pending = false;
    /* Every 3D view of every workspace's screen, once: the user's toggle afterwards stands.
     * (12-07, the user's default startup: "I have the navigation turned off for the gizmos, so I
     * don't want to see navigation ... turn off ... under viewport overlays ... text": Viewport
     * Overlays > Text Info off too; and "turn off the 3D cursor ... in the modes and turn off
     * origins as well ... keep them off when we start it up": 3D Cursor and Origins off.) */
    int views = 0;
    for (bScreen &screen : CTX_data_main(C)->screens) {
      for (ScrArea &area : screen.areabase) {
        for (SpaceLink &sl : area.spacedata) {
          if (sl.spacetype == SPACE_VIEW3D) {
            View3D &v3d = reinterpret_cast<View3D &>(sl);
            v3d.gizmo_flag |= V3D_GIZMO_HIDE_NAVIGATE;
            v3d.overlay.flag |= V3D_OVERLAY_HIDE_TEXT | V3D_OVERLAY_HIDE_CURSOR |
                                V3D_OVERLAY_HIDE_OBJECT_ORIGINS;
            views++;
          }
        }
        ED_area_tag_redraw(&area);
      }
    }
    lifecycle_log(("classic touch: navigation gizmos, text info, 3D cursor and origins off in the "
                   "new file's " +
                   std::to_string(views) + " 3D views")
                      .c_str());
  }
  if (!want && win && g_ui.classic_repair_pending) {
    g_ui.classic_repair_pending = false;
    classic_repair_layout(C, win);
  }
  if ((!want && !pie_alone) || win == nullptr) {
    return;
  }

  /* Other Blender windows (Preferences, a file browser) open in iPad windows of their own now
   * (#GHOST_WindowIOS::attachToWindowScene), not over this one: the controls stay. */
  const bool others_open = false;
  if (want && others_open != g_ui.hidden_for_window) {
    g_ui.hidden_for_window = others_open;
    WM_ios_native_ui_set_enabled(!others_open);
  }

  /* Switching workspace shows a new screen: hide Blender's panels on that one too. */
  if (want && !others_open) {
    bScreen *screen = WM_window_get_active_screen(win);
    if (screen && screen->state != SCREENFULL && render_view(win).area == nullptr) {
      g_ui.entered_focus = false;
      enter_focus(C, win);
    }
    apply_canvas(C, win);
  }

  /* Every file opens in the Sculpting workspace and its mode (-=S=-, the user, 12-06: Sculpting
   * only for now; the switcher offers nothing else: the state's "workspaces"). */
  if (want && g_ui.startup_workspace_pending && !others_open) {
    g_ui.startup_workspace_pending = false;
    WorkSpace *sculpting = reinterpret_cast<WorkSpace *>(
        BKE_libblock_find_name(CTX_data_main(C), ID_WS, "Sculpting"));
    if (sculpting) {
      const bool switching = sculpting != WM_window_get_active_workspace(win);
      if (switching) {
        /* The window in the context: a switch frees the old screen's popups, which writes the
         * window's status bar (crashed without one). */
        wmWindow *prev_win = CTX_wm_window(C);
        CTX_wm_window_set(C, win);
        WM_window_set_active_workspace(C, win, sculpting);
        CTX_wm_window_set(C, prev_win);
      }
      g_ui.workspace_mode_pending = "Sculpting";
      g_ui.workspace_mode_object = false;
      g_ui.workspace_mode_time = BLI_time_now_seconds();
      g_ui.last_state_json.clear();
      if (switching) {
        return; /* The new screen settles first. */
      }
    }
  }

  ViewTarget target = target_view(win);
  if (want) {
    apply_workspace_mode(C, win, target);
  }

  /* A tool committed (decision 41; the knife's confirm too): once its operation finished, the
   * selection tool last used (Select Box at first). */
  if (g_ui.knife_exit_pending && target.area && !knife_running(win) && !tool_operation(win)) {
    g_ui.knife_exit_pending = false;
    ContextOverride override(C, win, target.area, target.region);
    Object *ob = active_object(win);
    const bToolRef *tref = WM_toolsystem_ref_from_context(C);
    if (tref && !is_selection_tool(tref->idname) &&
        (ob == nullptr || ELEM(ob->mode, OB_MODE_OBJECT, OB_MODE_EDIT)))
    {
      WM_toolsystem_ref_set_by_id(C, g_ui.last_selection_tool.c_str());
    }
  }
  else if (g_ui.knife_exit_pending && BLI_time_now_seconds() - g_ui.knife_exit_time > 3.0) {
    g_ui.knife_exit_pending = false;
  }
  /* The selection tool last active (decision 41's "back to selection"). */
  if (target.area) {
    ContextOverride override(C, win, target.area, target.region);
    const bToolRef *tref = WM_toolsystem_ref_from_context(C);
    if (tref && is_selection_tool(tref->idname) && g_ui.last_selection_tool != tref->idname) {
      g_ui.last_selection_tool = tref->idname;
    }
  }

  /* Development: `Documents/native_command_request` holds one command as the native controls send
   * it (JSON), run as if they had sent it (a check's way into the controls' own routes). */
  {
    char documents[FILE_MAX], request[FILE_MAX];
    if (BKE_appdir_folder_documents(documents)) {
      BLI_path_join(request, sizeof(request), documents, "native_command_request");
      if (BLI_exists(request)) {
        std::ifstream in(request);
        std::stringstream text;
        text << in.rdbuf();
        in.close();
        BLI_delete(request, false, false);
        WM_ios_script_driven_mark();
        std::istringstream stream(text.str());
        serialize::JsonFormatter formatter;
        const std::unique_ptr<serialize::Value> value = formatter.deserialize(stream);
        if (const serialize::DictionaryValue *command = value ? value->as_dictionary_value() :
                                                                nullptr)
        {
          lifecycle_log("development: native command " + text.str());
          if (run_command(C, win, target, *command)) {
            g_ui.last_state_json.clear();
            return;
          }
        }
      }
    }
  }
  char buf[4096];
  while (WM_ios_native_ui_pop_command(buf, sizeof(buf))) {
    std::istringstream stream(buf);
    serialize::JsonFormatter formatter;
    const std::unique_ptr<serialize::Value> value = formatter.deserialize(stream);
    const serialize::DictionaryValue *command = value ? value->as_dictionary_value() : nullptr;
    if (command == nullptr) {
      continue;
    }
    const bool stale = run_command(C, win, target, *command);
    if (stale) {
      /* Windows, screens or areas changed (a file loaded, a workspace switched): the rest of the
       * commands wait for the next iteration. */
      g_ui.last_state_json.clear();
      return;
    }
    win = main_window(wm);
    if (win == nullptr) {
      return;
    }
    target = target_view(win);
  }

  /* Edit Mesh: the component under the Pencil (the preselection highlight), not while an
   * operator (a drag, a transform) or the native controls run. */
  if (want && target.area) {
    bool modal = false;
    for (wmEventHandler &handler : win->runtime->modalhandlers) {
      if (handler.type == WM_HANDLER_TYPE_OP &&
          reinterpret_cast<wmEventHandler_Op &>(handler).op != nullptr)
      {
        modal = true;
      }
    }
    const wmEvent *event = win->runtime->eventstate;
    const int no_xy[2] = {-1, -1};
    ContextOverride override(C, win, target.area, target.region);
    ED_mesh_ios_highlight_hover(C,
                                event && !modal && !WM_ios_native_ui_is_modal() && G.moving == 0,
                                event ? event->xy : no_xy,
                                event && (event->modifier & KM_CTRL));
  }

  if (g_ui.symmetry_tap != 0 && g_ui.symmetry_tap_turns < 2) {
    g_ui.symmetry_tap_turns++;
  }
  /* What the controls show, when it changed: at most 30 times a second, and 4 while nothing
   * happens (no input, nothing drawn for a second; a touch brings the full rate back). */
  const double now = BLI_time_now_seconds();
  const double state_interval = GHOST_iosIsIdle() ? 1.0 / 4.0 : 1.0 / 30.0;
  if (now - g_ui.last_state_time < state_interval) {
    return;
  }
  g_ui.last_state_time = now;
  native_images_send();
  const std::string state = build_state(C, win, target);
  if (state != g_ui.last_state_json) {
    g_ui.last_state_json = state;
    WM_ios_native_ui_set_state(state.c_str());
  }
}

static void run_dropped_scripts(bContext *C);

/* -------------------------------------------------------------------- */
/** \name The script runner's gate (SHARiT, editors, 12-06)
 *
 * The facts #blender::wm::ios_script_runner::decide judges, read from the running app itself:
 * its embedded profile and its own code signature's entitlements (not Info.plist, which anyone
 * re-signing the app could leave as it was).
 * \{ */

namespace script_runner_gate {

static std::string cf_string(CFTypeRef value)
{
  if (value == nullptr || CFGetTypeID(value) != CFStringGetTypeID()) {
    return "";
  }
  char text[256];
  return CFStringGetCString(CFStringRef(value), text, sizeof(text), kCFStringEncodingUTF8) ? text :
                                                                                            "";
}

/** The XML property list inside `bytes` (a profile's CMS envelope, or an entitlements blob). */
static CFDictionaryRef plist_in(const char *bytes, const size_t size)
{
  const std::string_view all(bytes, size);
  const size_t start = all.find("<?xml");
  const size_t end = all.find("</plist>", start == std::string_view::npos ? 0 : start);
  if (start == std::string_view::npos || end == std::string_view::npos) {
    return nullptr;
  }
  const size_t length = end + strlen("</plist>") - start;
  CFDataRef data = CFDataCreate(nullptr, reinterpret_cast<const UInt8 *>(bytes + start), length);
  if (data == nullptr) {
    return nullptr;
  }
  CFPropertyListRef plist = CFPropertyListCreateWithData(
      nullptr, data, kCFPropertyListImmutable, nullptr, nullptr);
  CFRelease(data);
  if (plist && CFGetTypeID(plist) != CFDictionaryGetTypeID()) {
    CFRelease(plist);
    return nullptr;
  }
  return CFDictionaryRef(plist);
}

/** `embedded.mobileprovision` in the app's bundle: there, and its `get-task-allow`. */
static void read_profile(blender::wm::ios_script_runner::Facts &facts)
{
  CFURLRef url = CFBundleCopyResourceURL(
      CFBundleGetMainBundle(), CFSTR("embedded"), CFSTR("mobileprovision"), nullptr);
  if (url == nullptr) {
    return;
  }
  char path[FILE_MAX];
  const bool have_path = CFURLGetFileSystemRepresentation(
      url, true, reinterpret_cast<UInt8 *>(path), sizeof(path));
  CFRelease(url);
  if (!have_path) {
    return;
  }
  std::ifstream file(path, std::ios::binary);
  const std::string bytes((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
  facts.has_profile = !bytes.empty();
  if (CFDictionaryRef profile = plist_in(bytes.data(), bytes.size())) {
    CFTypeRef ents = CFDictionaryGetValue(profile, CFSTR("Entitlements"));
    if (ents && CFGetTypeID(ents) == CFDictionaryGetTypeID()) {
      CFTypeRef allow = CFDictionaryGetValue(CFDictionaryRef(ents), CFSTR("get-task-allow"));
      facts.get_task_allow = allow && CFGetTypeID(allow) == CFBooleanGetTypeID() &&
                             CFBooleanGetValue(CFBooleanRef(allow));
    }
    CFRelease(profile);
  }
}

static uint32_t be32(const uint8_t *p)
{
  return (uint32_t(p[0]) << 24) | (uint32_t(p[1]) << 16) | (uint32_t(p[2]) << 8) | uint32_t(p[3]);
}

/**
 * The team in the running executable's own code signature: its entitlements blob
 * (`CSSLOT_ENTITLEMENTS` in the signature's SuperBlob, in `__LINKEDIT`, mapped with the
 * executable), `com.apple.developer.team-identifier`, else the `application-identifier`'s prefix.
 */
static void read_signed_team(blender::wm::ios_script_runner::Facts &facts)
{
  const mach_header_64 *header = nullptr;
  intptr_t slide = 0;
  for (uint32_t i = 0; i < _dyld_image_count(); i++) {
    const mach_header *h = _dyld_get_image_header(i);
    if (h && h->magic == MH_MAGIC_64 && h->filetype == MH_EXECUTE) {
      header = reinterpret_cast<const mach_header_64 *>(h);
      slide = _dyld_get_image_vmaddr_slide(i);
      break;
    }
  }
  if (header == nullptr) {
    return;
  }
  const segment_command_64 *linkedit = nullptr;
  const linkedit_data_command *signature = nullptr;
  const uint8_t *cmd = reinterpret_cast<const uint8_t *>(header + 1);
  for (uint32_t i = 0; i < header->ncmds; i++) {
    const load_command *lc = reinterpret_cast<const load_command *>(cmd);
    if (lc->cmd == LC_SEGMENT_64 &&
        strncmp(reinterpret_cast<const segment_command_64 *>(lc)->segname, "__LINKEDIT", 16) == 0)
    {
      linkedit = reinterpret_cast<const segment_command_64 *>(lc);
    }
    else if (lc->cmd == LC_CODE_SIGNATURE) {
      signature = reinterpret_cast<const linkedit_data_command *>(lc);
    }
    cmd += lc->cmdsize;
  }
  if (linkedit == nullptr || signature == nullptr || signature->dataoff < linkedit->fileoff ||
      uint64_t(signature->dataoff) + signature->datasize > linkedit->fileoff + linkedit->filesize)
  {
    return;
  }
  const uint8_t *blob = reinterpret_cast<const uint8_t *>(
      linkedit->vmaddr + slide + (signature->dataoff - linkedit->fileoff));
  const uint32_t size = signature->datasize;
  /* The SuperBlob (big-endian): magic, length, count, then (type, offset) pairs. */
  constexpr uint32_t k_super_blob = 0xfade0cc0, k_entitlements_blob = 0xfade7171;
  constexpr uint32_t k_slot_entitlements = 5;
  if (size < 12 || be32(blob) != k_super_blob) {
    return;
  }
  const uint32_t count = be32(blob + 8);
  for (uint32_t i = 0; i < count && 12 + (i + 1) * 8 <= size; i++) {
    const uint32_t type = be32(blob + 12 + i * 8), offset = be32(blob + 16 + i * 8);
    if (type != k_slot_entitlements || offset + 8 > size) {
      continue;
    }
    const uint32_t length = be32(blob + offset + 4);
    if (be32(blob + offset) != k_entitlements_blob || length < 8 || offset + length > size) {
      return;
    }
    if (CFDictionaryRef ents = plist_in(reinterpret_cast<const char *>(blob + offset + 8),
                                        length - 8))
    {
      std::string team = cf_string(
          CFDictionaryGetValue(ents, CFSTR("com.apple.developer.team-identifier")));
      if (team.empty()) {
        const std::string app_id = cf_string(
            CFDictionaryGetValue(ents, CFSTR("application-identifier")));
        team = app_id.substr(0, app_id.find('.'));
      }
      facts.team = team;
      CFRelease(ents);
    }
    return;
  }
}

/** Decided once per launch (the app's signature and profile don't change while it runs). */
static bool runner_allowed()
{
  static const bool allowed = []() {
    blender::wm::ios_script_runner::Facts facts;
    read_profile(facts);
    read_signed_team(facts);
    const blender::wm::ios_script_runner::Decision decision =
        blender::wm::ios_script_runner::decide(facts);
#  ifndef WITH_SHARIT_IPAD
    /* Bench builds: one line at launch (the bench's test reads it from the app's stdout). */
    printf("SHARiT script runner: %s (%s)\n", decision.on ? "on" : "off", decision.why.c_str());
    fflush(stdout);
#  endif
    return decision.on;
  }();
  return allowed;
}

}  // namespace script_runner_gate

/** \} */

/** Seconds between looks for a dropped script (shorter while the test bench is in use). */
static double g_script_look_interval = 2.0;

/**
 * iOS ends SHARiT without a normal quit, so Blender's cleanup on quit never runs: every launch left
 * an empty `blender_XXXXXX` session folder and its `<pid>_autosave.blend` behind in `tmp`. Once
 * per launch, a little after it, remove other launches' session folders and keep only the newest
 * few autosaves (Blender's "Recover Auto Save" lists them). Runs on its own thread.
 */
static void temp_cleanup_once()
{
  static bool done = false;
  static double launch = BLI_time_now_seconds();
  if (done || BLI_time_now_seconds() - launch < 10.0) {
    return;
  }
  done = true;
  std::string base = BKE_tempdir_base();
  std::string own = BKE_tempdir_session();
  while (!own.empty() && own.back() == '/') {
    own.pop_back();
  }
  const std::string own_autosave = std::to_string(getpid()) + "_autosave.blend";
  std::thread([base, own, own_autosave]() {
    constexpr int keep_autosaves = 5;
    std::vector<std::pair<time_t, std::string>> autosaves;
    int folders = 0;
    if (DIR *d = opendir(base.c_str())) {
      while (const dirent *entry = readdir(d)) {
        const std::string name = entry->d_name;
        std::string path = base;
        if (!path.empty() && path.back() != '/') {
          path += '/';
        }
        path += name;
        if (entry->d_type == DT_DIR && name.rfind("blender_", 0) == 0 && path != own) {
          BLI_delete(path.c_str(), true, true);
          folders++;
        }
        else if (entry->d_type == DT_REG && name.size() > 15 &&
                 name.compare(name.size() - 15, 15, "_autosave.blend") == 0 &&
                 name.find(own_autosave) == std::string::npos)
        {
          struct stat st;
          if (stat(path.c_str(), &st) == 0) {
            autosaves.emplace_back(st.st_mtime, path);
          }
        }
      }
      closedir(d);
    }
    std::sort(autosaves.begin(), autosaves.end(), [](const auto &a, const auto &b) {
      return a.first > b.first;
    });
    int removed = 0;
    for (size_t i = keep_autosaves; i < autosaves.size(); i++) {
      if (BLI_delete(autosaves[i].second.c_str(), false, false) == 0) {
        removed++;
      }
    }
    if (folders > 0 || removed > 0) {
      printf("SHARiT: removed %d old temp folders and %d old autosaves\n", folders, removed);
    }
  }).detach();
}

/* -------------------------------------------------------------------- */
/** \name The axis puck (Touch's on-screen stick while a transform runs)
 *
 * -=S=- (editors, 12-10, the user): while a Move / Rotate / Scale / Transform runs, the stick
 * over the puck turns into a second puck: up Z, right Y, down X, left Snap (held). Its keys do
 * what Blender's own keys do there: the key the Transform Modal Map binds to AXIS_X / AXIS_Y /
 * AXIS_Z, and to SNAP_INV_ON / SNAP_INV_OFF (Ctrl's press and release, `blender_default.py`), is
 * put in the window's queue, so `transformEvent` runs as for the key: the same axis again goes
 * to the next orientation, then off (`transform_event_modal_constraint`). (A queued event may
 * not be #EVT_MODAL_MAP itself: #wm_event_modalkeymap_begin makes that from the key.)
 * \{ */

/** The transform running in `win` that takes axis locks (its state), or null. */
static wmOperator *axis_transform(wmWindow *win, ed::transform::IOSTransformState *r_state)
{
  if (win == nullptr || win->runtime == nullptr) {
    return nullptr;
  }
  for (wmEventHandler &handler : win->runtime->modalhandlers) {
    if (handler.type != WM_HANDLER_TYPE_OP) {
      continue;
    }
    wmOperator *op = reinterpret_cast<wmEventHandler_Op &>(handler).op;
    if (op && ed::transform::ios_transform_state(op, r_state)) {
      return op;
    }
  }
  return nullptr;
}

/** (12-10, the user on the iPad: "lock the frame fill at 58%") How much of the view's shorter side
 * Frame gives the selection's box on screen. */
static constexpr float k_frame_fill = 0.58f;

/* (12-10, the user) The axis puck's Frame key: the fill asked for (-1 none), and a frame under
 * way (its smooth view still moving the transform's view). */
static float g_frame_request = -1.0f;
static bool g_framing = false;

bool WM_ios_transform_frame()
{
  if (G_MAIN == nullptr) {
    return false;
  }
  ed::transform::IOSTransformState state;
  if (axis_transform(main_window(G_MAIN->wm.first()), &state) == nullptr) {
    return false;
  }
  g_frame_request = k_frame_fill;
  return true;
}

/**
 * The Frame key, on the main loop: the selection framed with room round it in the transform's
 * own view (#ED_view3d_ios_frame_selected_padded, a smooth view). The transform is held while the
 * view moves (#ios_transform_frame_hold: nothing moves, whatever the finger does); the view there,
 * it is re-based on the finger where it is (#ios_transform_frame_release): what it moves stays as
 * it was until the finger moves, then goes on from there.
 */
static void axis_puck_frame_tick(bContext *C, wmWindow *win, wmOperator *op)
{
  const float fill = g_frame_request;
  g_frame_request = -1.0f;
  ScrArea *area = nullptr;
  ARegion *region = op ? ed::transform::ios_transform_region(op, &area) : nullptr;
  if (area == nullptr || region == nullptr || region->regiondata == nullptr) {
    g_framing = false;
    return;
  }
  if (fill >= 0.0f && !g_framing) {
    ContextOverride override(C, win, area, region);
    ed::transform::ios_transform_frame_hold(op);
    g_framing = ED_view3d_ios_frame_selected_padded(C, area, region, fill);
    if (!g_framing) {
      /* (Nothing to frame: let go at once, the transform as it was.) */
      const int mval[2] = {win->runtime->eventstate->xy[0] - region->winrct.xmin,
                           win->runtime->eventstate->xy[1] - region->winrct.ymin};
      ed::transform::ios_transform_frame_release(op, mval);
      return;
    }
  }
  if (!g_framing) {
    return;
  }
  const RegionView3D *rv3d = static_cast<const RegionView3D *>(region->regiondata);
  if (rv3d->sms != nullptr) {
    return; /* (Still framing: the transform held.) */
  }
  g_framing = false;
  const int mval[2] = {win->runtime->eventstate->xy[0] - region->winrct.xmin,
                       win->runtime->eventstate->xy[1] - region->winrct.ymin};
  ed::transform::ios_transform_frame_release(op, mval);
}

/** Each turn: the running transform to Touch's on-screen stick (nothing running: the stick). */
static void axis_puck_tick(bContext *C, wmWindowManager *wm)
{
  ed::transform::IOSTransformState state;
  wmWindow *win = main_window(wm);
  wmOperator *op = axis_transform(win, &state);
  const bool running = op != nullptr;
  if (g_frame_request >= 0.0f || g_framing) {
    axis_puck_frame_tick(C, win, op);
    if (op) {
      /* (The frame may have changed what the transform shows: read it again.) */
      ed::transform::ios_transform_state(op, &state);
    }
  }
  float colors[3][3];
  const int ids[3] = {TH_AXIS_X, TH_AXIS_Y, TH_AXIS_Z};
  for (int i = 0; i < 3; i++) {
    ui::theme::get_color_3fv(ids[i], colors[i]);
  }
  ed::sharit::touch_transform_mirror(running,
                                     state.axis,
                                     state.axes,
                                     state.orientation,
                                     state.snap_invert,
                                     state.snap_active,
                                     state.is_2d,
                                     colors);
}

bool WM_ios_transform_key(const int what)
{
  static const char *const names[5] = {
      "AXIS_X", "AXIS_Y", "AXIS_Z", "SNAP_INV_ON", "SNAP_INV_OFF"};
  if (what < 0 || what > 4 || G_MAIN == nullptr) {
    return false;
  }
  wmWindowManager *wm = G_MAIN->wm.first();
  wmWindow *win = main_window(wm);
  ed::transform::IOSTransformState state;
  wmOperator *op = axis_transform(win, &state);
  if (op == nullptr) {
    return false;
  }
  wmOperator *top = (op->type->flag & OPTYPE_MACRO) && op->opm ? op->opm : op;
  wmKeyMap *keymap = top->type->modalkeymap ? WM_keymap_active(wm, top->type->modalkeymap) :
                                              nullptr;
  int value = 0;
  if (keymap == nullptr || keymap->modal_items == nullptr ||
      !RNA_enum_value_from_id(
          static_cast<const EnumPropertyItem *>(keymap->modal_items), names[what], &value))
  {
    return false;
  }
  for (wmKeyMapItem &kmi : keymap->items) {
    if ((kmi.flag & KMI_INACTIVE) || kmi.propvalue != value || !ISKEYBOARD(kmi.type) ||
        !ELEM(kmi.val, KM_PRESS, KM_RELEASE))
    {
      continue;
    }
    wmEvent event = *win->runtime->eventstate;
    event.type = wmEventType(kmi.type);
    event.val = kmi.val;
    event.flag = eWM_EventFlag(0);
    /* What the item asks held (nothing for "any"): a puck's Shift held must not make X a
     * plane lock. */
    int modifier = 0;
    modifier |= kmi.shift == KM_MOD_HELD ? KM_SHIFT : 0;
    modifier |= kmi.ctrl == KM_MOD_HELD ? KM_CTRL : 0;
    modifier |= kmi.alt == KM_MOD_HELD ? KM_ALT : 0;
    modifier |= kmi.oskey == KM_MOD_HELD ? KM_OSKEY : 0;
    modifier |= kmi.hyper == KM_MOD_HELD ? KM_HYPER : 0;
    event.modifier = wmEventModifierFlag(modifier);
    WM_event_add(win, &event);
    if (kmi.val == KM_PRESS && what < 3) {
      event.val = KM_RELEASE; /* (A key's press comes with its release.) */
      WM_event_add(win, &event);
    }
    return true;
  }
  return false;
}

/** \} */

void WM_ios_native_ui_main_loop_tick(bContext *C)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  if (wm == nullptr) {
    return;
  }
  WM_ios_native_ui_background_tick();
  ED_view3d_ios_navigation_settle(C);
  native_ui_tick(C, wm);
  /* An interface switch may have reopened the file (a new window manager). */
  wm = CTX_wm_manager(C);
  if (wm == nullptr) {
    return;
  }
  gamepad_tick(C, wm);
  axis_puck_tick(C, wm);
  /* Development: the test bench's touches and view list; while it is in use, scripts are looked
   * for ten times a second, not every two. */
  g_script_look_interval = ed::sharit::dev_bench_tick() ? 0.1 : 2.0;
  run_dropped_scripts(C);
  temp_cleanup_once();
  bke::sculpt_timing::report_if_requested();
}

/**
 * Development script runner: a `.py` file copied into `Documents/run/` (files copied to the
 * device can't be replaced or removed, so each run is a new file) runs once inside the running
 * app, with the full bpy API and the main window's context, like a script run from the Text
 * Editor. Its output and errors go to `Documents/run/<name>.log`, then the script moves to
 * `Documents/run/done/`. Looked for every two seconds. Only in our own development installs
 * (#script_runner_gate: `Documents` is open to the Files app; 12-06).
 */
static void run_dropped_scripts(bContext *C)
{
#  ifdef WITH_PYTHON
  /* SHARiT (editors, 12-06): only in our own development installs (#script_runner_gate). */
  if (!script_runner_gate::runner_allowed()) {
    return;
  }
  static double next_check = 0.0;
  const double now = BLI_time_now_seconds();
  if (now < next_check) {
    return;
  }
  next_check = now + g_script_look_interval;
  char documents[FILE_MAX];
  if (!BKE_appdir_folder_documents(documents)) {
    return;
  }
  char dir[FILE_MAX];
  BLI_path_join(dir, sizeof(dir), documents, "run");
  if (!BLI_is_dir(dir)) {
    return;
  }
  /* Names only (#BLI_filelist_dir_contents also reads every entry's details, about 16 ms on the
   * main thread every check once the folder holds a few hundred logs: a dropped frame). */
  std::vector<std::string> scripts;
  if (DIR *d = opendir(dir)) {
    while (const dirent *entry = readdir(d)) {
      if (entry->d_type == DT_REG && BLI_path_extension_check(entry->d_name, ".py")) {
        scripts.emplace_back(entry->d_name);
      }
    }
    closedir(d);
  }
  std::sort(scripts.begin(), scripts.end());
  if (scripts.empty()) {
    return;
  }
  /* One script a check, the first by name (the rest follow, a check each). */
  const std::string name = scripts.front();
  char script[FILE_MAX], done_dir[FILE_MAX], done[FILE_MAX], log[FILE_MAX];
  BLI_path_join(script, sizeof(script), dir, name.c_str());
  BLI_path_join(done_dir, sizeof(done_dir), dir, "done");
  BLI_dir_create_recursive(done_dir);
  BLI_path_join(done, sizeof(done), done_dir, name.c_str());
  BLI_path_join(log, sizeof(log), dir, (name.substr(0, name.size() - 3) + ".log").c_str());
  /* Moved first, so a script that ends the app can't run again on every launch. */
  BLI_rename_overwrite(script, done);
  WM_ios_script_driven_mark();

  auto quoted = [](const char *path) { return std::string("r\"") + path + "\""; };
  const std::string code =
      "import sys, runpy, traceback, time\n"
      "_log = open(" + quoted(log) + ", 'w', buffering=1)\n"
      "_out, _err = sys.stdout, sys.stderr\n"
      "sys.stdout = sys.stderr = _log\n"
      "_t = time.perf_counter()\n"
      "try:\n"
      "    runpy.run_path(" + quoted(done) + ", run_name='__main__')\n"
      "except SystemExit:\n"
      "    pass\n"
      "except BaseException:\n"
      "    traceback.print_exc()\n"
      "finally:\n"
      "    print('[SHARiT script runner] finished in %.2f s' % (time.perf_counter() - _t))\n"
      "    sys.stdout, sys.stderr = _out, _err\n"
      "    _log.close()\n";
  BPY_run_string_exec(C, nullptr, code.c_str());
#  else
  UNUSED_VARS(C);
#  endif
}

void WM_ios_native_ui_file_loaded()
{
  /* Every window, screen and area from before is gone. */
  g_ui.entered_focus = false;
  g_ui.classic_repair_pending = true;
  g_ui.canvas_backup.clear();
  g_ui.single_color_backup.clear();
  g_ui.last_state_json.clear();
  g_ui.workspace_mode_pending.clear();
  g_ui.workspace_mode_object = false;
  /* The Brushes popover's shelf (Blender's, for the whole session): on All, no search. */
  blender::ed::sharit::asset_shelf_file_loaded();
  /* Every file opens in the Sculpting workspace (-=S=-, 12-06). */
  g_ui.startup_workspace_pending = true;
  /* Classic Desktop's sizes, over Blender's factory startup only: an untitled file while the
   * user has no startup file of their own (File > Defaults > Save Startup File writes one, and
   * that is theirs to keep as it is). */
  g_ui.desktop_sizes_pending = false;
  if (BKE_main_blendfile_path_from_global()[0] == '\0') {
    const std::optional<std::string> config = BKE_appdir_folder_id(BLENDER_USER_CONFIG, nullptr);
    char startup[FILE_MAX] = "";
    if (config) {
      BLI_path_join(startup, sizeof(startup), config->c_str(), BLENDER_STARTUP_FILE);
    }
    g_ui.desktop_sizes_pending = !config || !BLI_exists(startup);
  }
  /* Classic Touch: a new file's 3D views start with Viewport Gizmos > Navigate off (hand test
   * 11-22: "i want the navigate gizmos turned off by default in touch, the user can turn them on
   * if they want"): Blender's factory startup only, loaded in Classic Touch; a file the user
   * saved or opened, or their own startup file, keeps its setting. */
  g_ui.touch_gizmo_pending = g_ui.desktop_sizes_pending; /* (Applied once Touch is the style.) */
  g_pad.orbiting = false;
  g_pad.pivot.reset();
  ED_mesh_ios_highlight_file_loaded();
}

/** \} */

}  // namespace blender

#endif /* WITH_APPLE_CROSSPLATFORM */
