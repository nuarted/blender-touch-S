/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Self-test of Preferences (and Blender's other temporary windows) as a panel over the main
 * window (development: `Documents/touch_panel_check_request`, report
 * `Documents/run/touch_panel_check.txt`, a picture per style `Documents/run/panel_<style>.png`).
 *
 * Hand test 1: "don't make the preferences go over the entire screen... a button where I can
 * just close preferences". For each interface (Classic, Classic Touch, SHARiT): Preferences
 * opens as a centred panel (about 2/3 of the width, 3/4 of the height, not full screen, the main
 * window around it), its Done button closes it through Blender's close request and the changed
 * preferences are saved. Then, once: Esc closes it (when nothing in it used Esc); a number typed
 * through the iOS keyboard's text field reaches a Preferences field live; the panel follows a
 * rotation; F12's render window is a panel too.
 */

#import <UIKit/UIKit.h>

#include <algorithm>
#include <functional>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

#include "BKE_appdir.hh"
#include "BKE_context.hh"
#include "BKE_main.hh"
#include "BKE_screen.hh"
#include "BKE_wm_runtime.hh"

#include "BLI_listbase.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_path_utils.hh"
#include "BLI_rect.hh"
#include "BLI_string.hh"
#include "BLI_time.hh"

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "UI_interface.hh"
#include "WM_api.hh"
#include "WM_types.hh"

#include "interface_intern.hh"

#include "sharit_internal.hh"

#if !__has_feature(objc_arc)
#  error "This file must be compiled with ARC."
#endif

namespace blender::ed::sharit {

namespace {

FILE *g_out = nullptr;
int g_fail = 0;

void ck(const bool ok, const std::string &what)
{
  if (g_out) {
    fprintf(g_out, "%s %s\n", ok ? "[ok]  " : "[FAIL]", what.c_str());
    fflush(g_out);
  }
  g_fail += ok ? 0 : 1;
}

void note(const std::string &what)
{
  if (g_out) {
    fprintf(g_out, "[info] %s\n", what.c_str());
    fflush(g_out);
  }
}

const char *style_name(const int style)
{
  return style == USER_INTERFACE_STYLE_CLASSIC ? "Classic" :
         style == USER_INTERFACE_STYLE_TOUCH   ? "Classic Touch" :
                                                 "SHARiT";
}

wmWindow *main_win(bContext *C)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  return wm ? wm->windows.first() : nullptr;
}

/** A window other than the main one whose editor is `spacetype`. */
wmWindow *other_win(bContext *C, const int spacetype)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  wmWindow *main = main_win(C);
  for (wmWindow &win : wm->windows) {
    bScreen *screen = WM_window_get_active_screen(&win);
    if (&win == main || screen == nullptr) {
      continue;
    }
    for (ScrArea &area : screen->areabase) {
      if (spacetype < 0 || area.spacetype == spacetype) {
        return &win;
      }
    }
  }
  return nullptr;
}

void in_main(bContext *C, const std::function<void()> &fn)
{
  CTX_wm_window_set(C, main_win(C));
  CTX_wm_area_set(C, nullptr);
  CTX_wm_region_set(C, nullptr);
  fn();
}

void call(bContext *C, const char *idname, const wm::OpCallContext ctx,
          const std::function<void(PointerRNA &)> &set = nullptr)
{
  wmOperatorType *ot = WM_operatortype_find(idname, false);
  if (!ot) {
    return;
  }
  PointerRNA ptr = WM_operator_properties_create_ptr(ot);
  if (set) {
    set(ptr);
  }
  WM_operator_name_call_ptr(C, ot, ctx, &ptr, nullptr);
  WM_operator_properties_free(&ptr);
}

void open_prefs(bContext *C, const char *section)
{
  in_main(C, [&]() {
    call(C, "SCREEN_OT_userpref_show", wm::OpCallContext::InvokeDefault, [&](PointerRNA &p) {
      RNA_enum_set_identifier(C, &p, "section", section);
    });
  });
}

/** The panel's UIKit windows: its chrome (with Done) and Blender's window in it. */
struct PanelViews {
  UIWindow *chrome = nil;
  UIButton *done = nil;
  UIWindow *content = nil;
  CGRect scene = CGRectZero;
};

UIView *find_view(UIView *root, NSString *identifier)
{
  if ([root.accessibilityIdentifier isEqualToString:identifier]) {
    return root;
  }
  for (UIView *sub in root.subviews) {
    if (UIView *v = find_view(sub, identifier)) {
      return v;
    }
  }
  return nil;
}

PanelViews panel_views()
{
  PanelViews p;
  UIWindowScene *scene = nil;
  for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
    if ([s isKindOfClass:[UIWindowScene class]] &&
        s.activationState == UISceneActivationStateForegroundActive)
    {
      scene = (UIWindowScene *)s;
      break;
    }
  }
  if (scene == nil) {
    return p;
  }
  p.scene = scene.effectiveGeometry.coordinateSpace.bounds;
  for (UIWindow *w in scene.windows) {
    if (w.hidden) {
      continue;
    }
    if (UIButton *done = (UIButton *)find_view(w, @"SHARiTPanelDone")) {
      p.chrome = w;
      p.done = done;
    }
  }
  if (p.chrome) {
    for (UIWindow *w in scene.windows) {
      if (!w.hidden && w != p.chrome && w.windowLevel > p.chrome.windowLevel &&
          w.windowLevel < p.chrome.windowLevel + 0.15)
      {
        p.content = w;
      }
    }
  }
  return p;
}

/** The panel is a centred panel over the main window, not full screen. */
void check_panel_shape(const std::string &what, const PanelViews &p, wmWindow *win)
{
  ck(p.chrome != nil && p.done != nil, what + ": a panel with a Done button");
  ck(p.content != nil, what + ": Blender's window inside the panel");
  if (!p.chrome || !p.content) {
    return;
  }
  const CGRect f = p.chrome.frame, s = p.scene;
  char buf[200];
  snprintf(buf, sizeof(buf), "%s: panel %.0f,%.0f %.0fx%.0f in a %.0fx%.0f scene", what.c_str(),
           f.origin.x, f.origin.y, f.size.width, f.size.height, s.size.width, s.size.height);
  note(buf);
  ck(f.size.width < s.size.width - 20.0 && f.size.height < s.size.height - 20.0,
     what + ": not full screen (the main window shows around it)");
  ck(fabs(CGRectGetMidX(f) - CGRectGetMidX(s)) < 2.0, what + ": centred across");
  const double wr = f.size.width / s.size.width, hr = f.size.height / s.size.height;
  ck(wr > 0.5 && wr < 0.8 && hr > 0.55 && hr < 0.85,
     what + ": about 2/3 of the width and 3/4 of the height");
  ck(p.done.bounds.size.height >= 44.0, what + ": Done is at least 44 pt tall");
  ck(CGRectGetMinY(p.content.frame) - CGRectGetMinY(f) >= 43.5 &&
         CGRectGetMaxY(p.content.frame) <= CGRectGetMaxY(f) + 0.5,
     what + ": Blender's window sits under the 44 pt bar, inside the panel");
  if (win) {
    const CGFloat scale = p.content.screen.scale;
    const int want_w = int(p.content.frame.size.width * scale);
    ck(abs(WM_window_native_pixel_x(win) - want_w) <= 2,
       what + ": Blender lays the window out at the panel's size (" +
           std::to_string(WM_window_native_pixel_x(win)) + " px wide)");
  }
}

std::string userpref_path()
{
  const std::optional<std::string> dir = BKE_appdir_folder_id(BLENDER_USER_CONFIG, nullptr);
  if (!dir) {
    return "";
  }
  char path[FILE_MAX];
  BLI_path_join(path, sizeof(path), dir->c_str(), BLENDER_USERPREF_FILE);
  return path;
}

double mtime(const std::string &path)
{
  struct stat st;
  if (path.empty() || stat(path.c_str(), &st) != 0) {
    return 0.0;
  }
  return double(st.st_mtimespec.tv_sec) + double(st.st_mtimespec.tv_nsec) * 1e-9;
}

/** A preference changed and changed back, through RNA (it marks them changed, as a person's
 * edit in Preferences does). */
void touch_a_preference(bContext *C)
{
  PointerRNA ptr = RNA_pointer_create_discrete(nullptr, RNA_PreferencesView, &U);
  PropertyRNA *prop = RNA_struct_find_property(&ptr, "show_tooltips");
  if (!prop) {
    return;
  }
  const bool v = RNA_property_boolean_get(&ptr, prop);
  RNA_property_boolean_set(&ptr, prop, !v);
  RNA_property_update(C, &ptr, prop);
  RNA_property_boolean_set(&ptr, prop, v);
  RNA_property_update(C, &ptr, prop);
}

void add_key(wmWindow *win, const int type, const int val)
{
  wmEvent event = *win->runtime->eventstate;
  event.type = wmEventType(type);
  event.val = val;
  event.flag = eWM_EventFlag(0);
  WM_event_add(win, &event);
}

void add_move(wmWindow *win, const int xy[2])
{
  wmEvent event = *win->runtime->eventstate;
  event.type = MOUSEMOVE;
  event.val = KM_NOTHING;
  event.flag = eWM_EventFlag(0);
  event.tablet.ios_touch = WM_IOS_TOUCH_HOVER;
  for (int i = 0; i < 2; i++) {
    event.prev_xy[i] = win->runtime->eventstate->xy[i];
    event.xy[i] = xy[i];
  }
  WM_event_add(win, &event);
  win->runtime->eventstate->xy[0] = xy[0];
  win->runtime->eventstate->xy[1] = xy[1];
}

/** The number button of Preferences property `identifier` in `win`, its centre (window px). */
bool find_number_button(wmWindow *win, const char *identifier, int r_xy[2])
{
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (!screen) {
    return false;
  }
  for (ScrArea &area : screen->areabase) {
    for (ARegion &region : area.regionbase) {
      for (ui::Block &block : region.runtime->uiblocks) {
        for (const std::unique_ptr<ui::Button> &but : block.buttons_ptrs) {
          if (but->rnaprop && STREQ(RNA_property_identifier(but->rnaprop), identifier) &&
              ELEM(but->type, ui::ButtonType::Num, ui::ButtonType::NumSlider))
          {
            rctf r;
            ui::block_to_window_rctf(&region, &block, &r, &but->rect);
            r_xy[0] = int(BLI_rctf_cent_x(&r));
            r_xy[1] = int(BLI_rctf_cent_y(&r));
            return BLI_rcti_isect_pt_v(&region.winrct, r_xy);
          }
        }
      }
    }
  }
  return false;
}

UITextField *find_text_field(UIView *root)
{
  if ([root isKindOfClass:[UITextField class]] && root.isFirstResponder) {
    return (UITextField *)root;
  }
  for (UIView *sub in root.subviews) {
    if (UITextField *t = find_text_field(sub)) {
      return t;
    }
  }
  return nil;
}

/* -------------------------------------------------------------------- */
/** Steps: each returns the seconds to wait before the next, or -1 to be asked again shortly. */

using Step = std::function<double(bContext *)>;
std::vector<Step> g_steps;
size_t g_step = 0;
double g_next = 0.0;
double g_step_start = 0.0;

bool waiting(const double timeout)
{
  return BLI_time_now_seconds() - g_step_start < timeout;
}

void switch_to(const int style)
{
  g_steps.push_back([style](bContext *C) {
    if (int(U.interface_style.style) == style) {
      return 0.5;
    }
    in_main(C, [&]() {
      call(C, "WM_OT_ios_switch_interface", wm::OpCallContext::ExecDefault,
           [&](PointerRNA &p) { RNA_enum_set(&p, "style", style); });
    });
    return 4.0;
  });
}

void wait_for_prefs(const std::string &what)
{
  g_steps.push_back([what](bContext *C) {
    if (!other_win(C, SPACE_USERPREF) || panel_views().chrome == nil) {
      if (waiting(8.0)) {
        return -1.0;
      }
      ck(false, what + ": Preferences opened");
      return 0.5;
    }
    return 1.0;
  });
}

void add_style_case(const int style)
{
  const std::string what = std::string(style_name(style));
  auto before = std::make_shared<double>(0.0);
  switch_to(style);
  g_steps.push_back([](bContext *C) {
    open_prefs(C, "INTERFACE");
    return 0.25;
  });
  wait_for_prefs(what);
  g_steps.push_back([what, style](bContext *C) {
    const PanelViews p = panel_views();
    check_panel_shape(what, p, other_win(C, SPACE_USERPREF));
    const std::string png = documents_dir() + "/run/panel_" +
                            (style == USER_INTERFACE_STYLE_CLASSIC ? "classic" :
                             style == USER_INTERFACE_STYLE_TOUCH   ? "touch" :
                                                                     "sharit") +
                            ".png";
    write_screenshot_png(png.c_str());
    return 0.5;
  });
  /* A preference changed, then Done. */
  g_steps.push_back([before](bContext *C) {
    *before = mtime(userpref_path());
    touch_a_preference(C);
    return 0.5;
  });
  g_steps.push_back([what](bContext *) {
    const PanelViews p = panel_views();
    if (p.done) {
      [p.done sendActionsForControlEvents:UIControlEventTouchUpInside];
    }
    else {
      ck(false, what + ": Done found");
    }
    return 0.5;
  });
  g_steps.push_back([what, before](bContext *C) {
    if ((other_win(C, SPACE_USERPREF) || panel_views().chrome) && waiting(6.0)) {
      return -1.0;
    }
    ck(other_win(C, SPACE_USERPREF) == nullptr, what + ": Done closes Preferences");
    ck(panel_views().chrome == nil, what + ": the panel is gone");
    const double now = mtime(userpref_path());
    ck(!U.runtime.is_dirty && now > *before,
       what + ": the changed preferences were saved as it closed");
    return 1.0;
  });
}

void add_esc_case()
{
  const std::string what = "Esc";
  g_steps.push_back([](bContext *C) {
    open_prefs(C, "INTERFACE");
    return 0.25;
  });
  wait_for_prefs(what);
  g_steps.push_back([](bContext *C) {
    if (wmWindow *win = other_win(C, SPACE_USERPREF)) {
      add_key(win, EVT_ESCKEY, KM_PRESS);
      add_key(win, EVT_ESCKEY, KM_RELEASE);
    }
    return 0.5;
  });
  g_steps.push_back([what](bContext *C) {
    if (other_win(C, SPACE_USERPREF) && waiting(4.0)) {
      return -1.0;
    }
    ck(other_win(C, SPACE_USERPREF) == nullptr && panel_views().chrome == nil,
       what + ": Esc (nothing in Preferences using it) closes the panel");
    return 1.0;
  });
}

/** With the panel open, a finger tap on the main 3D view outside it: the main window gets it
 * (here, a click on empty space deselects everything), and the panel stays open. */
void add_outside_tap_case()
{
  const std::string what = "tap outside the panel";
  auto point = std::make_shared<CGPoint>(CGPointZero);
  g_steps.push_back([](bContext *C) {
    open_prefs(C, "INTERFACE");
    return 0.25;
  });
  wait_for_prefs(what);
  g_steps.push_back([what, point](bContext *C) {
    /* Everything selected first. */
    in_main(C, [&]() {
      call(C, "OBJECT_OT_select_all", wm::OpCallContext::ExecDefault,
           [&](PointerRNA &p) { RNA_enum_set_identifier(C, &p, "action", "SELECT"); });
    });
    const PanelViews p = panel_views();
    UIWindow *main = blender_window();
    if (!p.chrome || !main) {
      ck(false, what + ": panel and main window found");
      return 0.5;
    }
    /* Left of the panel, below the tool column's undo and above the puck: empty 3D view. */
    const CGRect f = p.chrome.frame, s = p.scene;
    *point = CGPointMake(round(CGRectGetMinX(f) * 0.6), round(s.size.height * 0.62));
    /* Which window UIKit gives a touch there: the topmost one whose hit test answers. */
    NSArray<UIWindow *> *windows = [p.chrome.windowScene.windows
        sortedArrayUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
          return a.windowLevel > b.windowLevel ? NSOrderedAscending : NSOrderedDescending;
        }];
    UIWindow *target = nil;
    for (UIWindow *w in windows) {
      if (w.hidden || !w.userInteractionEnabled) {
        continue;
      }
      const CGPoint local = [w convertPoint:*point fromCoordinateSpace:w.windowScene.effectiveGeometry.coordinateSpace];
      if ([w hitTest:local withEvent:nil]) {
        target = w;
        break;
      }
    }
    char buf[120];
    snprintf(buf, sizeof(buf), "%s: at %.0f,%.0f pt", what.c_str(), point->x, point->y);
    note(buf);
    ck(target == main, what + ": UIKit gives the touch to the main window (not the panel)");
    return 0.5;
  });
  g_steps.push_back([what, point](bContext *C) {
    wmWindow *win = main_win(C);
    UIWindow *main = blender_window();
    if (!win || !main) {
      return 0.5;
    }
    const CGFloat sc = CGFloat(WM_window_native_pixel_x(win)) / MAX(main.bounds.size.width, 1.0);
    const int xy[2] = {int(point->x * sc), WM_window_native_pixel_y(win) - int(point->y * sc)};
    /* As GHOST adds a finger tap there. */
    WM_ios_touch_note_event(WM_IOS_TOUCH_FINGER | WM_IOS_TOUCH_CONTACT);
    WM_ios_script_driven_mark();
    wmEvent event = *win->runtime->eventstate;
    event.flag = eWM_EventFlag(0);
    for (int i = 0; i < 2; i++) {
      event.prev_xy[i] = win->runtime->eventstate->xy[i];
      event.xy[i] = xy[i];
    }
    event.type = MOUSEMOVE;
    event.val = KM_NOTHING;
    event.tablet.ios_touch = WM_IOS_TOUCH_FINGER | WM_IOS_TOUCH_CONTACT;
    WM_event_add(win, &event);
    win->runtime->eventstate->xy[0] = xy[0];
    win->runtime->eventstate->xy[1] = xy[1];
    event.prev_xy[0] = xy[0];
    event.prev_xy[1] = xy[1];
    event.tablet.ios_touch = WM_IOS_TOUCH_FINGER;
    for (const int val : {int(KM_PRESS), int(KM_RELEASE)}) {
      WM_ios_touch_note_button(WM_IOS_TOUCH_FINGER, val == KM_PRESS);
      event.type = LEFTMOUSE;
      event.val = val;
      WM_event_add(win, &event);
    }
    (void)what;
    return 1.0;
  });
  g_steps.push_back([what](bContext *C) {
    int selected = 0;
    for (const PointerRNA &ptr : CTX_data_collection_get(C, "selected_objects")) {
      (void)ptr;
      selected++;
    }
    ck(selected == 0, what + ": the main 3D view got it (a tap on empty space deselected, " +
                          std::to_string(selected) + " still selected)");
    ck(other_win(C, SPACE_USERPREF) != nullptr && panel_views().chrome != nil,
       what + ": the panel stays open");
    const PanelViews p = panel_views();
    if (p.done) {
      [p.done sendActionsForControlEvents:UIControlEventTouchUpInside];
    }
    return 1.5;
  });
}

/** A number typed through the iOS keyboard's text field into a Preferences field. */
void add_live_text_case()
{
  const std::string what = "live text";
  auto original = std::make_shared<int>(0);
  g_steps.push_back([original](bContext *C) {
    *original = U.undosteps;
    open_prefs(C, "SYSTEM");
    return 0.25;
  });
  wait_for_prefs(what);
  /* Hover the field, Return: Blender starts editing it as text (and asks for the keyboard). */
  g_steps.push_back([what](bContext *C) {
    wmWindow *win = other_win(C, SPACE_USERPREF);
    int xy[2];
    if (!win || !find_number_button(win, "undo_steps", xy)) {
      if (waiting(4.0)) {
        return -1.0;
      }
      ck(false, what + ": Preferences shows Undo Steps");
      return 0.5;
    }
    add_move(win, xy);
    add_key(win, EVT_RETKEY, KM_PRESS);
    add_key(win, EVT_RETKEY, KM_RELEASE);
    return 1.0;
  });
  /* The keyboard's text field (first responder in the panel's window): type into it, as the
   * keyboard does; GHOST passes it on live. */
  g_steps.push_back([what](bContext *) {
    const PanelViews p = panel_views();
    UITextField *field = p.content ? find_text_field(p.content) : nil;
    ck(field != nil, what + ": the keyboard's text field is in the panel's window");
    if (field) {
      field.text = @"40";
      [field sendActionsForControlEvents:UIControlEventEditingChanged];
    }
    return 0.8;
  });
  g_steps.push_back([](bContext *C) {
    if (wmWindow *win = other_win(C, SPACE_USERPREF)) {
      add_key(win, EVT_RETKEY, KM_PRESS);
      add_key(win, EVT_RETKEY, KM_RELEASE);
    }
    return 0.8;
  });
  g_steps.push_back([what, original](bContext *C) {
    ck(U.undosteps == 40, what + ": typed 40 reaches Undo Steps (now " +
                              std::to_string(U.undosteps) + ")");
    U.undosteps = *original;
    U.runtime.is_dirty = true;
    const PanelViews p = panel_views();
    if (p.done) {
      [p.done sendActionsForControlEvents:UIControlEventTouchUpInside];
    }
    (void)C;
    return 1.5;
  });
}

/** The panel follows a rotation of the iPad (re-centred and clamped). */
void add_rotation_case()
{
  const std::string what = "rotation";
  auto first = std::make_shared<CGRect>(CGRectZero);
  auto mask = std::make_shared<int>(0);
  g_steps.push_back([](bContext *C) {
    open_prefs(C, "INTERFACE");
    return 0.25;
  });
  wait_for_prefs(what);
  g_steps.push_back([what, first, mask](bContext *) {
    const PanelViews p = panel_views();
    *first = p.chrome ? p.chrome.frame : CGRectZero;
    UIWindowScene *scene = p.chrome.windowScene;
    if (scene == nil) {
      ck(false, what + ": panel found");
      return 0.5;
    }
    const bool landscape = scene.effectiveGeometry.coordinateSpace.bounds.size.width >
                           scene.effectiveGeometry.coordinateSpace.bounds.size.height;
    *mask = landscape ? 1 : 2;
    UIWindowSceneGeometryPreferencesIOS *prefs = [[UIWindowSceneGeometryPreferencesIOS alloc]
        initWithInterfaceOrientations:landscape ? UIInterfaceOrientationMaskPortrait :
                                                  UIInterfaceOrientationMaskLandscapeRight];
    [scene requestGeometryUpdateWithPreferences:prefs
                                   errorHandler:^(NSError *error) {
                                     note("rotation: iPadOS declined (" +
                                          std::string(error.localizedDescription.UTF8String) +
                                          ")");
                                   }];
    return 3.0;
  });
  g_steps.push_back([what, first](bContext *C) {
    const PanelViews p = panel_views();
    if (p.chrome && CGSizeEqualToSize(p.scene.size, CGSizeZero)) {
      return 0.5;
    }
    const bool rotated = p.chrome && !CGRectEqualToRect(p.chrome.frame, *first);
    if (!rotated) {
      note("rotation: the scene kept its size (rotation locked, or Stage Manager): skipped");
    }
    else {
      check_panel_shape(what, p, other_win(C, SPACE_USERPREF));
    }
    return 0.5;
  });
  /* Back as it was. */
  g_steps.push_back([mask](bContext *) {
    const PanelViews p = panel_views();
    if (UIWindowScene *scene = p.chrome.windowScene) {
      UIWindowSceneGeometryPreferencesIOS *prefs = [[UIWindowSceneGeometryPreferencesIOS alloc]
          initWithInterfaceOrientations:*mask == 1 ? UIInterfaceOrientationMaskLandscape :
                                                     UIInterfaceOrientationMaskPortrait];
      [scene requestGeometryUpdateWithPreferences:prefs errorHandler:nil];
      /* Then any orientation again. */
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(2.5 * NSEC_PER_SEC)),
                     dispatch_get_main_queue(),
                     ^{
                       [scene requestGeometryUpdateWithPreferences:
                                  [[UIWindowSceneGeometryPreferencesIOS alloc]
                                      initWithInterfaceOrientations:
                                          UIInterfaceOrientationMaskAll]
                                                      errorHandler:nil];
                     });
    }
    return 3.0;
  });
  g_steps.push_back([](bContext *) {
    const PanelViews p = panel_views();
    if (p.done) {
      [p.done sendActionsForControlEvents:UIControlEventTouchUpInside];
    }
    return 1.5;
  });
}

/** F12's render window: the same panel (spot check). */
void add_render_case()
{
  const std::string what = "render window (F11, as F12 opens it)";
  /* The render in a window of its own (SHARiT's iPad setting may show it elsewhere), as
   * Blender's default does; the setting is put back afterwards. */
  auto display = std::make_shared<int>(0);
  g_steps.push_back([display](bContext *C) {
    *display = int(U.render_display_type);
    U.render_display_type = USER_RENDER_DISPLAY_WINDOW;
    /* View Render (F11): the window F12 opens, through the same code (`render_view_open`),
     * without needing a camera to render from. */
    in_main(C, [&]() {
      call(C, "RENDER_OT_view_show", wm::OpCallContext::InvokeDefault);
    });
    return 1.0;
  });
  g_steps.push_back([what](bContext *C) {
    wmWindow *win = other_win(C, -1);
    if ((!win || panel_views().chrome == nil) && waiting(15.0)) {
      return -1.0;
    }
    check_panel_shape(what, panel_views(), win);
    return 0.5;
  });
  g_steps.push_back([](bContext *C) {
    /* A render still running ends first. */
    if (wmWindow *win = other_win(C, -1)) {
      add_key(win, EVT_ESCKEY, KM_PRESS);
      add_key(win, EVT_ESCKEY, KM_RELEASE);
    }
    return 2.0;
  });
  g_steps.push_back([what](bContext *C) {
    const PanelViews p = panel_views();
    if (p.done) {
      [p.done sendActionsForControlEvents:UIControlEventTouchUpInside];
    }
    (void)C;
    return 1.5;
  });
  g_steps.push_back([what](bContext *C) {
    if (other_win(C, -1) && waiting(5.0)) {
      return -1.0;
    }
    ck(other_win(C, -1) == nullptr && panel_views().chrome == nil,
       what + ": Done closes the render window");
    return 0.5;
  });
  g_steps.push_back([display](bContext *) {
    U.render_display_type = eUserpref_RenderDisplayType(*display);
    return 0.0;
  });
}

/** Panels on screen now (each with its Done). */
int panel_count()
{
  int n = 0;
  for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
    if (![sc isKindOfClass:[UIWindowScene class]]) {
      continue;
    }
    for (UIWindow *w in ((UIWindowScene *)sc).windows) {
      if (!w.hidden && find_view(w, @"SHARiTPanelDone")) {
        n++;
      }
    }
  }
  return n;
}

/** Blender's windows after the first. */
int other_window_count(bContext *C)
{
  return std::max(int(BLI_listbase_count(&CTX_wm_manager(C)->windows)) - 1, 0);
}

/** Window ▸ New Main Window: on the iPad a panel too (every window after the first), closed by
 * Done, no hang. */
void add_new_main_window_case()
{
  const std::string what = "New Main Window";
  g_steps.push_back([](bContext *C) {
    in_main(C, [&]() { call(C, "WM_OT_window_new_main", wm::OpCallContext::ExecDefault); });
    return 1.0;
  });
  g_steps.push_back([what](bContext *C) {
    if ((other_window_count(C) == 0 || panel_count() == 0) && waiting(6.0)) {
      return -1.0;
    }
    ck(other_window_count(C) == 1 && panel_count() == 1,
       what + ": opens as a panel over the main window");
    wmWindow *main = main_win(C);
    ck(main && !WM_window_is_temp_screen(main), what + ": the first window stays the main one");
    const PanelViews p = panel_views();
    if (p.done) {
      [p.done sendActionsForControlEvents:UIControlEventTouchUpInside];
    }
    return 1.0;
  });
  g_steps.push_back([what](bContext *C) {
    if ((other_window_count(C) > 0 || panel_count() > 0) && waiting(6.0)) {
      return -1.0;
    }
    ck(other_window_count(C) == 0 && panel_count() == 0, what + ": Done closes it");
    return 0.5;
  });
}

/** A file reopened (File ▸ Revert, as the interface switch does) while a panel is open:
 * Blender may close and make windows again while it loads. The first window stays the main
 * one; no panel is left without its window (nor a window without its panel); no hang. */
void add_revert_case(const bool render)
{
  const std::string what = std::string("revert with ") +
                           (render ? "the render window" : "Preferences") + " open";
  auto skip = std::make_shared<bool>(false);
  g_steps.push_back([render, what, skip](bContext *C) {
    /* The user's own file is never saved or renamed by a check: a revert runs only when the open
     * file is saved and unchanged (it reopens as it is); otherwise this case is skipped. */
    const bool saved = BKE_main_blendfile_path(CTX_data_main(C))[0] != '\0' &&
                       CTX_wm_manager(C)->file_saved;
    if (!saved) {
      *skip = true;
      note(what + ": skipped (the open file isn't saved, and a check doesn't save the user's "
                  "file)");
      return 0.0;
    }
    if (render) {
      U.render_display_type = USER_RENDER_DISPLAY_WINDOW;
      in_main(C, [&]() { call(C, "RENDER_OT_view_show", wm::OpCallContext::InvokeDefault); });
    }
    else {
      open_prefs(C, "INTERFACE");
    }
    return 1.0;
  });
  g_steps.push_back([what, skip](bContext *C) {
    if (*skip) {
      return 0.0;
    }
    if ((other_window_count(C) == 0 || panel_count() == 0) && waiting(8.0)) {
      return -1.0;
    }
    ck(other_window_count(C) == 1 && panel_count() == 1, what + ": the panel is open first");
    in_main(C, [&]() { call(C, "WM_OT_revert_mainfile", wm::OpCallContext::ExecDefault); });
    return 2.0;
  });
  g_steps.push_back([what, skip](bContext *C) {
    if (*skip) {
      return 0.0;
    }
    wmWindow *main = main_win(C);
    ck(main && !WM_window_is_temp_screen(main),
       what + ": after the reload the first window is still the main one");
    const int windows = other_window_count(C), panels = panel_count();
    ck(windows == panels, what + ": every panel has its window and every window its panel (" +
                              std::to_string(windows) + " windows, " +
                              std::to_string(panels) + " panels)");
    const PanelViews p = panel_views();
    if (p.done) {
      [p.done sendActionsForControlEvents:UIControlEventTouchUpInside];
    }
    return 1.0;
  });
  g_steps.push_back([what, skip](bContext *C) {
    if (*skip) {
      return 0.0;
    }
    if ((other_window_count(C) > 0 || panel_count() > 0) && waiting(6.0)) {
      return -1.0;
    }
    ck(other_window_count(C) == 0 && panel_count() == 0,
       what + ": all closed afterwards, the main loop still running");
    return 0.5;
  });
}

void finish()
{
  if (g_out) {
    fprintf(g_out, "[panel] %s (%d failures)\n[panel] done\n", g_fail ? "FAIL" : "PASS", g_fail);
    fclose(g_out);
    g_out = nullptr;
  }
  g_steps.clear();
  g_step = 0;
}

}  // namespace

void panel_check_tick(bContext *C)
{
  const double now = BLI_time_now_seconds();
  if (!g_steps.empty()) {
    if (now < g_next) {
      return;
    }
    if (g_step >= g_steps.size()) {
      finish();
      return;
    }
    const double wait = g_steps[g_step](C);
    if (wait < 0.0) {
      g_next = now + 0.25;
      return;
    }
    g_step++;
    g_step_start = now + wait;
    g_next = now + wait;
    return;
  }
  static double last = 0.0;
  if (now - last < 1.0) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_panel_check_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  unlink(request.c_str());
  g_out = fopen((documents_dir() + "/run/touch_panel_check.txt").c_str(), "w");
  g_fail = 0;
  const int start = int(U.interface_style.style);
  fprintf(g_out, "[panel] Preferences and temporary windows as a panel (starting in %s)\n",
          style_name(start));
  fflush(g_out);
  for (const int style : {USER_INTERFACE_STYLE_CLASSIC,
                          USER_INTERFACE_STYLE_TOUCH,
                          USER_INTERFACE_STYLE_NATIVE_IOS})
  {
    add_style_case(style);
  }
  switch_to(USER_INTERFACE_STYLE_TOUCH);
  add_esc_case();
  add_outside_tap_case();
  add_live_text_case();
  add_rotation_case();
  add_render_case();
  add_new_main_window_case();
  add_revert_case(false);
  add_revert_case(true);
  const int display = int(U.render_display_type);
  g_steps.push_back([display](bContext *) {
    U.render_display_type = eUserpref_RenderDisplayType(display);
    return 0.0;
  });
  switch_to(start);
  g_steps.push_back([start](bContext *) {
    ck(int(U.interface_style.style) == start,
       std::string("ends in the style it started in (") + style_name(start) + ")");
    return 0.0;
  });
  g_step = 0;
  g_next = now;
  g_step_start = now;
}

}  // namespace blender::ed::sharit
