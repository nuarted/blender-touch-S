/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Python Console (A6): the console region on the shared canvas host, its content
 * the theme's ground, and over it a native console: the scrollback (Blender's, each line in the
 * theme's colour for its kind: output, input, info, error), selectable for copying, and under it
 * Blender's prompt with an input line (the touch keyboard, every smart typing feature off, a bar
 * over the keyboard with history and autocomplete). Blender stays the source of truth: the input
 * line is Blender's current console line (`SpaceConsole.history`'s last, set through RNA before any
 * of Blender's console operators runs), Return runs Blender's own `console.execute`, the history
 * keys run `console.history_cycle`, autocomplete runs `console.autocomplete`, and the line is read
 * back afterwards; a hardware keyboard gets the Console keymap's other keys as key commands
 * running Blender's operators. Development switch `sharit_console_` (off by default), Touch only;
 * `sharit_console_log_` for the checks.
 */

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "BKE_context.hh"

#include "BLI_listbase_iterator.hh"

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "ED_screen.hh"
#include "ED_sharit_console.hh"
#include "ED_sharit_frame.hh"

#include "GPU_framebuffer.hh"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "UI_interface.hh"
#include "UI_resources.hh"

#include "WM_api.hh"

#include "BLI_sharit_dev_switch.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh" /* next_turn, documents_dir. */
#include "../node/sharit_node_intern.hh" /* find_region. */


using namespace blender;
using namespace blender::ed::sharit;

namespace blender::ed::sharit {

struct ConsoleRow {
  std::string text;
  int type = 0;
};

/** What the region's drawer and the view share. */
struct ConsoleShared {
  __strong UIView *view = nil;
  __strong UITextView *scrollback = nil;
  __strong UITextField *input = nil;
  __strong UILabel *prompt = nil;
  __strong id delegate = nil;
  const ARegion *region = nullptr;
  uint64_t shown_stamp = 0;
  bool has_stamp = false;
  /** The current line as Blender has it, last read (the input shows it when it changes). */
  std::string shown_line;
  /** While a line written to Blender is not yet read back (the input is ahead). */
  int pending = 0;
};

namespace {

void in_region(const ARegion *region_ptr, std::function<void(bContext &, SpaceConsole &)> fn)
{
  next_turn([region_ptr, fn](bContext *C) {
    wmWindow *win = nullptr;
    ScrArea *area = nullptr;
    if (!node::find_region(region_ptr, &win, &area) || area->spacetype != SPACE_CONSOLE) {
      return;
    }
    SpaceConsole *sc = area->spacedata.first_as<SpaceConsole>();
    if (sc == nullptr) {
      return;
    }
    wmWindow *prev_win = CTX_wm_window(C);
    ScrArea *prev_area = CTX_wm_area(C);
    ARegion *prev_region = CTX_wm_region(C);
    CTX_wm_window_set(C, win);
    CTX_wm_area_set(C, area);
    CTX_wm_region_set(C, const_cast<ARegion *>(region_ptr));
    fn(*C, *sc);
    ED_area_tag_redraw(area);
    CTX_wm_window_set(C, prev_win);
    CTX_wm_area_set(C, prev_area);
    CTX_wm_region_set(C, prev_region);
  });
}

/** Blender's current console line set to `text` through RNA (`ConsoleLine.body`), its cursor at
 * code point `cursor` (RNA's `current_character`, which Blender turns into the line's UTF-8 byte
 * offset), as Blender's console operators find it. */
void line_set(SpaceConsole &sc, const std::string &text, const int cursor)
{
  ConsoleLine *cl = sc.history.last();
  if (cl == nullptr) {
    return;
  }
  PointerRNA ptr = RNA_pointer_create_discrete(nullptr, RNA_ConsoleLine, cl);
  RNA_string_set(&ptr, "body", text.c_str());
  RNA_int_set(&ptr, "current_character", cursor);
}

/** The code point index of a UTF-16 position in `text` (a surrogate pair is one code point). */
int code_points(NSString *text, const NSUInteger utf16)
{
  NSString *before = [text substringToIndex:MIN(utf16, text.length)];
  return int([before lengthOfBytesUsingEncoding:NSUTF32LittleEndianStringEncoding] / 4);
}

std::string line_get(const SpaceConsole &sc)
{
  const ConsoleLine *cl = sc.history.last();
  return cl ? std::string(cl->line, size_t(cl->len)) : std::string();
}

/** Blender's cursor in the current line, in bytes (`ConsoleLine::cursor`). */
int line_cursor(const SpaceConsole &sc)
{
  const ConsoleLine *cl = sc.history.last();
  return cl ? cl->cursor : 0;
}

bool run_op(bContext &C, const char *idname, std::function<void(PointerRNA &)> props = nullptr)
{
  wmOperatorType *ot = WM_operatortype_find(idname, false);
  if (ot == nullptr) {
    return false;
  }
  PointerRNA ptr = WM_operator_properties_create_ptr(ot);
  if (props) {
    props(ptr);
  }
  const wmOperatorStatus status = WM_operator_name_call_ptr(
      &C, ot, wm::OpCallContext::InvokeDefault, &ptr, nullptr);
  WM_operator_properties_free(&ptr);
  return (status & OPERATOR_FINISHED) != 0;
}

/** The input written to Blender's current line, then `fn` (Blender's operators), then the line
 * read back into the input on the next draw. */
void with_line(const std::shared_ptr<ConsoleShared> &shared, std::function<void(bContext &, SpaceConsole &)> fn)
{
  NSString *text = shared->input.text ?: @"";
  const std::string line = text.UTF8String ?: "";
  UITextField *input = shared->input;
  const NSUInteger caret = [input offsetFromPosition:input.beginningOfDocument
                                          toPosition:input.selectedTextRange ? input.selectedTextRange.start : input.endOfDocument];
  const int cursor = code_points(text, caret);
  std::shared_ptr<ConsoleShared> keep = shared;
  keep->pending++;
  in_region(shared->region, [keep, line, cursor, fn](bContext &C, SpaceConsole &sc) {
    line_set(sc, line, cursor);
    fn(C, sc);
    keep->pending = std::max(0, keep->pending - 1);
    /* The input shows Blender's line from the next draw on. */
    keep->shown_line = "\x01";
  });
}

int type_color_id(const int type)
{
  switch (type) {
    case CONSOLE_LINE_INPUT: return TH_CONSOLE_INPUT;
    case CONSOLE_LINE_INFO: return TH_CONSOLE_INFO;
    case CONSOLE_LINE_ERROR: return TH_CONSOLE_ERROR;
    default: return TH_CONSOLE_OUTPUT;
  }
}

UIColor *theme_color(const int id)
{
  uchar rgb[3];
  ui::theme::get_color_3ubv(id, rgb);
  return [UIColor colorWithRed:rgb[0] / 255.0 green:rgb[1] / 255.0 blue:rgb[2] / 255.0 alpha:1.0];
}

/** The scrollback and a stamp of it (its line count, last line and length). */
uint64_t read_scrollback(const SpaceConsole &sc, std::vector<ConsoleRow> &r_rows)
{
  r_rows.clear();
  uint64_t h = 1469598103934665603ull;
  for (const ConsoleLine &cl : sc.scrollback) {
    r_rows.push_back({std::string(cl.line, size_t(cl.len)), cl.type});
    h = (h ^ uint64_t(cl.len)) * 1099511628211ull;
    h = (h ^ uint64_t(uintptr_t(&cl))) * 1099511628211ull;
  }
  return h ^ uint64_t(r_rows.size());
}

void dev_requests(const std::shared_ptr<ConsoleShared> &shared);

}  // namespace

}  // namespace blender::ed::sharit

/* -------------------------------------------------------------------- */
/** \name The input line
 * \{ */

@interface SHConsoleInput : UITextField {
 @public
  std::shared_ptr<blender::ed::sharit::ConsoleShared> shared;
}
- (void)execute;
- (void)history:(BOOL)reverse;
- (void)autocomplete;
- (void)indentOrAutocomplete;
@end

@implementation SHConsoleInput

- (void)execute
{
  blender::ed::sharit::with_line(shared, [](blender::bContext &C, blender::SpaceConsole &) {
    blender::ed::sharit::run_op(C, "CONSOLE_OT_execute", [](blender::PointerRNA &p) { RNA_boolean_set(&p, "interactive", true); });
  });
}

- (void)history:(BOOL)reverse
{
  const bool rev = reverse;
  blender::ed::sharit::with_line(shared, [rev](blender::bContext &C, blender::SpaceConsole &) {
    blender::ed::sharit::run_op(C, "CONSOLE_OT_history_cycle", [rev](blender::PointerRNA &p) { RNA_boolean_set(&p, "reverse", rev); });
  });
}

- (void)autocomplete
{
  blender::ed::sharit::with_line(shared, [](blender::bContext &C, blender::SpaceConsole &) {
    blender::ed::sharit::run_op(C, "CONSOLE_OT_autocomplete");
  });
}

/** Tab: Blender's own `console.indent_or_autocomplete` (its keymap's Tab), so whether it indents
 * or completes stays Blender's choice. */
- (void)indentOrAutocomplete
{
  blender::ed::sharit::with_line(shared, [](blender::bContext &C, blender::SpaceConsole &) {
    blender::ed::sharit::run_op(C, "CONSOLE_OT_indent_or_autocomplete");
  });
}

- (void)sh_up { [self history:YES]; }
- (void)sh_down { [self history:NO]; }

/** Up and down are the history and Tab is indent-or-autocomplete (Blender's console keymap);
 * the rest is the system's. (No Ctrl+Space: Blender's console keymap has none, and Blender's
 * screen keymap uses it to maximize the area.) */
- (NSArray<UIKeyCommand *> *)keyCommands
{
  UIKeyCommand *up = [UIKeyCommand keyCommandWithInput:UIKeyInputUpArrow modifierFlags:0 action:@selector(sh_up)];
  UIKeyCommand *down = [UIKeyCommand keyCommandWithInput:UIKeyInputDownArrow modifierFlags:0 action:@selector(sh_down)];
  UIKeyCommand *tab = [UIKeyCommand keyCommandWithInput:@"\t" modifierFlags:0 action:@selector(indentOrAutocomplete)];
  for (UIKeyCommand *k in @[ up, down, tab ]) {
    k.wantsPriorityOverSystemBehavior = YES;
  }
  return @[ up, down, tab ];
}

@end

@interface SHConsoleDelegate : NSObject <UITextFieldDelegate>
@end
@implementation SHConsoleDelegate
- (BOOL)textFieldShouldReturn:(UITextField *)textField
{
  [(SHConsoleInput *)textField execute];
  return NO;
}
@end

/** \} */

namespace blender::ed::sharit {

namespace {

UIView *keyboard_bar(SHConsoleInput *input)
{
  UIToolbar *bar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
  __weak SHConsoleInput *weak = input;
  UIBarButtonItem *up = [[UIBarButtonItem alloc]
      initWithPrimaryAction:[UIAction actionWithTitle:@"Previous Command"
                                                image:[UIImage systemImageNamed:@"chevron.up"]
                                           identifier:nil
                                              handler:^(UIAction *) { [weak history:YES]; }]];
  UIBarButtonItem *down = [[UIBarButtonItem alloc]
      initWithPrimaryAction:[UIAction actionWithTitle:@"Next Command"
                                                image:[UIImage systemImageNamed:@"chevron.down"]
                                           identifier:nil
                                              handler:^(UIAction *) { [weak history:NO]; }]];
  UIBarButtonItem *complete = [[UIBarButtonItem alloc]
      initWithPrimaryAction:[UIAction actionWithTitle:@"Autocomplete"
                                                image:nil
                                           identifier:nil
                                              handler:^(UIAction *) { [weak autocomplete]; }]];
  UIBarButtonItem *flex = [UIBarButtonItem flexibleSpaceItem];
  bar.items = @[ up, down, flex, complete ];
  return bar;
}

void make_view(const std::shared_ptr<ConsoleShared> &keep, ARegion *key)
{
  UIView *view = [[UIView alloc] initWithFrame:CGRectZero];
  view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  UITextView *scroll = [[UITextView alloc] initWithFrame:CGRectZero];
  scroll.editable = NO;
  scroll.selectable = YES;
  scroll.alwaysBounceVertical = YES;
  scroll.accessibilityLabel = @"Console Output";
  UILabel *prompt = [[UILabel alloc] initWithFrame:CGRectZero];
  SHConsoleInput *input = [[SHConsoleInput alloc] initWithFrame:CGRectZero];
  input->shared = keep;
  input.autocorrectionType = UITextAutocorrectionTypeNo;
  input.autocapitalizationType = UITextAutocapitalizationTypeNone;
  input.smartQuotesType = UITextSmartQuotesTypeNo;
  input.smartDashesType = UITextSmartDashesTypeNo;
  input.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
  input.spellCheckingType = UITextSpellCheckingTypeNo;
  input.inlinePredictionType = UITextInlinePredictionTypeNo;
  input.returnKeyType = UIReturnKeyGo;
  input.accessibilityLabel = @"Console Input";
  SHConsoleDelegate *delegate = [[SHConsoleDelegate alloc] init];
  input.delegate = delegate;
  input.inputAccessoryView = keyboard_bar(input);
  [view addSubview:scroll];
  [view addSubview:prompt];
  [view addSubview:input];
  keep->view = view;
  keep->scrollback = scroll;
  keep->input = input;
  keep->prompt = prompt;
  keep->delegate = delegate;
  canvas::overlay_view_add(*key, (__bridge void *)view);
}

/** Development (`sharit_console_log_`; the device checks): Documents/sharit_console_request,
 * "tag|step", answered in run/sharit_console_answer.txt. Steps: "type:<text>" (the input set, as
 * typed), "return", "up", "down", "complete", "read" (the input, the scrollback's last lines and
 * "color@<n>" the colour of the scrollback's nth line from the end). */
void dev_requests(const std::shared_ptr<ConsoleShared> &shared)
{
  if (!SHARIT_DEV_SWITCH("sharit_console_log_")) {
    return;
  }
  const std::string path = documents_dir() + "/sharit_console_request";
  NSString *req = [NSString stringWithContentsOfFile:@(path.c_str()) encoding:NSUTF8StringEncoding error:nil];
  if (req == nil) {
    return;
  }
  [[NSFileManager defaultManager] removeItemAtPath:@(path.c_str()) error:nil];
  const NSRange bar = [req rangeOfString:@"|"];
  NSString *tag = bar.location == NSNotFound ? @"" : [req substringToIndex:bar.location];
  NSString *step = bar.location == NSNotFound ? req : [req substringFromIndex:bar.location + 1];
  SHConsoleInput *input = (SHConsoleInput *)shared->input;
  NSString *answer = @"no view";
  if (input != nil) {
    if ([step hasPrefix:@"type:"]) {
      input.text = [step substringFromIndex:5];
      /* The caret at the end, where typing leaves it (A6's second try: it stayed at 0, so Blender's
       * cursor was at the line's start and Tab indented there). */
      input.selectedTextRange = [input textRangeFromPosition:input.endOfDocument toPosition:input.endOfDocument];
      answer = @"typed";
    }
    else if ([step hasPrefix:@"caret:"]) {
      /* The caret moved inside the input, as a finger does (a UTF-16 position). */
      UITextPosition *at = [input positionFromPosition:input.beginningOfDocument offset:[step substringFromIndex:6].integerValue];
      if (at != nil) {
        input.selectedTextRange = [input textRangeFromPosition:at toPosition:at];
      }
      answer = @"caret set";
    }
    else if ([step hasPrefix:@"insert:"]) {
      /* Typed at the caret, as the keyboard does. */
      [input insertText:[step substringFromIndex:7]];
      answer = @"inserted";
    }
    else if ([step isEqualToString:@"sync"]) {
      /* The input given to Blender's current line (as before any of its operators), no operator. */
      with_line(shared, [](bContext &, SpaceConsole &) {});
      answer = @"synced";
    }
    else if ([step isEqualToString:@"return"]) {
      [input execute];
      answer = @"returned";
    }
    else if ([step isEqualToString:@"up"] || [step isEqualToString:@"down"]) {
      [input history:[step isEqualToString:@"up"]];
      answer = @"cycled";
    }
    else if ([step isEqualToString:@"complete"]) {
      [input autocomplete];
      answer = @"completed";
    }
    else if ([step isEqualToString:@"tab"]) {
      /* Tab, as its key command: Blender's indent_or_autocomplete. */
      [input indentOrAutocomplete];
      answer = @"tab";
    }
    else if ([step hasPrefix:@"read"]) {
      NSArray<NSString *> *lines = [shared->scrollback.text componentsSeparatedByString:@"\n"];
      /* (The scrollback ends with a line break: its empty last piece is not a line. The nth line
       * from the end counts from the last one shown; A6's second try read past it.) */
      if (lines.count > 1 && lines.lastObject.length == 0) {
        lines = [lines subarrayWithRange:NSMakeRange(0, lines.count - 1)];
      }
      NSArray<NSString *> *tail = lines.count > 4 ? [lines subarrayWithRange:NSMakeRange(lines.count - 4, 4)] : lines;
      NSMutableString *colors = [NSMutableString string];
      NSTextStorage *ts = shared->scrollback.textStorage;
      /* Each line's start, to read the colour of the nth line from the end. */
      std::vector<NSUInteger> starts;
      NSUInteger at = 0;
      for (NSString *l in lines) {
        starts.push_back(at);
        at += l.length + 1;
      }
      for (NSUInteger back = 1; back <= 3 && back <= lines.count; back++) {
        const NSUInteger start = starts[lines.count - back];
        if (start < ts.length && lines[lines.count - back].length > 0) {
          UIColor *c = [ts attribute:NSForegroundColorAttributeName atIndex:start effectiveRange:nil];
          CGFloat r = 0, g = 0, b = 0, a = 0;
          [c getRed:&r green:&g blue:&b alpha:&a];
          [colors appendFormat:@" color@%lu=%d,%d,%d", (unsigned long)back, int(lround(r * 255)), int(lround(g * 255)), int(lround(b * 255))];
        }
      }
      answer = [NSString stringWithFormat:@"input '%@' prompt '%@' tail '%@'%@", input.text ?: @"",
                                          shared->prompt.text ?: @"",
                                          [tail componentsJoinedByString:@"\\n"], colors];
    }
  }
  NSString *line = [NSString stringWithFormat:@"%@ %@: %@\n", tag, step, answer];
  [line writeToFile:@((documents_dir() + "/run/sharit_console_answer.txt").c_str())
         atomically:YES
           encoding:NSUTF8StringEncoding
              error:nil];
}

class ConsoleDrawer final : public canvas::ContentDrawer {
 public:
  std::shared_ptr<ConsoleShared> shared;

  ~ConsoleDrawer() override
  {
    UIView *view = shared ? shared->view : nil;
    if (view != nil) {
      dispatch_async(dispatch_get_main_queue(), ^{
        [view removeFromSuperview];
      });
    }
  }

  void draw(const bContext &C, const ARegion &region, const canvas::DrawInfo &info) override
  {
    ui::theme::theme_set(SPACE_CONSOLE, RGN_TYPE_WINDOW);
    float back[4];
    ui::theme::get_color_4fv(TH_BACK, back);
    GPU_framebuffer_clear_color(GPU_framebuffer_active_get(), double4(back[0], back[1], back[2], 1.0));
    SpaceConsole *sc = CTX_wm_space_console(&C);
    if (sc == nullptr || !shared) {
      return;
    }
    if (sc->scrollback.is_empty()) {
      /* Blender's own banner first, as its region draw does. */
      WM_operator_name_call(const_cast<bContext *>(&C), "CONSOLE_OT_banner", wm::OpCallContext::ExecDefault, nullptr, nullptr);
    }
    shared->region = &region;
    auto rows = std::make_shared<std::vector<ConsoleRow>>();
    const uint64_t stamp = read_scrollback(*sc, *rows);
    const std::string line = line_get(*sc);
    const int cursor_bytes = line_cursor(*sc);
    const std::string prompt = sc->prompt;
    const bool scroll_changed = !shared->has_stamp || stamp != shared->shown_stamp;
    const bool line_changed = shared->pending == 0 && line != shared->shown_line;
    std::shared_ptr<ConsoleShared> keep = shared;
    if (!scroll_changed && !line_changed && shared->view != nil) {
      dispatch_async(dispatch_get_main_queue(), ^{
        dev_requests(keep);
      });
      return;
    }
    shared->has_stamp = true;
    shared->shown_stamp = stamp;
    if (line_changed) {
      shared->shown_line = line;
    }
    const float point_px = info.point_px > 0.0f ? info.point_px : 2.0f;
    const CGFloat font_pt = CGFloat(std::max(8.0f, float(sc->line_height) * UI_SCALE_FAC / point_px));
    UIColor *back_c = theme_color(TH_BACK);
    NSMutableDictionary<NSNumber *, UIColor *> *colors = [NSMutableDictionary dictionary];
    for (const int t : {CONSOLE_LINE_OUTPUT, CONSOLE_LINE_INPUT, CONSOLE_LINE_INFO, CONSOLE_LINE_ERROR}) {
      colors[@(t)] = theme_color(type_color_id(t));
    }
    ARegion *key = const_cast<ARegion *>(&region);
    dispatch_async(dispatch_get_main_queue(), ^{
      if (keep->view == nil) {
        make_view(keep, key);
      }
      UIFont *font = [UIFont monospacedSystemFontOfSize:font_pt weight:UIFontWeightRegular];
      UIView *view = keep->view;
      if (view.superview != nil) {
        view.frame = view.superview.bounds;
      }
      const CGFloat line_h = MAX(44.0, ceil(font.lineHeight + 16.0));
      const CGSize size = view.bounds.size;
      keep->scrollback.frame = CGRectMake(0, 0, size.width, MAX(size.height - line_h, 0.0));
      NSString *prompt_s = @(prompt.c_str()) ?: @"";
      const CGFloat prompt_w = ceil([prompt_s sizeWithAttributes:@{NSFontAttributeName : font}].width) + 12.0;
      keep->prompt.frame = CGRectMake(0, size.height - line_h, prompt_w, line_h);
      keep->input.frame = CGRectMake(prompt_w, size.height - line_h, MAX(size.width - prompt_w - 8.0, 0.0), line_h);
      view.backgroundColor = back_c;
      keep->scrollback.backgroundColor = back_c;
      keep->prompt.font = font;
      keep->prompt.textAlignment = NSTextAlignmentRight;
      keep->prompt.textColor = colors[@(CONSOLE_LINE_INPUT)];
      keep->prompt.text = prompt_s;
      keep->input.font = font;
      keep->input.textColor = colors[@(CONSOLE_LINE_INPUT)];
      if (scroll_changed) {
        NSMutableAttributedString *text = [[NSMutableAttributedString alloc] init];
        for (size_t i = 0; i < rows->size(); i++) {
          const ConsoleRow &row = (*rows)[i];
          NSString *s = [NSString stringWithFormat:@"%@%@", @(row.text.c_str()) ?: @"", i + 1 < rows->size() ? @"\n" : @""];
          [text appendAttributedString:[[NSAttributedString alloc] initWithString:s
                                                                       attributes:@{NSFontAttributeName : font,
                                                                                    NSForegroundColorAttributeName : colors[@(row.type)]}]];
        }
        keep->scrollback.attributedText = text;
        /* The newest output in sight, as Blender's console keeps it. */
        if (text.length > 0) {
          [keep->scrollback scrollRangeToVisible:NSMakeRange(text.length - 1, 1)];
        }
      }
      if (line_changed && keep->pending == 0) {
        NSString *ns_line = @(line.c_str()) ?: @"";
        keep->input.text = ns_line;
        /* The caret where Blender's cursor is (its bytes as the input's UTF-16 position). */
        NSString *before = [[NSString alloc] initWithBytes:line.data()
                                                    length:size_t(std::clamp(cursor_bytes, 0, int(line.size())))
                                                  encoding:NSUTF8StringEncoding] ?: @"";
        UITextPosition *at = [keep->input positionFromPosition:keep->input.beginningOfDocument offset:NSInteger(before.length)];
        if (at != nil) {
          keep->input.selectedTextRange = [keep->input textRangeFromPosition:at toPosition:at];
        }
      }
      dev_requests(keep);
    });
  }
};

std::unique_ptr<canvas::CanvasClient> make_client(ScrArea & /*area*/, ARegion & /*region*/)
{
  auto client = std::make_unique<canvas::CanvasClient>();
  client->accessibility_name = "Python Console";
  auto drawer = std::make_unique<ConsoleDrawer>();
  drawer->shared = std::make_shared<ConsoleShared>();
  client->drawer = std::move(drawer);
  return client;
}

}  // namespace

bool console_region_native(const bContext *C, const ARegion *region)
{
  if (C == nullptr || region == nullptr || region->regiontype != RGN_TYPE_WINDOW) {
    return false;
  }
  const bool on = CTX_wm_space_console(C) != nullptr && SHARIT_DEV_SWITCH("sharit_console_") &&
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

bool console_region_draw(const bContext *C, ARegion *region)
{
  return canvas::region_draw(*C, *region, true, make_client);
}

}  // namespace blender::ed::sharit
