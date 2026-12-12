/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Touch's Preferences, native (-=S=- 12-06, the user: "the preference window still looks like
 * blender in touch mode"; decision 40: nothing in Touch looks like Blender's widgets).
 *
 * A form sheet, as an iPad settings window (Apple's Human Interface Guidelines: a sidebar of
 * sections, the chosen section's settings beside it): Blender's sections in a sidebar (the items
 * of `Preferences.active_section`, Blender's names, icons, order and groups), the chosen section's
 * panels as the panel engine's native rows (`sharit_panel_builtin.cc`, `prefs_<section>`, written
 * from `space_userpref.py`), Done to close. Blender's own header buttons are here too: Save
 * Preferences while they aren't saved by themselves, and a menu with Auto-Save Preferences,
 * Revert to Saved Preferences and Load Factory Preferences (`USERPREF_MT_save_load`).
 *
 * A section not native yet (Themes, Add-ons, Keymap...) opens Blender's own Preferences at that
 * section, as before, so no setting is ever out of reach while the sections are built one by one.
 */

#import <UIKit/UIKit.h>

#include <cctype>
#include <string>
#include <vector>

#include "BKE_context.hh"

#include "MEM_guardedalloc.h"

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "BLI_listbase_iterator.hh"

#include "ED_screen.hh"

#include "RNA_access.hh"
#include "RNA_enum_types.hh"
#include "RNA_prototypes.hh"

#include "WM_api.hh"

#include "BPY_extern_run.hh"

#include "sharit_door.hh"
#include "sharit_internal.hh"
#include "sharit_panel_bind.hh"

#import "SKItems.h"
#import "SKTheme.h"

#if !__has_feature(objc_arc)
#  error "sharit_preferences.mm must be compiled with -fobjc-arc"
#endif

using namespace blender;
using namespace blender::ed::sharit;

/** One of Blender's sections (`active_section`'s item). */
struct PrefsSection {
  std::string identifier, name, icon;
  int value = 0;
  /** The first of a group (Blender's navigation bar draws a gap before it). */
  bool group_start = false;
};

/** The sections whose panels are native now (their sets: `prefs_<identifier in lower case>`). */
static bool section_native(const std::string &identifier)
{
  return identifier == "INTERFACE" || identifier == "VIEWPORT" || identifier == "EDITING" ||
         identifier == "ANIMATION" || identifier == "INPUT" || identifier == "SYSTEM" ||
         identifier == "SAVE_LOAD" || identifier == "FILE_PATHS" || identifier == "THEMES" ||
         identifier == "LIGHTS" || identifier == "DONATE" || identifier == "NAVIGATION" ||
         identifier == "ASSETS" || identifier == "ADDONS" ||
         identifier == "EXTENSIONS";
}

static std::string section_set(const std::string &identifier)
{
  std::string set = "prefs_";
  for (const char c : identifier) {
    set += char(tolower(c));
  }
  return set;
}

/** Blender's sections now (the Experimental section only with the developer extras on, as
 * Blender's navigation bar shows it; no Keymap in Touch for now). Main thread. */
static std::vector<PrefsSection> sections_now()
{
  std::vector<PrefsSection> out;
  bContext *C = main_context();
  PointerRNA prefs = RNA_pointer_create_discrete(nullptr, RNA_Preferences, &U);
  PropertyRNA *prop = RNA_struct_find_property(&prefs, "active_section");
  if (prop == nullptr) {
    return out;
  }
  const EnumPropertyItem *items = nullptr;
  int total = 0;
  bool free = false;
  RNA_property_enum_items(C, &prefs, prop, &items, &total, &free);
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
    /* (The user, 12-06: the Keymap goes with the keyboard and shortcut work, a later release;
     * Touch's Preferences leave it out meanwhile. Classic Desktop keeps Blender's.) */
    if (STREQ(item.identifier, "KEYMAP")) {
      continue;
    }
    PrefsSection s;
    s.identifier = item.identifier;
    s.name = item.name ? item.name : item.identifier;
    s.value = item.value;
    s.group_start = gap && !out.empty();
    gap = false;
    if (item.icon) {
      s.icon = icon_name(item.icon);
    }
    out.push_back(std::move(s));
  }
  if (free) {
    MEM_delete(const_cast<EnumPropertyItem *>(items));
  }
  return out;
}

/** An operator of Blender's, in the main window, through the door (`sharit_door.hh`): the
 * context set there, its settings filled by the door. */
static void run_operator(const std::string &idname,
                         const wm::OpCallContext context,
                         const std::string &section = std::string())
{
  door::run(door::Where::window(), [idname, context, section](bContext *C) {
    wmOperatorType *ot = WM_operatortype_find(idname.c_str(), true);
    if (ot == nullptr) {
      return;
    }
    door::OpSettings settings;
    if (!section.empty()) {
      settings.emplace_back("section", "'" + section + "'");
    }
    door::operator_call(C, ot, context == wm::OpCallContext::InvokeDefault, settings);
  });
}

/** One of the Preferences' own settings written through the door, as a native row's value is
 * (`sharit_panel_bind`: the property's update runs). */
static void prefs_bool_set(const char *prop, const bool value)
{
  door::run(door::Where::window(), [prop, value](bContext *C) {
    Binding b;
    b.ptr = RNA_pointer_create_discrete(nullptr, RNA_Preferences, &U);
    b.prop = RNA_struct_find_property(&b.ptr, prop);
    if (b.valid()) {
      set_bool(C, b, -1, value);
    }
  });
}

static void prefs_section_set(const std::string &section)
{
  door::run(door::Where::window(), [section](bContext *C) {
    set_enum_identifier(C,
                        RNA_pointer_create_discrete(nullptr, RNA_Preferences, &U),
                        "active_section",
                        section.c_str());
  });
}

/* -------------------------------------------------------------------- */
/** \name The sheet
 * \{ */

/** The sheet's window: a touch in it is a person's press, as one in Blender's window is
 * (`WM_ios_touch_note_button`): a setting changed here is a person's choice (the interface style
 * is then asked about before the interface restarts, never switched as a script's would be). */
@interface SHPreferencesWindow : UIWindow
@end
@implementation SHPreferencesWindow
- (void)sendEvent:(UIEvent *)event
{
  if (event.type == UIEventTypeTouches) {
    for (UITouch *touch in event.allTouches) {
      if (touch.window != self) {
        continue;
      }
      if (touch.phase == UITouchPhaseBegan) {
        WM_ios_touch_note_button(WM_IOS_TOUCH_FINGER, true);
      }
      else if (touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled) {
        WM_ios_touch_note_button(WM_IOS_TOUCH_FINGER, false);
      }
    }
  }
  [super sendEvent:event];
}
@end

@interface SHPreferencesController
    : UIViewController <UITableViewDataSource, UITableViewDelegate,
                        UIAdaptivePresentationControllerDelegate>
@property(nonatomic, copy) NSString *section;
- (void)sk_showSection:(NSString *)identifier;
- (NSString *)sk_shownSet;
@end

static UIWindow *g_window = nil;
static UIWindow *g_key_before = nil;

static void sheet_close(const bool animated);
static void fallback_watch_start();
static int fallback_windows_hide_nav(bContext *C);

/** Blender's Preferences at a section (its own window, as before), the sheet closed; the sheet
 * comes back when it closes (#fallback_watch_start). */
static void open_in_blender(const std::string &id)
{
  prefs_section_set(id);
  run_operator("SCREEN_OT_userpref_show", wm::OpCallContext::InvokeDefault, id);
  /* Its sections' list hidden before its first draw (the watch keeps it so). */
  door::run(door::Where::window(), [](bContext *C) { fallback_windows_hide_nav(C); });
  sheet_close(true);
  fallback_watch_start();
}

@implementation SHPreferencesController {
  std::vector<PrefsSection> _sections;
  /** Rows of the sidebar's table: per group, its sections' indices. */
  std::vector<std::vector<size_t>> _groups;
  UITableView *_sidebar;
  UIView *_detail;
  UIView *_host;
  NSString *_set;
  UIBarButtonItem *_save;
  NSTimer *_watch;
}

- (void)viewDidLoad
{
  [super viewDidLoad];
  self.title = @"Preferences";
  self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
  _sections = sections_now();
  _groups.clear();
  for (size_t i = 0; i < _sections.size(); i++) {
    if (_groups.empty() || _sections[i].group_start) {
      _groups.emplace_back();
    }
    _groups.back().push_back(i);
  }

  _sidebar = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
  _sidebar.translatesAutoresizingMaskIntoConstraints = NO;
  _sidebar.dataSource = self;
  _sidebar.delegate = self;
  _sidebar.accessibilityIdentifier = @"prefs.sidebar";
  [_sidebar registerClass:UITableViewCell.class forCellReuseIdentifier:@"section"];
  [self.view addSubview:_sidebar];

  _detail = [[UIView alloc] init];
  _detail.translatesAutoresizingMaskIntoConstraints = NO;
  _detail.accessibilityIdentifier = @"prefs.detail";
  [self.view addSubview:_detail];

  UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [_sidebar.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
    [_sidebar.topAnchor constraintEqualToAnchor:safe.topAnchor],
    [_sidebar.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
    [_sidebar.widthAnchor constraintEqualToConstant:230.0],
    [_detail.leadingAnchor constraintEqualToAnchor:_sidebar.trailingAnchor],
    [_detail.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
    [_detail.topAnchor constraintEqualToAnchor:safe.topAnchor],
    [_detail.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
  ]];

  UIBarButtonItem *done = [[UIBarButtonItem alloc]
      initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                           target:self
                           action:@selector(sk_done)];
  _save = [[UIBarButtonItem alloc] initWithTitle:@"Save Preferences"
                                           style:UIBarButtonItemStylePlain
                                          target:self
                                          action:@selector(sk_save)];
  UIBarButtonItem *more = [[UIBarButtonItem alloc]
      initWithImage:[UIImage systemImageNamed:SKMoreSymbol]
               menu:[self sk_saveLoadMenu]];
  more.accessibilityLabel = @"Save & Load";
  done.accessibilityIdentifier = @"prefs.done";
  _save.accessibilityIdentifier = @"prefs.save";
  more.accessibilityIdentifier = @"prefs.more";
  self.navigationItem.rightBarButtonItem = done;
  self.navigationItem.leftBarButtonItems = @[ more, _save ];
  [self sk_updateSave];
  /* Save Preferences follows Blender's: shown while the preferences aren't saved by themselves,
   * "* " while changed (`USERPREF_HT_header`). */
  __weak SHPreferencesController *weak_self = self;
  _watch = [NSTimer scheduledTimerWithTimeInterval:0.5
                                           repeats:YES
                                             block:^(NSTimer *) {
                                               [weak_self sk_updateSave];
                                             }];
  [self sk_showSection:_section.length ? _section : @"INTERFACE"];
}

- (void)viewDidDisappear:(BOOL)animated
{
  [super viewDidDisappear:animated];
  [_watch invalidate];
  _watch = nil;
}

/** Blender's Save & Load menu (`USERPREF_MT_save_load`). */
- (UIMenu *)sk_saveLoadMenu
{
  __weak SHPreferencesController *weak_self = self;
  UIDeferredMenuElement *items = [UIDeferredMenuElement
      elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        UIAction *autosave = [UIAction actionWithTitle:@"Auto-Save Preferences"
                                                 image:nil
                                            identifier:nil
                                               handler:^(UIAction *) {
                                                 prefs_bool_set(
                                                     "use_preferences_save",
                                                     !(U.pref_flag & USER_PREF_FLAG_SAVE));
                                                 [weak_self sk_updateSave];
                                               }];
        autosave.state = (U.pref_flag & USER_PREF_FLAG_SAVE) ? UIMenuElementStateOn :
                                                               UIMenuElementStateOff;
        UIAction *revert = [UIAction actionWithTitle:@"Revert to Saved Preferences"
                                               image:nil
                                          identifier:nil
                                             handler:^(UIAction *) {
                                               run_operator("WM_OT_read_userpref",
                                                            wm::OpCallContext::InvokeDefault);
                                             }];
        if (!U.runtime.is_dirty) {
          revert.attributes = UIMenuElementAttributesDisabled;
        }
        UIAction *factory = [UIAction actionWithTitle:@"Load Factory Preferences"
                                                image:nil
                                           identifier:nil
                                              handler:^(UIAction *) {
                                                run_operator("WM_OT_read_factory_userpref",
                                                             wm::OpCallContext::InvokeDefault);
                                              }];
        factory.attributes = UIMenuElementAttributesDestructive;
        NSMutableArray<UIMenuElement *> *out = [NSMutableArray arrayWithObject:autosave];
        if (U.pref_flag & USER_PREF_FLAG_SAVE) {
          [out addObject:[UIAction actionWithTitle:@"Save Preferences"
                                             image:nil
                                        identifier:nil
                                           handler:^(UIAction *) {
                                             run_operator("WM_OT_save_userpref",
                                                          wm::OpCallContext::ExecDefault);
                                           }]];
        }
        [out addObject:[UIMenu menuWithTitle:@""
                                       image:nil
                                  identifier:nil
                                     options:UIMenuOptionsDisplayInline
                                    children:@[ revert, factory ]]];
        completion(out);
      }];
  return [UIMenu menuWithChildren:@[ items ]];
}

- (void)sk_updateSave
{
  const bool autosave = (U.pref_flag & USER_PREF_FLAG_SAVE) != 0;
  NSString *title = U.runtime.is_dirty ? @"* Save Preferences" : @"Save Preferences";
  if (![_save.title isEqualToString:title]) {
    _save.title = title;
  }
  /* (Hidden while they save themselves, as Blender's header shows it.) */
  if (_save.hidden != autosave) {
    _save.hidden = autosave;
  }
}

- (void)sk_save
{
  run_operator("WM_OT_save_userpref", wm::OpCallContext::ExecDefault);
}

- (void)sk_done
{
  sheet_close(true);
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)controller
{
  sheet_close(false);
}

- (NSString *)sk_shownSet
{
  return _set;
}

/** A section shown: native rows, or (not native yet) Blender's own Preferences at it. */
- (void)sk_showSection:(NSString *)identifier
{
  const std::string id = identifier.UTF8String ?: "";
  if (!section_native(id)) {
    open_in_blender(id);
    return;
  }
  _section = [identifier copy];
  const std::string set = section_set(id);
  [_host removeFromSuperview];
  _host = (__bridge_transfer UIView *)panel_popover_view(set.c_str());
  _set = @(set.c_str());
  trace("preferences: %s (%s)", id.c_str(), _host ? "native rows" : "NO ROWS");
  if (_host) {
    _host.frame = _detail.bounds;
    _host.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [_detail addSubview:_host];
  }
  /* Blender's own choice follows (its Preferences open at it next time). */
  prefs_section_set(id);
  [_sidebar reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
  return NSInteger(_groups.size());
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
  return NSInteger(_groups[size_t(section)].size());
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)path
{
  UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"section"
                                                          forIndexPath:path];
  const PrefsSection &s = _sections[_groups[size_t(path.section)][size_t(path.row)]];
  UIListContentConfiguration *config = cell.defaultContentConfiguration;
  config.text = @(s.name.c_str());
  if (!s.icon.empty()) {
    config.image = [SKIcons icon:@(s.icon.c_str()) size:20.0];
  }
  cell.contentConfiguration = config;
  const bool chosen = [@(s.identifier.c_str()) isEqualToString:_section];
  cell.accessoryType = chosen ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
  cell.accessibilityTraits = chosen ? UIAccessibilityTraitSelected : UIAccessibilityTraitNone;
  /* (A section shown in Blender's own Preferences for now says so to VoiceOver.) */
  cell.accessibilityHint = section_native(s.identifier) ? nil : @"Opens in Blender's Preferences";
  return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path
{
  [tableView deselectRowAtIndexPath:path animated:YES];
  const PrefsSection &s = _sections[_groups[size_t(path.section)][size_t(path.row)]];
  [self sk_showSection:@(s.identifier.c_str())];
}

@end

static SHPreferencesController *sheet_controller()
{
  UINavigationController *nav = (UINavigationController *)
                                    g_window.rootViewController.presentedViewController;
  if (![nav isKindOfClass:UINavigationController.class]) {
    return nil;
  }
  return (SHPreferencesController *)nav.viewControllers.firstObject;
}

/* -------------------------------------------------------------------- */
/** \name A section not native yet (the user, 12-07)
 *
 * "when I hit lights, it reverts back to the Blender looking preferences ... even if I go back
 * up to interface or viewport ... it never goes back to liquid glass." Blender's own window,
 * opened from the sheet for one section, shows that section only: its navigation bar (the
 * sections' list) is hidden, so Blender's look never reaches the native ones. When it closes,
 * the sheet comes back.
 * \{ */

static NSTimer *g_fallback_watch = nil;

/** Blender's Preferences editors in windows other than the main one (and their sections' list
 * hidden on the way). */
static int fallback_windows_hide_nav(bContext *C)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  int count = 0;
  if (wm == nullptr) {
    return 0;
  }
  wmWindow *main_win = wm->windows.first();
  for (wmWindow &win : wm->windows) {
    if (&win == main_win) {
      continue;
    }
    bScreen *screen = WM_window_get_active_screen(&win);
    if (screen == nullptr) {
      continue;
    }
    for (ScrArea &area : screen->areabase) {
      if (area.spacetype != SPACE_USERPREF) {
        continue;
      }
      count++;
      for (ARegion &region : area.regionbase) {
        if (region.regiontype == RGN_TYPE_NAV_BAR && !(region.flag & RGN_FLAG_HIDDEN)) {
          region.flag |= RGN_FLAG_HIDDEN;
          ED_area_tag_region_size_update(&area, &region);
          ED_area_tag_redraw(&area);
        }
      }
    }
  }
  return count;
}

static void fallback_watch_start()
{
  [g_fallback_watch invalidate];
  __block bool seen = false;
  __block int ticks = 0;
  g_fallback_watch = [NSTimer
      scheduledTimerWithTimeInterval:0.25
                             repeats:YES
                               block:^(NSTimer *timer) {
                                 int open = 0;
                                 door::read(door::Where::window(), [&](bContext *C) {
                                   open = fallback_windows_hide_nav(C);
                                 });
                                 ticks++;
                                 if (open > 0) {
                                   seen = true;
                                   return;
                                 }
                                 /* Blender's window closed (or never came, after 8 s): the
                                  * sheet again, as the user left it. */
                                 if (seen || ticks > 32) {
                                   [timer invalidate];
                                   if (g_fallback_watch == timer) {
                                     g_fallback_watch = nil;
                                   }
                                   if (seen) {
                                     trace("preferences: Blender's window closed, the sheet again");
                                     preferences_sheet_show();
                                   }
                                 }
                               }];
}

/** \} */

static void sheet_close(const bool animated)
{
  UIWindow *window = g_window;
  UIWindow *key = g_key_before;
  if (window == nil) {
    return;
  }
  g_window = nil;
  g_key_before = nil;
  void (^finish)(void) = ^{
    window.hidden = YES;
    if (key && !key.hidden) {
      [key makeKeyWindow];
    }
  };
  UIViewController *presented = window.rootViewController.presentedViewController;
  if (presented && !presented.isBeingDismissed) {
    [window.rootViewController dismissViewControllerAnimated:animated completion:finish];
  }
  else {
    finish();
  }
}

/** \} */

namespace blender::ed::sharit {

/* -------------------------------------------------------------------- */
/** \name Themes (piece 4)
 *
 * Blender makes its Themes panels while it runs (`space_userpref.py`):
 * `ThemeGenericClassGenerator` makes one panel per theme area (closed), and below it one per
 * pointer of the area's struct, and so on down (`generate_theme_area_child_panel_classes`),
 * each drawing its struct's other settings (`_theme_generic`: the `"auto": "theme"` rows).
 * USER_INTERFACE, STYLE, BONE_COLOR_SETS and PROJECT have panels of their own there; here the
 * User Interface area is made the same generic way (its widget colors are its pointers), the
 * text style is `ui_styles[0]`, and the color sets are one section per item.
 * \{ */

static std::string json_quote(const std::string &text)
{
  std::string out = "\"";
  for (const char c : text) {
    if (c == '"' || c == '\\') {
      out += '\\';
    }
    out += c;
  }
  return out + "\"";
}

/** The sub-sections of the struct at `path` (`ptr`): one per pointer, in the struct's order. */
static std::string theme_children(PointerRNA ptr, const std::string &path, const std::string &id)
{
  std::string out;
  RNA_STRUCT_BEGIN (&ptr, prop) {
    if (RNA_property_type(prop) != PROP_POINTER || (RNA_property_flag(prop) & PROP_HIDDEN) ||
        STREQ(RNA_property_identifier(prop), "rna_type"))
    {
      continue;
    }
    PointerRNA child = RNA_property_pointer_get(&ptr, prop);
    if (child.data == nullptr) {
      continue;
    }
    const std::string ident = RNA_property_identifier(prop);
    const std::string child_path = path + "." + ident;
    const std::string child_id = id + "_" + ident;
    out += std::string(out.empty() ? "" : ",") + "{\"id\": " + json_quote(child_id) +
           ", \"title\": " + json_quote(RNA_property_ui_name(prop)) +
           ", \"closed\": true, \"data\": " + json_quote(child_path) +
           ", \"rows\": [{\"auto\": \"theme\"}], \"children\": [" +
           theme_children(child, child_path, child_id) + "]}";
  }
  RNA_STRUCT_END;
  return out;
}

static std::string theme_section(PointerRNA ptr,
                                 const std::string &path,
                                 const std::string &id,
                                 const std::string &title)
{
  return "{\"id\": " + json_quote(id) + ", \"title\": " + json_quote(title) +
         ", \"closed\": true, \"data\": " + json_quote(path) +
         ", \"rows\": [{\"auto\": \"theme\"}], \"children\": [" +
         theme_children(ptr, path, id) + "]}";
}

/** One section per item of a theme collection (Bone Color Sets, Collection and Strip Colors),
 * as Blender's panels list them. */
static std::string theme_each(const char *coll, const std::string &id, const std::string &title)
{
  return "{\"id\": " + json_quote(id) + ", \"title\": " + json_quote(title) +
         ", \"closed\": true, \"data\": \"preferences.themes[0]\", \"rows\": [], "
         "\"children\": [{\"id\": " + json_quote(id + "_item") +
         ", \"title\": " + json_quote(title) + ", \"each\": " + json_quote(coll) +
         ", \"rows\": [{\"auto\": \"theme\"}]}]}";
}

const char *prefs_themes_json()
{
  static std::string json;
  if (!json.empty()) {
    return json.c_str();
  }
  bTheme *btheme = U.themes.first();
  if (btheme == nullptr) {
    return "{\"root\": \"preferences\", \"sections\": []}";
  }
  PointerRNA theme = RNA_pointer_create_discrete(nullptr, RNA_Theme, btheme);
  std::string sections;
  auto add = [&](const std::string &section) {
    sections += (sections.empty() ? "" : ",\n") + section;
  };
  /* `USERPREF_PT_theme`: the presets, add, remove, save; Install and Reset. */
  add("{\"id\": \"USERPREF_PT_theme\", \"title\": \"Themes\", \"closed\": false, "
      "\"hide_header\": true, \"data\": \"preferences.themes[0]\", \"rows\": ["
      "{\"menu\": \"USERPREF_MT_interface_theme_presets\", \"text\": \"Presets\"},"
      "{\"operator\": \"wm.interface_theme_preset_add\", \"text\": \"Add Preset\", "
      "\"icon\": \"ADD\"},"
      "{\"operator\": \"wm.interface_theme_preset_remove\", \"text\": \"Remove Preset\", "
      "\"icon\": \"REMOVE\"},"
      "{\"operator\": \"wm.interface_theme_preset_save\", \"text\": \"Save Preset\", "
      "\"icon\": \"FILE_TICK\"},"
      "{\"operator\": \"preferences.theme_install\", \"text\": \"Install...\", "
      "\"icon\": \"IMPORT\"},"
      "{\"operator\": \"preferences.reset_default_theme\", \"text\": \"Reset\", "
      "\"icon\": \"LOOP_BACK\"}]}");
  /* The theme areas (`Theme.theme_area`), in Blender's order. */
  PropertyRNA *area_prop = RNA_struct_find_property(&theme, "theme_area");
  const EnumPropertyItem *items = nullptr;
  int count = 0;
  bool free_items = false;
  if (area_prop) {
    RNA_property_enum_items(nullptr, &theme, area_prop, &items, &count, &free_items);
  }
  for (int i = 0; i < count; i++) {
    const EnumPropertyItem &item = items[i];
    if (item.identifier == nullptr || item.identifier[0] == '\0') {
      continue;
    }
    std::string ident = item.identifier;
    if (ident == "STYLE" || ident == "BONE_COLOR_SETS" || ident == "PROJECT") {
      continue;
    }
    for (char &c : ident) {
      c = char(std::tolower((unsigned char)c));
    }
    PropertyRNA *prop = RNA_struct_find_property(&theme, ident.c_str());
    if (prop == nullptr || RNA_property_type(prop) != PROP_POINTER) {
      continue;
    }
    PointerRNA area = RNA_property_pointer_get(&theme, prop);
    if (area.data == nullptr) {
      continue;
    }
    add(theme_section(area,
                      "preferences.themes[0]." + ident,
                      "USERPREF_PT_theme_" + ident,
                      item.name ? item.name : ident));
  }
  if (free_items) {
    MEM_delete(const_cast<EnumPropertyItem *>(items));
  }
  /* The text style (`USERPREF_PT_theme_text_style`): `ui_styles[0]`'s fonts. */
  if (uiStyle *style = U.uistyles.first()) {
    PointerRNA style_ptr = RNA_pointer_create_discrete(nullptr, RNA_ThemeStyle, style);
    add(theme_section(style_ptr, "preferences.ui_styles[0]", "USERPREF_PT_theme_text_style",
                      "Text Style"));
  }
  add(theme_each("bone_color_sets", "USERPREF_PT_theme_bone_color_sets", "Bone Color Sets"));
  add(theme_each("collection_color", "USERPREF_PT_theme_collection_colors", "Collection Colors"));
  add(theme_each("strip_color", "USERPREF_PT_theme_strip_colors", "Strip Colors"));
  json = "{\"root\": \"preferences\", \"sections\": [\n" + sections + "\n]}";
  return json.c_str();
}

/** \} */

bool preferences_sheet_show()
{
  UIWindowScene *scene = blender_window().windowScene;
  if (scene == nil || g_window != nil ||
      scene.activationState == UISceneActivationStateBackground)
  {
    /* Why Blender's own Preferences window comes instead (the caller's fallback): which of the
     * three, and the app's scenes with their states (0 foreground active, 1 inactive, 2
     * background, -1 unattached). On the iPad a tap comes only to a scene in the foreground and
     * the sheet's window is gone with the sheet, so the fallback is reached from a script, a
     * shortcut or the Mac bench's window out of sight, not from the Touch button. */
    std::string states;
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
      states += (states.empty() ? "" : ",") + std::to_string(int(sc.activationState));
    }
    trace("preferences: the native sheet refused: %s (scenes: %s)",
          scene == nil ? "no window scene" :
          g_window != nil ? "a sheet window already up" :
                            "the scene is in the background",
          states.c_str());
    return false;
  }
  SHPreferencesController *controller = [[SHPreferencesController alloc] init];
  /* Opens at Blender's own current section (where its Preferences would open). */
  const std::vector<PrefsSection> sections = sections_now();
  for (const PrefsSection &s : sections) {
    if (s.value == int(U.space_data.section_active) && section_native(s.identifier)) {
      controller.section = @(s.identifier.c_str());
    }
  }
  UINavigationController *nav = [[UINavigationController alloc]
      initWithRootViewController:controller];
  nav.modalPresentationStyle = UIModalPresentationFormSheet;
  nav.preferredContentSize = CGSizeMake(860.0, 760.0);
  nav.presentationController.delegate = controller;

  UIWindow *window = [[SHPreferencesWindow alloc] initWithWindowScene:scene];
  window.frame = scene.coordinateSpace.bounds;
  window.backgroundColor = UIColor.clearColor;
  CGFloat level = UIWindowLevelAlert;
  for (UIWindow *w in scene.windows) {
    if (!w.hidden) {
      level = MAX(level, w.windowLevel + 1.0);
    }
  }
  window.windowLevel = level;
  window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  window.tintColor = SKTheme.accent;
  UIViewController *root = [[UIViewController alloc] init];
  root.view.backgroundColor = UIColor.clearColor;
  window.rootViewController = root;
  for (UIWindow *w in scene.windows) {
    if (w.isKeyWindow) {
      g_key_before = w;
    }
  }
  /* The kit's controls (fields, number pads, menus) work in this window as in SHARiT's own. */
  kit_setup((__bridge void *)window);
  [window makeKeyAndVisible];
  g_window = window;
  trace("preferences: the native sheet");
  dispatch_async(dispatch_get_main_queue(), ^{
    if (g_window == window) {
      [root presentViewController:nav animated:YES completion:nil];
    }
  });
  return true;
}

bool preferences_sheet_show_current()
{
  /* -=S=- (12-08, with audio): the operators that open Blender's Preferences at a section (View
   * Details, a package's details, Online Extensions) set `active_section` and then asked for
   * Blender's window, which in Touch came over the native sheet. They ask here first. Decided
   * now (Blender's section, the sheet's room); the views on the next run-loop turn, outside the
   * operator running in Blender's loop. */
  std::string id;
  for (const PrefsSection &s : sections_now()) {
    if (s.value == int(U.space_data.section_active)) {
      id = s.identifier;
    }
  }
  if (id.empty() || !section_native(id)) {
    return false;
  }
  UIWindowScene *scene = blender_window().windowScene;
  if (g_window == nil && (scene == nil || scene.activationState == UISceneActivationStateBackground))
  {
    return false;
  }
  NSString *section = @(id.c_str());
  dispatch_async(dispatch_get_main_queue(), ^{
    if (g_window != nil) {
      /* (Up: switched to the section, its rows made anew, so a search set just before shows.) */
      [sheet_controller() sk_showSection:section];
    }
    else {
      preferences_sheet_show();
    }
  });
  return true;
}

bool preferences_sheet_showing()
{
  return g_window != nil;
}

void preferences_sheet_close()
{
  sheet_close(false);
}

void preferences_addon_open_in_blender(const char *module)
{
  /* Blender's list narrowed to the add-on, its row open (`sharit_addons.show_one`), then its
   * Add-ons section in Blender's window. */
  std::string quoted = "'";
  for (const char *c = module; *c; c++) {
    if (*c == '\\' || *c == '\'') {
      quoted += '\\';
    }
    quoted += *c;
  }
  quoted += "'";
  const std::string expr = "sharit_addons.show_one(" + quoted + ")";
  door::run(door::Where::window(), [expr](bContext *C) {
    const char *imports[] = {"sharit_addons", nullptr};
    BPY_run_string_exec(C, imports, expr.c_str());
  });
  open_in_blender("ADDONS");
}

}  // namespace blender::ed::sharit
