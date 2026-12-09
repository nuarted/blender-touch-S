/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * The SHARiT style's sculpting interface: the Brush panel. The third button of the rail at the
 * 3D view's right (`sharit_sculpt_rail.hh`) opens it.
 *
 * It is Blender's Tool tab and nothing else: the panels of the 3D view's sidebar, category
 * "Tool" (in Sculpt Mode the active tool, Brush Asset, Brush Settings with all its sub-panels,
 * Dyntopo, Remesh, Symmetry, Options, Workspace), as Touch's Properties shows its Tool tab: the
 * same native description of the mode's panels (#tool_tab_panel_set; `properties_tool_sculpt`
 * in Sculpt Mode) drawn by the panel engine's rows (`panel_rows_view`: the kit's rows bound
 * through `sharit_panel_bind`, with its undo, auto-keying, typed numbers and pickers). Nothing
 * here restates a field.
 *
 * WHERE: the rows are hosted in the main 3D view's SIDEBAR region (`RGN_TYPE_UI`), not in a
 * Properties editor. These panels are Blender's `VIEW_3D` / `UI` panels of category "Tool"
 * (`space_view3d_toolbar.py`, `View3DPanel`); Properties' Tool tab only borrows them
 * (`space_buttons.cc`: `ED_view3d_buttons_region_layout_ex(C, region, "Tool")`). In the sidebar
 * their polls are true as in Blender (`UnifiedPaintPanel.get_brush_mode`: a `VIEW_3D` space),
 * their open and closed state is Blender's own entry in that region (`region->panels`, as the
 * sidebar's), and their operators run where the sidebar's buttons run them. The SHARiT style
 * has no Properties editor of its own to borrow one from.
 */

#import <UIKit/UIKit.h>

#include <algorithm>
#include <sstream>
#include <string>
#include <vector>

#import "SKLabel.h"

#include "DNA_screen_types.h"
#include "DNA_windowmanager_types.h"

#include "BLI_serialize.hh"

#include "BKE_context.hh"
#include "BKE_screen.hh"

#include "RNA_access.hh"

#include "WM_api.hh"

#include "ED_sharit_frame.hh"

#include "sharit_internal.hh"
#include "sharit_panel_desc.hh"
#include "sharit_sculpt_rail.hh"

using namespace blender;
using namespace blender::ed::sharit;

/** The main 3D view's sidebar region (the rows' context), its area and window. */
static bool main_view3d_sidebar(bContext *C, wmWindow **r_win, ScrArea **r_area, ARegion **r_region)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  wmWindow *win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  ScrArea *area = screen ? frame_main_area(screen) : nullptr;
  if (area == nullptr || area->spacetype != SPACE_VIEW3D) {
    area = screen ? BKE_screen_find_big_area(screen, SPACE_VIEW3D, 0) : nullptr;
  }
  ARegion *region = area ? BKE_area_find_region_type(area, RGN_TYPE_UI) : nullptr;
  *r_win = win;
  *r_area = area;
  *r_region = region;
  return region != nullptr;
}

/* -------------------------------------------------------------------- */
/** \name The rail's Sculpt Mode Tool tab: Blender's, less what the user drives otherwise
 *
 * The user (12-03, after build 1+2): Radius, Strength and Hardness are on the Joy-Con, the
 * mirror is in the top bar, Add/Subtract on the Joy-Con, the brushes in the pie menu; the panel
 * shows "the other stuff". So the rail's set is Blender's own Sculpt Mode Tool tab
 * (`properties_tool_sculpt`, the very description Touch's Properties shows) FILTERED, never
 * restated: the sections and rows below are taken out by their panel idname and property, every
 * other section and row stays as Blender has it, in its order, with its polls (`when`).
 * \{ */

/** Panels taken out whole: Brush Asset (the pie picks brushes) and Symmetry (the top bar's
 * mirror). */
static const char *const k_drop_sections[] = {
    "VIEW3D_PT_tools_brush_select",
    "VIEW3D_PT_sculpt_symmetry",
};

/** Value rows taken out (every variant Blender draws by the unified and scene-size settings):
 * Size and Strength (`UnifiedPaintPanel.prop_unified`, Brush Settings), Hardness (Shape,
 * `ShapePanel.draw`, `properties_paint_common.py` 753), the direction (Brush Settings). */
static const char *const k_drop_props[] = {
    "size",
    "unprojected_size",
    "scene.tool_settings.sculpt.unified_paint_settings.size",
    "scene.tool_settings.sculpt.unified_paint_settings.unprojected_size",
    "strength",
    "scene.tool_settings.sculpt.unified_paint_settings.strength",
    "hardness",
    "direction",
};

static bool listed(const char *const *list, const size_t len, const StringRef value)
{
  for (size_t i = 0; i < len; i++) {
    if (value == list[i]) {
      return true;
    }
  }
  return false;
}

namespace serialize = blender::io::serialize;

static std::shared_ptr<serialize::Value> filtered(const std::shared_ptr<serialize::Value> &value);

/** An array of sections or rows, without the taken-out ones. A taken-out value row leaves its
 * Pencil toggles (pressure, the curve's visibility: the Joy-Con sets neither) as rows of their
 * own under the row's own condition; its Unified toggle goes with the value it shares. */
static std::shared_ptr<serialize::Value> filtered_array(const serialize::ArrayValue &array)
{
  auto out = std::make_shared<serialize::ArrayValue>();
  std::vector<std::string> kept_toggles; /* (prop + when: one row per variant that differs.) */
  for (const std::shared_ptr<serialize::Value> &element : array.elements()) {
    const serialize::DictionaryValue *dict = element->as_dictionary_value();
    if (dict == nullptr) {
      out->append(element);
      continue;
    }
    if (const std::optional<StringRefNull> id = dict->lookup_str("id")) {
      if (listed(k_drop_sections, std::size(k_drop_sections), *id)) {
        continue;
      }
    }
    const std::optional<StringRefNull> prop = dict->lookup_str("prop");
    if (!prop || !listed(k_drop_props, std::size(k_drop_props), *prop)) {
      out->append(filtered(element));
      continue;
    }
    const std::optional<StringRefNull> when = dict->lookup_str("when");
    if (const serialize::ArrayValue *trailing = dict->lookup_array("trailing")) {
      for (const std::shared_ptr<serialize::Value> &t : trailing->elements()) {
        const serialize::DictionaryValue *td = t->as_dictionary_value();
        const std::optional<StringRefNull> tprop = td ? td->lookup_str("prop") : std::nullopt;
        if (!tprop || StringRef(*tprop).startswith("use_unified_")) {
          continue;
        }
        const std::string key = std::string(*tprop) + "|" + (when ? std::string(*when) : "");
        if (std::find(kept_toggles.begin(), kept_toggles.end(), key) != kept_toggles.end()) {
          continue;
        }
        kept_toggles.push_back(key);
        std::shared_ptr<serialize::DictionaryValue> row = out->append_dict();
        row->append_str("prop", *tprop);
        if (when) {
          row->append_str("when", *when);
        }
      }
    }
  }
  return out;
}

static std::shared_ptr<serialize::Value> filtered(const std::shared_ptr<serialize::Value> &value)
{
  if (const serialize::ArrayValue *array = value->as_array_value()) {
    return filtered_array(*array);
  }
  if (const serialize::DictionaryValue *dict = value->as_dictionary_value()) {
    auto out = std::make_shared<serialize::DictionaryValue>();
    for (const serialize::DictionaryValue::Item &item : dict->elements()) {
      out->append(item.first, filtered(item.second));
    }
    return out;
  }
  return value; /* (A leaf: shared, not copied.) */
}

/** The rail's set for Sculpt Mode with a brush tool, registered from Blender's on first use.
 * Null when Blender's set could not be read (the caller then shows Blender's whole tab). */
static const char *rail_sculpt_set()
{
  static const char *const name = "sharit_rail_tool_sculpt";
  static int state = 0; /* 0: not yet, 1: registered, -1: failed. */
  if (state == 0) {
    state = -1;
    const StringRef text = panel_set_builtin("properties_tool_sculpt");
    if (!text.is_empty()) {
      std::istringstream is{std::string(text)};
      serialize::JsonFormatter json;
      std::unique_ptr<serialize::Value> parsed = json.deserialize(is);
      if (parsed && parsed->as_dictionary_value()) {
        std::ostringstream os;
        json.serialize(os, *filtered(std::shared_ptr<serialize::Value>(std::move(parsed))));
        panel_set_register(name, os.str());
        state = 1;
      }
    }
  }
  return state == 1 ? name : nullptr;
}

/** \} */

/** The Brush panel's content (no glass and no title of its own: the rail's card holds it). */
@interface SHSculptBrushPanel : UIView <SHSculptRailPanel>
@end

@implementation SHSculptBrushPanel {
  /** The rows scroll inside this when the rail gives less room than they want. */
  UIScrollView *_scroll;
  /** The engine's rows (a `UIView *` from `panel_rows_view`); nil without a Tool tab. */
  UIView *_rows;
  /** The set `_rows` shows (the mode's Tool tab). (The rows' region is the host's own: a region
   * gone makes #panel_rows_refresh answer 0, and they are built again.) */
  std::string _set;
  /** The width `_rows` was built for (the card's, less the margins). */
  CGFloat _rows_width;
  CGFloat _rows_height;
  SKLabel *_none;
}

- (instancetype)init
{
  if ((self = [super initWithFrame:CGRectZero])) {
    self.accessibilityIdentifier = @"sculpt.brush";
    _scroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    _scroll.alwaysBounceVertical = NO;
    _scroll.showsVerticalScrollIndicator = YES;
    _scroll.accessibilityIdentifier = @"sculpt.brush.scroll";
    [self addSubview:_scroll];
    _none = [[SKLabel alloc] initWithFrame:CGRectZero];
    _none.text = @"No Tool Settings";
    _none.textAlignment = NSTextAlignmentCenter;
    _none.accessibilityIdentifier = @"sculpt.brush.none";
    _none.hidden = YES;
    [_scroll addSubview:_none];
  }
  return self;
}

/** The rows' width now: the card's (the rail may give less than asked), less the margins. */
- (CGFloat)rowsWidth
{
  const CGFloat card = self.bounds.size.width > 0.0 ? self.bounds.size.width :
                                                      sculpt_rail::k_panel_width;
  return MAX(80.0, card - 2.0 * sculpt_rail::k_panel_margin);
}

- (CGFloat)rowsHeight
{
  return _rows ? _rows_height : sculpt_rail::k_row_height;
}

- (CGFloat)heightForWidth:(CGFloat)width
{
  (void)width; /* (Always the rail's own width.) */
  return 2.0 * sculpt_rail::k_panel_margin + [self rowsHeight];
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGFloat margin = sculpt_rail::k_panel_margin;
  const CGSize size = self.bounds.size;
  const CGFloat width = MAX(0.0, size.width - 2.0 * margin);
  if (_rows && fabs(width - _rows_width) > 0.5) {
    /* Another width (the window changed): built again at the next refresh, at once. */
    sculpt_rail::refresh_soon();
  }
  _scroll.frame = self.bounds;
  _scroll.contentSize = CGSizeMake(size.width, [self heightForWidth:size.width]);
  _rows.frame = CGRectMake(margin, margin, width, [self rowsHeight]);
  _none.frame = CGRectMake(margin, margin, width, sculpt_rail::k_row_height);
}

- (void)dropRows
{
  [_rows removeFromSuperview];
  _rows = nil;
  _set.clear();
}

- (void)refreshWithContext:(bContext *)C
{
  wmWindow *win = nullptr;
  ScrArea *area = nullptr;
  ARegion *region = nullptr;
  const char *set = (C && main_view3d_sidebar(C, &win, &area, &region)) ?
                        tool_tab_panel_set(C, win, area, region) :
                        nullptr;
  if (set && StringRef(set) == "properties_tool_sculpt") {
    /* Sculpt Mode with a brush tool: the user's part of it (#rail_sculpt_set). */
    if (const char *rail = rail_sculpt_set()) {
      set = rail;
    }
  }
  const CGFloat before = [self heightForWidth:self.bounds.size.width];
  if (set == nullptr) {
    [self dropRows];
  }
  else {
    /* The rows' own node is unused by the Tool tab's sets (their root is the context's object);
     * the scene stands in, so another object or mode does not count as another node. */
    Scene *scene = CTX_data_scene(C);
    const PointerRNA node = scene ? RNA_id_pointer_create(&scene->id) : PointerRNA();
    float height = 0.0f;
    const CGFloat width = [self rowsWidth];
    if (_rows && _set == set && fabs(width - _rows_width) <= 0.5) {
      height = panel_rows_refresh((__bridge void *)_rows, node);
    }
    if (height <= 0.0f) {
      /* First open, another mode's Tool tab, another width, or the region gone. */
      [self dropRows];
      _rows = (__bridge_transfer UIView *)panel_rows_view(set, node, win, area, region, float(width));
      if (_rows) {
        _rows_width = width;
        _rows.accessibilityIdentifier = @"sculpt.brush.rows";
        _set = set;
        [_scroll insertSubview:_rows atIndex:0];
        height = float(_rows.frame.size.height);
      }
    }
    _rows_height = height;
  }
  _none.hidden = _rows != nil;
  if (fabs([self heightForWidth:self.bounds.size.width] - before) > 0.5) {
    [self setNeedsLayout];
  }
}

@end

namespace blender::ed::sharit {
/** Nothing: called once from `sharit_editor_canvas.mm` so the linker keeps this file's panel
 * class, which the rail finds by its name (the app is not linked with -ObjC). */
void sculpt_brush_panel_keep() {}
}  // namespace blender::ed::sharit
