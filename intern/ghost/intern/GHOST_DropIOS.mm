/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup GHOST
 *
 * -=S=-: files dropped on a window from another app (the Files app beside it, Slide Over).
 * A dropped file goes the way a file opened from the Files app goes
 * (#GHOST_SystemIOS::handleOpenDocumentRequest): a `.blend` file opens, a USD file is imported
 * into the open file (`wm_sharit_open_document.cc`). A copy the system makes for the drop is
 * moved under the app's temporary folder first, as the copy is removed when the load returns.
 *
 * Also the access to a document lent in place (dropped, or opened in place from the Files app):
 * see #GHOST_iosDocumentAccessTake.
 *
 * Written with ARC.
 */

#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include "GHOST_SystemIOS.hh"

extern "C" void GHOST_iosFileAccessKeep(void *nsurl);

/** Path -> the URL whose access is borrowed for one import (main thread only). */
static NSMutableDictionary<NSString *, NSURL *> *ghost_import_access = nil;

/**
 * A document the system lends in place (`nsurl`: an `NSURL *`, borrowed) is reached through its
 * security scope. A `.blend` file's access is kept for the session, as a picked file's is
 * (#GHOST_iosFileAccessKeep: it is saved back in place, and Recent Files reaches it again). Any
 * other document is imported once, so its access is borrowed only until the import is done
 * (#GHOST_iosDocumentAccessReturn). Main thread only.
 */
extern "C" void GHOST_iosDocumentAccessTake(void *nsurl)
{
  NSURL *url = (__bridge NSURL *)nsurl;
  NSString *path = url.path;
  if (path.length == 0) {
    return;
  }
  if ([path.pathExtension.lowercaseString isEqualToString:@"blend"]) {
    GHOST_iosFileAccessKeep(nsurl);
    return;
  }
  if (ghost_import_access == nil) {
    ghost_import_access = [[NSMutableDictionary alloc] init];
  }
  if (ghost_import_access[path] == nil && [url startAccessingSecurityScopedResource]) {
    ghost_import_access[path] = url;
  }
}

/** The import of `filepath` is done: the access borrowed for it is given back. */
extern "C" void GHOST_iosDocumentAccessReturn(const char *filepath)
{
  @autoreleasepool {
    NSString *path = filepath ? [NSString stringWithUTF8String:filepath] : nil;
    NSURL *url = path.length ? ghost_import_access[path] : nil;
    if (url == nil) {
      return;
    }
    [url stopAccessingSecurityScopedResource];
    [ghost_import_access removeObjectForKey:path];
  }
}

/** Development: how many documents' access is borrowed for an import now. */
extern "C" int GHOST_iosDocumentAccessBorrowed()
{
  return int(ghost_import_access.count);
}

/** The types a drop is taken for: the ones the app's Info.plist declares it opens (-=S=- audio,
 * 12-08: add-ons too, a `.zip` or `.py`, installed after a question: `wm_sharit_open_document.cc`). */
static NSArray<NSString *> *ghost_drop_types()
{
  return @[
    @"org.blenderfoundation.blender.file",
    @"com.pixar.universal-scene-description",
    @"public.zip-archive",
    @"public.python-script",
  ];
}

/** The first type `provider` has that conforms to one the app takes, or nil. */
static NSString *ghost_drop_type_for(NSItemProvider *provider)
{
  for (NSString *identifier in provider.registeredTypeIdentifiers) {
    UTType *type = [UTType typeWithIdentifier:identifier];
    for (NSString *wanted in ghost_drop_types()) {
      UTType *wanted_type = [UTType typeWithIdentifier:wanted];
      if (type != nil && wanted_type != nil && [type conformsToType:wanted_type]) {
        return identifier;
      }
    }
  }
  return nil;
}

static void ghost_drop_open(NSString *path)
{
  dispatch_async(dispatch_get_main_queue(), ^{
    GHOST_SystemIOS *system = static_cast<GHOST_SystemIOS *>(GHOST_ISystem::getSystem());
    if (system != nullptr && path.length > 0) {
      system->handleOpenDocumentRequest((__bridge void *)path);
    }
  });
}

@interface GHOSTDropDelegate : NSObject <UIDropInteractionDelegate>
@end

@implementation GHOSTDropDelegate

- (BOOL)dropInteraction:(UIDropInteraction *)interaction canHandleSession:(id<UIDropSession>)session
{
  return [session hasItemsConformingToTypeIdentifiers:ghost_drop_types()];
}

- (UIDropProposal *)dropInteraction:(UIDropInteraction *)interaction
                   sessionDidUpdate:(id<UIDropSession>)session
{
  return [[UIDropProposal alloc] initWithDropOperation:UIDropOperationCopy];
}

- (void)dropInteraction:(UIDropInteraction *)interaction performDrop:(id<UIDropSession>)session
{
  for (UIDragItem *item in session.items) {
    NSItemProvider *provider = item.itemProvider;
    NSString *type = ghost_drop_type_for(provider);
    if (type == nil) {
      continue;
    }
    NSString *name = provider.suggestedName;
    [provider loadInPlaceFileRepresentationForTypeIdentifier:type
                                           completionHandler:^(NSURL *url,
                                                               BOOL is_in_place,
                                                               NSError *error) {
                                             if (url == nil) {
                                               return;
                                             }
                                             if (is_in_place) {
                                               dispatch_sync(dispatch_get_main_queue(), ^{
                                                 GHOST_iosDocumentAccessTake((__bridge void *)url);
                                               });
                                               ghost_drop_open(url.path);
                                               return;
                                             }
                                             /* The system's copy goes away when this returns. */
                                             NSFileManager *fm = NSFileManager.defaultManager;
                                             NSString *dir = [NSTemporaryDirectory()
                                                 stringByAppendingPathComponent:
                                                     [NSUUID UUID].UUIDString];
                                             [fm createDirectoryAtPath:dir
                                                 withIntermediateDirectories:YES
                                                                  attributes:nil
                                                                       error:nil];
                                             NSString *file = url.lastPathComponent;
                                             if (name.length > 0 &&
                                                 [name.pathExtension isEqualToString:@""]) {
                                               file = [name stringByAppendingPathExtension:
                                                                url.pathExtension];
                                             }
                                             NSString *dest = [dir
                                                 stringByAppendingPathComponent:file];
                                             if ([fm copyItemAtPath:url.path
                                                             toPath:dest
                                                              error:nil])
                                             {
                                               ghost_drop_open(dest);
                                             }
                                           }];
  }
}

@end

static GHOSTDropDelegate *ghost_drop_delegate = nil;

/** Takes drops of the app's document types on `view` (a `UIView *`, borrowed). */
extern "C" void GHOST_iosDropAttach(void *view_ptr)
{
  UIView *view = (__bridge UIView *)view_ptr;
  if (view == nil) {
    return;
  }
  if (ghost_drop_delegate == nil) {
    ghost_drop_delegate = [[GHOSTDropDelegate alloc] init];
  }
  for (id<UIInteraction> interaction in view.interactions) {
    if ([interaction isKindOfClass:UIDropInteraction.class]) {
      return;
    }
  }
  [view addInteraction:[[UIDropInteraction alloc] initWithDelegate:ghost_drop_delegate]];
}
