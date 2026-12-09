/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editor/io
 *
 * -=S=-: Share as USDZ. The scene is exported to a `.usdz` package (USD's own exporter, its
 * default options) in the session's temporary folder and handed to the system's share sheet, so
 * it can go to AR Quick Look, Messages, Keynote, Files or AirDrop. Apple's HIG: the share sheet
 * is a popover on the iPad, anchored to what the user touched: Touch's Export button, whose
 * menu holds Share as USDZ first (#WM_usd_share_anchor_set); with none on screen it is centred
 * in the window, with no arrow. The package is removed once the sheet closes (whoever
 * took it has its own copy by then).
 *
 * Written with ARC.
 */

#ifdef WITH_USD

#  import <UIKit/UIKit.h>

#  include <string>

#  include "BLI_fileops.hh"
#  include "BLI_path_utils.hh"
#  include "BLI_string.hh"

#  include "BKE_appdir.hh"
#  include "BKE_context.hh"
#  include "BKE_main.hh"
#  include "BKE_report.hh"

#  include "RNA_access.hh"
#  include "RNA_define.hh"

#  include "WM_api.hh"
#  include "WM_types.hh"

#  include "io_usd.hh"

/** Touch's Export button: the share sheet's anchor (weak: gone with the button). */
static __weak UIView *usd_share_anchor = nil;

extern "C" void WM_usd_share_anchor_set(void *view)
{
  usd_share_anchor = (__bridge UIView *)view;
}

/** Development: the anchor's accessibility label ("Export"), or "" with none on screen. The Mac
 * shows the share sheet as its own, not as a popover, so a check asks here; reached through the
 * Objective-C runtime (the app's C symbols are not exported). */
@interface SHUSDShareAnchor : NSObject
+ (NSString *)label;
@end

@implementation SHUSDShareAnchor
+ (NSString *)label
{
  UIView *anchor = usd_share_anchor;
  return (anchor != nil && anchor.window != nil) ? (anchor.accessibilityLabel ?: @"") : @"";
}
@end

namespace blender {

/** The controller on top of the app's key window, which presents the sheet. */
static UIViewController *usd_share_top_controller()
{
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class] ||
        scene.activationState != UISceneActivationStateForegroundActive)
    {
      continue;
    }
    UIViewController *top = ((UIWindowScene *)scene).keyWindow.rootViewController;
    while (top.presentedViewController != nil && !top.presentedViewController.isBeingDismissed) {
      top = top.presentedViewController;
    }
    if (top != nil) {
      return top;
    }
  }
  return nil;
}

/** The package's name: the `.blend` file's, or "Scene" for an unsaved file. */
static std::string usd_share_name(const Main *bmain)
{
  const char *blend = BKE_main_blendfile_path(bmain);
  if (blend == nullptr || blend[0] == '\0') {
    return "Scene";
  }
  char name[FILE_MAX];
  STRNCPY(name, BLI_path_basename(blend));
  BLI_path_extension_strip(name);
  return name;
}

static wmOperatorStatus usd_share_exec(bContext *C, wmOperator *op)
{
  UIViewController *top = usd_share_top_controller();
  if (top == nil) {
    BKE_report(op->reports, RPT_ERROR, "The share sheet could not be shown");
    return OPERATOR_CANCELLED;
  }

  char dir[FILE_MAX];
  BLI_path_join(dir, sizeof(dir), BKE_tempdir_session(), "share");
  BLI_dir_create_recursive(dir);
  char filepath[FILE_MAX];
  BLI_path_join(filepath,
                sizeof(filepath),
                dir,
                (usd_share_name(CTX_data_main(C)) + ".usdz").c_str());
  BLI_delete(filepath, false, false);

  wmOperatorType *ot = WM_operatortype_find("WM_OT_usd_export", false);
  PointerRNA props_ptr = WM_operator_properties_create_ptr(ot);
  RNA_string_set(&props_ptr, "filepath", filepath);
  const wmOperatorStatus status = WM_operator_name_call_ptr(
      C, ot, wm::OpCallContext::ExecDefault, &props_ptr, nullptr);
  WM_operator_properties_free(&props_ptr);
  if (!(status & OPERATOR_FINISHED) || !BLI_exists(filepath)) {
    BKE_report(op->reports, RPT_ERROR, "The scene could not be exported to USDZ");
    return OPERATOR_CANCELLED;
  }

  NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:filepath]];
  UIActivityViewController *sheet = [[UIActivityViewController alloc]
      initWithActivityItems:@[ url ]
      applicationActivities:nil];
  sheet.completionWithItemsHandler = ^(UIActivityType /*type*/,
                                       BOOL /*completed*/,
                                       NSArray * /*items*/,
                                       NSError * /*error*/) {
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
  };
  UIPopoverPresentationController *popover = sheet.popoverPresentationController;
  if (popover != nil) {
    UIView *anchor = usd_share_anchor;
    if (anchor != nil && anchor.window != nil && !anchor.hidden) {
      popover.sourceView = anchor;
      popover.sourceRect = anchor.bounds;
    }
    else {
      UIView *view = top.view;
      popover.sourceView = view;
      popover.sourceRect = CGRectMake(
          CGRectGetMidX(view.bounds), CGRectGetMidY(view.bounds), 0, 0);
      popover.permittedArrowDirections = 0;
    }
  }
  [top presentViewController:sheet animated:YES completion:nil];
  BKE_reportf(op->reports, RPT_INFO, "Sharing %s", BLI_path_basename(filepath));
  return OPERATOR_FINISHED;
}

void WM_OT_usd_share(wmOperatorType *ot)
{
  ot->name = "Share as USDZ";
  ot->idname = "WM_OT_usd_share";
  ot->description =
      "Export the scene to a USDZ package and share it (AR Quick Look, Messages, Keynote, "
      "Files)";
  ot->exec = usd_share_exec;
  ot->poll = WM_operator_winactive;
}

}  // namespace blender

#endif /* WITH_USD */
