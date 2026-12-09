/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Touch: the running tool, read from Blender (T3 and the input table's running-tool rows).
 *
 * Nothing here says what a tool's keys are: the list is the tool's own, the one Blender's
 * status bar shows while it runs (`WorkspaceStatus` in the operator's code, e.g.
 * `editmesh_bevel.cc` `edbm_bevel_update_status_text`, `editmesh_inset.cc`
 * `edbm_inset_update_header`, `editmesh_loopcut.cc` `loopcut_update_status`): each item is a
 * key's icon and a name, lit when it is on. An icon gives the key back
 * (`ui::icon_from_event_type`), and pressing that key is what a tap on the bar does.
 */

#include <algorithm>

#include "BLI_listbase.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_map.hh"
#include "BLI_rect.hh"
#include "BLI_string.hh"
#include "BLI_string_ref.hh"

#include "BLT_translation.hh"

#include "DNA_screen_types.h"
#include "DNA_userdef_types.h"
#include "DNA_view3d_types.h"
#include "DNA_windowmanager_types.h"
#include "DNA_workspace_types.h"

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_wm_runtime.hh"
#include "BKE_workspace.hh"

#include "RNA_types.hh"

#include "UI_interface_c.hh"
#include "UI_resources.hh"

#include "WM_api.hh"
#include "WM_keymap.hh"
#include "WM_types.hh"
#include "wm_event_system.hh"
#include "wm_event_types.hh"

#include "ED_sharit_frame.hh"
#include "ED_sharit_running_tool.hh"
#ifdef WITH_GHOST_ANDROID
#  include "ED_sharit_android.hh"
#endif
#include "ED_transform.hh"

namespace blender::ed::sharit::running_tool {

/** The key an event icon stands for (the reverse of #ui::icon_from_event_type). */
static short type_from_icon(const int icon)
{
  static Map<int, short> *types = nullptr;
  if (types == nullptr) {
    types = new Map<int, short>();
    for (short type = 0x0001; type < 0x0200; type++) {
      if (ELEM(type, EVT_RIGHTSHIFTKEY, EVT_RIGHTCTRLKEY, EVT_RIGHTALTKEY)) {
        continue;
      }
      const int type_icon = ui::icon_from_event_type(type, KM_PRESS);
      if (type_icon != ICON_NONE) {
        types->add(type_icon, type);
      }
    }
  }
  return types->lookup_default(icon, 0);
}

static uint8_t modifier_from_type(const short type)
{
  switch (type) {
    case EVT_LEFTSHIFTKEY:
      return KM_SHIFT;
    case EVT_LEFTCTRLKEY:
      return KM_CTRL;
    case EVT_LEFTALTKEY:
      return KM_ALT;
    case EVT_OSKEY:
      return KM_OSKEY;
  }
  return 0;
}

/** The modal operator on top in \a win (inside a macro, the step that runs). One of Blender's
 * own before one written in Python: a script's modal operator that only watches (it passes
 * every event on) may stand above the tool. */
static const wmOperator *modal_operator(const wmWindow *win)
{
  if (win == nullptr || win->runtime == nullptr) {
    return nullptr;
  }
  const wmOperator *first = nullptr;
  for (const wmEventHandler &handler : win->runtime->modalhandlers) {
    if (handler.type != WM_HANDLER_TYPE_OP) {
      continue;
    }
    const wmOperator *op = reinterpret_cast<const wmEventHandler_Op &>(handler).op;
    if (op == nullptr || op->type == nullptr) {
      continue;
    }
    op = op->opm ? op->opm : op;
    if (op->type->rna_ext.srna == nullptr) {
      return op;
    }
    if (first == nullptr) {
      first = op;
    }
  }
  return first;
}

/**
 * A tool begun by a drag that is still held (a gizmo's handle, a tool's drag in the view) ends
 * when the drag is let go: it gets no bar and no rows of its own. Asked once, when the tool is
 * first seen. The tool is known by "one is running" and its type's name, not by its address,
 * which the next tool may get again.
 */
static bool begun_by_a_held_drag(const wmWindow *win, const wmOperator *op)
{
  static bool running = false;
  static bool held = false;
  static char name[OP_MAX_TYPENAME] = "";
  if (op == nullptr) {
    running = false;
    held = false;
    return false;
  }
  const char *idname = op->type ? op->type->idname : "";
  if (!running || !STREQ(name, idname)) {
    running = true;
    STRNCPY(name, idname);
    const wmEvent *state = win->runtime ? win->runtime->eventstate : nullptr;
    held = state && state->type == LEFTMOUSE && state->val == KM_PRESS;
  }
  return op != nullptr && held;
}

/** One line of the status bar: the icons before a name, and the name. */
struct Line {
  Vector<int> icons;
  std::string text;
  bool lit = false;
  /** From a modal key map: the key itself (the icons then only tell the kind). */
  short key_type = 0;
  uint8_t key_modifier = 0;
};

static Vector<Line> status_lines(const wmWindow *win)
{
  Vector<Line> lines;
  const WorkSpace *workspace = win ? WM_window_get_active_workspace(win) : nullptr;
  if (workspace == nullptr || workspace->runtime == nullptr) {
    return lines;
  }
  Line line;
  for (const bke::WorkSpaceStatusItem &item : workspace->runtime->status) {
    if (item.icon) {
      line.icons.append(item.icon);
      line.lit = line.lit || item.inverted;
    }
    if (!item.text.empty()) {
      line.text = item.text;
      lines.append(line);
      line = Line();
    }
  }
  return lines;
}

/**
 * A tool that writes no list of its own (Move, Rotate, Scale and the other transforms): its
 * modal key map is the list, as the status bar shows it then
 * (`WM_window_modal_keymap_status_draw`, `ui::template_status_bar_modal_item`): each of the
 * map's items the tool allows now, with the first key bound to it; a keyboard key's release is
 * left out (it ends what the press began).
 */
static Vector<Line> modal_keymap_lines(const wmOperator *op)
{
  Vector<Line> lines;
  if (op == nullptr || op->type->modalkeymap == nullptr) {
    return lines;
  }
  const wmWindowManager *wm = static_cast<const wmWindowManager *>(G_MAIN->wm.first());
  const wmKeyMap *keymap = WM_keymap_active(wm, op->type->modalkeymap);
  const EnumPropertyItem *items = keymap ?
                                      static_cast<const EnumPropertyItem *>(keymap->modal_items) :
                                      nullptr;
  if (items == nullptr) {
    return lines;
  }
  for (const EnumPropertyItem *item = items; item->identifier; item++) {
    if (!item->identifier[0] || item->name == nullptr || !item->name[0]) {
      continue;
    }
    if (keymap->poll_modal_item &&
        !keymap->poll_modal_item(const_cast<wmOperator *>(op), item->value))
    {
      continue;
    }
    for (const wmKeyMapItem &kmi : keymap->items) {
      if (kmi.propvalue != item->value || (kmi.flag & KMI_INACTIVE)) {
        continue;
      }
      if (!(kmi.val == KM_RELEASE && ISKEYBOARD(kmi.type))) {
        Line line;
        int icon_mod[KM_MOD_NUM] = {0};
        line.icons.append(ui::icon_from_keymap_item(&kmi, icon_mod));
        line.text = IFACE_(item->name);
        line.key_type = kmi.type;
        line.key_modifier = (kmi.shift == KM_MOD_HELD ? KM_SHIFT : 0) |
                            (kmi.ctrl == KM_MOD_HELD ? KM_CTRL : 0) |
                            (kmi.alt == KM_MOD_HELD ? KM_ALT : 0) |
                            (kmi.oskey == KM_MOD_HELD ? KM_OSKEY : 0);
        lines.append(line);
      }
      break;
    }
  }
  return lines;
}

/** The tool's list: its own, else its modal key map's. */
static Vector<Line> tool_lines(const wmWindow *win, const wmOperator *op)
{
  Vector<Line> lines = status_lines(win);
  if (lines.is_empty()) {
    lines = modal_keymap_lines(op);
  }
  return lines;
}

static bool has_icon(const Line &line, const int icon)
{
  return line.icons.contains(icon);
}

static bool is_wheel_icon(const int icon)
{
  return ELEM(icon, ICON_MOUSE_MMB, ICON_MOUSE_MMB_SCROLL);
}

/** Does a left press confirm the tool? By its modal key map where it has one (Knife's left
 * press adds a cut), else by its own list (the line named Confirm shows the left button). */
static bool left_press_confirms(const wmWindow *win,
                                const wmOperator *op,
                                const Vector<Line> &lines)
{
  if (op->type->modalkeymap) {
    const wmWindowManager *wm = static_cast<const wmWindowManager *>(G_MAIN->wm.first());
    const wmKeyMap *keymap = WM_keymap_active(wm, op->type->modalkeymap);
    const EnumPropertyItem *items = keymap ?
                                        static_cast<const EnumPropertyItem *>(keymap->modal_items) :
                                        nullptr;
    if (items) {
      for (const wmKeyMapItem &kmi : keymap->items) {
        if (kmi.type != LEFTMOUSE || !ELEM(kmi.val, KM_PRESS, KM_ANY) ||
            (kmi.flag & KMI_INACTIVE))
        {
          continue;
        }
        for (const EnumPropertyItem *item = items; item->identifier; item++) {
          if (item->value == kmi.propvalue) {
            return STREQ(item->identifier, "CONFIRM");
          }
        }
      }
      return false;
    }
  }
  UNUSED_VARS(win);
  const StringRef confirm = IFACE_("Confirm");
  for (const Line &line : lines) {
    if (line.text == confirm) {
      return has_icon(line, ICON_MOUSE_LMB);
    }
  }
  return false;
}

static bool bar_is_there()
{
#ifdef WITH_GHOST_ANDROID
  /* Android: no Touch frame (yet); the bar is offered whenever it is switched on. */
  return android::touch_bar_enabled();
#else
  return U.interface_style.style == USER_INTERFACE_STYLE_TOUCH && frame_active();
#endif
}

static Kind kind_of(const wmWindow *win, const wmOperator *op, const Vector<Line> &lines)
{
  if (op == nullptr || lines.is_empty() || !left_press_confirms(win, op, lines)) {
    return Kind::None;
  }
  for (const Line &line : lines) {
    if (has_icon(line, ICON_MOUSE_MOVE)) {
      return Kind::Point;
    }
  }
  return Kind::Value;
}

Kind kind(const wmWindow *win)
{
  if (!bar_is_there()) {
    return Kind::None;
  }
  const wmOperator *op = modal_operator(win);
  if (begun_by_a_held_drag(win, op) || op == nullptr) {
    return Kind::None;
  }
  return kind_of(win, op, tool_lines(win, op));
}

static const char *modal_identifier(const EnumPropertyItem *items, const int propvalue)
{
  for (const EnumPropertyItem *item = items; item->identifier; item++) {
    if (item->value == propvalue) {
      return item->identifier;
    }
  }
  return nullptr;
}

/**
 * What a tool's modal key map puts on the wheel has no line in its status list: a pair of
 * items named `<what>_UP` and `<what>_DOWN` (Bevel's `SEGMENTS_UP`, `SEGMENTS_DOWN` on the
 * wheel, `km_bevel_modal_map`). Each becomes a stepper beside the key of the same `<what>`
 * (`VALUE_SEGMENTS`, the S key, "Segments"), under that key's name.
 */
static void steppers_from_modal_keymap(const wmOperator *op, Tool &tool)
{
  if (op->type->modalkeymap == nullptr) {
    return;
  }
  const wmWindowManager *wm = static_cast<const wmWindowManager *>(G_MAIN->wm.first());
  const wmKeyMap *keymap = WM_keymap_active(wm, op->type->modalkeymap);
  const EnumPropertyItem *items = keymap ?
                                      static_cast<const EnumPropertyItem *>(keymap->modal_items) :
                                      nullptr;
  if (items == nullptr) {
    return;
  }
  for (const EnumPropertyItem *up = items; up->identifier; up++) {
    const StringRef up_name = up->identifier;
    if (!up_name.endswith("_UP")) {
      continue;
    }
    const std::string what = up_name.drop_suffix(3);
    const std::string down_name = what + "_DOWN";
    const EnumPropertyItem *down = nullptr;
    for (const EnumPropertyItem *item = items; item->identifier; item++) {
      if (down_name == item->identifier) {
        down = item;
      }
    }
    const wmKeyMapItem *kmi_up = WM_modalkeymap_find_propvalue(keymap, up->value);
    const wmKeyMapItem *kmi_down = down ? WM_modalkeymap_find_propvalue(keymap, down->value) :
                                          nullptr;
    if (kmi_up == nullptr || kmi_down == nullptr) {
      continue;
    }
    /* The listed key of the same thing: the stepper goes after it, under its name. */
    for (int i = 0; i < tool.entries.size(); i++) {
      const Entry &key = tool.entries[i];
      if (key.kind != EntryKind::Key) {
        continue;
      }
      const char *identifier = nullptr;
      for (const wmKeyMapItem &kmi : keymap->items) {
        if (kmi.type == key.type && !(kmi.flag & KMI_INACTIVE)) {
          identifier = modal_identifier(items, kmi.propvalue);
          break;
        }
      }
      if (identifier == nullptr || StringRef(identifier).find(what) == StringRef::not_found) {
        continue;
      }
      Entry stepper;
      stepper.kind = EntryKind::Stepper;
      stepper.label = key.label;
      stepper.type = kmi_up->type;
      stepper.type_down = kmi_down->type;
      tool.entries.insert(i + 1, stepper);
      break;
    }
  }
}

Tool read(const bContext *C, const wmWindow *win)
{
  Tool tool;
  if (!bar_is_there()) {
    return tool;
  }
  const wmOperator *op = modal_operator(win);
  if (begun_by_a_held_drag(win, op) || op == nullptr) {
    return tool;
  }
  const Vector<Line> lines = tool_lines(win, op);
  tool.kind = kind_of(win, op, lines);
  if (tool.kind == Kind::None) {
    return tool;
  }
  tool.idname = op->type->idname;
  tool.blender_own = op->type->rna_ext.srna == nullptr;
  UNUSED_VARS(C);

  const StringRef confirm = IFACE_("Confirm");
  const StringRef cancel = IFACE_("Cancel");
  for (const Line &line : lines) {
    /* Confirm and Cancel are the bar's own two buttons, always there. */
    if (line.text == confirm || line.text == cancel) {
      continue;
    }
    Entry entry;
    /* (Blender writes some names with a space after them: "Affect (Edges) ".) */
    entry.label = StringRef(line.text).trim();
    entry.on = line.lit;
    if (line.key_type != 0) {
      /* From a modal key map: the key is known. A mouse button or the pointer is no key. */
      if (ISMOUSE_BUTTON(line.key_type) || line.key_type == MOUSEMOVE) {
        continue;
      }
      entry.kind = modifier_from_type(line.key_type) ? EntryKind::Hold : EntryKind::Key;
      entry.type = line.key_type;
      entry.modifier = line.key_modifier;
      tool.entries.append(entry);
      continue;
    }
    Vector<short> keys;
    bool wheel = false;
    bool pointer = false;
    for (const int icon : line.icons) {
      if (is_wheel_icon(icon)) {
        wheel = true;
        continue;
      }
      if (icon == ICON_MOUSE_MOVE) {
        pointer = true;
        continue;
      }
      const short type = type_from_icon(icon);
      if (type == 0 || ISMOUSE_BUTTON(type)) {
        continue;
      }
      keys.append(type);
    }
    /* Modifiers that stand before another key or the wheel are held with it. */
    Vector<short> plain;
    for (const short type : keys) {
      if (modifier_from_type(type) && (keys.size() > 1 || wheel)) {
        entry.modifier |= modifier_from_type(type);
      }
      else {
        plain.append(type);
      }
    }
    if (plain.size() >= 2) {
      /* Two keys for one thing (Page Up, Page Down): up first, as Blender lists them. */
      entry.kind = EntryKind::Stepper;
      entry.type = plain[0];
      entry.type_down = plain[1];
    }
    else if (plain.size() == 1) {
      entry.kind = modifier_from_type(plain[0]) ? EntryKind::Hold : EntryKind::Key;
      entry.type = plain[0];
    }
    else if (wheel) {
      entry.kind = EntryKind::Stepper;
      entry.type = WHEELUPMOUSE;
      entry.type_down = WHEELDOWNMOUSE;
    }
    else {
      /* The pointer itself (Loop Cut's "Select Ring"), or nothing a key reaches. */
      UNUSED_VARS(pointer);
      continue;
    }
    tool.entries.append(entry);
  }
  steppers_from_modal_keymap(op, tool);
  return tool;
}

/** How far right of the selection's middle a tool starts from, as a part of the region's width. */
static const float k_start_distance = 0.2f;

void start_cursor_place(bContext *C)
{
  wmWindow *win = CTX_wm_window(C);
  const ARegion *region = CTX_wm_region(C);
  if (!bar_is_there() || win == nullptr || win->runtime == nullptr ||
      win->runtime->eventstate == nullptr || region == nullptr ||
      region->regiontype != RGN_TYPE_WINDOW)
  {
    return;
  }
  const float width = float(BLI_rcti_size_x(&region->winrct));
  const float height = float(BLI_rcti_size_y(&region->winrct));
  /* A touch's width clear of the region's edge, so a drag has room both ways. */
  const float margin = 88.0f;
  float x = width * 0.75f, y = height * 0.5f;
  float center_3d[3], center_2d[2];
  if (CTX_wm_view3d(C) &&
      transform::calculateTransformCenter(C, V3D_AROUND_CENTER_MEDIAN, center_3d, center_2d) &&
      center_2d[0] >= 0.0f && center_2d[0] <= width && center_2d[1] >= 0.0f &&
      center_2d[1] <= height)
  {
    x = center_2d[0] + width * k_start_distance;
    y = center_2d[1];
  }
  x = std::clamp(x, std::min(margin, width * 0.5f), std::max(width - margin, width * 0.5f));
  y = std::clamp(y, std::min(margin, height * 0.5f), std::max(height - margin, height * 0.5f));
  wmEvent *state = win->runtime->eventstate;
  state->xy[0] = state->prev_xy[0] = region->winrct.xmin + int(x);
  state->xy[1] = state->prev_xy[1] = region->winrct.ymin + int(y);
}

/**
 * What two fingers are while an operator of Blender's runs modally in \a win (the master's
 * decisions of 12-04, F4 conflict 7): 1 when it is a transform in a 3D view that navigates with
 * Alt held (the keyconfig's "Transform Navigation with Alt": the transform's modal map has an
 * active `PASSTHROUGH_NAVIGATE` item, `km_transform_modal_map`), 2 when it is Fly or Walk, else 0
 * (a transform that navigates without Alt included: the general rows hold).
 */
int two_fingers(const wmWindow *win)
{
  if (win == nullptr || win->runtime == nullptr) {
    return 0;
  }
  for (const wmEventHandler &handler : win->runtime->modalhandlers) {
    if (handler.type != WM_HANDLER_TYPE_OP) {
      continue;
    }
    const wmEventHandler_Op &handler_op = reinterpret_cast<const wmEventHandler_Op &>(handler);
    const wmOperator *op = handler_op.op;
    if (op == nullptr || op->type == nullptr) {
      continue;
    }
    op = op->opm ? op->opm : op;
    const StringRef idname = op->type->idname;
    if (ELEM(idname, "VIEW3D_OT_fly", "VIEW3D_OT_walk")) {
      return 2;
    }
    if (!idname.startswith("TRANSFORM_OT_")) {
      continue;
    }
    const ScrArea *area = handler_op.context.area;
    if (area == nullptr || area->spacetype != SPACE_VIEW3D || op->type->modalkeymap == nullptr) {
      return 0;
    }
    const wmWindowManager *wm = static_cast<const wmWindowManager *>(G_MAIN->wm.first());
    const wmKeyMap *keymap = WM_keymap_active(wm, op->type->modalkeymap);
    const EnumPropertyItem *items = keymap ?
                                        static_cast<const EnumPropertyItem *>(keymap->modal_items) :
                                        nullptr;
    if (items == nullptr) {
      return 0;
    }
    for (const wmKeyMapItem &kmi : keymap->items) {
      if (kmi.flag & KMI_INACTIVE) {
        continue;
      }
      const char *name = modal_identifier(items, kmi.propvalue);
      if (name && STREQ(name, "PASSTHROUGH_NAVIGATE")) {
        return 1;
      }
    }
    return 0;
  }
  return 0;
}

}  // namespace blender::ed::sharit::running_tool

namespace blender {

int ED_sharit_running_tool_kind(const wmWindow *win)
{
  return int(ed::sharit::running_tool::kind(win));
}

int ED_sharit_running_tool_two_fingers(const wmWindow *win)
{
  return ed::sharit::running_tool::two_fingers(win);
}

}  // namespace blender
