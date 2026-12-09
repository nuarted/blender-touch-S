/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit_gallery
 *
 * The gallery as its own app, for the Simulator (`build_gallery.sh`). Inside SHARiT the same
 * screen is a hidden developer screen instead (`wm_sharit_gallery.mm`).
 */

#import <UIKit/UIKit.h>

#import "SKGallery.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/* -------------------------------------------------------------------- */
/** \name App and Scene
 * \{ */

@interface SKGallerySceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@end

@implementation SKGallerySceneDelegate

- (void)scene:(UIScene *)scene
    willConnectToSession:(UISceneSession *)session
                 options:(UISceneConnectionOptions *)options
{
  UIWindowScene *window_scene = (UIWindowScene *)scene;
  self.window = [[UIWindow alloc] initWithWindowScene:window_scene];
  self.window.rootViewController = [[SKGalleryViewController alloc] init];
  self.window.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
  [self.window makeKeyAndVisible];
}

@end

@interface SKGalleryAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation SKGalleryAppDelegate

- (UISceneConfiguration *)application:(UIApplication *)application
    configurationForConnectingSceneSession:(UISceneSession *)session
                                   options:(UISceneConnectionOptions *)options
{
  UISceneConfiguration *config = [[UISceneConfiguration alloc] initWithName:@"Default"
                                                                sessionRole:session.role];
  config.delegateClass = SKGallerySceneDelegate.class;
  return config;
}

@end

int main(int argc, char *argv[])
{
  @autoreleasepool {
    return UIApplicationMain(argc, argv, nil, NSStringFromClass(SKGalleryAppDelegate.class));
  }
}

/** \} */
