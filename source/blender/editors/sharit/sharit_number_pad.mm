/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit
 *
 * Number entry with the kit's number pad in Touch and SHARiT (iPadOS's
 * floating keyboard sat far from the field with no way to confirm). Desktop keeps the system
 * keyboard; with a hardware keyboard attached a number is typed straight into the field, as a
 * keyboard user expects.
 *
 * - SHARiT's own number fields (`SKNumberField`): the pad as a popover anchored to the field
 *   (#SKNumberField.padPresenter).
 * - Blender's own number fields (Preferences, Blender's panels and popovers): GHOST asks for the
 *   pad instead of the keyboard (#GHOST_iosSetNumberPad). The pad needs a field to point at and
 *   to commit to: a stand-in, invisible, laid exactly over Blender's field in a window of its
 *   own above every other (so the pad is above a Preferences panel too, and touches on it never
 *   reach Blender's window underneath). What is typed goes to Blender's field as it is typed;
 *   Done applies (the keyboard's Return), Cancel restores, a tap outside applies.
 *
 * The keys click as the system keyboard does (the kit's pad, #SKNumberPad.inputClicks).
 */

#import <GameController/GameController.h>
#import <UIKit/UIKit.h>

#include <string>

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_screen.hh"
#include "BKE_wm_runtime.hh"

#include "BLI_listbase.hh"
#include "BLI_listbase_iterator.hh"
#include "BLI_rect.hh"
#include "BLI_string.hh"

#include "DNA_screen_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "RNA_access.hh"

#include "ED_screen.hh"

#include "UI_interface.hh"
#include "WM_api.hh"
#include "WM_types.hh"

#include "interface_intern.hh"

#include "sharit_internal.hh"

#import "SKNumberField.h"
#import "SKNumberPad.h"

#if !__has_feature(objc_arc)
#  error "sharit_number_pad.mm must be compiled with -fobjc-arc"
#endif

using namespace blender;

/* GHOST's side (`GHOST_WindowIOS.mm`), the same layout. */
struct GHOST_IOSNumberPad {
  bool (*wanted)(void);
  bool (*begin)(void *view, double x, double y, double w, double h, const char *text,
                const char *label, void *context, void (*changed)(void *context, const char *text),
                void (*finished)(void *context, bool apply, const char *text));
  void (*end)(void);
  void (*apply)(void);
  bool (*active)(void);
};
extern "C" void GHOST_iosSetNumberPad(const GHOST_IOSNumberPad *pad);

/** Above every other window (Preferences' panel, SHARiT's own), passing through every touch
 * that doesn't land on the pad or the popover's own outside catcher. */
@interface SHPadWindow : UIWindow
@end
@implementation SHPadWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
  UIView *hit = [super hitTest:point withEvent:event];
  /* -=S=- (12-08, GitHub issue 1): on iPadOS 26 UIKit puts a plain UIView between the window's
   * drop-shadow view and the root view controller's view (iPadOS 27 has none). The root view lets
   * a touch through by answering nil, so the hit is then that wrapper: neither the window nor the
   * root view, and this window kept every touch meant for the window below. The app took no touch
   * outside a native control ("it freezes when the welcome sheet closes"). Whatever the root view
   * sits in is the window's own wrapping, never a control: all of it lets the touch through.
   * (`isDescendantOfView:` holds for the view itself.) */
  UIView *root = self.rootViewController.view;
  if (hit == self || (hit != nil && root != nil && [root isDescendantOfView:hit])) {
    return nil;
  }
  return hit;
}
@end

/** The stand-in for one of Blender's fields: Blender's text is what the pad starts with. */
@interface SHBlenderPadField : SKNumberField
@property(nonatomic, copy) NSString *blenderText;
@end
@implementation SHBlenderPadField
- (NSString *)editText
{
  return self.blenderText ?: @"";
}
@end

@interface SHPadTarget : NSObject
- (void)changed:(SKNumberField *)field;
- (void)ended:(SKNumberField *)field;
- (void)cancelled:(SKNumberField *)field;
@end

namespace {

struct PadEntry {
  void *context = nullptr;
  void (*changed)(void *, const char *) = nullptr;
  void (*finished)(void *, bool, const char *) = nullptr;
};

SHPadWindow *g_window = nil;
SHBlenderPadField *g_field = nil;
SHPadTarget *g_target = nil;
PadEntry g_entry;
NSString *g_committed = nil;

bool pad_style()
{
  return U.interface_style.style != USER_INTERFACE_STYLE_CLASSIC;
}

bool hardware_keyboard()
{
  return GCKeyboard.coalescedKeyboard != nil;
}

/** The pad's text in the form Blender evaluates (`×` `÷` `−` `π` as `*` `/` `-` `pi`). */
std::string blender_text(NSString *text)
{
  NSString *t = text ?: @"";
  t = [t stringByReplacingOccurrencesOfString:@"×" withString:@"*"];
  t = [t stringByReplacingOccurrencesOfString:@"÷" withString:@"/"];
  t = [t stringByReplacingOccurrencesOfString:@"−" withString:@"-"];
  t = [t stringByReplacingOccurrencesOfString:@"π" withString:@"pi"];
  return t.UTF8String ?: "";
}

void stand_in_remove()
{
  SHBlenderPadField *field = g_field;
  g_field = nil;
  g_committed = nil;
  [field removeTarget:nil action:nullptr forControlEvents:UIControlEventAllEvents];
  /* After the popover's dismissal has run (it points at the field until then). */
  dispatch_async(dispatch_get_main_queue(), ^{
    [field removeFromSuperview];
    if (g_field == nil) {
      g_window.hidden = YES;
    }
  });
}

bool pad_wanted()
{
  return pad_style() && !hardware_keyboard();
}

bool pad_active()
{
  return g_field != nil && g_field.isTypedEditing;
}

/** Blender ended the entry: the pad closes, no callback. */
void pad_end()
{
  g_entry = PadEntry();
  if (g_field == nil) {
    return;
  }
  SKNumberPad *pad = SKNumberPad.current;
  if (pad && pad.field == g_field) {
    [pad cancel];
  }
  else if (g_field.isTypedEditing) {
    [g_field cancelTypedEdit];
  }
  stand_in_remove();
}

/** As a tap outside the pad: it applies. */
void pad_apply()
{
  SKNumberPad *pad = SKNumberPad.current;
  if (g_field && pad && pad.field == g_field) {
    [pad applyFromOutside];
  }
}

/** The name of the field Blender is editing (its property's, else its label): the pad's title
 * (GHOST passes the tooltip, too long for one). */
NSString *editing_field_name()
{
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  if (wm == nullptr) {
    return nil;
  }
  auto name_of = [](ARegion *region) -> NSString * {
    ui::Button *but = ui::region_find_active_but(region);
    if (but == nullptr) {
      return nil;
    }
    if (but->rnaprop) {
      return [NSString stringWithUTF8String:RNA_property_ui_name(but->rnaprop, &but->rnapoin)];
    }
    return but->str.empty() ? nil : [NSString stringWithUTF8String:but->str.c_str()];
  };
  for (wmWindow &win : wm->windows) {
    bScreen *screen = WM_window_get_active_screen(&win);
    if (screen == nullptr) {
      continue;
    }
    for (ARegion &region : screen->regionbase) { /* Popups first. */
      if (NSString *name = name_of(&region)) {
        return name;
      }
    }
    ED_screen_areas_iter (&win, screen, area) {
      for (ARegion &region : area->regionbase) {
        if (NSString *name = name_of(&region)) {
          return name;
        }
      }
    }
  }
  return nil;
}

bool pad_begin(void *view,
               const double x,
               const double y,
               const double w,
               const double h,
               const char *text,
               const char *label,
               void *context,
               void (*changed)(void *, const char *),
               void (*finished)(void *, bool, const char *))
{
  UIView *source = (__bridge UIView *)view;
  UIWindowScene *scene = source.window.windowScene;
  if (scene == nil) {
    return false;
  }
  pad_end();
  if (g_window == nil || g_window.windowScene != scene) {
    g_window = [[SHPadWindow alloc] initWithWindowScene:scene];
    g_window.windowLevel = UIWindowLevelAlert + 20.0;
    g_window.backgroundColor = UIColor.clearColor;
    g_window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    UIViewController *root = [[UIViewController alloc] init];
    root.view.backgroundColor = UIColor.clearColor;
    g_window.rootViewController = root;
  }
  g_window.frame = scene.coordinateSpace.bounds;
  g_window.hidden = NO;
  if (g_target == nil) {
    g_target = [[SHPadTarget alloc] init];
  }
  UIView *root = g_window.rootViewController.view;
  [root layoutIfNeeded];
  const CGRect rect = [source convertRect:CGRectMake(x, y, w, h) toCoordinateSpace:root];
  SHBlenderPadField *field = [[SHBlenderPadField alloc] initWithFrame:rect];
  field.blenderText = [NSString stringWithUTF8String:text ? text : ""];
  field.label = editing_field_name() ?:
                ((label && label[0]) ? [NSString stringWithUTF8String:label] : nil);
  field.accessibilityLabel = field.label;
  /* Invisible: Blender's own field is underneath and shows what is typed. */
  field.alpha = 0.0;
  field.userInteractionEnabled = NO;
  field.parser = ^BOOL(NSString *typed, double *r_value) {
    g_committed = [typed copy];
    *r_value = 0.0;
    return YES;
  };
  [field addTarget:g_target
                action:@selector(changed:)
      forControlEvents:UIControlEventEditingChanged];
  [field addTarget:g_target action:@selector(ended:) forControlEvents:UIControlEventEditingDidEnd];
  [field addTarget:g_target
                action:@selector(cancelled:)
      forControlEvents:SKControlEventEditingCancelled];
  [root addSubview:field];
  g_field = field;
  g_entry.context = context;
  g_entry.changed = changed;
  g_entry.finished = finished;
  [field beginTypedEdit]; /* The presenter: the pad, anchored to the field. */
  SKNumberPad *pad = SKNumberPad.current;
  if (pad == nil || pad.field != field) {
    /* No pad (no room?): the keyboard as before. */
    g_entry = PadEntry();
    if (field.isTypedEditing) {
      [field cancelTypedEdit];
    }
    stand_in_remove();
    return false;
  }
  return true;
}

void present_or_type(SKNumberField *field)
{
  if (!pad_style() || hardware_keyboard() || [SKNumberPad presentForField:field] == nil) {
    [field beginKeyboardEdit];
  }
}

const GHOST_IOSNumberPad g_ghost_pad = {
    pad_wanted, pad_begin, pad_end, pad_apply, pad_active};

}  // namespace

@implementation SHPadTarget
- (void)changed:(SKNumberField *)field
{
  if (field == g_field && g_entry.changed) {
    const std::string text = blender_text(field.liveText ?: ((SHBlenderPadField *)field).blenderText);
    g_entry.changed(g_entry.context, text.c_str());
  }
}

- (void)ended:(SKNumberField *)field
{
  if (field != g_field) {
    return;
  }
  const PadEntry entry = g_entry;
  g_entry = PadEntry();
  const std::string text = blender_text(g_committed ?: ((SHBlenderPadField *)field).blenderText);
  stand_in_remove();
  if (entry.finished) {
    entry.finished(entry.context, true, text.c_str());
  }
}

- (void)cancelled:(SKNumberField *)field
{
  if (field != g_field) {
    return;
  }
  const PadEntry entry = g_entry;
  g_entry = PadEntry();
  stand_in_remove();
  if (entry.finished) {
    entry.finished(entry.context, false, "");
  }
}
@end

namespace blender::ed::sharit {

void number_pad_tick()
{
  static bool registered = false;
  if (!registered) {
    registered = true;
    GHOST_iosSetNumberPad(&g_ghost_pad);
    SKNumberField.padPresenter = ^(SKNumberField *field) {
      present_or_type(field);
    };
  }
}

/* -------------------------------------------------------------------- */
/** \name Development: the number pad check
 * \{ */

static void find_number_fields(UIView *view, NSString *label, NSMutableArray<SKNumberField *> *out)
{
  if (view.hidden || view.alpha < 0.01) {
    return;
  }
  if ([view isKindOfClass:SKNumberField.class] && ![view isKindOfClass:SHBlenderPadField.class]) {
    SKNumberField *f = (SKNumberField *)view;
    if ([f.label isEqualToString:label] || [f.accessibilityLabel isEqualToString:label]) {
      [out addObject:f];
    }
  }
  for (UIView *sub in view.subviews) {
    find_number_fields(sub, label, out);
  }
}

/** A click (as a tap) on the centre of the button of RNA property `prop_id` in any window. */
static std::string click_blender_field(bContext *C, const char *prop_id)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  for (wmWindow &win : wm->windows) {
    bScreen *screen = WM_window_get_active_screen(&win);
    if (screen == nullptr) {
      continue;
    }
    ED_screen_areas_iter (&win, screen, area) {
      for (ARegion &region : area->regionbase) {
        for (ui::Block &block : region.runtime->uiblocks) {
          for (ui::Button &but : block.buttons()) {
            if (but.rnaprop == nullptr ||
                !STREQ(RNA_property_identifier(but.rnaprop), prop_id))
            {
              continue;
            }
            rctf rect;
            ui::block_to_window_rctf(&region, &block, &rect, &but.rect);
            const int xy[2] = {int(BLI_rctf_cent_x(&rect)), int(BLI_rctf_cent_y(&rect))};
            wmEvent event = *win.runtime->eventstate;
            event.flag = eWM_EventFlag(0);
            event.prev_xy[0] = event.xy[0];
            event.prev_xy[1] = event.xy[1];
            event.xy[0] = xy[0];
            event.xy[1] = xy[1];
            event.type = MOUSEMOVE;
            event.val = KM_NOTHING;
            WM_event_add(&win, &event);
            event.type = LEFTMOUSE;
            event.val = KM_PRESS;
            WM_event_add(&win, &event);
            event.val = KM_RELEASE;
            WM_event_add(&win, &event);
            win.runtime->eventstate->xy[0] = xy[0];
            win.runtime->eventstate->xy[1] = xy[1];
            char buf[160];
            SNPRINTF(buf, "clicked %s at %d,%d in window %d", prop_id, xy[0], xy[1],
                     BLI_findindex(&wm->windows, &win));
            return buf;
          }
        }
      }
    }
  }
  return std::string("no button for ") + prop_id;
}

/** Where the pad is against its field (points, screen space): beside it, not over it. */
static std::string pad_state()
{
  SKNumberPad *pad = SKNumberPad.current;
  if (pad == nil || pad.window == nil || pad.field == nil || pad.field.window == nil) {
    return "pad not up";
  }
  SKNumberField *field = pad.field;
  id<UICoordinateSpace> screen = pad.window.windowScene.screen.coordinateSpace;
  const CGRect p = [pad convertRect:pad.bounds toCoordinateSpace:screen];
  const CGRect f = [field convertRect:field.bounds toCoordinateSpace:screen];
  const CGFloat gap_x = MAX(CGRectGetMinX(p) - CGRectGetMaxX(f), CGRectGetMinX(f) - CGRectGetMaxX(p));
  const CGFloat gap_y = MAX(CGRectGetMinY(p) - CGRectGetMaxY(f), CGRectGetMinY(f) - CGRectGetMaxY(p));
  const CGFloat gap = MAX(gap_x, gap_y);
  const bool covers = CGRectIntersectsRect(p, f);
  const bool beside = !covers && gap <= 40.0;
  char buf[400];
  SNPRINTF(buf,
           "pad up, %s field, field %.0f,%.0f %.0fx%.0f, pad %.0f,%.0f %.0fx%.0f, gap %.0f pt, "
           "%s; live '%s'",
           [field isKindOfClass:SHBlenderPadField.class] ? "Blender's" : "native", f.origin.x,
           f.origin.y, f.size.width, f.size.height, p.origin.x, p.origin.y, p.size.width,
           p.size.height, gap,
           beside ? "anchored beside it" : (covers ? "FAIL: over the field" : "FAIL: far from it"),
           field.liveText.UTF8String ?: "");
  return buf;
}

/**
 * Development (`Documents/number_pad_request`, "tag|step"; `number_pad_check.sh`). Steps:
 * "blender:<rna property>" (a tap on that Blender field: typing starts), "native:<label>" (a tap
 * on that SHARiT number field), "type:<text>" (the pad's keys), "done", "cancel", "outside" (a
 * tap outside the pad) and "read" (where the pad is). Answers in `run/number_pad.txt`.
 */
void number_pad_request_if_asked(bContext *C)
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 0.4) {
    return;
  }
  last = now;
  const std::string path = documents_dir() + "/number_pad_request";
  NSString *request = [NSString stringWithUTF8String:path.c_str()];
  if (![NSFileManager.defaultManager fileExistsAtPath:request]) {
    return;
  }
  NSString *text = [[NSString stringWithContentsOfFile:request
                                              encoding:NSUTF8StringEncoding
                                                 error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  [NSFileManager.defaultManager removeItemAtPath:request error:nil];
  NSArray<NSString *> *parts = [text ?: @"" componentsSeparatedByString:@"|"];
  const std::string tag = parts.count ? parts[0].UTF8String : "";
  const std::string step = parts.count > 1 ? parts[1].UTF8String : "read";
  std::string answer = "done";
  SKNumberPad *pad = SKNumberPad.current;
  if (step.rfind("blender:", 0) == 0) {
    answer = click_blender_field(C, step.substr(8).c_str());
  }
  else if (step.rfind("native:", 0) == 0) {
    NSMutableArray<SKNumberField *> *found = [NSMutableArray array];
    for (UIWindowScene *scene in UIApplication.sharedApplication.connectedScenes) {
      if (![scene isKindOfClass:UIWindowScene.class]) {
        continue;
      }
      for (UIWindow *w in scene.windows) {
        if (!w.hidden) {
          find_number_fields(w, [NSString stringWithUTF8String:step.c_str() + 7], found);
        }
      }
    }
    if (found.count) {
      [found.firstObject beginTypedEdit]; /* As a tap on it (`endTrackingWithTouch`). */
      answer = "tapped";
    }
    else {
      answer = "no such field";
    }
  }
  else if (step.rfind("type:", 0) == 0) {
    [pad typeText:[NSString stringWithUTF8String:step.c_str() + 5]];
    answer = pad ? "typed" : "pad not up";
  }
  else if (step == "done") {
    answer = pad ? ([pad done] ? "applied" : "refused") : "pad not up";
  }
  else if (step == "cancel") {
    [pad cancel];
    answer = pad ? "cancelled" : "pad not up";
  }
  else if (step == "outside") {
    [pad applyFromOutside];
    answer = pad ? "tapped outside" : "pad not up";
  }
  else {
    answer = pad_state();
  }
  /* Written one pass of the edit queue later: what the step gave Blender (the pad's text, its
   * events) is handled first, so a check reading the value on the answer sees it. */
  const std::string answer_path = documents_dir() + "/run/number_pad.txt";
  const std::string line = "[pad] " + tag + " " + step + ": " + answer;
  enqueue_edit(nullptr, [answer_path, line](bContext *) {
    if (FILE *out = fopen(answer_path.c_str(), "a")) {
      fprintf(out, "%s\n", line.c_str());
      fclose(out);
    }
  });
}

/** \} */

}  // namespace blender::ed::sharit
