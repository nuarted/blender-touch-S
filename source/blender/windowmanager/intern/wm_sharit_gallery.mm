/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup wm
 *
 * SHARiT's control-kit gallery as a hidden developer screen: while `Documents/sharit_gallery_<n>`
 * holds "on" (newest file wins), the gallery is shown full screen over the app, with a close
 * button. Closing keeps it away until the switch is turned off and on again. It shows every kit
 * control in Classic Touch's look, the touch layout's glass over a moving scene (with frame
 * statistics), and the open design questions, whose answers it saves to
 * `Documents/sharit_gallery_answers.json`.
 *
 * Here the kit uses Blender's own icons and the app's shared haptics helper.
 *
 * Compiled with ARC.
 */

#import <UIKit/UIKit.h>

#include "IMB_imbuf.hh"
#include "IMB_imbuf_types.hh"

#include "RNA_access.hh"
#include "RNA_enum_types.hh"

#include "UI_interface_icons.hh"
#include "UI_resources.hh"

#include "WM_sharit.hh"
#include "BLI_sharit_dev_switch.hh"

#import "SKGallery.h"
#import "SKHaptics.h"
#import "SKItems.h"
#import "SKModifiers.h"
#import "SKNumberPad.h"

#if !__has_feature(objc_arc)
#  error "wm_sharit_gallery.mm must be compiled with -fobjc-arc"
#endif

extern "C" void GHOST_iosHaptic(int kind);
extern "C" void GHOST_iosHapticSetPoint(void *view, double x, double y);

namespace blender {

static SKGalleryViewController *g_gallery = nil;
/** While the gallery covers the screen, Blender's view leaves the window and its main loop stops
 * ticking, so the switch is watched from UIKit's run loop instead. */
static NSTimer *g_watch = nil;
/** Closed by the user while the switch is still on: stays closed until it is turned off. */
static bool g_closed = false;

static UIWindow *key_window()
{
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if ([scene isKindOfClass:UIWindowScene.class]) {
      UIWindowScene *ws = (UIWindowScene *)scene;
      if (ws.keyWindow) {
        return ws.keyWindow;
      }
      if (ws.windows.count) {
        return ws.windows.firstObject;
      }
    }
  }
  return nil;
}

/** Blender's icon by name, rasterized by Blender, as a template image; the S mark keeps its own
 * orange (-=S=-). */
static UIImage *blender_icon(NSString *name, CGFloat point_size)
{
  int icon = 0;
  if (!RNA_enum_value_from_id(rna_enum_icon_items, name.UTF8String, &icon) || icon == 0) {
    return nil;
  }
  const bool own_colors = icon == ICON_SHARIT_MARK;
  const CGFloat scale = 2.0; /* Every supported iPad draws two pixels per point. */
  ImBuf *ibuf = ui::svg_icon_bitmap(uint(icon), float(point_size * scale), own_colors);
  if (ibuf == nullptr || ibuf->byte_buffer.data == nullptr) {
    if (ibuf) {
      IMB_freeImBuf(ibuf);
    }
    return nil;
  }
  const int w = ibuf->x, h = ibuf->y;
  CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
  CGContextRef ctx = CGBitmapContextCreate(
      nullptr, w, h, 8, w * 4, space, kCGImageAlphaPremultipliedLast);
  uint8_t *dst = static_cast<uint8_t *>(CGBitmapContextGetData(ctx));
  const uint8_t *src = ibuf->byte_buffer.data;
  /* ImBuf rows go bottom to top; premultiply while copying. */
  for (int y = 0; y < h; y++) {
    const uint8_t *s = src + size_t(h - 1 - y) * w * 4;
    uint8_t *d = dst + size_t(y) * w * 4;
    for (int x = 0; x < w; x++) {
      const uint8_t a = s[x * 4 + 3];
      d[x * 4 + 0] = uint8_t(s[x * 4 + 0] * a / 255);
      d[x * 4 + 1] = uint8_t(s[x * 4 + 1] * a / 255);
      d[x * 4 + 2] = uint8_t(s[x * 4 + 2] * a / 255);
      d[x * 4 + 3] = a;
    }
  }
  CGImageRef cg = CGBitmapContextCreateImage(ctx);
  UIImage *image = [UIImage imageWithCGImage:cg scale:scale orientation:UIImageOrientationUp];
  CGImageRelease(cg);
  CGContextRelease(ctx);
  CGColorSpaceRelease(space);
  IMB_freeImBuf(ibuf);
  return [image imageWithRenderingMode:own_colors ? UIImageRenderingModeAlwaysOriginal :
                                                    UIImageRenderingModeAlwaysTemplate];
}

void WM_sharit_kit_icons(void)
{
  static bool done = false;
  if (done) {
    return;
  }
  done = true;
  SKIcons.provider = ^UIImage *(NSString *name, CGFloat point_size) {
    /* -=S=- (sculpt, 12-09; the user: "if we do have hamburger menus anywhere else, we need the
     * more button like Apple has"): a button that opens a menu of more choices shows the app's
     * one More glyph (#SKMoreSymbol), whichever of Blender's two icons for it its maker named:
     * the three lines of `COLLAPSEMENU` (the top row's Menus, the editors' menus, Mode Options,
     * every header's Menus) or `THREE_DOTS` (a modifier's, a constraint's menu). */
    if ([name isEqualToString:@"COLLAPSEMENU"] || [name isEqualToString:@"THREE_DOTS"]) {
      return [SKIcons symbol:SKMoreSymbol size:point_size];
    }
    return blender_icon(name, point_size);
  };
  /* -=S=-: the name as written is said "S" (decision 35), wherever the kit takes a label from a
   * title. */
  SKSpokenNames.names = @{@"-=S=-" : @"S"};
}

void WM_sharit_kit_setup(void *uiwindow)
{
  UIWindow *window = (__bridge UIWindow *)uiwindow;
  static bool done = false;
  WM_sharit_kit_icons();
  if (!done) {
    done = true;
    /* One shared haptics helper for the whole app (plan, section L). */
    SKHaptics.handler = ^(SKHapticEvent event, UIView *view, CGPoint location) {
      int kind = 0;
      switch (event) {
        case SKHapticEventSelection:
        case SKHapticEventAlignment:
          kind = 0;
          break;
        case SKHapticEventLimit:
        case SKHapticEventDrop:
          kind = 1;
          break;
        case SKHapticEventPickUp:
        case SKHapticEventError:
          kind = 2;
          break;
        case SKHapticEventSuccess:
          kind = 3;
          break;
      }
      GHOST_iosHapticSetPoint((__bridge void *)view, location.x, location.y);
      GHOST_iosHaptic(kind);
    };
    [SKNumberPad install];
  }
  /* G2: a resting second finger gives fine adjustment while dragging a control. */
  [SKModifiers.shared observeTouchesInWindow:window];
}

/** One line in `Documents/run/sharit_gallery.log` when the screen opens or closes (for the
 * device check). */
static void gallery_log(NSString *what)
{
  NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:
                                          @"Documents/run/sharit_gallery.log"];
  NSString *line = [NSString stringWithFormat:@"%@ %@\n", what, NSDate.date];
  NSFileHandle *file = [NSFileHandle fileHandleForWritingAtPath:path];
  if (file == nil) {
    [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return;
  }
  [file seekToEndOfFile];
  [file writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
  [file closeFile];
}

static void gallery_close()
{
  [g_watch invalidate];
  g_watch = nil;
  if (g_gallery == nil) {
    return;
  }
  [g_gallery.presentingViewController dismissViewControllerAnimated:YES
                                                         completion:^{
                                                           gallery_log(@"closed");
                                                         }];
  g_gallery = nil;
}

void wm_sharit_gallery_tick()
{
  if (@available(iOS 26.0, *)) {
    const bool on = SHARIT_DEV_SWITCH("sharit_gallery_");
    if (!on) {
      g_closed = false;
      gallery_close();
      return;
    }
    if (g_gallery != nil || g_closed) {
      return;
    }
    UIWindow *window = key_window();
    UIViewController *top = window.rootViewController;
    while (top.presentedViewController) {
      top = top.presentedViewController;
    }
    if (top == nil) {
      return;
    }
    WM_sharit_kit_setup((__bridge void *)window);
    g_gallery = [[SKGalleryViewController alloc] init];
    g_gallery.modalPresentationStyle = UIModalPresentationFullScreen;
    g_gallery.onClose = ^{
      g_closed = true;
      gallery_close();
    };
    [top presentViewController:g_gallery
                      animated:YES
                    completion:^{
                      gallery_log(@"shown");
                    }];
    g_watch = [NSTimer scheduledTimerWithTimeInterval:1.0
                                              repeats:YES
                                                block:^(NSTimer *timer) {
                                                  if (!SHARIT_DEV_SWITCH("sharit_gallery_")) {
                                                    g_closed = false;
                                                    gallery_close();
                                                  }
                                                }];
  }
}

}  // namespace blender
