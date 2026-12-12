/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Touch: Blender's operator dialogs asked natively. First the
 * confirmations (`WM_operator_confirm_ex`), by the Human Interface Guidelines' Alerts and Action
 * sheets pages (read 2026-11-23):
 *
 * - Without a message (Blender's small popup at the pointer: "Delete selected objects?"): an
 *   action sheet anchored where the action was started (the native control just tapped, else the
 *   touch point). "Use an action sheet, not an alert, to offer choices related to an intentional
 *   action." Its destructive choice is drawn destructive, as that page asks.
 * - With a message (Blender's centred dialog: "Switch to Touch? SHARiT saves your file and
 *   restarts..."): an alert. The confirming button is named by the action. A destructive one has
 *   no default button, so Return can't destroy anything ("you don't want to make a Cancel button
 *   the default button... avoid making any button the default button"); Esc cancels.
 *
 * Blender keeps the logic and the return path: the answer runs Blender's own popup callbacks in
 * Blender's main loop, in the window, area and region the operator asked in; when those are gone
 * (a file load, an interface switch) only the cancel callback runs. The callback runs exactly
 * once on every path: a button, a tap outside the sheet, the app going to the background, a file
 * load, the development press.
 */

#import <UIKit/UIKit.h>

#include <functional>
#include <optional>
#include <string>
#include <vector>

#include "BLI_listbase.hh"
#include "BLI_sharit_dev_switch.hh"

#include "BLT_translation.hh"

#include "DNA_screen_types.h"
#include "DNA_windowmanager_types.h"

#include "DNA_ID.h"
#include "DNA_brush_types.h"

#include "BKE_callbacks.hh"
#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_paint.hh"
#include "BKE_report.hh"
#include "BKE_screen.hh"
#include "BKE_wm_runtime.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "ED_sharit_dialogs.hh"
#include "ED_sharit_frame.hh"

#include "sharit_door.hh"
#include "sharit_internal.hh"

namespace blender::ed::sharit {

/** The question being asked: where the operator asked it, and Blender's answer path. Taken (so
 * emptied) by whichever path answers first: the callback runs once. */
struct Pending {
  /** Where the operator asked, by name (F2): found again when the answer runs. */
  keys::Place place;
  std::function<void(bContext *C, bool ok)> done;
  /** A question with buttons of its own (#alert_native): the button's id, -1 when it was closed
   * without one. Used in place of `done`. */
  std::function<void(bContext *C, int id)> done_button;
};
static std::optional<Pending> g_pending;
/** Its views: an own window above every other (Preferences is a panel window above the main
 * one: the question must come up over it), key while it shows so a hardware keyboard's Return
 * and Esc reach the alert. */
static UIWindow *g_window = nil;
static UIWindow *g_key_before = nil;
static UIAlertController *g_alert = nil;
static id g_dismiss_watch = nil;
static std::string g_text;
static bool g_is_sheet = false;
/** A question with buttons of its own: their titles and ids, and the default one's id (-1:
 * none), for the development press. */
static std::vector<std::pair<std::string, int>> g_buttons;
static int g_default_id = -1;

static void views_close()
{
  UIAlertController *alert = g_alert;
  UIWindow *window = g_window;
  UIWindow *key = g_key_before;
  g_alert = nil;
  g_window = nil;
  g_key_before = nil;
  g_dismiss_watch = nil;
  g_text.clear();
  g_buttons.clear();
  g_default_id = -1;
  if (alert.presentingViewController) {
    [alert dismissViewControllerAnimated:NO completion:nil];
  }
  window.hidden = YES;
  if (key && !key.hidden) {
    [key makeKeyWindow];
  }
}

/** In Blender's main loop: the answer, where the operator asked; cancel when that place is
 * gone. */
static void pending_run(bContext *C, const Pending &p, const bool ok, const int id)
{
  const std::optional<keys::PlaceFound> found = p.place.resolve(C);
  if (!found) {
    if (p.done_button) {
      p.done_button(C, -1);
    }
    else {
      p.done(C, false);
    }
    return;
  }
  auto answer = [&]() {
    if (p.done_button) {
      p.done_button(C, ok ? id : -1);
    }
    else {
      p.done(C, ok);
    }
  };
  if (found->area == nullptr || found->region == nullptr) {
    /* -=S=- (12-08, found by audio): asked with a window and no editor (an open-document event,
     * a script's own context): answered there, as asked. The region scope below finds no place
     * without a region and dropped the answer, so neither OK nor Cancel ran and the operator
     * was left waiting. */
    const door::Scope scope(C, door::Where::given(found->win, found->area, found->region));
    answer();
    return;
  }
  in_region_context(C, found->win, found->area, found->region, answer);
}

/** An answer from UIKit (a button, a tap outside, the background): the views go now, Blender's
 * callback runs on its next pass of the edit queue. A second answer finds nothing to run. */
static void answer_from_uikit(const bool ok, const int id = -1)
{
  if (!g_pending) {
    return;
  }
  const Pending p = std::move(*g_pending);
  g_pending.reset();
  views_close();
  enqueue_edit(nullptr, [p, ok, id](bContext *C) { pending_run(C, p, ok, id); });
}

/** A file is about to load (Blender's callback, in its main loop): the question is withdrawn
 * and cancelled now, while the operator's context still exists. */
static void answer_before_load()
{
  if (!g_pending) {
    return;
  }
  const Pending p = std::move(*g_pending);
  g_pending.reset();
  views_close();
  if (bContext *C = main_context()) {
    if (p.done_button) {
      p.done_button(C, -1);
    }
    else {
      p.done(C, false);
    }
  }
}

static void load_pre_cb(Main * /*bmain*/, PointerRNA ** /*pointers*/, int /*num*/, void * /*arg*/)
{
  answer_before_load();
}

/** Blender's file-load callback and the app's background notice, registered once. */
static void watch_once()
{
  static bCallbackFuncStore load_pre = {nullptr, nullptr, load_pre_cb, nullptr, 0};
  static bool added = false;
  if (added) {
    return;
  }
  added = true;
  BKE_callback_add(&load_pre, BKE_CB_EVT_LOAD_PRE);
  [NSNotificationCenter.defaultCenter
      addObserverForName:UIApplicationDidEnterBackgroundNotification
                  object:nil
                   queue:NSOperationQueue.mainQueue
              usingBlock:^(NSNotification *) {
                answer_from_uikit(false);
              }];
}

}  // namespace blender::ed::sharit

/** A tap outside the action sheet (its popover dismissed by the system): cancelled. */
@interface SHDialogDismissWatch : NSObject <UIPopoverPresentationControllerDelegate>
@end

@implementation SHDialogDismissWatch
- (void)presentationControllerDidDismiss:(UIPresentationController *)controller
{
  blender::ed::sharit::answer_from_uikit(false);
}
@end

namespace blender::ed::sharit {

/** Blender names no action destructive; its warning and error icons, and these button names,
 * are taken as that (the action sheet's destructive style). */
static bool names_destruction(const char *confirm_text)
{
  for (const char *word : {"Delete", "Remove", "Discard", "Erase", "Clear", "Revert"}) {
    if (STREQ(confirm_text, word) || STREQ(confirm_text, IFACE_(word))) {
      return true;
    }
  }
  return false;
}

/** Where the action was started, in the scene's points: the native control just tapped, else
 * Blender's pointer in the main window; else the screen's centre (no arrow). */
static CGRect ask_anchor(const wmWindow *win, UIWindowScene *scene, bool *r_centre)
{
  *r_centre = false;
  double rect[4];
  if (popups_anchor_peek(rect)) {
    return CGRectMake(rect[0], rect[1], rect[2], rect[3]);
  }
  UIWindow *blender = blender_window();
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  if (blender && wm && win == wm->windows.first() && win->runtime && win->runtime->eventstate) {
    const CGFloat scale = CGFloat(WM_window_native_pixel_x(win)) /
                          MAX(blender.bounds.size.width, 1.0);
    const CGFloat x = CGFloat(win->runtime->eventstate->xy[0]) / MAX(scale, 0.01);
    const CGFloat y = CGFloat(WM_window_native_pixel_y(win) - win->runtime->eventstate->xy[1]) /
                      MAX(scale, 0.01);
    const CGPoint p = [blender convertPoint:CGPointMake(x, y) toWindow:nil];
    return CGRectMake(p.x - 1.0, p.y - 1.0, 2.0, 2.0);
  }
  *r_centre = true;
  const CGRect b = scene.coordinateSpace.bounds;
  return CGRectMake(CGRectGetMidX(b) - 1.0, CGRectGetMidY(b) - 1.0, 2.0, 2.0);
}

/** The question, or with `notice` a message with OK alone (an alert: it needs a message). */
static bool ask_native(bContext *C,
                       const char *title,
                       const char *message,
                       const char *confirm_text,
                       const bool destructive_icon,
                       const bool cancel_default,
                       const bool notice,
                       std::function<void(bContext *C, bool ok)> done)
{
  wmWindow *win = CTX_wm_window(C);
  /* Touch only; never without a window to ask in (background, a script without one); one
   * question at a time; and the checks' off switch (`Documents/confirm_native_off_<n>`). */
  if (!frame_active() || G.background || win == nullptr || g_pending || g_window != nil ||
      SHARIT_DEV_SWITCH("confirm_native_off_"))
  {
    return false;
  }
  UIWindow *blender = blender_window();
  UIWindowScene *scene = blender.windowScene;
  if (scene == nil || scene.activationState == UISceneActivationStateBackground) {
    return false;
  }
  watch_once();
  g_pending = Pending{keys::Place::of(win, CTX_wm_area(C), CTX_wm_region(C)), std::move(done)};

  NSString *ns_title = [NSString stringWithUTF8String:title ? title : ""] ?: @"";
  const bool has_message = message && message[0];
  NSString *ns_message = has_message ? [NSString stringWithUTF8String:message] : nil;
  const char *confirm_c = (confirm_text && confirm_text[0]) ? confirm_text : IFACE_("OK");
  NSString *ns_confirm = [NSString stringWithUTF8String:confirm_c] ?: @"OK";
  const bool destructive = destructive_icon || names_destruction(confirm_c);
  g_is_sheet = !has_message;
  g_text = std::string(title ? title : "") + " | " + confirm_c +
           (destructive ? " | destructive" : "");

  UIAlertController *alert = [UIAlertController
      alertControllerWithTitle:ns_title
                       message:ns_message
                preferredStyle:has_message ? UIAlertControllerStyleAlert :
                                             UIAlertControllerStyleActionSheet];
  UIAlertAction *confirm = [UIAlertAction
      actionWithTitle:ns_confirm
                style:destructive ? UIAlertActionStyleDestructive : UIAlertActionStyleDefault
              handler:^(UIAlertAction *) {
                answer_from_uikit(true);
              }];
  UIAlertAction *cancel = [UIAlertAction actionWithTitle:@"Cancel"
                                                   style:UIAlertActionStyleCancel
                                                 handler:^(UIAlertAction *) {
                                                   answer_from_uikit(false);
                                                 }];
  [alert addAction:confirm];
  if (!notice) {
    [alert addAction:cancel];
  }
  if (has_message && !destructive && !cancel_default) {
    /* Return presses Blender's default button; a destructive question, or one Blender gives
     * Cancel as its default, has none (Esc always cancels). */
    alert.preferredAction = confirm;
  }

  UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];
  window.frame = scene.coordinateSpace.bounds;
  window.backgroundColor = UIColor.clearColor;
  /* Above every window the scene shows: SHARiT's own overlay window sits just above the alert
   * level (try 1 of 11-23 came up under it), a temporary window's panel beside it. */
  CGFloat level = UIWindowLevelAlert;
  for (UIWindow *w in scene.windows) {
    if (!w.hidden) {
      level = MAX(level, w.windowLevel + 1.0);
    }
  }
  window.windowLevel = level;
  window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  UIViewController *root = [[UIViewController alloc] init];
  root.view.backgroundColor = UIColor.clearColor;
  window.rootViewController = root;
  for (UIWindow *w in scene.windows) {
    if (w.isKeyWindow) {
      g_key_before = w;
    }
  }
  if (!has_message) {
    bool centre = false;
    CGRect anchor = ask_anchor(win, scene, &centre);
    const CGRect screen_bounds = scene.coordinateSpace.bounds;
    if (!CGRectContainsPoint(screen_bounds,
                             CGPointMake(CGRectGetMidX(anchor), CGRectGetMidY(anchor))))
    {
      /* (No usable place: a pointer position never set, as when a script asks.) */
      centre = true;
      anchor = CGRectMake(CGRectGetMidX(screen_bounds) - 1.0, CGRectGetMidY(screen_bounds) - 1.0,
                          2.0, 2.0);
    }
    UIPopoverPresentationController *popover = alert.popoverPresentationController;
    popover.sourceView = root.view;
    popover.sourceRect = anchor;
    if (centre) {
      popover.permittedArrowDirections = 0;
    }
    SHDialogDismissWatch *watch = [[SHDialogDismissWatch alloc] init];
    popover.delegate = watch;
    g_dismiss_watch = watch;
    char at[48];
    snprintf(at, sizeof(at), " | at %.0f,%.0f", CGRectGetMidX(anchor), CGRectGetMidY(anchor));
    g_text += at;
  }
  [window makeKeyAndVisible];
  g_window = window;
  g_alert = alert;
  /* A turn of the run loop later: the new window's view is in place by then, and never inside
   * Blender's event handling. */
  dispatch_async(dispatch_get_main_queue(), ^{
    if (g_window == window) {
      [root presentViewController:alert animated:YES completion:nil];
    }
  });
  trace("operator confirm: native %s '%s'", has_message ? "alert" : "action sheet", g_text.c_str());
  return true;
}

bool alert_native(bContext *C,
                  const std::string &title,
                  const std::string &message,
                  const std::vector<AlertButton> &buttons,
                  std::function<void(bContext *C, int id)> done)
{
  wmWindow *win = CTX_wm_window(C);
  /* As the confirmations: Touch only, a window to ask in, one question at a time, and the
   * checks' off switch. */
  if (!frame_active() || G.background || win == nullptr || g_pending || g_window != nil ||
      buttons.empty() || SHARIT_DEV_SWITCH("confirm_native_off_"))
  {
    return false;
  }
  UIWindowScene *scene = blender_window().windowScene;
  if (scene == nil || scene.activationState == UISceneActivationStateBackground) {
    return false;
  }
  watch_once();
  Pending pending{keys::Place::of(win, nullptr, nullptr), nullptr};
  pending.done_button = std::move(done);
  g_pending = std::move(pending);
  g_is_sheet = false;
  g_text = title;

  UIAlertController *alert = [UIAlertController
      alertControllerWithTitle:[NSString stringWithUTF8String:title.c_str()] ?: @""
                       message:message.empty() ? nil : [NSString stringWithUTF8String:message.c_str()]
                preferredStyle:UIAlertControllerStyleAlert];
  bool any_cancel = false;
  for (const AlertButton &button : buttons) {
    const int id = button.id;
    /* (One cancel button at most: UIKit refuses a second.) */
    const bool cancel = button.cancel && !any_cancel;
    any_cancel = any_cancel || cancel;
    UIAlertAction *action = [UIAlertAction
        actionWithTitle:[NSString stringWithUTF8String:button.title.c_str()] ?: @""
                  style:cancel ? UIAlertActionStyleCancel :
                                 button.destructive ? UIAlertActionStyleDestructive :
                                                      UIAlertActionStyleDefault
                handler:^(UIAlertAction *) {
                  answer_from_uikit(!cancel, id);
                }];
    [alert addAction:action];
    if (button.is_default && !button.destructive && !cancel) {
      /* Return presses Blender's default button; Esc the cancel one. */
      alert.preferredAction = action;
      g_default_id = id;
    }
    g_buttons.push_back({button.title, cancel ? -1 : id});
    g_text += " | " + button.title + (button.destructive ? " (destructive)" : "") +
              (cancel ? " (cancel)" : "");
  }

  UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];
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
  UIViewController *root = [[UIViewController alloc] init];
  root.view.backgroundColor = UIColor.clearColor;
  window.rootViewController = root;
  for (UIWindow *w in scene.windows) {
    if (w.isKeyWindow) {
      g_key_before = w;
    }
  }
  [window makeKeyAndVisible];
  g_window = window;
  g_alert = alert;
  dispatch_async(dispatch_get_main_queue(), ^{
    if (g_window == window) {
      [root presentViewController:alert animated:YES completion:nil];
    }
  });
  trace("question: native alert '%s'", g_text.c_str());
  return true;
}

bool operator_confirm_showing()
{
  return g_window != nil || g_pending.has_value();
}

bool operator_confirm_native(bContext *C,
                             const char *title,
                             const char *message,
                             const char *confirm_text,
                             const bool destructive_icon,
                             const bool cancel_default,
                             std::function<void(bContext *C, bool ok)> done)
{
  return ask_native(C, title, message, confirm_text, destructive_icon, cancel_default, false,
                    std::move(done));
}

void id_assign_refused(bContext *C, ID *owner, ID *value)
{
  const std::string owner_name = owner->name + 2, value_name = value->name + 2;
  /* Asked in the main window when the caller has none in context (the native rows always
   * have theirs; the checks' request doesn't, and without this told nothing). */
  std::optional<door::Scope> in_main_window;
  if (CTX_wm_window(C) == nullptr) {
    wmWindowManager *wm = CTX_wm_manager(C);
    if (wm != nullptr && !wm->windows.is_empty()) {
      in_main_window.emplace(C, door::Where::given(wm->windows.first(), nullptr, nullptr));
    }
  }
  /* Blender's Save As Asset for the paint mode's own brush, when it can run where the row is:
   * a brush of the user's own can use the file's textures. */
  wmOperatorType *save_as = nullptr;
  if (GS(owner->name) == ID_BR) {
    Paint *paint = BKE_paint_get_active_from_context(C);
    const Brush *active = paint ? BKE_paint_brush(paint) : nullptr;
    if (active != nullptr && &active->id == owner) {
      save_as = WM_operatortype_find("BRUSH_OT_asset_save_as", true);
      if (save_as != nullptr && !WM_operator_poll(C, save_as)) {
        save_as = nullptr;
      }
    }
  }
  const std::string title = GS(owner->name) == ID_BR ? "Brush From a Library" : "Linked Data";
  std::string message = "\u201c" + owner_name +
                        "\u201d comes from a library, so it can\u2019t use \u201c" + value_name +
                        "\u201d, which is stored in this file.";
  if (save_as != nullptr) {
    message += " Save the brush as your own asset, then choose it again.";
  }
  const bool shown = save_as != nullptr ?
                         ask_native(C, title.c_str(), message.c_str(), "Save As Asset\u2026",
                                    false, false, false,
                                    [](bContext *C, const bool ok) {
                                      if (ok) {
                                        if (wmOperatorType *ot = WM_operatortype_find(
                                                "BRUSH_OT_asset_save_as", true))
                                        {
                                          door::operator_call(C, ot, true);
                                        }
                                      }
                                    }) :
                         ask_native(C, title.c_str(), message.c_str(), "OK", false, false, true,
                                    [](bContext * /*C*/, const bool /*ok*/) {});
  if (!shown) {
    BKE_report(CTX_wm_reports(C), RPT_WARNING, message.c_str());
  }
  trace("id row: '%s' may not use '%s' (%s)", owner_name.c_str(), value_name.c_str(),
        shown ? "told natively" : "reported");
}

std::string dialog_dev_state()
{
  if (g_window == nil) {
    return g_pending ? "no alert, an answer pending FAIL" : "no alert";
  }
  /* (Above every other window of the scene, the Preferences panel's too, and key.) */
  int above = 0;
  for (UIWindow *w in g_window.windowScene.windows) {
    if (w != g_window && !w.hidden && w.windowLevel > g_window.windowLevel) {
      above++;
    }
  }
  return std::string(g_is_sheet ? "sheet '" : "alert '") + g_text + "'" +
         (above == 0 ? ", top" : ", UNDER " + std::to_string(above) + " windows FAIL") +
         (g_window.isKeyWindow ? ", key" : ", not key") +
         (g_alert.preferredAction ? ", default '" +
                                        std::string(g_alert.preferredAction.title.UTF8String ?: "") +
                                        "'" :
                                    ", no default");
}

bool dialog_dev_press(const bool ok)
{
  if (g_window == nil || !g_pending) {
    return false;
  }
  if (ok && g_pending->done_button && g_default_id == -1) {
    return false; /* (A question with buttons of its own and no default: name the button.) */
  }
  answer_from_uikit(ok, g_default_id);
  return true;
}

bool dialog_dev_press_button(const std::string &title)
{
  if (g_window == nil || !g_pending || !g_pending->done_button) {
    return false;
  }
  for (const auto &[name, id] : g_buttons) {
    if (name == title) {
      answer_from_uikit(id != -1, id);
      return true;
    }
  }
  return false;
}

bool dialog_dev_cancel_stranded()
{
  if (!g_pending && g_window == nil) {
    return false;
  }
  if (g_pending) {
    answer_from_uikit(false);
  }
  if (g_window) {
    views_close();
  }
  return true;
}

bool dialog_dev_load_pre()
{
  if (!g_pending) {
    return false;
  }
  answer_before_load();
  return true;
}

}  // namespace blender::ed::sharit
