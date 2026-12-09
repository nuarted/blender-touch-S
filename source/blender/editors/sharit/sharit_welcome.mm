/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Touch: Blender's splash screen as a native welcome sheet. When the
 * splash is shown stays Blender's logic (start-up without a file, the S menu's Splash Screen):
 * `WM_OT_splash` asks #splash_native first.
 *
 * By the Human Interface Guidelines' Launching and File management pages (read 2026-11-23):
 * no splash for its own sake ("a launch screen isn't a branding opportunity"), get people to
 * their content. What the system's document launcher gives a document app at launch is kept: the
 * app's title, a primary button that makes a new document, a secondary one for the templates
 * ("the primary button typically creates a new document, and the secondary button can provide
 * additional options... Choose a Template"), and the files to go back to. So the sheet holds
 * what Blender's splash does that matters: New File (the General template), Choose a Template,
 * the recent files with the thumbnails Blender saved in them, Open and Recover Last Session.
 * The version, the credits and the links are not on it: they are the S menu's About.
 *
 * - A form sheet: a tap outside, a swipe down, the Close button and Esc take it away.
 * - One after the other at launch: it waits while "Recover Unsaved Work?" (or an operator's
 *   question) is up, and is not shown at all when the answer loaded a file.
 * - Every choice closes the sheet first, then runs Blender's own operator in Blender's main
 *   loop with the main window in context, once: a second tap finds no sheet.
 */

#import <UIKit/UIKit.h>

#include <algorithm>
#include <functional>
#include <string>
#include <sys/stat.h>
#include <vector>

#include "BLI_fileops.hh"
#include "BLI_listbase.hh"
#include "BLI_path_utils.hh"
#include "BLI_sharit_dev_switch.hh"
#include "BLI_string.hh"

#include "BLT_translation.hh"

#include "DNA_userdef_types.h"

#include "GHOST_ISystem.hh"
#include "DNA_windowmanager_types.h"

#include "BKE_appdir.hh"
#include "BKE_autoexec.hh"
#include "BKE_blender.hh"
#include "BKE_blendfile.hh"
#include "BKE_callbacks.hh"
#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"

#include "BLO_readfile.hh"

#include "IMB_imbuf.hh"
#include "IMB_imbuf_types.hh"

#include "RNA_access.hh"

#include "WM_api.hh"
#include "WM_sharit.hh"
#include "WM_types.hh"

#include "ED_sharit_dialogs.hh"
#include "ED_sharit_frame.hh"

#include "sharit_internal.hh"

#import "SKItems.h"
#import "SKTheme.h"

/** "Recover Unsaved Work?" (`GHOST_NativeUIIOS.mm`): 0 not up, 1 its window, 2 showing. */
extern "C" int GHOST_iosRecoveryShown();

@class SHWelcomeController;

namespace blender::ed::sharit {

/** A file of Blender's recent list, as the sheet shows it. */
struct WelcomeRecent {
  std::string path;
  bool exists = false;
  time_t modified = 0;
};

/** What the sheet offers, read from Blender when it is shown. */
struct WelcomeContent {
  /** Blender's application templates (folder names, sorted as the File menu sorts them). */
  std::vector<std::string> templates;
  std::vector<WelcomeRecent> recents;
  bool has_last_session = false;
};

/** Asked for and not shown yet (it waits for the questions before it). */
static bool g_wanted = false;
/** Counts up whenever the wait is given up or starts again: an older wait finds it changed. */
static int g_generation = 0;
/** The sheet: a window of its own above every other, key while it shows (Esc, Return). */
static UIWindow *g_window = nil;
static UIWindow *g_key_before = nil;
static SHWelcomeController *g_controller = nil;
/** A choice was taken from the sheet that is up: the next tap does nothing. */
static bool g_chosen = false;
/** Development: what happened last, how many operators the sheet has run, how often shown. */
static std::string g_last = "never asked";
static int g_runs = 0;
static int g_shown = 0;

static void views_close(const bool animated, void (^then)(void));
/** The sheet taken away without a choice (the Close button: animated). */
void welcome_dismiss_animated(bool animated);

/** Blender's display name of a template's folder (as the File menu's New list names it). */
static std::string template_label(const std::string &id)
{
  if (id.empty()) {
    return IFACE_("General");
  }
  char name[FILE_MAX];
  BLI_path_to_display_name(name, sizeof(name), IFACE_(id.c_str()));
  return name;
}

/** The File menu's icon for a template (`TOPBAR_MT_file_new`), by Blender's icon name. */
static NSString *template_icon(const std::string &id)
{
  if (id == "2D_Animation") {
    return @"GREASEPENCIL_LAYER_GROUP";
  }
  if (id == "Sculpting") {
    return @"SCULPTMODE_HLT";
  }
  if (id == "Storyboarding") {
    return @"GREASEPENCIL";
  }
  if (id == "VFX") {
    return @"TRACKER";
  }
  if (id == "Video_Editing") {
    return @"SEQUENCE";
  }
  return @"FILE_NEW";
}

static WelcomeContent content_read()
{
  WelcomeContent content;
  ListBaseT<LinkData> templates = {};
  BKE_appdir_app_templates(&templates);
  for (LinkData &link : templates) {
    const char *name = static_cast<const char *>(link.data);
    /* (As `TOPBAR_MT_file_new.app_template_paths`: no hidden folders, each name once.) */
    if (name && name[0] && name[0] != '.' && !(name[0] == '_' && name[1] == '_') &&
        std::find(content.templates.begin(), content.templates.end(), name) ==
            content.templates.end())
    {
      content.templates.push_back(name);
    }
    MEM_delete(static_cast<char *>(link.data));
  }
  templates.free_no_destruct();
  std::sort(content.templates.begin(), content.templates.end());

  for (const RecentFile &recent : G.recent_files) {
    if (recent.filepath == nullptr || recent.filepath[0] == '\0') {
      continue;
    }
    WelcomeRecent entry;
    entry.path = recent.filepath;
    /* A file outside the app (Files, iCloud Drive) is reached only with its security-scoped
     * access, taken through the bookmark kept when the user picked it, as Blender's read takes
     * it (`WM_file_read`) and `sharit_files.mm` before its own check: without it the look below
     * said "File not found" for a file that opens (-=S=-, 12-05). Within the app: nothing. */
    if (GHOST_ISystem *system = GHOST_ISystem::getSystem()) {
      system->startSecurityScopedFileAccess(recent.filepath);
    }
    BLI_stat_t status;
    if (BLI_stat(recent.filepath, &status) != -1) {
      entry.exists = true;
      entry.modified = status.st_mtime;
    }
    content.recents.push_back(entry);
  }

  char quit[FILE_MAX];
  BLI_path_join(quit, sizeof(quit), BKE_tempdir_base(), BLENDER_QUIT_FILE);
  content.has_last_session = BLI_exists(quit);
  return content;
}

/** The thumbnail Blender saved in a .blend file (not made when there is none), top row first.
 * Any thread: it reads the file's start only, as Blender's thumbnail job does. */
static UIImage *blend_thumbnail(const std::string &path)
{
  BlendThumbnail *data = BLO_thumbnail_from_file(path.c_str());
  if (data == nullptr) {
    return nil;
  }
  ImBuf *ibuf = BKE_main_thumbnail_to_imbuf(nullptr, data);
  MEM_delete(data);
  if (ibuf == nullptr || ibuf->byte_buffer.data == nullptr || ibuf->x < 1 || ibuf->y < 1) {
    if (ibuf) {
      IMB_freeImBuf(ibuf);
    }
    return nil;
  }
  const size_t w = size_t(ibuf->x), h = size_t(ibuf->y);
  NSMutableData *pixels = [NSMutableData dataWithLength:w * h * 4];
  uint8_t *dst = static_cast<uint8_t *>(pixels.mutableBytes);
  const uint8_t *src = ibuf->byte_buffer.data;
  for (size_t y = 0; y < h; y++) {
    memcpy(dst + y * w * 4, src + (h - 1 - y) * w * 4, w * 4);
  }
  IMB_freeImBuf(ibuf);
  CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
  CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
  CGImageRef cg = CGImageCreate(w, h, 8, 32, w * 4, space,
                                CGBitmapInfo(kCGImageAlphaPremultipliedLast) |
                                    kCGBitmapByteOrderDefault,
                                provider, nullptr, true, kCGRenderingIntentDefault);
  UIImage *image = cg ? [UIImage imageWithCGImage:cg scale:2.0 orientation:UIImageOrientationUp] :
                        nil;
  if (cg) {
    CGImageRelease(cg);
  }
  CGColorSpaceRelease(space);
  CGDataProviderRelease(provider);
  return image;
}

/** In Blender's main loop: `run` with the main window in context (no area, no region: the
 * operators here are the window's). What was in context before may be freed by a file load, so
 * afterwards the context is the main window as it is then. */
static void run_in_main_window(bContext *C, const std::function<void(bContext *C)> &run)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  if (wm == nullptr || wm->windows.is_empty()) {
    return;
  }
  CTX_wm_window_set(C, wm->windows.first());
  CTX_wm_area_set(C, nullptr);
  CTX_wm_region_set(C, nullptr);
  run(C);
  wm = CTX_wm_manager(C);
  CTX_wm_window_set(C, (wm && !wm->windows.is_empty()) ? wm->windows.first() : nullptr);
  CTX_wm_area_set(C, nullptr);
  CTX_wm_region_set(C, nullptr);
}

static void call_operator(bContext *C,
                          const char *idname,
                          const wm::OpCallContext context,
                          const std::function<void(PointerRNA &props)> &set)
{
  wmOperatorType *ot = WM_operatortype_find(idname, false);
  if (ot == nullptr) {
    return;
  }
  PointerRNA props = WM_operator_properties_create_ptr(ot);
  if (set) {
    set(props);
  }
  WM_operator_name_call_ptr(C, ot, context, &props, nullptr);
  WM_operator_properties_free(&props);
}

/** A choice from the sheet: the sheet goes, then Blender's operator runs on its next pass of
 * the edit queue. Only the first choice of a sheet does anything. */
static bool choose(const std::string &what, std::function<void(bContext *C)> run)
{
  if (g_window == nil || g_chosen) {
    return false;
  }
  g_chosen = true;
  g_last = "chose " + what;
  trace("welcome: %s", g_last.c_str());
  views_close(true, ^{
    enqueue_edit(nullptr, [run](bContext *C) {
      g_runs++;
      run_in_main_window(C, run);
    });
  });
  return true;
}

/** New File with a template ("" is General): as the splash's own button, Blender's Invoke (it
 * asks about unsaved changes itself). */
static bool choose_new(const std::string &app_template)
{
  return choose("new '" + template_label(app_template) + "'", [app_template](bContext *C) {
    call_operator(C, "WM_OT_read_homefile", wm::OpCallContext::InvokeDefault,
                  [&](PointerRNA &props) {
                    RNA_string_set(&props, "app_template", app_template.c_str());
                  });
  });
}

/** A recent file: the same call as Blender's recent files list (`template_recent_file`). */
static bool choose_recent(const std::string &path)
{
  return choose("recent '" + std::string(BLI_path_basename(path.c_str())) + "'",
                [path](bContext *C) {
                  AutoExec_Params params;
                  params.skip_overrides = false;
                  params.canonicalize = true;
                  params.strip_filename = true;
                  const bool trusted = BKE_autoexec_default_trust_source(path.c_str(), params);
                  call_operator(C, "WM_OT_open_mainfile", wm::OpCallContext::InvokeDefault,
                                [&](PointerRNA &props) {
                                  RNA_string_set(&props, "filepath", path.c_str());
                                  RNA_boolean_set(&props, "display_file_selector", false);
                                  RNA_boolean_set(&props, "use_scripts", trusted);
                                });
                });
}

static bool choose_open()
{
  return choose("open", [](bContext *C) {
    call_operator(C, "WM_OT_open_mainfile", wm::OpCallContext::InvokeDefault, nullptr);
  });
}

/** Recover Last Session. Blender's splash runs it at once; here it is Blender's Invoke, which
 * is the same with nothing unsaved and asks first when there is (the sheet can be opened from
 * the S menu with work open). */
static bool choose_recover()
{
  return choose("recover last session", [](bContext *C) {
    call_operator(C, "WM_OT_recover_last_session", wm::OpCallContext::InvokeDefault, nullptr);
  });
}

}  // namespace blender::ed::sharit

using blender::ed::sharit::WelcomeContent;
using blender::ed::sharit::WelcomeRecent;

/* -------------------------------------------------------------------- */
/** \name The sheet
 * \{ */

static const NSInteger k_section_recent = 0;
static const NSInteger k_section_actions = 1;
static const CGSize k_thumb_size = {64.0, 48.0};

/** The sheet's content: the two buttons of a document launcher's title card over a grouped
 * list (the recent files, then Open and Recover Last Session). */
@interface SHWelcomeController
    : UITableViewController <UIAdaptivePresentationControllerDelegate>
- (instancetype)initWithContent:(const WelcomeContent &)content;
/** Development: what the sheet offers, in words. */
- (std::string)sk_describe;
- (const WelcomeContent &)sk_content;
@end

@implementation SHWelcomeController {
  WelcomeContent _content;
  NSMutableDictionary<NSNumber *, UIImage *> *_thumbs;
  NSDateFormatter *_dates;
  UIView *_card;
}

- (instancetype)initWithContent:(const WelcomeContent &)content
{
  self = [super initWithStyle:UITableViewStyleInsetGrouped];
  if (self) {
    _content = content;
    _thumbs = [NSMutableDictionary dictionary];
    _dates = [[NSDateFormatter alloc] init];
    _dates.dateStyle = NSDateFormatterMediumStyle;
    _dates.timeStyle = NSDateFormatterShortStyle;
    _dates.doesRelativeDateFormatting = YES;
  }
  return self;
}

- (const WelcomeContent &)sk_content
{
  return _content;
}

- (void)viewDidLoad
{
  [super viewDidLoad];
  /* -=S=-: the title is the S mark in its orange; VoiceOver says "S", as a heading. The title
   * text stays "S" for whatever names the sheet (never drawn: the mark stands in its place). */
  self.navigationItem.title = @"S";
  self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
  blender::WM_sharit_kit_icons(); /* (The sheet may come at the launch, before the kit's setup.) */
  UIImageView *mark = [[UIImageView alloc] initWithImage:[SKIcons icon:@"SHARIT_MARK" size:28.0]];
  mark.contentMode = UIViewContentModeScaleAspectFit;
  mark.isAccessibilityElement = YES;
  mark.accessibilityLabel = @"S";
  mark.accessibilityTraits = UIAccessibilityTraitHeader | UIAccessibilityTraitImage;
  mark.accessibilityIdentifier = @"SHARiTWelcomeMark";
  [mark.heightAnchor constraintEqualToConstant:28.0].active = YES;
  [mark.widthAnchor constraintEqualToConstant:28.0].active = YES;
  self.navigationItem.titleView = mark;
  self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
      initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                           target:self
                           action:@selector(sk_close)];
  [self.tableView registerClass:UITableViewCell.class forCellReuseIdentifier:@"row"];
  self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
  [self sk_buildCard];
  [self sk_loadThumbnails];
}

/** The title card's buttons: New File (the primary one), Choose a Template. */
- (void)sk_buildCard
{
  UIButtonConfiguration *primary = [UIButtonConfiguration filledButtonConfiguration];
  primary.title = @"New File";
  primary.image = [UIImage systemImageNamed:@"plus"];
  primary.imagePadding = 6.0;
  primary.buttonSize = UIButtonConfigurationSizeLarge;
  primary.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  UIButton *new_file = [UIButton
      buttonWithConfiguration:primary
                primaryAction:[UIAction actionWithHandler:^(UIAction *) {
                  blender::ed::sharit::choose_new("");
                }]];
  new_file.accessibilityIdentifier = @"welcome.new";

  UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ new_file ]];
  row.axis = UILayoutConstraintAxisHorizontal;
  row.spacing = 12.0;
  row.distribution = UIStackViewDistributionFillEqually;

  if (!_content.templates.empty()) {
    UIButtonConfiguration *secondary = [UIButtonConfiguration grayButtonConfiguration];
    secondary.title = @"Choose a Template";
    secondary.buttonSize = UIButtonConfigurationSizeLarge;
    secondary.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    UIButton *templates = [UIButton buttonWithConfiguration:secondary primaryAction:nil];
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
    std::vector<std::string> ids = {""};
    ids.insert(ids.end(), _content.templates.begin(), _content.templates.end());
    for (const std::string &id : ids) {
      const std::string label = blender::ed::sharit::template_label(id);
      const std::string id_copy = id;
      [items addObject:[UIAction actionWithTitle:[NSString stringWithUTF8String:label.c_str()] ?:
                                                     @""
                                           image:[SKIcons icon:blender::ed::sharit::template_icon(
                                                                   id)
                                                          size:20.0]
                                      identifier:nil
                                         handler:^(UIAction *) {
                                           blender::ed::sharit::choose_new(id_copy);
                                         }]];
    }
    templates.menu = [UIMenu menuWithChildren:items];
    templates.showsMenuAsPrimaryAction = YES;
    templates.accessibilityIdentifier = @"welcome.templates";
    [row addArrangedSubview:templates];
  }

  UIView *card = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 320.0, 76.0)];
  row.translatesAutoresizingMaskIntoConstraints = NO;
  [card addSubview:row];
  UILayoutGuide *margins = card.layoutMarginsGuide;
  card.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(8.0, 20.0, 12.0, 20.0);
  [NSLayoutConstraint activateConstraints:@[
    [row.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
    [row.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
    [row.topAnchor constraintEqualToAnchor:margins.topAnchor],
    [row.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],
  ]];
  _card = card;
  self.tableView.tableHeaderView = card;
}

/** The header's height follows its buttons (larger text makes them taller). */
- (void)viewDidLayoutSubviews
{
  [super viewDidLayoutSubviews];
  const CGFloat width = self.tableView.bounds.size.width;
  const CGFloat height = [_card systemLayoutSizeFittingSize:CGSizeMake(width, 0.0)
                              withHorizontalFittingPriority:UILayoutPriorityRequired
                                    verticalFittingPriority:UILayoutPriorityFittingSizeLevel]
                             .height;
  if (fabs(_card.frame.size.height - height) > 0.5 || fabs(_card.frame.size.width - width) > 0.5) {
    _card.frame = CGRectMake(0.0, 0.0, width, height);
    self.tableView.tableHeaderView = _card;
  }
}

/** The files' own thumbnails, read off the main thread, each row redrawn when its picture is
 * there. */
- (void)sk_loadThumbnails
{
  __weak SHWelcomeController *weak = self;
  for (size_t i = 0; i < _content.recents.size(); i++) {
    if (!_content.recents[i].exists) {
      continue;
    }
    const std::string path = _content.recents[i].path;
    const NSInteger row = NSInteger(i);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      UIImage *image = blender::ed::sharit::blend_thumbnail(path);
      if (image == nil) {
        return;
      }
      dispatch_async(dispatch_get_main_queue(), ^{
        SHWelcomeController *me = weak;
        if (me == nil) {
          return;
        }
        me->_thumbs[@(row)] = image;
        NSIndexPath *at = [NSIndexPath indexPathForRow:row inSection:k_section_recent];
        if ([me.tableView cellForRowAtIndexPath:at] != nil) {
          [me.tableView reconfigureRowsAtIndexPaths:@[ at ]];
        }
      });
    });
  }
}

/** Esc on a hardware keyboard closes the sheet, as the Close button. */
- (NSArray<UIKeyCommand *> *)keyCommands
{
  return @[ [UIKeyCommand keyCommandWithInput:UIKeyInputEscape
                                modifierFlags:0
                                       action:@selector(sk_close)] ];
}

- (BOOL)canBecomeFirstResponder
{
  return YES;
}

- (void)viewDidAppear:(BOOL)animated
{
  [super viewDidAppear:animated];
  [self becomeFirstResponder];
}

- (void)sk_close
{
  blender::ed::sharit::welcome_dismiss_animated(true);
}

/** A tap outside the sheet, a swipe down or Esc: the system took it away. */
- (void)presentationControllerDidDismiss:(UIPresentationController *)controller
{
  blender::ed::sharit::welcome_dismiss();
}

#pragma mark Rows

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
  return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
  if (section == k_section_recent) {
    return MAX(NSInteger(_content.recents.size()), 1);
  }
  return 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section
{
  return section == k_section_recent ? @"Recent Files" : nil;
}

- (BOOL)sk_rowEnabled:(NSIndexPath *)at
{
  if (at.section == k_section_recent) {
    return size_t(at.row) < _content.recents.size() && _content.recents[at.row].exists;
  }
  return at.row == 0 || _content.has_last_session;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)at
{
  UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"row" forIndexPath:at];
  const BOOL enabled = [self sk_rowEnabled:at];
  UIListContentConfiguration *config;
  if (at.section == k_section_recent) {
    if (_content.recents.empty()) {
      config = [UIListContentConfiguration cellConfiguration];
      config.text = @"No Recent Files";
      config.textProperties.color = UIColor.secondaryLabelColor;
    }
    else {
      const WelcomeRecent &recent = _content.recents[at.row];
      config = [UIListContentConfiguration subtitleCellConfiguration];
      /* The name as iPadOS shows a document's (no ".blend"; a backup keeps its ending). */
      NSString *name = [NSString stringWithUTF8String:blender::BLI_path_basename(recent.path.c_str())] ?:
                           @"";
      if ([name.pathExtension.lowercaseString isEqualToString:@"blend"]) {
        name = name.stringByDeletingPathExtension;
      }
      config.text = name;
      NSString *folder = [[NSString stringWithUTF8String:recent.path.c_str()]
                             stringByDeletingLastPathComponent]
                             .lastPathComponent
                             ?: @"";
      if (recent.exists) {
        NSString *when = [_dates
            stringFromDate:[NSDate dateWithTimeIntervalSince1970:NSTimeInterval(recent.modified)]];
        config.secondaryText = folder.length ? [NSString stringWithFormat:@"%@ · %@", folder, when] :
                                               when;
      }
      else {
        config.secondaryText = @"File not found";
      }
      UIImage *thumb = _thumbs[@(at.row)];
      config.image = thumb ?: [SKIcons icon:@"FILE_BLEND" size:28.0] ?:
                                 [UIImage systemImageNamed:@"doc"];
      config.imageProperties.reservedLayoutSize = k_thumb_size;
      config.imageProperties.maximumSize = k_thumb_size;
      config.imageProperties.cornerRadius = thumb ? 6.0 : 0.0;
      config.imageProperties.tintColor = UIColor.secondaryLabelColor;
      if (!enabled) {
        config.textProperties.color = UIColor.tertiaryLabelColor;
      }
    }
  }
  else {
    config = [UIListContentConfiguration cellConfiguration];
    config.text = at.row == 0 ? @"Open…" : @"Recover Last Session";
    config.image = [UIImage systemImageNamed:at.row == 0 ? @"folder" :
                                                           @"clock.arrow.circlepath"];
    config.textProperties.color = enabled ? tableView.tintColor : UIColor.tertiaryLabelColor;
    config.imageProperties.tintColor = enabled ? tableView.tintColor :
                                                 UIColor.tertiaryLabelColor;
  }
  cell.contentConfiguration = config;
  cell.selectionStyle = enabled ? UITableViewCellSelectionStyleDefault :
                                  UITableViewCellSelectionStyleNone;
  cell.accessibilityTraits = enabled ? UIAccessibilityTraitButton :
                                       (UIAccessibilityTraitButton |
                                        UIAccessibilityTraitNotEnabled);
  return cell;
}

- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)at
{
  return [self sk_rowEnabled:at];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)at
{
  [tableView deselectRowAtIndexPath:at animated:YES];
  if (![self sk_rowEnabled:at]) {
    return;
  }
  if (at.section == k_section_recent) {
    blender::ed::sharit::choose_recent(_content.recents[at.row].path);
  }
  else if (at.row == 0) {
    blender::ed::sharit::choose_open();
  }
  else {
    blender::ed::sharit::choose_recover();
  }
}

- (std::string)sk_describe
{
  std::string text = "templates [General";
  for (const std::string &id : _content.templates) {
    text += ", " + blender::ed::sharit::template_label(id);
  }
  text += "]; recents " + std::to_string(_content.recents.size()) + " [";
  for (size_t i = 0; i < _content.recents.size() && i < 6; i++) {
    const WelcomeRecent &recent = _content.recents[i];
    text += (i ? ", " : "") + std::string(blender::BLI_path_basename(recent.path.c_str())) +
            (recent.exists ? (_thumbs[@(NSInteger(i))] ? " (picture)" : "") : " (missing)");
  }
  text += std::string("]; open; recover ") + (_content.has_last_session ? "on" : "off");
  return text;
}

@end

/** \} */

namespace blender::ed::sharit {

/* -------------------------------------------------------------------- */
/** \name Showing and closing
 * \{ */

/** Takes the sheet's views away; `then` runs when they are gone (at once without animation). */
static void views_close(const bool animated, void (^then)(void))
{
  UIWindow *window = g_window;
  UIWindow *key = g_key_before;
  g_window = nil;
  g_key_before = nil;
  g_controller = nil;
  void (^finish)(void) = ^{
    window.hidden = YES;
    if (key && !key.hidden) {
      [key makeKeyWindow];
    }
    if (then) {
      then();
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

void welcome_dismiss_animated(const bool animated)
{
  if (g_wanted) {
    g_wanted = false;
    g_generation++;
    g_last = "given up before it was shown";
  }
  if (g_window == nil) {
    return;
  }
  if (!g_chosen) {
    g_last = "dismissed";
    trace("welcome: dismissed");
  }
  views_close(animated, nil);
}

void welcome_dismiss()
{
  welcome_dismiss_animated(false);
}

/** A file is about to load (Blender's callback): the sheet has nothing to offer any more. Its
 * own choices closed it before their operator ran. */
static void load_pre_cb(Main * /*bmain*/, PointerRNA ** /*pointers*/, int /*num*/, void * /*arg*/)
{
  if (g_wanted || (g_window != nil && !g_chosen)) {
    welcome_dismiss();
    g_last = "withdrawn before a file load";
  }
}

static void watch_once()
{
  static bCallbackFuncStore load_pre = {nullptr, nullptr, load_pre_cb, nullptr, 0};
  static bool added = false;
  if (added) {
    return;
  }
  added = true;
  BKE_callback_add(&load_pre, BKE_CB_EVT_LOAD_PRE);
}

static void present_now()
{
  UIWindowScene *scene = blender_window().windowScene;
  if (scene == nil || g_window != nil) {
    return;
  }
  g_wanted = false;
  g_chosen = false;
  SHWelcomeController *controller = [[SHWelcomeController alloc]
      initWithContent:content_read()];
  UINavigationController *nav = [[UINavigationController alloc]
      initWithRootViewController:controller];
  nav.navigationBar.prefersLargeTitles = YES;
  nav.modalPresentationStyle = UIModalPresentationFormSheet;
  nav.presentationController.delegate = controller;

  UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];
  window.frame = scene.coordinateSpace.bounds;
  window.backgroundColor = UIColor.clearColor;
  /* Above every window the scene shows (SHARiT's overlay window sits just above the alert
   * level); an operator's question asked later comes up above this one in turn. */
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
  [window makeKeyAndVisible];
  g_window = window;
  g_controller = controller;
  g_shown++;
  g_last = "shown";
  trace("welcome: shown (%s)", [controller sk_describe].c_str());
  /* A turn of the run loop later: the new window's view is in place by then. */
  dispatch_async(dispatch_get_main_queue(), ^{
    if (g_window == window) {
      [root presentViewController:nav animated:YES completion:nil];
    }
  });
}

/** Why the sheet can't come up yet (nullptr: it can). */
static const char *waits_for()
{
  if (GHOST_iosRecoveryShown() != 0) {
    return "Recover Unsaved Work?";
  }
  if (operator_confirm_showing()) {
    return "an operator's question";
  }
  UIWindowScene *scene = blender_window().windowScene;
  if (scene == nil || scene.activationState != UISceneActivationStateForegroundActive) {
    return "the app in front";
  }
  return nullptr;
}

/**
 * Shows the sheet once nothing is asked before it. Two passes of Blender's main loop come
 * first: the launch's "Recover Unsaved Work?" is offered from that loop (so it is up by then,
 * when there is one), and its answer is taken there (so a recovered file has loaded, and
 * withdrawn the sheet, before the sheet is looked at again).
 */
static void present_when_clear(const int generation, const int passes)
{
  enqueue_edit(nullptr, [generation, passes](bContext * /*C*/) {
    if (generation != g_generation || !g_wanted) {
      return;
    }
    if (passes > 1) {
      present_when_clear(generation, passes - 1);
      return;
    }
    /* UIKit's part outside Blender's handling. */
    dispatch_async(dispatch_get_main_queue(), ^{
      if (generation != g_generation || !g_wanted) {
        return;
      }
      if (const char *why = waits_for()) {
        g_last = std::string("waiting for ") + why;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                         if (generation == g_generation && g_wanted) {
                           present_when_clear(generation, 2);
                         }
                       });
        return;
      }
      present_now();
    });
  });
}

bool splash_native(bContext *C)
{
  /* Touch only; never without a window (background, a script without one); and the checks' off
   * switch (`Documents/welcome_native_off_<n>`): Blender's splash then. */
  if (!frame_active() || G.background || CTX_wm_window(C) == nullptr ||
      SHARIT_DEV_SWITCH("welcome_native_off_"))
  {
    return false;
  }
  watch_once();
  if (g_window != nil || g_wanted) {
    /* Up, or on its way, already. */
    return true;
  }
  g_wanted = true;
  g_last = "asked";
  present_when_clear(++g_generation, 2);
  return true;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Development
 * \{ */

std::string welcome_dev_step(bContext *C, const std::string &what)
{
  if (what == "read") {
    std::string text;
    if (g_window != nil) {
      int above = 0;
      for (UIWindow *w in g_window.windowScene.windows) {
        if (w != g_window && !w.hidden && w.windowLevel > g_window.windowLevel) {
          above++;
        }
      }
      const bool presented = g_window.rootViewController.presentedViewController != nil;
      text = "sheet " + std::string(presented ? "up" : "coming") + ": " +
             [g_controller sk_describe] +
             (above == 0 ? "; top" : "; UNDER " + std::to_string(above) + " windows FAIL") +
             (g_window.isKeyWindow ? ", key" : ", not key");
    }
    else {
      text = g_wanted ? "no sheet yet" : "no sheet";
    }
    return text + "; shown " + std::to_string(g_shown) + ", operators run " +
           std::to_string(g_runs) + ", last '" + g_last + "'";
  }
  if (what == "open") {
    /* As the S menu's Splash Screen: Blender's operator, which asks #splash_native. */
    run_in_main_window(C, [](bContext *C) {
      call_operator(C, "WM_OT_splash", wm::OpCallContext::InvokeDefault, nullptr);
    });
    return (g_wanted || g_window != nil) ? "asked through Blender's operator" :
                                           "Blender's own splash FAIL";
  }
  if (what == "close") {
    /* As a tap outside the sheet. */
    if (g_window == nil) {
      return "no sheet FAIL";
    }
    welcome_dismiss();
    return "dismissed";
  }
  if (what == "guard") {
    /* The checks' last step: the sheet never stays up after one. */
    const bool up = g_wanted || g_window != nil;
    welcome_dismiss();
    return up ? "was up, closed" : "clear";
  }
  if (g_window == nil || g_controller == nil) {
    return "no sheet FAIL";
  }
  const WelcomeContent &content = [g_controller sk_content];
  bool taken = false;
  if (what == "new") {
    taken = choose_new("");
  }
  else if (what.rfind("template:", 0) == 0) {
    const std::string id = what.substr(9);
    if (std::find(content.templates.begin(), content.templates.end(), id) ==
        content.templates.end())
    {
      return "no such template FAIL";
    }
    taken = choose_new(id);
  }
  else if (what.rfind("recent:", 0) == 0) {
    const size_t index = size_t(atoi(what.c_str() + 7));
    if (index >= content.recents.size() || !content.recents[index].exists) {
      return "no such recent file FAIL";
    }
    taken = choose_recent(content.recents[index].path);
  }
  else {
    return "unknown welcome step FAIL";
  }
  return taken ? "chosen" : "a choice was taken already";
}

/** \} */

}  // namespace blender::ed::sharit
