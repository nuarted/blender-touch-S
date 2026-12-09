/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Text Editor (A5): the text region on the shared canvas host, its content the
 * theme's ground, and over it a native text view (the touch keyboard, the system's selection and
 * its find bar) with a line-number gutter. Blender's Text is the source of truth: the view shows
 * its lines, coloured by Blender's own syntax formatter in the theme's syntax colours; every edit
 * in the view is Blender's own text change with a text undo step (`sharit_text_model.cc`), and
 * the view's selection is Blender's cursor and selection, so Blender's operators (run script,
 * comment, indent, the header's menus) act on it. Changes made elsewhere (Python, undo, another
 * editor on the same Text) come back by a content stamp at the next region draw. The view's own
 * undo is off: undo and redo are Blender's.
 * Development switch `sharit_text_` (off by default), Touch only; `sharit_text_log_` logs.
 */

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#include <chrono>
#include <fstream>
#include <functional>
#include <memory>
#include <string>

#include "BKE_context.hh"

#include "BLI_string.hh"
#include "BLI_string_utf8.hh"

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_text_types.h"
#include "DNA_userdef_types.h"

#include "ED_screen.hh"
#include "ED_sharit_frame.hh"
#include "ED_sharit_text.hh"

#include "GPU_framebuffer.hh"

#include "UI_interface.hh"
#include "UI_resources.hh"

#include "WM_api.hh"

#include "BLI_sharit_dev_switch.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh" /* next_turn, documents_dir. */
#include "../node/sharit_node_intern.hh" /* find_region. */
#include "text_format.hh" /* (The colours trace: ED_text_format_get.) */
#include "sharit_text_intern.hh"


using namespace blender;
using namespace blender::ed::sharit;

/* -------------------------------------------------------------------- */
/** \name The view
 * \{ */

/** Undo stays Blender's: the view registers none of its own. */
@interface SHTextNoUndoManager : NSUndoManager
@end
@implementation SHTextNoUndoManager
- (instancetype)init
{
  self = [super init];
  if (self) {
    [self disableUndoRegistration];
  }
  return self;
}
@end

namespace blender::ed::sharit {
struct TextShared;
namespace {
/* (Defined further down, in this file's own namespace: the key commands call it.) */
void text_run_binding(const std::shared_ptr<TextShared> &shared, const std::string &keymap, int item_id, const std::string &idname);
}  // namespace
}  // namespace blender::ed::sharit

/** The text view: its undo off (Blender's), and Blender's Text Editor keymap offered to a hardware
 * keyboard as key commands that run Blender's operators (the system keeps its own text keys). */
@interface SHTextTextView : UITextView {
 @public
  std::shared_ptr<blender::ed::sharit::TextShared> shared;
}
@property(nonatomic, strong) SHTextNoUndoManager *noUndo;
@property(nonatomic, strong) NSArray<UIKeyCommand *> *blenderKeys;
@end
@implementation SHTextTextView
- (NSUndoManager *)undoManager
{
  if (_noUndo == nil) {
    _noUndo = [[SHTextNoUndoManager alloc] init];
  }
  return _noUndo;
}

static NSString *sh_key_input(const std::string &input)
{
  if (input == "UP") return UIKeyInputUpArrow;
  if (input == "DOWN") return UIKeyInputDownArrow;
  if (input == "LEFT") return UIKeyInputLeftArrow;
  if (input == "RIGHT") return UIKeyInputRightArrow;
  if (input == "HOME") return UIKeyInputHome;
  if (input == "END") return UIKeyInputEnd;
  if (input == "PGUP") return UIKeyInputPageUp;
  if (input == "PGDN") return UIKeyInputPageDown;
  if (input == "ESC") return UIKeyInputEscape;
  if (input == "DEL") return UIKeyInputDelete;
  if (input.size() > 1 && input[0] == 'F') {
    static NSString *const fkeys[] = {UIKeyInputF1, UIKeyInputF2, UIKeyInputF3, UIKeyInputF4, UIKeyInputF5, UIKeyInputF6,
                                      UIKeyInputF7, UIKeyInputF8, UIKeyInputF9, UIKeyInputF10, UIKeyInputF11, UIKeyInputF12};
    const int n = std::atoi(input.c_str() + 1);
    return (n >= 1 && n <= 12) ? fkeys[n - 1] : nil;
  }
  return @(input.c_str());
}

/** Built once from Blender's keymaps (the user's own edits included). */
- (NSArray<UIKeyCommand *> *)keyCommands
{
  if (_blenderKeys == nil) {
    NSMutableArray<UIKeyCommand *> *keys = [NSMutableArray array];
    for (const blender::ed::sharit::TextKeyBinding &b : blender::ed::sharit::text_key_bindings()) {
      NSString *input = sh_key_input(b.input);
      if (input == nil) {
        continue;
      }
      UIKeyModifierFlags flags = 0;
      flags |= b.shift ? UIKeyModifierShift : 0;
      flags |= b.ctrl ? UIKeyModifierControl : 0;
      flags |= b.alt ? UIKeyModifierAlternate : 0;
      flags |= b.oskey ? UIKeyModifierCommand : 0;
      UIKeyCommand *k = [UIKeyCommand commandWithTitle:@(b.idname.c_str())
                                                 image:nil
                                                action:@selector(sh_runKey:)
                                                 input:input
                                         modifierFlags:flags
                                          propertyList:@{@"km" : @(b.keymap.c_str()), @"id" : @(b.item_id),
                                                         @"op" : @(b.idname.c_str())}];
      k.wantsPriorityOverSystemBehavior = YES;
      [keys addObject:k];
    }
    _blenderKeys = keys;
  }
  return _blenderKeys;
}

- (void)sh_runKey:(UIKeyCommand *)command
{
  NSDictionary *p = command.propertyList;
  blender::ed::sharit::text_run_binding(shared, [p[@"km"] UTF8String], [p[@"id"] intValue], [p[@"op"] UTF8String]);
}
@end

/** The line numbers beside the text, at each logical line's first fragment. */
@interface SHTextGutter : UIView
@property(nonatomic, weak) UITextView *textView;
@property(nonatomic, strong) UIFont *font;
@property(nonatomic, strong) UIColor *numberColor;
@property(nonatomic) NSInteger currentLine;
@end

@implementation SHTextGutter
- (void)drawRect:(CGRect)rect
{
  UITextView *tv = self.textView;
  if (tv == nil) {
    return;
  }
  NSLayoutManager *lm = tv.layoutManager;
  NSString *text = tv.text ?: @"";
  const CGFloat offset_y = tv.contentOffset.y - tv.textContainerInset.top;
  NSDictionary *attrs = @{NSFontAttributeName : self.font ?: [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular],
                          NSForegroundColorAttributeName : self.numberColor ?: UIColor.secondaryLabelColor};
  NSUInteger index = 0, line = 0;
  const NSUInteger length = text.length;
  while (index <= length) {
    const NSUInteger glyph = length > 0 ? [lm glyphIndexForCharacterAtIndex:MIN(index, length - 1)] : 0;
    CGRect frag = length > 0 ? [lm lineFragmentRectForGlyphAtIndex:glyph effectiveRange:nil] :
                               CGRectMake(0, 0, 10, self.font.lineHeight);
    if (index == length && length > 0 && [text characterAtIndex:length - 1] != '\n') {
      break;
    }
    if (index == length && length > 0) {
      frag = lm.extraLineFragmentRect;
    }
    const CGFloat y = frag.origin.y - offset_y;
    if (y > self.bounds.size.height) {
      break;
    }
    if (y + frag.size.height >= 0.0) {
      NSString *number = [NSString stringWithFormat:@"%lu", (unsigned long)(line + 1)];
      const CGSize size = [number sizeWithAttributes:attrs];
      [number drawAtPoint:CGPointMake(self.bounds.size.width - size.width - 8.0, y) withAttributes:attrs];
    }
    const NSRange next = [text rangeOfString:@"\n" options:0 range:NSMakeRange(index, length - index)];
    if (next.location == NSNotFound) {
      break;
    }
    index = next.location + 1;
    line++;
  }
}
@end

namespace blender::ed::sharit {

/** What the region's drawer and the view share. */
struct TextShared {
  __strong UIView *view = nil;
  __strong SHTextTextView *text_view = nil;
  __strong SHTextGutter *gutter = nil;
  const ARegion *region = nullptr;
  /** The stamp of the Text as the view shows it (its own edits included). */
  uint64_t shown_stamp = 0;
  /** While the view is being given Blender's text (its delegate calls are then not edits). */
  bool applying = false;
  /** The view's edits not yet applied to Blender's Text (on the next turn): the view's text is
   * ahead of Blender's then, and a draw must not give it Blender's (it would undo the typing). */
  int pending_edits = 0;
  /** What the view shows: the Text's quick stamp, and the settings it was styled with. */
  TextQuickStamp shown_quick;
  bool has_quick = false;
  std::string settings_key;
  /** Development: the last suggestions shown, and their menu (the checks pick from it). */
  __strong NSArray<NSString *> *last_suggestions = nil;
  __strong UIAlertController *suggestion_menu = nil;
};

}  // namespace blender::ed::sharit

@interface SHTextDelegate : NSObject <UITextViewDelegate> {
 @public
  std::shared_ptr<blender::ed::sharit::TextShared> shared;
}
@end

/** Lines and columns of a UTF-16 position in `text`, as Blender's `txt_sel_set` takes them:
 * columns in characters (code points), which it turns into bytes itself
 * (`BLI_str_utf8_offset_from_index`). Bytes here put every column after an é, 中 or 😀 too far
 * right (the A5 land's third try, 11-25). */
static void sh_text_line_col(NSString *text, const NSUInteger location, int &r_line, int &r_col)
{
  const NSUInteger at = MIN(location, text.length);
  NSString *before = [text substringToIndex:at];
  const NSRange last = [before rangeOfString:@"\n" options:NSBackwardsSearch];
  NSString *line_part = last.location == NSNotFound ? before : [before substringFromIndex:last.location + 1];
  r_line = int([[before componentsSeparatedByString:@"\n"] count]) - 1;
  const char *utf8 = line_part.UTF8String ?: "";
  r_col = int(BLI_strlen_utf8(utf8));
}

@implementation SHTextDelegate

- (BOOL)textView:(UITextView *)textView shouldChangeTextInRange:(NSRange)range replacementText:(NSString *)replacement
{
  if (shared->applying) {
    return YES;
  }
  int l0, c0, l1, c1;
  sh_text_line_col(textView.text ?: @"", range.location, l0, c0);
  sh_text_line_col(textView.text ?: @"", range.location + range.length, l1, c1);
  const std::string text_in = replacement.UTF8String ?: "";
  const ARegion *region_ptr = shared->region;
  std::shared_ptr<TextShared> keep = shared;
  keep->pending_edits++;
  next_turn([region_ptr, keep, l0, c0, l1, c1, text_in](bContext *C) {
    keep->pending_edits = std::max(0, keep->pending_edits - 1);
    wmWindow *win = nullptr;
    ScrArea *area = nullptr;
    if (!node::find_region(region_ptr, &win, &area) || area->spacetype != SPACE_TEXT) {
      return;
    }
    SpaceText *st = area->spacedata.first_as<SpaceText>();
    if (st == nullptr || st->text == nullptr) {
      return;
    }
    wmWindow *prev_win = CTX_wm_window(C);
    ScrArea *prev_area = CTX_wm_area(C);
    ARegion *prev_region = CTX_wm_region(C);
    CTX_wm_window_set(C, win);
    CTX_wm_area_set(C, area);
    CTX_wm_region_set(C, const_cast<ARegion *>(region_ptr));
    text_replace(*C, *st->text, l0, c0, l1, c1, text_in);
    /* The view already shows this: no reset from the next draw. */
    keep->shown_quick = text_quick_stamp(*st->text);
    keep->has_quick = true;
    ED_area_tag_redraw(area);
    CTX_wm_window_set(C, prev_win);
    CTX_wm_area_set(C, prev_area);
    CTX_wm_region_set(C, prev_region);
  });
  return YES;
}

- (void)textViewDidChangeSelection:(UITextView *)textView
{
  if (shared->applying) {
    return;
  }
  const NSRange r = textView.selectedRange;
  int l0, c0, l1, c1;
  sh_text_line_col(textView.text ?: @"", r.location, l0, c0);
  sh_text_line_col(textView.text ?: @"", r.location + r.length, l1, c1);
  const ARegion *region_ptr = shared->region;
  next_turn([region_ptr, l0, c0, l1, c1](bContext *C) {
    wmWindow *win = nullptr;
    ScrArea *area = nullptr;
    if (!node::find_region(region_ptr, &win, &area) || area->spacetype != SPACE_TEXT) {
      return;
    }
    SpaceText *st = area->spacedata.first_as<SpaceText>();
    if (st == nullptr || st->text == nullptr) {
      return;
    }
    /* (Blender's selection runs from the anchor `sel` to the cursor `cur`.) */
    text_select(*C, *st->text, l0, c0, l1, c1);
  });
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
  [shared->gutter setNeedsDisplay];
}

@end

namespace blender::ed::sharit {

namespace {

/** The theme's colour for a `FMT_TYPE_*` character (Blender's `format_draw_color`), read from the
 * theme now active: call it only while the Text Editor's theme is set (in the draw). */
static UIColor *syntax_color_now(const char format)
{
  int id = TH_TEXT;
  switch (format) {
    case '_': id = TH_TEXT; break;
    case '!': id = TH_SYNTAX_S; break;
    case '#': id = TH_SYNTAX_C; break;
    case 'n': id = TH_SYNTAX_N; break;
    case 'l': id = TH_SYNTAX_L; break;
    case 'd': id = TH_SYNTAX_D; break;
    case 'v': id = TH_SYNTAX_V; break;
    case 'r': id = TH_SYNTAX_R; break;
    case 'b': id = TH_SYNTAX_B; break;
    case 'q': id = TH_TEXT; break;
    default: break;
  }
  uchar rgb[3];
  ui::theme::get_color_3ubv(id, rgb);
  return [UIColor colorWithRed:rgb[0] / 255.0 green:rgb[1] / 255.0 blue:rgb[2] / 255.0 alpha:1.0];
}

/** Every format character's colour, read in the draw with the Text Editor's theme set. The view is
 * styled later, on the next run-loop turn, when another editor's theme may be active (its syntax
 * colours then read 0,0,0: the A5 colours case, found by the diagnosis run of 11-25). */
NSDictionary<NSNumber *, UIColor *> *syntax_table()
{
  NSMutableDictionary<NSNumber *, UIColor *> *t = [NSMutableDictionary dictionary];
  for (const char f : {'_', '!', '#', 'n', 'l', 'd', 'v', 'r', 'b', 'q'}) {
    t[@(int(f))] = syntax_color_now(f);
  }
  return t;
}

static UIColor *syntax_color(NSDictionary<NSNumber *, UIColor *> *table, const char format, UIColor *text_color)
{
  return table[@(int(format))] ?: text_color;
}

UIColor *theme_color(const int id)
{
  uchar rgb[3];
  ui::theme::get_color_3ubv(id, rgb);
  return [UIColor colorWithRed:rgb[0] / 255.0 green:rgb[1] / 255.0 blue:rgb[2] / 255.0 alpha:1.0];
}

/** The snapshot as an attributed string (the runs' byte ranges turned into UTF-16 ones). */
NSAttributedString *attributed(const TextSnapshot &snap,
                               UIFont *font,
                               UIColor *text_color,
                               NSDictionary<NSNumber *, UIColor *> *syntax)
{
  NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
  Vector<NSUInteger> line_starts;
  for (int i = 0; i < snap.lines.size(); i++) {
    line_starts.append(out.length);
    NSString *line = [[NSString alloc] initWithBytes:snap.lines[i].data()
                                              length:snap.lines[i].size()
                                            encoding:NSUTF8StringEncoding] ?: @"";
    [out appendAttributedString:[[NSAttributedString alloc] initWithString:line
                                                                attributes:@{NSFontAttributeName : font,
                                                                             NSForegroundColorAttributeName : text_color}]];
    if (i + 1 < snap.lines.size()) {
      [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"
                                                                  attributes:@{NSFontAttributeName : font}]];
    }
  }
  for (const TextRun &run : snap.runs) {
    const std::string &line = snap.lines[run.line];
    if (run.start + run.len > int(line.size())) {
      continue;
    }
    NSString *before = [[NSString alloc] initWithBytes:line.data() length:run.start encoding:NSUTF8StringEncoding] ?: @"";
    NSString *part = [[NSString alloc] initWithBytes:line.data() + run.start length:run.len encoding:NSUTF8StringEncoding] ?: @"";
    const NSRange r = NSMakeRange(line_starts[run.line] + before.length, part.length);
    if (NSMaxRange(r) <= out.length) {
      [out addAttribute:NSForegroundColorAttributeName value:syntax_color(syntax, run.format, text_color) range:r];
    }
  }
  return out;
}

/** The UTF-16 position of Blender's line/column (bytes) in the snapshot's text. */
NSUInteger position_of(const TextSnapshot &snap, const int line, const int col)
{
  NSUInteger pos = 0;
  for (int i = 0; i < snap.lines.size() && i < line; i++) {
    NSString *l = [[NSString alloc] initWithBytes:snap.lines[i].data() length:snap.lines[i].size() encoding:NSUTF8StringEncoding] ?: @"";
    pos += l.length + 1;
  }
  if (line < snap.lines.size()) {
    const std::string &l = snap.lines[line];
    const int c = std::min(col, int(l.size()));
    NSString *part = [[NSString alloc] initWithBytes:l.data() length:c encoding:NSUTF8StringEncoding] ?: @"";
    pos += part.length;
  }
  return pos;
}

void dev_log(const std::string &line)
{
  if (!SHARIT_DEV_SWITCH("sharit_text_log_")) {
    return;
  }
  std::ofstream(documents_dir() + "/run/sharit_text.txt", std::ios::app) << line << "\n";
}

/** Development (`sharit_text_log_`; the device checks, which can't use the keyboard): a request
 * in Documents/sharit_text_request, "tag|step", answered in run/sharit_text_answer.txt as
 * "tag step: ...". Steps: "type:<text>" (typed into the view, as the keyboard does: the view's
 * edit path), "select:<location>,<length>" (UTF-16, as a finger's selection), "read" (the view's
 * text with "\n" for line breaks, its selection, and "color@<location>" the foreground there). */
void in_region(const ARegion *region_ptr, std::function<void(bContext &, SpaceText &)> fn);

void dev_requests(const std::shared_ptr<TextShared> &shared)
{
  if (!SHARIT_DEV_SWITCH("sharit_text_log_")) {
    return;
  }
  const std::string path = documents_dir() + "/sharit_text_request";
  NSString *req = [NSString stringWithContentsOfFile:@(path.c_str()) encoding:NSUTF8StringEncoding error:nil];
  if (req == nil) {
    return;
  }
  [[NSFileManager defaultManager] removeItemAtPath:@(path.c_str()) error:nil];
  const NSRange bar = [req rangeOfString:@"|"];
  NSString *tag = bar.location == NSNotFound ? @"" : [req substringToIndex:bar.location];
  NSString *step = bar.location == NSNotFound ? req : [req substringFromIndex:bar.location + 1];
  UITextView *tv = shared->text_view;
  NSString *answer = @"no view";
  if (tv != nil) {
    if ([step hasPrefix:@"type:"]) {
      NSString *typed = [[step substringFromIndex:5] stringByReplacingOccurrencesOfString:@"\\n" withString:@"\n"];
      /* As the keyboard does it: the delegate asked first (the edit queued for Blender's Text),
       * then the view's own change, then its selection. A programmatic insertText: alone skips
       * the delegate, so Blender's Text would not get it (the A5 land's first try, 11-25). */
      if ([tv.delegate textView:tv shouldChangeTextInRange:tv.selectedRange replacementText:typed]) {
        shared->applying = true;
        [tv insertText:typed];
        shared->applying = false;
        [tv.delegate textViewDidChangeSelection:tv];
      }
      answer = @"typed";
    }
    else if ([step hasPrefix:@"select:"]) {
      NSArray<NSString *> *parts = [[step substringFromIndex:7] componentsSeparatedByString:@","];
      if (parts.count == 2) {
        tv.selectedRange = NSMakeRange(NSUInteger(parts[0].integerValue), NSUInteger(parts[1].integerValue));
        [tv.delegate textViewDidChangeSelection:tv];
        answer = @"selected";
      }
    }
    else if ([step hasPrefix:@"key:"]) {
      /* As the key's command: the binding with this operator. */
      NSString *op = [step substringFromIndex:4];
      answer = @"no such key";
      for (UIKeyCommand *k in [(SHTextTextView *)tv keyCommands]) {
        if ([k.propertyList[@"op"] isEqualToString:op]) {
          [(SHTextTextView *)tv sh_runKey:k];
          answer = [NSString stringWithFormat:@"ran %@ (input '%@', modifiers %ld)", op, k.input, (long)k.modifierFlags];
          break;
        }
      }
    }
    else if ([step isEqualToString:@"complete"]) {
      /* The bar's Autocomplete button. */
      text_run_binding(shared, "", 0, "TEXT_OT_autocomplete");
      answer = @"complete";
    }
    else if ([step hasPrefix:@"suggestions"]) {
      answer = [NSString stringWithFormat:@"suggestions %@", [shared->last_suggestions componentsJoinedByString:@";"] ?: @""];
    }
    else if ([step hasPrefix:@"pick:"]) {
      NSString *name = [step substringFromIndex:5];
      const std::string picked = name.UTF8String ?: "";
      [shared->suggestion_menu dismissViewControllerAnimated:NO completion:nil];
      in_region(shared->region, [picked](bContext &C, SpaceText &st) {
        text_autocomplete_apply(C, *st.text, picked);
      });
      answer = @"picked";
    }
    else if ([step hasPrefix:@"read"]) {
      NSString *text = [tv.text stringByReplacingOccurrencesOfString:@"\n" withString:@"\\n"];
      NSMutableString *colors = [NSMutableString string];
      NSArray<NSString *> *locs = [step hasPrefix:@"read:"] ? [[step substringFromIndex:5] componentsSeparatedByString:@","] : @[];
      for (NSString *loc in locs) {
        const NSUInteger at = NSUInteger(loc.integerValue);
        if (at < tv.textStorage.length) {
          UIColor *c = [tv.textStorage attribute:NSForegroundColorAttributeName atIndex:at effectiveRange:nil];
          CGFloat r = 0, g = 0, b = 0, a = 0;
          [c getRed:&r green:&g blue:&b alpha:&a];
          [colors appendFormat:@" color@%lu=%d,%d,%d", (unsigned long)at, int(lround(r * 255)), int(lround(g * 255)), int(lround(b * 255))];
        }
      }
      answer = [NSString stringWithFormat:@"text '%@' selection %lu,%lu%@", text,
                                          (unsigned long)tv.selectedRange.location,
                                          (unsigned long)tv.selectedRange.length, colors];
    }
  }
  NSString *line = [NSString stringWithFormat:@"%@ %@: %@\n", tag, step, answer];
  [line writeToFile:@((documents_dir() + "/run/sharit_text_answer.txt").c_str())
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
}

/** Development (`sharit_text_log_`): the draw's time and what it did, one line a draw. */
void timing_log(const std::chrono::steady_clock::time_point t0, const char *path, const int lines)
{
  if (!SHARIT_DEV_SWITCH("sharit_text_log_")) {
    return;
  }
  const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  char line[160];
  SNPRINTF(line, "draw %s: %d lines, %.3f ms", path, lines, ms);
  dev_log(line);
}

void dev_requests(const std::shared_ptr<TextShared> &shared);

/** A draw that changed nothing still answers the device checks' requests. */
void dev_requests_later(const std::shared_ptr<TextShared> &shared)
{
  if (!SHARIT_DEV_SWITCH("sharit_text_log_") || shared->text_view == nil) {
    return;
  }
  std::shared_ptr<TextShared> keep = shared;
  dispatch_async(dispatch_get_main_queue(), ^{
    dev_requests(keep);
  });
}

/** The UTF-16 starts of the view's lines. */
Vector<NSUInteger> line_starts(NSString *text)
{
  Vector<NSUInteger> starts;
  starts.append(0);
  NSUInteger at = 0;
  const NSUInteger length = text.length;
  while (at < length) {
    const NSRange r = [text rangeOfString:@"\n" options:NSLiteralSearch range:NSMakeRange(at, length - at)];
    if (r.location == NSNotFound) {
      break;
    }
    at = r.location + 1;
    starts.append(at);
  }
  return starts;
}

/** The lines `indices` of the view styled again from `changed` (their texts and Blender's runs). */
void restyle_lines(UITextView *tv,
                   const TextSnapshot &changed,
                   const Vector<int> &indices,
                   UIFont *font,
                   UIColor *text_color,
                   NSParagraphStyle *para,
                   NSDictionary<NSNumber *, UIColor *> *syntax)
{
  NSString *text = tv.text ?: @"";
  const Vector<NSUInteger> starts = line_starts(text);
  const NSRange sel = tv.selectedRange;
  [tv.textStorage beginEditing];
  for (int k = 0; k < indices.size(); k++) {
    const int index = indices[k];
    if (index >= starts.size()) {
      continue;
    }
    const NSUInteger start = starts[index];
    const NSUInteger end = index + 1 < starts.size() ? starts[index + 1] - 1 : text.length;
    if (end < start || end > tv.textStorage.length) {
      continue;
    }
    [tv.textStorage setAttributes:@{NSFontAttributeName : font, NSForegroundColorAttributeName : text_color,
                                    NSParagraphStyleAttributeName : para}
                            range:NSMakeRange(start, end - start)];
    const std::string &line = changed.lines[k];
    for (const TextRun &run : changed.runs) {
      if (run.line != k || run.start + run.len > int(line.size())) {
        continue;
      }
      NSString *before = [[NSString alloc] initWithBytes:line.data() length:run.start encoding:NSUTF8StringEncoding] ?: @"";
      NSString *part = [[NSString alloc] initWithBytes:line.data() + run.start length:run.len encoding:NSUTF8StringEncoding] ?: @"";
      const NSRange r = NSMakeRange(start + before.length, part.length);
      if (NSMaxRange(r) <= end) {
        [tv.textStorage addAttribute:NSForegroundColorAttributeName value:syntax_color(syntax, run.format, text_color) range:r];
      }
    }
  }
  [tv.textStorage endEditing];
  tv.selectedRange = sel;
}

/** The view, made once: the text view (every smart typing feature off, for code), its delegate,
 * the gutter, handed to the host. */
void make_view(const std::shared_ptr<TextShared> &keep, ARegion *key)
{
  UIView *view = [[UIView alloc] initWithFrame:CGRectZero];
  view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  SHTextTextView *tv = [[SHTextTextView alloc] initWithFrame:CGRectZero];
  tv.autocorrectionType = UITextAutocorrectionTypeNo;
  tv.autocapitalizationType = UITextAutocapitalizationTypeNone;
  tv.smartQuotesType = UITextSmartQuotesTypeNo;
  tv.smartDashesType = UITextSmartDashesTypeNo;
  tv.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
  tv.spellCheckingType = UITextSpellCheckingTypeNo;
  tv.inlinePredictionType = UITextInlinePredictionTypeNo;
  tv.findInteractionEnabled = YES;
  tv.alwaysBounceVertical = YES;
  tv.accessibilityLabel = @"Text";
  tv->shared = keep;
  SHTextDelegate *delegate = [[SHTextDelegate alloc] init];
  delegate->shared = keep;
  tv.delegate = delegate;
  objc_setAssociatedObject(tv, "sh_delegate", delegate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  SHTextGutter *gutter = [[SHTextGutter alloc] initWithFrame:CGRectZero];
  gutter.backgroundColor = UIColor.clearColor;
  gutter.textView = tv;
  gutter.userInteractionEnabled = NO;
  /* The bar above the touch keyboard: Autocomplete, for a touch-only user (Blender's
   * text.autocomplete, its list shown natively), as the Console's bar has it. */
  UIToolbar *bar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
  std::weak_ptr<TextShared> weak_shared = keep;
  UIBarButtonItem *complete = [[UIBarButtonItem alloc]
      initWithPrimaryAction:[UIAction actionWithTitle:@"Autocomplete"
                                                image:nil
                                           identifier:nil
                                              handler:^(UIAction *) {
                                                if (std::shared_ptr<TextShared> sh = weak_shared.lock()) {
                                                  text_run_binding(sh, "", 0, "TEXT_OT_autocomplete");
                                                }
                                              }]];
  complete.accessibilityIdentifier = @"SHARiTTextAutocomplete";
  bar.items = @[ [UIBarButtonItem flexibleSpaceItem], complete ];
  tv.inputAccessoryView = bar;
  [view addSubview:tv];
  [view addSubview:gutter];
  keep->view = view;
  keep->text_view = tv;
  keep->gutter = gutter;
  canvas::overlay_view_add(*key, (__bridge void *)view);
}

/** Runs `fn` on the next turn in the text region's window, area and region. */
void in_region(const ARegion *region_ptr, std::function<void(bContext &, SpaceText &)> fn)
{
  next_turn([region_ptr, fn](bContext *C) {
    wmWindow *win = nullptr;
    ScrArea *area = nullptr;
    if (!node::find_region(region_ptr, &win, &area) || area->spacetype != SPACE_TEXT) {
      return;
    }
    SpaceText *st = area->spacedata.first_as<SpaceText>();
    if (st == nullptr || st->text == nullptr) {
      return;
    }
    wmWindow *prev_win = CTX_wm_window(C);
    ScrArea *prev_area = CTX_wm_area(C);
    ARegion *prev_region = CTX_wm_region(C);
    CTX_wm_window_set(C, win);
    CTX_wm_area_set(C, area);
    CTX_wm_region_set(C, const_cast<ARegion *>(region_ptr));
    fn(*C, *st);
    ED_area_tag_redraw(area);
    CTX_wm_window_set(C, prev_win);
    CTX_wm_area_set(C, prev_area);
    CTX_wm_region_set(C, prev_region);
  });
}

/** Blender's suggestions as a native menu at the caret; a pick completes the identifier. */
void show_suggestions(const std::shared_ptr<TextShared> &shared, const Vector<std::string> &names)
{
  NSMutableArray<NSString *> *list = [NSMutableArray array];
  for (const std::string &n : names) {
    [list addObject:@(n.c_str())];
  }
  shared->last_suggestions = list;
  std::shared_ptr<TextShared> keep = shared;
  dispatch_async(dispatch_get_main_queue(), ^{
    UITextView *tv = keep->text_view;
    UIViewController *vc = tv.window.rootViewController;
    while (vc.presentedViewController != nil) {
      vc = vc.presentedViewController;
    }
    if (tv == nil || vc == nil) {
      return;
    }
    UIAlertController *menu = [UIAlertController alertControllerWithTitle:nil
                                                                  message:nil
                                                           preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSString *name in list) {
      [menu addAction:[UIAlertAction actionWithTitle:name
                                               style:UIAlertActionStyleDefault
                                             handler:^(UIAlertAction *) {
                                               const std::string picked = name.UTF8String ?: "";
                                               in_region(keep->region, [picked](bContext &C, SpaceText &st) {
                                                 text_autocomplete_apply(C, *st.text, picked);
                                               });
                                             }]];
    }
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    menu.popoverPresentationController.sourceView = tv;
    menu.popoverPresentationController.sourceRect = [tv caretRectForPosition:tv.selectedTextRange.end];
    keep->suggestion_menu = menu;
    [vc presentViewController:menu animated:YES completion:nil];
  });
}

void text_run_binding(const std::shared_ptr<TextShared> &shared,
                      const std::string &keymap,
                      const int item_id,
                      const std::string &idname)
{
  if (!shared) {
    return;
  }
  std::shared_ptr<TextShared> keep = shared;
  in_region(shared->region, [keep, keymap, item_id, idname](bContext &C, SpaceText & /*st*/) {
    if (idname == "TEXT_OT_autocomplete" || idname == "TEXT_OT_indent_or_autocomplete") {
      /* Blender's operator runs and decides; when it opens Blender's suggestion list, that list
       * shows as a native menu (its own is closed). */
      Vector<std::string> names;
      std::string prefix;
      bool completed = false;
      if (text_autocomplete_list(C, names, prefix, completed, idname.c_str()) && !completed) {
        show_suggestions(keep, names);
      }
      return;
    }
    text_key_run(C, keymap, item_id);
  });
}

class TextDrawer final : public canvas::ContentDrawer {
 public:
  std::shared_ptr<TextShared> shared;

  ~TextDrawer() override
  {
    UIView *view = shared ? shared->view : nil;
    if (view != nil) {
      dispatch_async(dispatch_get_main_queue(), ^{
        [view removeFromSuperview];
      });
    }
  }

  /** The theme's ground; then, only when something changed: the view given Blender's text (changed
   * elsewhere), or the lines Blender's formatter styled again (an edit), or everything restyled (a
   * setting or the theme). A draw with nothing changed walks the line list once (the quick stamp)
   * and touches no text: a 5,000-line text stays cheap to scroll and edit. */
  void draw(const bContext &C, const ARegion &region, const canvas::DrawInfo &info) override
  {
    const auto t0 = std::chrono::steady_clock::now();
    ui::theme::theme_set(SPACE_TEXT, RGN_TYPE_WINDOW);
    /* The syntax colours now, while the Text Editor's theme is set (the view is styled later). */
    NSDictionary<NSNumber *, UIColor *> *syntax = syntax_table();
    float back[4];
    ui::theme::get_color_4fv(TH_BACK, back);
    GPU_framebuffer_clear_color(GPU_framebuffer_active_get(), double4(back[0], back[1], back[2], 1.0));
    SpaceText *st = CTX_wm_space_text(&C);
    if (st == nullptr || st->text == nullptr || !shared) {
      return;
    }
    shared->region = &region;
    Text &text = *st->text;
    const float point_px = info.point_px > 0.0f ? info.point_px : 2.0f;
    const CGFloat font_pt = CGFloat(std::max(8.0f, float(st->line_height) * UI_SCALE_FAC / point_px));
    const bool numbers = st->showlinenrs;
    const bool wrap = st->wordwrap;
    const int tab = std::max(1, int(st->tabnumber));
    uchar th_back[3], th_text[3], th_b[3];
    ui::theme::get_color_3ubv(TH_BACK, th_back);
    ui::theme::get_color_3ubv(TH_TEXT, th_text);
    ui::theme::get_color_3ubv(TH_SYNTAX_B, th_b);
    char key_buf[160];
    SNPRINTF(key_buf, "%.2f %d %d %d %d %d,%d,%d %d,%d,%d %d,%d,%d", double(font_pt), int(numbers),
             int(wrap), tab, int(st->showsyntax), th_back[0], th_back[1], th_back[2], th_text[0],
             th_text[1], th_text[2], th_b[0], th_b[1], th_b[2]);
    const std::string settings_key = key_buf;
    const TextQuickStamp quick = text_quick_stamp(text);
    const bool full = !shared->has_quick || !(quick == shared->shown_quick) ||
                      settings_key != shared->settings_key;
    if (SHARIT_DEV_SWITCH("sharit_text_diag_")) {
      /* Diagnosis (A5's colours, 11-25): every draw's decision and why. */
      dev_log(std::string("decide: ") + (full ? "full" : "not full") + ", has_quick " +
              std::to_string(int(shared->has_quick)) + ", stamp changed " +
              std::to_string(int(!(quick == shared->shown_quick))) + ", settings changed " +
              std::to_string(int(settings_key != shared->settings_key)) + ", pending " +
              std::to_string(shared->pending_edits) + ", lines " + std::to_string(quick.lines) +
              ", showsyntax " + std::to_string(int(st->showsyntax)));
    }
    auto snap = std::make_shared<TextSnapshot>();
    auto lines = std::make_shared<Vector<int>>();
    const char *path = "nothing";
    if (full) {
      text_read(st, text, st->showsyntax, *snap);
      path = "full";
      {
        /* Trace (the A5 colours case, 11-25): the formatter's result on a full read. */
        std::string runs;
        for (int r = 0; r < std::min<int>(int(snap->runs.size()), 6); r++) {
          const TextRun &run = snap->runs[r];
          runs += " " + std::to_string(run.line) + ":" + std::to_string(run.start) + "+" + std::to_string(run.len) +
                  "=" + std::string(1, char(run.format));
        }
        dev_log("full read: showsyntax " + std::to_string(int(st->showsyntax)) + ", format " +
                (ED_text_format_get(&text) ? "yes" : "none") + ", " + std::to_string(snap->runs.size()) + " runs:" + runs);
      }
    }
    else {
      text_format_missing(st, text, *snap, *lines);
      if (lines->is_empty()) {
        shared->region = &region;
        dev_requests_later(shared);
        timing_log(t0, "nothing", 0);
        return;
      }
      path = "lines";
    }
    shared->has_quick = true;
    shared->shown_quick = quick;
    shared->settings_key = settings_key;
    UIColor *back_color = theme_color(TH_BACK);
    UIColor *text_color = theme_color(TH_TEXT);
    UIColor *number_color = theme_color(TH_GRID);
    std::shared_ptr<TextShared> keep = shared;
    ARegion *key = const_cast<ARegion *>(&region);
    timing_log(t0, path, int(full ? snap->lines.size() : lines->size()));
    dispatch_async(dispatch_get_main_queue(), ^{
      if (keep->view == nil) {
        make_view(keep, key);
      }
      SHTextTextView *tv = keep->text_view;
      UIFont *font = [UIFont monospacedSystemFontOfSize:font_pt weight:UIFontWeightRegular];
      NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
      para.defaultTabInterval = [@" " sizeWithAttributes:@{NSFontAttributeName : font}].width * tab;
      para.tabStops = @[];
      keep->applying = true;
      if (full) {
        const CGFloat gutter_w = numbers ? ceil(font_pt * 0.62 * 5.0) + 16.0 : 0.0;
        UIView *view = keep->view;
        if (view.superview != nil) {
          view.frame = view.superview.bounds;
        }
        keep->gutter.hidden = !numbers;
        keep->gutter.frame = CGRectMake(0, 0, gutter_w, view.bounds.size.height);
        keep->gutter.font = font;
        keep->gutter.numberColor = number_color;
        tv.frame = CGRectMake(gutter_w, 0, MAX(view.bounds.size.width - gutter_w, 0.0), view.bounds.size.height);
        tv.backgroundColor = back_color;
        view.backgroundColor = back_color;
        tv.textContainer.lineBreakMode = wrap ? NSLineBreakByWordWrapping : NSLineBreakByClipping;
        tv.textContainer.widthTracksTextView = wrap;
        if (!wrap) {
          tv.textContainer.size = CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX);
        }
        NSMutableAttributedString *styled = [attributed(*snap, font, text_color, syntax) mutableCopy];
        [styled addAttribute:NSParagraphStyleAttributeName value:para range:NSMakeRange(0, styled.length)];
        const bool diag = SHARIT_DEV_SWITCH("sharit_text_diag_");
        auto colour_at = [&](NSUInteger i) -> std::string {
          if (i >= tv.textStorage.length) {
            return "past end";
          }
          UIColor *c = [tv.textStorage attribute:NSForegroundColorAttributeName atIndex:i effectiveRange:nil];
          CGFloat r = 0, g = 0, b = 0, a = 0;
          const bool rgb = c && [c getRed:&r green:&g blue:&b alpha:&a];
          return c == nil ? "none" : rgb ? std::to_string(lround(r * 255)) + "," + std::to_string(lround(g * 255)) + "," +
                                               std::to_string(lround(b * 255)) :
                                           std::string("no rgb: ") + c.description.UTF8String;
        };
        if (diag) {
          UIColor *s6 = styled.length > 6 ? [styled attribute:NSForegroundColorAttributeName atIndex:6 effectiveRange:nil] : nil;
          dev_log(std::string("update: ") + std::to_string(snap->runs.size()) + " runs, pending " +
                  std::to_string(keep->pending_edits) + ", same text " +
                  std::to_string(int([tv.text isEqualToString:styled.string])) + ", styled colour@6 " +
                  (s6 ? s6.description.UTF8String : "none"));
        }
        if (keep->pending_edits > 0) {
          /* The view is ahead of Blender (its edit is applied on the next turn): leave it. */
          if (diag) {
            dev_log("update: skipped (pending edits)");
          }
        }
        else if (![tv.text isEqualToString:styled.string]) {
          /* Changed elsewhere: Blender's text and selection, the scroll kept. */
          const CGPoint offset = tv.contentOffset;
          tv.attributedText = styled;
          if (tv.textStorage.length > 0) {
            /* Trace (the A5 colours case): what the view holds at its start after the update. */
            UIColor *c0 = [tv.textStorage attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:nil];
            dev_log(std::string("view set: ") + std::to_string(snap->runs.size()) + " runs, colour@0 " +
                    (c0 ? c0.description.UTF8String : "none"));
          }
          if (diag) {
            dev_log("update: text set; view colour@0 " + colour_at(0) + ", @6 " + colour_at(6));
          }
          const NSUInteger a = position_of(*snap, snap->selection.sel_line, snap->selection.sel_col);
          const NSUInteger b = position_of(*snap, snap->selection.cur_line, snap->selection.cur_col);
          tv.selectedRange = NSMakeRange(MIN(a, b), (a > b ? a - b : b - a));
          tv.contentOffset = offset;
        }
        else {
          /* The same text: the colours and the settings only. */
          const NSRange sel = tv.selectedRange;
          [tv.textStorage beginEditing];
          [styled enumerateAttributesInRange:NSMakeRange(0, styled.length)
                                     options:0
                                  usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attrs, NSRange r, BOOL *) {
                                    [tv.textStorage setAttributes:attrs range:r];
                                  }];
          [tv.textStorage endEditing];
          tv.selectedRange = sel;
          if (diag) {
            dev_log("update: same text, colours set; view colour@0 " + colour_at(0) + ", @6 " + colour_at(6));
          }
        }
      }
      else if (keep->pending_edits == 0) {
        /* Only the lines Blender's formatter styled again. */
        restyle_lines(tv, *snap, *lines, font, text_color, para, syntax);
      }
      tv.typingAttributes = @{NSFontAttributeName : font, NSForegroundColorAttributeName : text_color,
                              NSParagraphStyleAttributeName : para};
      keep->applying = false;
      [keep->gutter setNeedsDisplay];
      dev_requests(keep);
    });
  }
};

std::unique_ptr<canvas::CanvasClient> make_client(ScrArea & /*area*/, ARegion & /*region*/)
{
  auto client = std::make_unique<canvas::CanvasClient>();
  client->accessibility_name = "Text Editor";
  auto drawer = std::make_unique<TextDrawer>();
  drawer->shared = std::make_shared<TextShared>();
  client->drawer = std::move(drawer);
  /* (No adapter or gestures: the text view takes its own touches, scroll included.) */
  return client;
}

}  // namespace

bool text_region_native(const bContext *C, const ARegion *region)
{
  if (C == nullptr || region == nullptr || region->regiontype != RGN_TYPE_WINDOW) {
    return false;
  }
  const SpaceText *st = CTX_wm_space_text(C);
  const bool on = st != nullptr && st->text != nullptr && SHARIT_DEV_SWITCH("sharit_text_") &&
                  U.interface_style.style == USER_INTERFACE_STYLE_TOUCH && frame_active();
  static bool hosted = false;
  if (on) {
    hosted = true;
    return true;
  }
  if (hosted) {
    hosted = false;
    canvas::region_draw(*C, *const_cast<ARegion *>(region), false, make_client);
  }
  return false;
}

bool text_region_draw(const bContext *C, ARegion *region)
{
  return canvas::region_draw(*C, *region, true, make_client);
}

}  // namespace blender::ed::sharit

/** \} */
