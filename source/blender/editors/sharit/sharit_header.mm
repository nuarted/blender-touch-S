/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Described headers (Classic Touch): the header of a main editor that isn't a 3D view (the Image
 * Editor first) as glass groups in the touch layout's floating row, where the 3D view's mode
 * groups stand, built from a panel set (`header_<space>`, `sharit_header_builtin.cc`): a
 * section is a group (`side`: leading or trailing), a row an item (`kind`). Values are read and
 * written through the panel engine's bindings, operators run with the editor's area in the
 * context (as Blender's header buttons run), popovers open as the panel engine's native sets in
 * the kit's popover. Blender's own header region of that area is hidden by the frame while this
 * shows (`frame_main_header_native_set`).
 *
 * Switch: `Documents/sharit_header_<space>` "off" brings Blender's header back.
 */

#import <UIKit/UIKit.h>

#include <algorithm>
#include <functional>
#include <map>
#include <string>
#include <sys/stat.h>
#include <vector>

#include "BKE_action.hh"
#include "BKE_anim_data.hh"
#include "BKE_context.hh"
#include "BKE_lib_id.hh"
#include "BKE_nla.hh"
#include "BKE_image.hh"
#include "BKE_screen.hh"

#include "BLI_listbase.hh"
#include "BLI_sharit_dev_switch.hh"
#include "BLI_string.hh"

#include "BLT_translation.hh"

#include "DNA_anim_types.h"
#include "DNA_image_types.h"
#include "IMB_imbuf_types.hh"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_node_types.h"
#include "DNA_space_types.h"

#include "RE_pipeline.h"

#include "RNA_access.hh"
#include "RNA_enum_types.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "sharit_door.hh"
#include "sharit_header.hh"
#include "sharit_internal.hh"
#include "sharit_panel_bind.hh"
#include "sharit_panel_desc.hh"

#import "SKButton.h"
#import "SKGlass.h"
#import "SKItems.h"
#import "SKLabel.h"
#import "SKMenus.h"
#import "SKNumberField.h"
#import "SKPopover.h"
#import "SKSearchList.h"

namespace blender::ed::sharit {

static NSString *ns(const std::string &s)
{
  return [NSString stringWithUTF8String:s.c_str()] ?: @"";
}

/** What a popover button says (VoiceOver, its tooltip): Blender's own label of the panel it opens
 * ("Keyframing", "Overlays"), never the panel's id. */
static NSString *panel_label(const std::string &idname)
{
  if (PanelType *pt = WM_paneltype_find(idname.c_str(), true)) {
    if (pt->label[0]) {
      return ns(CTX_IFACE_(pt->translation_context, pt->label));
    }
  }
  return @"Options";
}

/** The described header of an editor type: `header_<space>`, the space type's RNA identifier in
 * lower case (`header_image_editor`, `header_node_editor`, `header_dopesheet_editor`), used when a
 * description of that name exists (built in, registered with #panel_set_register, or a file in
 * `Documents/sharit_panels`); "" for none (Blender's own header then). */
static std::string header_set_for_space(const int spacetype)
{
  const char *identifier = nullptr;
  if (!RNA_enum_identifier(rna_enum_space_type_items, spacetype, &identifier) || !identifier) {
    return "";
  }
  std::string name = identifier;
  for (char &c : name) {
    c = char(std::tolower((unsigned char)c));
  }
  return name;
}

/** `Documents/sharit_header_<name>`: "off" turns the described header off (read at most once a
 * second). */
static bool header_switch_on(const std::string &name)
{
  struct Cached {
    double at = -1.0;
    bool on = true;
  };
  static std::map<std::string, Cached> cache;
  Cached &c = cache[name];
  const double now = CACurrentMediaTime();
  if (c.at >= 0.0 && now - c.at < 1.0) {
    return c.on;
  }
  c.at = now;
  c.on = true;
  const std::string path = documents_dir() + "/sharit_header_" + name;
  if (FILE *f = fopen(path.c_str(), "r")) {
    char buf[16] = {0};
    fread(buf, 1, sizeof(buf) - 1, f);
    fclose(f);
    c.on = strncmp(buf, "off", 3) != 0;
  }
  return c.on;
}

/** The area is still one of the window's (a stale pointer after a screen change is never used). */
static bool area_alive(wmWindow *win, ScrArea *area)
{
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (screen == nullptr || area == nullptr) {
    return false;
  }
  for (ScrArea &a : screen->areabase) {
    if (&a == area) {
      return true;
    }
  }
  return false;
}

/** Icons of a boolean: off and on (Blender's consecutive icons: SNAP_OFF / SNAP_ON). */
static void bool_icons(const Binding &b, std::string *r_off, std::string *r_on)
{
  const int icon = RNA_property_ui_icon(b.prop);
  *r_off = icon ? icon_name(icon) : "";
  *r_on = *r_off;
  if (icon && (RNA_property_flag(b.prop) & PROP_ICONS_CONSECUTIVE)) {
    *r_on = icon_name(icon + 1);
  }
}

}  // namespace blender::ed::sharit

using namespace blender;
using namespace blender::ed::sharit;

using OpProps = door::OpSettings;

/** One item of a group: its view and the controls a refresh updates. */
struct SHHeaderItem {
  int section = 0, row = 0;
  UIView *view = nil;
  SKButton *button = nil;       /* enum, id, search, menus, operator */
  SKToggleButton *toggle = nil; /* toggle, toggle_popover */
  SKButton *enum_button = nil;  /* toggle_popover's popover_prop */
  SKButton *chevron = nil;      /* toggle_popover */
  NSArray<SKToggleButton *> *segments = nil;
  NSArray<SKButton *> *layers = nil; /* image_layers: slot, layer, pass */
  SKLabel *label = nil;              /* label */
  SKNumberField *number = nil;       /* number */
  UISearchTextField *text = nil;     /* text */
};

static constexpr CGFloat k_item = 38.0;
static constexpr CGFloat k_id_max = 220.0;

/** -=S=- (interface, 12-09) A group's row of items: it also answers the group's 3 pt padding
 * above and below it, so a touch there reaches the item under it (an item answers 44 pt: the
 * kit's controls by `SKTheme.minimumHitSize`, the search field below). Up and down only, inside
 * its own group (38 + 3 + 3 = 44): never sideways into a neighbour. */
@interface SHHeaderGroupRow : UIStackView
@end
@implementation SHHeaderGroupRow
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  return CGRectContainsPoint(CGRectInset(self.bounds, 0.0, -3.0), point);
}
@end

/** -=S=- (interface, 12-09) The header's search field: drawn 38 pt as its neighbours, it answers
 * touches over 44 pt (Apple's least touch area), up and down only. */
@interface SHHeaderSearchField : UISearchTextField
@end
@implementation SHHeaderSearchField
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  const CGFloat dy = MAX(0.0, (44.0 - self.bounds.size.height) * 0.5);
  return CGRectContainsPoint(CGRectInset(self.bounds, 0.0, -dy), point);
}
@end

@implementation SHEditorHeader {
  std::shared_ptr<const PanelSetDesc> _desc;
  std::string _set;
  std::vector<SHHeaderItem> _items;
  NSMutableArray<SKGlassView *> *_groups;
  /** Its editor and that editor's main region, by name (F2): found again at each use. */
  keys::Place _place;
}

/** The header's window, editor and region now; null when gone. Use at once. */
- (wmWindow *)sk_win
{
  const std::optional<keys::PlaceFound> found = _place.resolve(door::context());
  return found ? found->win : nullptr;
}

- (ScrArea *)sk_area
{
  const std::optional<keys::PlaceFound> found = _place.resolve(door::context());
  return found ? found->area : nullptr;
}

- (ARegion *)sk_region
{
  const std::optional<keys::PlaceFound> found = _place.resolve(door::context());
  return found ? found->region : nullptr;
}

- (instancetype)init
{
  self = [super init];
  if (self) {
    _leading = [[UIStackView alloc] init];
    _trailing = [[UIStackView alloc] init];
    for (UIStackView *s in @[ _leading, _trailing ]) {
      s.axis = UILayoutConstraintAxisHorizontal;
      s.spacing = 10.0;
      s.alignment = UIStackViewAlignmentCenter;
      s.translatesAutoresizingMaskIntoConstraints = NO;
    }
    _groups = [NSMutableArray array];
  }
  return self;
}

/* -------------------------------------------------------------------- */
/** \name Building
 * \{ */

static void fix_size(UIView *v, const CGFloat w, const CGFloat h)
{
  if (w > 0.0) {
    [v.widthAnchor constraintEqualToConstant:w].active = YES;
  }
  [v.heightAnchor constraintEqualToConstant:h].active = YES;
}

- (SKButton *)sk_icon:(NSString *)icon name:(NSString *)name action:(void (^)(SKButton *))action
{
  SKButton *b = [SKButton buttonWithTitle:nil icon:icon style:SKButtonStyleBareIcon];
  b.accessibilityLabel = name;
  b.tooltip = name;
  __weak SKButton *weak_b = b;
  [b addAction:[UIAction actionWithHandler:^(UIAction *) {
       popups_anchor_next(weak_b); /* A Blender menu it opens hangs from it. */
       action(weak_b);
     }]
      forControlEvents:UIControlEventPrimaryActionTriggered];
  fix_size(b, k_item, k_item);
  return b;
}

/** A button with a title (the mode, a data-block's name): its width follows the text, at most
 * `max_width`. */
- (SKButton *)sk_titled:(NSString *)icon
                   name:(NSString *)name
               maxWidth:(CGFloat)max_width
                 action:(void (^)(SKButton *))action
{
  SKButton *b = [SKButton buttonWithTitle:name icon:icon style:SKButtonStyleBareIcon];
  b.accessibilityLabel = name;
  b.tooltip = name;
  __weak SKButton *weak_b = b;
  [b addAction:[UIAction actionWithHandler:^(UIAction *) {
       popups_anchor_next(weak_b);
       action(weak_b);
     }]
      forControlEvents:UIControlEventPrimaryActionTriggered];
  [b.heightAnchor constraintEqualToConstant:k_item].active = YES;
  [b.widthAnchor constraintLessThanOrEqualToConstant:max_width].active = YES;
  [b.widthAnchor constraintGreaterThanOrEqualToConstant:k_item].active = YES;
  [b setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                     forAxis:UILayoutConstraintAxisHorizontal];
  return b;
}

- (SKToggleButton *)sk_toggle:(NSString *)name action:(void (^)(BOOL value))action
{
  SKToggleButton *t = [SKToggleButton buttonWithTitle:nil icon:@"BLANK1" style:SKButtonStyleBareIcon];
  t.accessibilityLabel = name;
  t.tooltip = name;
  __weak SKToggleButton *weak_t = t;
  [t addAction:[UIAction actionWithHandler:^(UIAction *) {
       action(weak_t.value);
     }]
      forControlEvents:UIControlEventValueChanged];
  fix_size(t, k_item, k_item);
  return t;
}

/** Runs `fn` on the next main-loop tick with the header's area in the context (skipped when the
 * area went away meanwhile). */
- (void)sk_edit:(std::function<void(bContext *C)>)fn
{
  const keys::Place place = _place;
  enqueue_edit(nullptr, [place, fn](bContext *C) {
    /* (By name: the editor may have gone, or another taken its address, by the time it runs.) */
    const std::optional<keys::PlaceFound> found = place.resolve(C);
    if (!found || found->area == nullptr) {
      return;
    }
    wmWindow *win = found->win;
    ScrArea *area = found->area;
    ARegion *region = BKE_area_find_region_type(area, RGN_TYPE_WINDOW);
    if (region == nullptr) {
      return;
    }
    in_region_context(C, win, area, region, [&]() { fn(C); });
    /* The dock's Tool tab shows the main editor's panels by that editor's mode and view (the
     * Image Editor's mask panels, the Movie Clip editor's categories): the Properties editor is
     * told to draw again, which a change of another editor's space wouldn't make it do. */
    WM_event_add_notifier(C, NC_SPACE | ND_SPACE_PROPERTIES, nullptr);
  });
}

/** An `id` item's target now: the item itself, or with `segments`, its first case whose `when`
 * holds (each case a rooted `prop` and its `new`: the compositor's Sequencer picker, whose
 * data-block is the active strip's, its compositor modifier's or the editor's own); null: none
 * holds (the item hides). */
static const RowDesc *id_case(const RowDesc &rd, const CondResolver &res)
{
  if (rd.segments.empty()) {
    return &rd;
  }
  for (const RowDesc &c : rd.segments) {
    if (c.when.evaluate(res)) {
      return &c;
    }
  }
  return nullptr;
}

/** The row's data (its section's), with the context's roots. */
static PointerRNA row_data(const Roots &roots, const PanelSetDesc &desc, const SectionDesc &sd)
{
  return resolve_data(roots, sd.data.empty() ? desc.root : sd.data);
}

- (void)sk_setPath:(const std::string &)path section:(int)s value:(int)value isBool:(bool)is_bool
{
  std::shared_ptr<const PanelSetDesc> desc = _desc;
  [self sk_edit:[desc, s, path, value, is_bool](bContext *C) {
    const Roots roots = roots_from_context(C);
    const PointerRNA data = row_data(roots, *desc, desc->sections[s]);
    const Binding b = resolve_property(roots, data, path, -1);
    if (!b.valid()) {
      return;
    }
    if (is_bool) {
      set_bool(C, b, -1, value != 0);
    }
    else {
      set_enum(C, b, value);
    }
    finish_edit(C, b, -1);
  }];
}

/** A text item's string (each keystroke, then its end: one edit, as Blender's field). */
- (void)sk_setText:(const std::string &)path section:(int)s value:(const std::string &)value finish:(BOOL)finish
{
  std::shared_ptr<const PanelSetDesc> desc = _desc;
  [self sk_edit:[desc, s, path, value, finish](bContext *C) {
    const Roots roots = roots_from_context(C);
    const PointerRNA data = row_data(roots, *desc, desc->sections[s]);
    const Binding b = resolve_property(roots, data, path, -1);
    if (!b.valid() || RNA_property_type(b.prop) != PROP_STRING) {
      return;
    }
    if (get_string(b) != value) {
      set_string(C, b, value);
    }
    if (finish) {
      finish_edit(C, b, -1);
    }
  }];
}

/** A number item's value (a drag's steps, then its end: one undo step, as Blender's field). */
- (void)sk_setNumber:(const std::string &)path section:(int)s value:(double)value finish:(BOOL)finish
{
  std::shared_ptr<const PanelSetDesc> desc = _desc;
  [self sk_edit:[desc, s, path, value, finish](bContext *C) {
    const Roots roots = roots_from_context(C);
    const PointerRNA data = row_data(roots, *desc, desc->sections[s]);
    const Binding b = resolve_property(roots, data, path, -1);
    if (!b.valid()) {
      return;
    }
    set_number(C, b, -1, value);
    if (finish) {
      finish_edit(C, b, -1);
    }
  }];
}

- (void)sk_runOperator:(const std::string &)idname props:(const OpProps &)props
{
  [self sk_edit:[idname, props](bContext *C) {
    wmOperatorType *ot = WM_operatortype_find(idname.c_str(), true);
    if (ot == nullptr) {
      return;
    }
    /* (A button that starts a tool running on from the cursor: its start is prepared.) */
    if (ot->modal != nullptr) {
      door::tool_start(C);
    }
    door::operator_call(C, ot, true, props);
  }];
}

/** An enum's items as a native menu, from `source`; a pick sets it. */
- (void)sk_enumMenu:(const std::string &)path_arg section:(int)s from:(UIView *)source title:(NSString *)title
{
  /* A copy: the menu's handler below outlives the caller's string (a block captures a C++
   * reference parameter as a reference). */
  const std::string path = path_arg;
  bContext *C = main_context();
  if (C == nullptr || !area_alive([self sk_win], [self sk_area])) {
    return;
  }
  NSMutableArray<SKEnumItem *> *items = [NSMutableArray array];
  std::shared_ptr<const PanelSetDesc> desc = _desc;
  in_region_context(C, [self sk_win], [self sk_area], [self sk_region], [&]() {
    const Roots roots = roots_from_context(C);
    const Binding b = resolve_property(roots, row_data(roots, *desc, desc->sections[s]), path, -1);
    if (!b.valid()) {
      return;
    }
    const PropInfo info = prop_info(C, b);
    const int current = get_enum(b);
    for (const EnumItemInfo &it : info.items) {
      SKEnumItem *item = it.separator ?
                             [SKEnumItem separatorWithName:it.name.empty() ? nil : ns(it.name)] :
                             [SKEnumItem itemWithIdentifier:ns(it.identifier)
                                                       name:ns(it.name)
                                                       icon:it.icon.empty() ? nil : ns(it.icon)];
      item.value = it.value;
      item.checked = !it.separator && it.value == current;
      item.itemDescription = it.description.empty() ? nil : ns(it.description);
      [items addObject:item];
    }
  });
  if (items.count == 0) {
    return;
  }
  __weak SHEditorHeader *weak_self = self;
  [SKMenuPopover presentItems:items
                        title:title
                     fromView:source
                      handler:^(SKEnumItem *item) {
                        [weak_self sk_setPath:path section:s value:int(item.value) isBool:false];
                      }];
}

/** A header popover: the item's native panel set (`popover_set`, at `popover_height`), else
 * Blender's own panel. */
- (void)sk_openPopover:(const std::string &)panel
                   set:(const std::string &)set
                height:(int)height_pt
                  from:(UIView *)source
{
  const CGFloat height = height_pt > 0 ? CGFloat(height_pt) : 400.0;
  if (!set.empty() && !panel_set_get(set)->sections.empty() && area_alive([self sk_win], [self sk_area]) && [self sk_region]) {
    if (UIView *content = (__bridge_transfer UIView *)panel_popover_view_in(
            set.c_str(), [self sk_win], [self sk_area], [self sk_region]))
    {
      [SKPopover presentContent:content
                  preferredSize:CGSizeMake(340.0, height)
                       fromView:source
                      onDismiss:nil];
      return;
    }
  }
  /* Blender's own (no native set yet). */
  const OpProps props = {{"name", "'" + panel + "'"}, {"keep_open", "True"}};
  [self sk_runOperator:"wm.call_panel" props:props];
}

/** An Action picker's New (`template_action`, the Dope Sheet's Action and Shape Key modes): what
 * Blender's `action.new` does from that template's button (`action_new_exec`, `action_data.cc`):
 * the owner's animation data made if it has none, the Action there kept in the NLA (stashed), a
 * new Action (a copy of it, else an empty "Action") assigned. Run without the button, Blender's
 * operator makes an Action and assigns it to nothing. NO: `path` is not `<id>.animation_data.action`
 * (the operator runs then). */
- (BOOL)sk_newActionAt:(std::shared_ptr<const PanelSetDesc>)desc
               section:(int)s
                  path:(const std::string &)path
{
  static const std::string tail = ".animation_data.action";
  if (path.size() <= tail.size() || path.compare(path.size() - tail.size(), tail.size(), tail) != 0) {
    return NO;
  }
  const std::string owner_path = path.substr(0, path.size() - tail.size());
  [self sk_edit:[desc, s, path, owner_path](bContext *C) {
    const Roots roots = roots_from_context(C);
    const PointerRNA owner = resolve_data(roots, owner_path);
    ID *id = owner.owner_id;
    if (id == nullptr || owner.data != id || !id_type_can_have_animdata(GS(id->name))) {
      return;
    }
    AnimData *adt = BKE_animdata_ensure_id(id);
    if (adt == nullptr || (adt->flag & ADT_NLA_EDIT_ON)) {
      return;
    }
    const Binding b = resolve_property(roots, row_data(roots, *desc, desc->sections[s]), path, -1);
    if (!b.valid()) {
      return;
    }
    Main *bmain = CTX_data_main(C);
    bAction *old = adt->action;
    if (old) {
      BKE_nla_action_stash({*id, *adt}, ID_IS_OVERRIDE_LIBRARY(id));
    }
    bAction *action = old ? id_cast<bAction *>(BKE_id_copy(bmain, &old->id)) :
                            BKE_action_add(bmain, DATA_("Action"));
    /* (One user already; the pointer's set gives it its users, as Blender's operator says.) */
    id_us_min(&action->id);
    if (set_pointer(C, b, RNA_id_pointer_create(&action->id))) {
      finish_edit(C, b, -1);
    }
    WM_event_add_notifier(C, NC_ANIMATION | ND_KEYFRAME | NA_ADDED, nullptr);
  }];
  return YES;
}

/** The data-block picker's list: the file's data-blocks of the pointer's type, New, Open. */
- (void)sk_idPicker:(int)s row:(int)r from:(UIView *)source
{
  bContext *C = main_context();
  if (C == nullptr || !area_alive([self sk_win], [self sk_area])) {
    return;
  }
  std::shared_ptr<const PanelSetDesc> desc = _desc;
  const RowDesc &rd = desc->sections[s].rows[r];
  NSMutableArray<SKSearchItem *> *items = [NSMutableArray array];
  NSString *current = nil;
  NSString *title = nil;
  std::string path, search, id_new;
  in_region_context(C, [self sk_win], [self sk_area], [self sk_region], [&]() {
    const Roots roots = roots_from_context(C);
    const PointerRNA data = row_data(roots, *desc, desc->sections[s]);
    const RowDesc *target = id_case(rd, RnaResolver(roots, data));
    if (target == nullptr) {
      return;
    }
    path = target->prop;
    search = target->search;
    id_new = rd.header_kind == "id" ? target->id_new : "";
    const Binding b = resolve_property(roots, data, path, -1);
    if (!b.valid()) {
      return;
    }
    const PropInfo info = prop_info(C, b);
    title = ns("Browse " + (info.pointer_type.empty() ? info.name : info.pointer_type));
    const PointerRNA cur = get_pointer(b);
    if (cur.data) {
      current = ns(pointer_name(cur));
    }
    PointerRNA search_ptr = {};
    PropertyRNA *search_prop = nullptr;
    if (!search.empty()) {
      const Binding sb = resolve_property(roots, data, search, -1);
      search_ptr = sb.ptr;
      search_prop = sb.prop;
    }
    for (const auto &cand : pointer_candidates(C, b, search_ptr, search_prop)) {
      [items addObject:[SKSearchItem itemWithIdentifier:ns(cand.first) name:ns(cand.first) icon:nil]];
    }
  });
  if (path.empty()) {
    return;
  }
  SKSearchList *list = [[SKSearchList alloc] initWithItems:items];
  list.title = title;
  list.currentIdentifier = current;
  if (!id_new.empty()) {
    list.createItemTitle = @"New";
  }
  __weak SHEditorHeader *weak_self = self;
  list.onPick = ^(SKSearchItem *item) {
    const std::string name = item.identifier.UTF8String ?: "";
    [weak_self sk_edit:[desc, s, path, search, name](bContext *C) {
      const Roots roots = roots_from_context(C);
      const PointerRNA data = row_data(roots, *desc, desc->sections[s]);
      const Binding b = resolve_property(roots, data, path, -1);
      if (!b.valid()) {
        return;
      }
      PointerRNA search_ptr = {};
      PropertyRNA *search_prop = nullptr;
      if (!search.empty()) {
        const Binding sb = resolve_property(roots, data, search, -1);
        search_ptr = sb.ptr;
        search_prop = sb.prop;
      }
      for (const auto &cand : pointer_candidates(C, b, search_ptr, search_prop)) {
        if (cand.first == name) {
          if (set_pointer(C, b, cand.second)) {
            finish_edit(C, b, -1);
          }
          break;
        }
      }
    }];
  };
  list.onNew = ^(NSString *) {
    if (id_new == "action.new" && [weak_self sk_newActionAt:desc section:s path:path]) {
      return;
    }
    [weak_self sk_runOperator:id_new props:OpProps()];
  };
  [list presentFromView:source];
}

/** The render result's or multilayer image's Slot / Layer / Pass menus
 * (`uiTemplateImageLayers`): `which` 0 slot, 1 layer, 2 pass. */
static void image_layer_items(bContext *C,
                              const int which,
                              std::vector<std::pair<std::string, int>> &r_items,
                              int *r_current,
                              std::string *r_title)
{
  SpaceImage *sima = CTX_wm_space_image(C);
  Image *ima = sima ? sima->image : nullptr;
  Scene *scene = CTX_data_scene(C);
  *r_current = -1;
  if (ima == nullptr || scene == nullptr) {
    return;
  }
  ImageUser *iuser = &sima->iuser;
  if (which == 0) {
    if (ima->type != IMA_TYPE_R_RESULT) {
      return;
    }
    *r_title = "Slot";
    int i = 0;
    for (const RenderSlot &slot : ima->renderslots) {
      char str[64];
      if (slot.name[0]) {
        STRNCPY(str, slot.name);
      }
      else {
        SNPRINTF(str, "Slot %d", i + 1);
      }
      r_items.emplace_back(str, i);
      i++;
    }
    *r_current = ima->render_slot;
    return;
  }
  RenderResult *rr = BKE_image_acquire_renderresult(scene, ima);
  if (rr == nullptr) {
    BKE_image_release_renderresult(scene, ima, rr);
    return;
  }
  const char *fake_name = nullptr;
  if (RenderView *rv = RE_RenderViewGetById(rr, 0)) {
    if (rv->ibuf && rv->ibuf->float_data()) {
      fake_name = "Composite";
    }
    else if (rv->ibuf && rv->ibuf->byte_data()) {
      fake_name = "Sequence";
    }
  }
  const int layer_index = iuser->layer - (fake_name ? 1 : 0);
  RenderLayer *rl = static_cast<RenderLayer *>(BLI_findlink(&rr->layers, layer_index));
  if (which == 1 && RE_layers_have_name(rr)) {
    *r_title = "Layer";
    int nr = 0;
    if (fake_name) {
      r_items.emplace_back(fake_name, nr++);
    }
    for (RenderLayer &l : rr->layers) {
      r_items.emplace_back(l.name, nr++);
    }
    *r_current = iuser->layer;
  }
  else if (which == 2 && rl && RE_passes_have_name(rl)) {
    *r_title = "Pass";
    int nr = 0;
    std::vector<std::string> seen;
    for (RenderPass &p : rl->passes) {
      const int index = nr++;
      if (std::find(seen.begin(), seen.end(), std::string(p.name)) != seen.end()) {
        continue; /* One pass of each kind (multiview has one per view). */
      }
      seen.emplace_back(p.name);
      r_items.emplace_back(p.name, index);
    }
    *r_current = iuser->pass;
  }
  BKE_image_release_renderresult(scene, ima, rr);
}

static void image_layer_set(bContext *C, const int which, const int value)
{
  SpaceImage *sima = CTX_wm_space_image(C);
  Image *ima = sima ? sima->image : nullptr;
  Scene *scene = CTX_data_scene(C);
  if (ima == nullptr || scene == nullptr) {
    return;
  }
  if (which == 0) {
    ima->render_slot = short(value);
  }
  else {
    (which == 1 ? sima->iuser.layer : sima->iuser.pass) = short(value);
    RenderResult *rr = BKE_image_acquire_renderresult(scene, ima);
    BKE_image_multilayer_index(rr, &sima->iuser);
    BKE_image_release_renderresult(scene, ima, rr);
  }
  WM_event_add_notifier(C, NC_IMAGE | ND_DRAW, nullptr);
}

- (void)sk_layerMenu:(int)which from:(UIView *)source
{
  bContext *C = main_context();
  if (C == nullptr || !area_alive([self sk_win], [self sk_area])) {
    return;
  }
  std::vector<std::pair<std::string, int>> entries;
  int current = -1;
  std::string title;
  in_region_context(C, [self sk_win], [self sk_area], [self sk_region], [&]() {
    image_layer_items(C, which, entries, &current, &title);
  });
  NSMutableArray<SKEnumItem *> *items = [NSMutableArray array];
  for (const auto &e : entries) {
    SKEnumItem *item = [SKEnumItem itemWithIdentifier:ns(e.first) name:ns(e.first) icon:nil];
    item.value = e.second;
    item.checked = e.second == current;
    [items addObject:item];
  }
  if (items.count == 0) {
    return;
  }
  __weak SHEditorHeader *weak_self = self;
  [SKMenuPopover presentItems:items
                        title:ns(title)
                     fromView:source
                      handler:^(SKEnumItem *item) {
                        const int v = int(item.value);
                        [weak_self sk_edit:[which, v](bContext *C) { image_layer_set(C, which, v); }];
                      }];
}

- (void)sk_treePathParent
{
  [self sk_edit:[](bContext *C) {
    SpaceNode *snode = CTX_wm_space_node(C);
    const int depth = snode ? BLI_listbase_count(&snode->treepath) : 0;
    if (depth < 2) {
      return;
    }
    wmOperatorType *ot = WM_operatortype_find("NODE_OT_tree_path_parent", true);
    if (ot == nullptr) {
      return;
    }
    door::operator_call(C, ot, true, {{"parent_tree_index", std::to_string(depth - 2)}});
  }];
}

- (void)sk_menusFrom:(UIView *)source section:(int)s row:(int)r
{
  bContext *C = main_context();
  if (C == nullptr || !area_alive([self sk_win], [self sk_area])) {
    return;
  }
  std::shared_ptr<const PanelSetDesc> desc = _desc;
  const RowDesc &rd = desc->sections[s].rows[r];
  NSMutableArray<SKEnumItem *> *items = [NSMutableArray array];
  in_region_context(C, [self sk_win], [self sk_area], [self sk_region], [&]() {
    const Roots roots = roots_from_context(C);
    const RnaResolver res(roots, row_data(roots, *desc, desc->sections[s]));
    int i = 0;
    for (const RowDesc &m : rd.segments) {
      if (m.when.evaluate(res)) {
        SKEnumItem *item = [SKEnumItem itemWithIdentifier:ns(m.menu) name:ns(m.text) icon:nil];
        item.value = i;
        [items addObject:item];
      }
      i++;
    }
  });
  __weak SHEditorHeader *weak_self = self;
  [SKMenuPopover presentItems:items
                        title:ns(rd.text)
                     fromView:source
                      handler:^(SKEnumItem *item) {
                        popups_anchor_next(source);
                        const OpProps props = {
                            {"name", "'" + std::string(item.identifier.UTF8String ?: "") + "'"}};
                        [weak_self sk_runOperator:"wm.call_menu" props:props];
                      }];
}

- (UIView *)sk_buildItem:(SHHeaderItem &)item
{
  const SectionDesc &sd = _desc->sections[item.section];
  const RowDesc &rd = sd.rows[item.row];
  const int s = item.section, r = item.row;
  const std::string kind = rd.header_kind;
  __weak SHEditorHeader *weak_self = self;
  NSString *name = ns(rd.text);
  const std::string path = rd.prop;
  if (kind == "enum") {
    if (rd.show_text) {
      item.button = [self sk_titled:@"BLANK1" name:name maxWidth:180.0 action:^(SKButton *b) {
        [weak_self sk_enumMenu:path section:s from:b title:b.accessibilityLabel];
      }];
    }
    else {
      item.button = [self sk_icon:@"BLANK1" name:name action:^(SKButton *b) {
        [weak_self sk_enumMenu:path section:s from:b title:b.accessibilityLabel];
      }];
    }
    return item.button;
  }
  if (kind == "toggle") {
    item.toggle = [self sk_toggle:name action:^(BOOL value) {
      [weak_self sk_setPath:path section:s value:value isBool:true];
    }];
    return item.toggle;
  }
  if (kind == "operator") {
    const std::string op = rd.op;
    const auto props = rd.op_props;
    item.button = [self sk_icon:ns(rd.icon) name:name action:^(SKButton *) {
      [weak_self sk_runOperator:op props:props];
    }];
    return item.button;
  }
  if (kind == "segments") {
    NSMutableArray<SKToggleButton *> *segments = [NSMutableArray array];
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 0.0;
    for (const RowDesc &seg : rd.segments) {
      const std::string op = seg.op;
      const auto props = seg.op_props;
      SKToggleButton *t = [SKToggleButton buttonWithTitle:nil icon:ns(seg.icon) style:SKButtonStyleBareIcon];
      t.accessibilityLabel = ns(seg.text);
      t.tooltip = ns(seg.text);
      __weak SKToggleButton *weak_t = t;
      [t addAction:[UIAction actionWithHandler:^(UIAction *) {
           /* The operator sets the state; the next refresh shows it. */
           popups_anchor_next(weak_t);
           [weak_self sk_runOperator:op props:props];
         }]
          forControlEvents:UIControlEventValueChanged];
      fix_size(t, k_item, k_item);
      [row addArrangedSubview:t];
      [segments addObject:t];
    }
    item.segments = segments;
    return row;
  }
  if (kind == "toggle_popover") {
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 0.0;
    item.toggle = [self sk_toggle:name action:^(BOOL value) {
      [weak_self sk_setPath:path section:s value:value isBool:true];
    }];
    [row addArrangedSubview:item.toggle];
    if (!rd.popover_prop.empty()) {
      const std::string pp = rd.popover_prop;
      item.enum_button = [self sk_icon:@"BLANK1" name:@"" action:^(SKButton *b) {
        [weak_self sk_enumMenu:pp section:s from:b title:b.accessibilityLabel];
      }];
      [row addArrangedSubview:item.enum_button];
    }
    const std::string panel = rd.popover, set = rd.popover_set;
    const int height = rd.popover_height;
    item.chevron = [self sk_icon:@"DOWNARROW_HLT" name:panel_label(panel) action:^(SKButton *b) {
      [weak_self sk_openPopover:panel set:set height:height from:b];
    }];
    [row addArrangedSubview:item.chevron];
    return row;
  }
  if (kind == "id") {
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 0.0;
    item.button = [self sk_titled:@"BLANK1" name:@"New" maxWidth:k_id_max action:^(SKButton *b) {
      [weak_self sk_idPicker:s row:r from:b];
    }];
    [row addArrangedSubview:item.button];
    if (!rd.id_open.empty()) {
      const std::string op = rd.id_open;
      [row addArrangedSubview:[self sk_icon:@"FILE_FOLDER" name:@"Open" action:^(SKButton *) {
             [weak_self sk_runOperator:op props:OpProps()];
           }]];
    }
    return row;
  }
  if (kind == "search") {
    item.button = [self sk_titled:ns(rd.icon) name:name maxWidth:180.0 action:^(SKButton *b) {
      [weak_self sk_idPicker:s row:r from:b];
    }];
    return item.button;
  }
  if (kind == "menus") {
    item.button = [self sk_icon:ns(rd.icon.empty() ? "COLLAPSEMENU" : rd.icon)
                           name:name
                         action:^(SKButton *b) { [weak_self sk_menusFrom:b section:s row:r]; }];
    return item.button;
  }
  if (kind == "popover") {
    /* A popover button without a switch (the Node Editor's Slot, the tool's Types / Modes). */
    const std::string panel = rd.popover, set = rd.popover_set;
    const int height = rd.popover_height;
    NSString *icon = ns(rd.icon.empty() ? "DOWNARROW_HLT" : rd.icon);
    void (^open)(SKButton *) = ^(SKButton *b) {
      [weak_self sk_openPopover:panel set:set height:height from:b];
    };
    item.button = rd.text.empty() ? [self sk_icon:icon name:panel_label(panel) action:open] :
                                    [self sk_titled:rd.icon.empty() ? nil : icon
                                               name:name
                                           maxWidth:180.0
                                             action:open];
    return item.button;
  }
  if (kind == "number") {
    /* A number field (the Timeline's current frame, its start and end): the kit's field with
     * Blender's drag and the number pad, `text` its label inside ("Start"; "-": none). */
    SKNumberField *field = [[SKNumberField alloc] init];
    field.label = rd.text == "-" ? nil : ns(rd.text);
    /* (Without text: the property's own name, given with its value; never its path.) */
    field.accessibilityLabel = rd.text == "-" ? nil : ns(rd.text);
    __weak SKNumberField *weak_field = field;
    [field addAction:[UIAction actionWithHandler:^(UIAction *) {
             [weak_self sk_setNumber:path section:s value:weak_field.value finish:NO];
           }]
        forControlEvents:UIControlEventValueChanged];
    [field addAction:[UIAction actionWithHandler:^(UIAction *) {
             [weak_self sk_setNumber:path section:s value:weak_field.value finish:YES];
           }]
        forControlEvents:UIControlEventEditingDidEnd];
    fix_size(field, rd.text == "-" || rd.text.empty() ? 76.0 : 112.0, k_item);
    item.number = field;
    return field;
  }
  if (kind == "text") {
    /* A text field for any string property: `prop` its path (from the section's data), `text`
     * its placeholder and spoken name ("Search" without one). The system's search field, drawn
     * 38 pt and touched over 44 (Apple's least touch target), written as it is typed, as Blender's filter fields are;
     * one edit when typing ends. (The Asset Browser's `params.filter_search`; editors' channel
     * search.) */
    UISearchTextField *field = [[SHHeaderSearchField alloc] init];
    field.placeholder = ns(rd.text.empty() ? "Search" : rd.text);
    field.accessibilityLabel = field.placeholder;
    field.returnKeyType = UIReturnKeySearch;
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    field.spellCheckingType = UITextSpellCheckingTypeNo;
    __weak UISearchTextField *weak_field = field;
    /* -=S=- (interface, 12-10) `"icon": "FILE_FOLDER"`: a folder's path (the File Browser's),
     * not a search: a folder before it, Go, and Blender changes folder once, when typing ends
     * (each letter would be a folder of its own). */
    const bool folder = rd.icon == "FILE_FOLDER";
    if (folder) {
      UIImageView *glyph = [[UIImageView alloc]
          initWithImage:[UIImage systemImageNamed:@"folder"]];
      glyph.tintColor = UIColor.secondaryLabelColor;
      field.leftView = glyph;
      field.leftViewMode = UITextFieldViewModeAlways;
      field.returnKeyType = UIReturnKeyGo;
      field.clearButtonMode = UITextFieldViewModeNever;
    }
    if (!folder) {
      [field addAction:[UIAction actionWithHandler:^(UIAction *) {
               [weak_self sk_setText:path section:s value:std::string(weak_field.text.UTF8String ?: "") finish:NO];
             }]
          forControlEvents:UIControlEventEditingChanged];
    }
    [field addAction:[UIAction actionWithHandler:^(UIAction *) {
             [weak_self sk_setText:path section:s value:std::string(weak_field.text.UTF8String ?: "") finish:YES];
           }]
        forControlEvents:UIControlEventEditingDidEnd];
    [field addAction:[UIAction actionWithHandler:^(UIAction *) { [weak_field resignFirstResponder]; }]
        forControlEvents:UIControlEventEditingDidEndOnExit];
    /* -=S=- (12-09) Wide enough for its whole placeholder (it was cut at 160): the text, the
     * magnifier before it (about 30 pt) and the clear button's room after it (about 30). */
    const CGFloat words = ceil([field.placeholder
                                   sizeWithAttributes:@{NSFontAttributeName : field.font}]
                                   .width);
    /* (Drawn 38 pt as the header's other items; it answers 44, #SHHeaderSearchField.) */
    fix_size(field, MAX(160.0, words + 64.0), k_item);
    item.text = field;
    return field;
  }
  if (kind == "label") {
    /* Text Blender's header writes itself (the clip editor's "Solve error: 0.52 px"): `text`,
     * with `{}` or Python's `{:.2f}` standing for the value of `prop`. */
    item.label = [SKLabel labelWithText:ns(rd.text) icon:rd.icon.empty() ? nil : ns(rd.icon)];
    item.label.style = SKLabelStyleSecondary;
    [item.label.heightAnchor constraintEqualToConstant:k_item].active = YES;
    [item.label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.layoutMarginsRelativeArrangement = YES;
    row.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0.0, 10.0, 0.0, 10.0);
    [row addArrangedSubview:item.label];
    return row;
  }
  if (kind == "template" && rd.template_name == "node_tree_path_parent") {
    /* Up to the parent node tree (Blender's `node.tree_path_parent` with the index of the
     * path's second-last tree), shown while a group is open. */
    item.button = [self sk_icon:@"FILE_PARENT" name:@"Parent Node Tree" action:^(SKButton *) {
      [weak_self sk_treePathParent];
    }];
    return item.button;
  }
  if (kind == "template" && rd.template_name == "image_layers") {
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 0.0;
    NSMutableArray<SKButton *> *layers = [NSMutableArray array];
    for (int which = 0; which < 3; which++) {
      SKButton *b = [self sk_titled:nil
                               name:(which == 0 ? @"Slot" : which == 1 ? @"Layer" : @"Pass")
                           maxWidth:160.0
                             action:^(SKButton *src) { [weak_self sk_layerMenu:which from:src]; }];
      [row addArrangedSubview:b];
      [layers addObject:b];
    }
    item.layers = layers;
    return row;
  }
  return nil;
}

- (void)sk_buildFrom:(std::shared_ptr<const PanelSetDesc>)desc
{
  for (SKGlassView *g in _groups) {
    [g removeFromSuperview];
  }
  [_groups removeAllObjects];
  _items.clear();
  _desc = desc;
  for (int s = 0; s < int(desc->sections.size()); s++) {
    const SectionDesc &sd = desc->sections[s];
    UIStackView *row = [[SHHeaderGroupRow alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 0.0;
    row.alignment = UIStackViewAlignmentCenter;
    for (int r = 0; r < int(sd.rows.size()); r++) {
      SHHeaderItem item;
      item.section = s;
      item.row = r;
      item.view = [self sk_buildItem:item];
      if (item.view == nil) {
        continue;
      }
      [row addArrangedSubview:item.view];
      _items.push_back(item);
    }
    /* A glass group as the 3D view's (15 pt outer radius, 3 pt padding, 44 pt). */
    SKGlassView *glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleClear
                                                      shape:SKGlassShapeSection]; /* -=S=- 12-09 */
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [glass.contentView addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
      [row.leadingAnchor constraintEqualToAnchor:glass.contentView.leadingAnchor constant:3.0],
      [row.trailingAnchor constraintEqualToAnchor:glass.contentView.trailingAnchor constant:-3.0],
      [row.topAnchor constraintEqualToAnchor:glass.contentView.topAnchor constant:3.0],
      [row.bottomAnchor constraintEqualToAnchor:glass.contentView.bottomAnchor constant:-3.0],
    ]];
    glass.translatesAutoresizingMaskIntoConstraints = NO;
    glass.accessibilityIdentifier = ns("header:" + sd.id);
    [(sd.side == "trailing" ? _trailing : _leading) addArrangedSubview:glass];
    [_groups addObject:glass];
  }
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Refreshing
 * \{ */

static void set_hidden(UIView *v, const bool hidden)
{
  if (v.hidden != hidden) {
    v.hidden = hidden;
  }
}

static void set_dim(UIView *v, const bool active, const bool enabled)
{
  const CGFloat alpha = (active && enabled) ? 1.0 : 0.45;
  if (fabs(v.alpha - alpha) > 0.01) {
    v.alpha = alpha;
  }
  if ([v isKindOfClass:[UIControl class]] && ((UIControl *)v).enabled != enabled) {
    ((UIControl *)v).enabled = enabled;
  }
}

/** An enum button: its current item's icon (and name). */
static void refresh_enum(bContext *C, SKButton *b, const Binding &bind, const bool show_text)
{
  const PropInfo info = prop_info(C, bind);
  const int current = get_enum(bind);
  for (const EnumItemInfo &it : info.items) {
    if (!it.separator && it.value == current) {
      NSString *icon = it.icon.empty() || it.icon == "NONE" ? (show_text ? nil : @"BLANK1") :
                                                               ns(it.icon);
      if (!(b.icon == icon || [b.icon isEqualToString:icon])) {
        b.icon = icon;
      }
      if (show_text && ![b.title isEqualToString:ns(it.name)]) {
        b.title = ns(it.name);
      }
      b.accessibilityValue = ns(it.name);
      break;
    }
  }
  if (b.accessibilityLabel.length == 0) {
    b.accessibilityLabel = ns(info.name);
    b.tooltip = ns(info.name);
  }
}

static void refresh_toggle(bContext *C,
                           SKToggleButton *t,
                           const Binding &bind,
                           const RowDesc &rd,
                           const CondResolver &res)
{
  std::string off, on;
  bool_icons(bind, &off, &on);
  std::string icon = rd.icon.empty() ? off : rd.icon;
  std::string on_icon = rd.icon.empty() ? on : rd.icon;
  for (const auto &iw : rd.icon_when) {
    if (iw.first.evaluate(res)) {
      icon = on_icon = iw.second;
      break;
    }
  }
  if (![t.icon isEqualToString:ns(icon)]) {
    t.icon = ns(icon);
  }
  if (!(t.onIcon == nil && on_icon == icon) && ![t.onIcon isEqualToString:ns(on_icon)]) {
    t.onIcon = on_icon == icon ? nil : ns(on_icon);
  }
  const bool v = get_bool(bind, -1);
  if (t.value != v) {
    t.value = v;
  }
  if (t.accessibilityLabel.length == 0) {
    const PropInfo info = prop_info(C, bind);
    t.accessibilityLabel = ns(info.name);
    t.tooltip = ns(info.name);
  }
}

- (BOOL)sk_refreshItem:(SHHeaderItem &)item
               context:(bContext *)C
                 roots:(const Roots &)roots
                  data:(const PointerRNA &)data
              resolver:(const CondResolver &)res
{
  const RowDesc &rd = _desc->sections[item.section].rows[item.row];
  const std::string &kind = rd.header_kind;
  const bool active = rd.active.evaluate(res);
  const bool enabled = rd.enabled.evaluate(res);
  if (kind == "enum" || kind == "toggle" || kind == "toggle_popover") {
    const Binding b = resolve_property(roots, data, rd.prop, rd.index);
    if (!b.valid()) {
      set_dim(item.view, false, false);
      return YES;
    }
    const bool editable = RNA_property_editable(const_cast<PointerRNA *>(&b.ptr), b.prop);
    if (kind == "enum") {
      refresh_enum(C, item.button, b, rd.show_text);
      set_dim(item.button, active, enabled && editable);
      return YES;
    }
    refresh_toggle(C, item.toggle, b, rd, res);
    set_dim(item.toggle, active, enabled && editable);
    if (kind == "toggle_popover") {
      /* The popover's controls greyed while it's off (Blender's `sub.active`). */
      const bool on = item.toggle.value;
      if (item.enum_button) {
        const Binding eb = resolve_property(roots, data, rd.popover_prop, -1);
        if (eb.valid()) {
          refresh_enum(C, item.enum_button, eb, false);
        }
        set_dim(item.enum_button, on, true);
      }
      set_dim(item.chevron, on, true);
    }
    return YES;
  }
  if (kind == "number") {
    const Binding b = resolve_property(roots, data, rd.prop, rd.index);
    if (!b.valid()) {
      set_dim(item.view, false, false);
      return YES;
    }
    SKNumberField *field = item.number;
    if (!field.dragging && !field.typedEditing) {
      const PropInfo info = prop_info(C, b);
      if (field.accessibilityLabel.length == 0) {
        field.accessibilityLabel = ns(info.name); /* ("Current Frame") */
      }
      field.integer = info.kind == ValueKind::Int;
      field.hardMin = info.hard_min;
      field.hardMax = info.hard_max;
      field.softMin = info.soft_min;
      field.softMax = info.soft_max;
      field.step = info.step > 0.0 ? info.step : 1.0;
      field.precision = field.integer ? 0 : info.precision;
      const double value = get_number(b, rd.index);
      if (field.value != value) {
        field.value = value;
      }
    }
    const bool editable = RNA_property_editable(const_cast<PointerRNA *>(&b.ptr), b.prop);
    set_dim(field, active, enabled && editable);
    return YES;
  }
  if (kind == "text") {
    const Binding b = resolve_property(roots, data, rd.prop, -1);
    if (!b.valid() || RNA_property_type(b.prop) != PROP_STRING) {
      set_dim(item.view, false, false);
      return YES;
    }
    UISearchTextField *field = item.text;
    if (!field.isEditing) {
      NSString *value = ns(get_string(b));
      if (![field.text isEqualToString:value]) {
        field.text = value;
      }
    }
    const bool editable = RNA_property_editable(const_cast<PointerRNA *>(&b.ptr), b.prop);
    set_dim(field, active, enabled && editable);
    return YES;
  }
  if (kind == "segments") {
    int i = 0;
    for (SKToggleButton *t in item.segments) {
      const RowDesc &seg = rd.segments[i++];
      const bool on = seg.depress.evaluate(res);
      if (t.value != on) {
        t.value = on;
      }
    }
    set_dim(item.view, active, enabled);
    return YES;
  }
  if (kind == "id" || kind == "search") {
    const RowDesc *target = id_case(rd, res);
    if (target == nullptr) {
      set_hidden(item.view, true);
      return NO;
    }
    const Binding b = resolve_property(roots, data, target->prop, -1);
    NSString *title = kind == "id" ? @"New" : ns(rd.text);
    NSString *label = nil; /* (When not the title: an empty picker is "New <type>".) */
    NSString *icon = kind == "id" ? nil : ns(rd.icon);
    if (b.valid()) {
      const PointerRNA cur = get_pointer(b);
      if (cur.data) {
        title = ns(pointer_name(cur));
        if (kind == "id") {
          const int ic = RNA_struct_ui_icon(cur.type);
          icon = ic ? ns(icon_name(ic)) : nil;
        }
      }
      else if (kind == "id") {
        const PropInfo info = prop_info(C, b);
        /* Blender's text ("New", `template_ID`); VoiceOver reads which kind ("New Node Tree"). */
        title = @"New";
        if (!info.pointer_type.empty()) {
          label = [@"New " stringByAppendingString:ns(info.pointer_type)];
        }
        icon = @"ADD";
      }
    }
    if (![item.button.title isEqualToString:title]) {
      item.button.title = title;
    }
    /* What VoiceOver reads is what the picker shows (the data-block's name), not the "New" it
     * was built with. */
    if (label == nil) {
      label = title;
    }
    if (![item.button.accessibilityLabel isEqualToString:label]) {
      item.button.accessibilityLabel = label;
      item.button.tooltip = label;
    }
    if (!(item.button.icon == icon || [item.button.icon isEqualToString:icon])) {
      item.button.icon = icon;
    }
    set_dim(item.view, active, enabled && b.valid());
    return YES;
  }
  if (kind == "label") {
    std::string text = rd.text;
    const size_t open = text.find('{');
    const size_t close = open == std::string::npos ? open : text.find('}', open);
    if (close != std::string::npos && !rd.prop.empty()) {
      const Binding b = resolve_property(roots, data, rd.prop, rd.index);
      if (!b.valid()) {
        set_hidden(item.view, true);
        return NO;
      }
      const std::string spec = text.substr(open + 1, close - open - 1);
      /* -=S=- (interface, 12-10) A text property as it is (the Text Editor's file). */
      const bool is_string = RNA_property_type(b.prop) == PROP_STRING;
      const double v = is_string ? 0.0 : get_number(b, rd.index);
      std::string value;
      int decimals = -1;
      if (is_string) {
        value = get_string(b);
      }
      else if (sscanf(spec.c_str(), ":.%df", &decimals) == 1 && decimals >= 0 && decimals <= 9) {
        char buf[64];
        snprintf(buf, sizeof(buf), "%.*f", decimals, v);
        value = buf;
      }
      else {
        value = format_number(C, b, prop_info(C, b), v);
      }
      text = text.substr(0, open) + value + text.substr(close + 1);
    }
    if (![item.label.text isEqualToString:ns(text)]) {
      item.label.text = ns(text);
    }
    set_dim(item.view, active, enabled);
    return YES;
  }
  if (kind == "template" && rd.template_name == "node_tree_path_parent") {
    SpaceNode *snode = CTX_wm_space_node(C);
    const bool shown = snode && BLI_listbase_count(&snode->treepath) > 1;
    set_hidden(item.view, !shown);
    return shown;
  }
  if (kind == "template" && item.layers) {
    for (int which = 0; which < 3; which++) {
      std::vector<std::pair<std::string, int>> entries;
      int current = -1;
      std::string title;
      image_layer_items(C, which, entries, &current, &title);
      SKButton *b = item.layers[which];
      std::string shown;
      for (const auto &e : entries) {
        if (e.second == current) {
          shown = e.first;
        }
      }
      set_hidden(b, entries.empty());
      if (!entries.empty() && ![b.title isEqualToString:ns(shown.empty() ? title : shown)]) {
        b.title = ns(shown.empty() ? title : shown);
      }
    }
    return YES;
  }
  set_dim(item.view, active, enabled);
  return YES;
}

- (BOOL)refreshWithContext:(bContext *)C window:(wmWindow *)win area:(ScrArea *)area
{
  if (C == nullptr || win == nullptr || area == nullptr) {
    return NO;
  }
  const std::string space = header_set_for_space(area->spacetype);
  if (space.empty() || !header_switch_on(space)) {
    return NO;
  }
  if (area->spacetype == SPACE_ACTION && SHARIT_DEV_SWITCH("touch_timeline_header_off_")) {
    return NO; /* (The Timeline's header: Blender's own, as agreed with the canvas's switch.) */
  }
  std::shared_ptr<const PanelSetDesc> desc = panel_set_get("header_" + space);
  ARegion *region = BKE_area_find_region_type(area, RGN_TYPE_WINDOW);
  if (!desc || desc->sections.empty() || region == nullptr) {
    return NO;
  }
  _place = keys::Place::of(win, area, region);
  if (desc != _desc) {
    [self sk_buildFrom:desc];
  }
  BOOL any = NO;
  in_region_context(C, win, area, region, [&]() {
    const Roots roots = roots_from_context(C);
    std::vector<bool> group_any(desc->sections.size(), false);
    std::vector<bool> group_on(desc->sections.size(), false);
    for (size_t s = 0; s < desc->sections.size(); s++) {
      const PointerRNA data = row_data(roots, *desc, desc->sections[s]);
      group_on[s] = desc->sections[s].when.evaluate(RnaResolver(roots, data));
    }
    for (SHHeaderItem &item : _items) {
      const SectionDesc &sd = desc->sections[item.section];
      const RowDesc &rd = sd.rows[item.row];
      const PointerRNA data = row_data(roots, *desc, sd);
      const RnaResolver res(roots, data);
      const bool on = group_on[item.section] && rd.when.evaluate(res);
      set_hidden(item.view, !on);
      if (on && [self sk_refreshItem:item context:C roots:roots data:data resolver:res]) {
        group_any[item.section] = true;
      }
    }
    for (size_t s = 0; s < desc->sections.size() && s < _groups.count; s++) {
      set_hidden(_groups[s], !group_any[s]);
      any = any || group_any[s];
    }
  });
  return any;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Development
 * \{ */

- (NSString *)checkSummary
{
  NSMutableString *out = [NSMutableString string];
  if (!_desc) {
    return @"[header] none";
  }
  for (const SHHeaderItem &item : _items) {
    const SectionDesc &sd = _desc->sections[item.section];
    const RowDesc &rd = sd.rows[item.row];
    if (item.view.hidden || _groups[item.section].hidden) {
      continue;
    }
    NSString *state = @"";
    if (item.toggle) {
      state = item.toggle.value ? @"on" : @"off";
    }
    else if (item.segments) {
      NSMutableArray *on = [NSMutableArray array];
      for (SKToggleButton *t in item.segments) {
        if (t.value) {
          [on addObject:t.accessibilityLabel ?: @"?"];
        }
      }
      state = [on componentsJoinedByString:@"+"];
    }
    else if (item.button) {
      state = item.button.accessibilityValue ?: item.button.title ?: @"";
    }
    else if (item.label) {
      state = item.label.text ?: @"";
    }
    else if (item.number) {
      state = [NSString stringWithFormat:@"%g", item.number.value];
    }
    else if (item.text) {
      state = item.text.text ?: @"";
    }
    const CGRect f = [item.view convertRect:item.view.bounds toView:nil];
    [out appendFormat:@"[item] %s/%d %s %s '%@' at %.0f,%.0f %.0fx%.0f%s\n",
                      sd.id.c_str(),
                      item.row,
                      rd.header_kind.c_str(),
                      (!rd.prop.empty() ? rd.prop : !rd.popover.empty() ? rd.popover : rd.op).c_str(),
                      state,
                      f.origin.x,
                      f.origin.y,
                      f.size.width,
                      f.size.height,
                      item.view.alpha < 0.9 ? " (greyed)" : ""];
  }
  return out;
}

- (UIControl *)controlForItem:(NSString *)key
{
  /* "<group>/<row>" (the toggle, button or first segment), "<group>/<row>/chevron",
   * "<group>/<row>/<segment>". */
  NSArray<NSString *> *parts = [key componentsSeparatedByString:@"/"];
  if (parts.count < 2 || !_desc) {
    return nil;
  }
  for (const SHHeaderItem &item : _items) {
    if (_desc->sections[item.section].id != parts[0].UTF8String || item.row != parts[1].intValue) {
      continue;
    }
    if (item.number) {
      return item.number;
    }
    if (item.text) {
      return item.text;
    }
    if (parts.count > 2) {
      if ([parts[2] isEqualToString:@"chevron"]) {
        return item.chevron;
      }
      const NSInteger i = parts[2].integerValue;
      if (item.segments && i < NSInteger(item.segments.count)) {
        return item.segments[i];
      }
      if (item.layers && i < NSInteger(item.layers.count)) {
        return item.layers[i];
      }
      return nil;
    }
    /* (A segments row without a segment named: its first, as the line above says. It gave nil
     * until 11-24, and a check's tap on a one-segment row found nothing.) */
    return item.toggle ? (UIControl *)item.toggle :
           item.button ? (UIControl *)item.button :
                         (UIControl *)item.segments.firstObject;
  }
  return nil;
}

- (BOOL)devPickEnum:(NSString *)key identifier:(NSString *)identifier
{
  NSArray<NSString *> *parts = [key componentsSeparatedByString:@"/"];
  bContext *C = main_context();
  if (parts.count < 2 || !_desc || C == nullptr || identifier.length == 0 ||
      !area_alive([self sk_win], [self sk_area]))
  {
    return NO;
  }
  std::shared_ptr<const PanelSetDesc> desc = _desc;
  for (const SHHeaderItem &item : _items) {
    const SectionDesc &sd = desc->sections[item.section];
    const RowDesc &rd = sd.rows[item.row];
    if (sd.id != parts[0].UTF8String || item.row != parts[1].intValue || rd.header_kind != "enum" ||
        item.view.hidden)
    {
      continue;
    }
    bool found = false;
    int value = 0;
    in_region_context(C, [self sk_win], [self sk_area], [self sk_region], [&]() {
      const Roots roots = roots_from_context(C);
      const Binding b = resolve_property(roots, row_data(roots, *desc, sd), rd.prop, -1);
      if (!b.valid()) {
        return;
      }
      for (const EnumItemInfo &it : prop_info(C, b).items) {
        if (!it.separator && it.identifier == identifier.UTF8String) {
          value = it.value;
          found = true;
        }
      }
    });
    if (found) {
      /* (What the menu's pick runs.) */
      [self sk_setPath:rd.prop section:item.section value:value isBool:false];
    }
    return found;
  }
  return NO;
}

/** \} */

@end
