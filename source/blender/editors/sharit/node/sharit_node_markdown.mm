/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas, P4: Markdown in a comment node. Blender lays a comment's text out
 * as Markdown (`Layout::label_markdown`: headings, strong and emphasized text, code, lists,
 * quotes, links). The canvas draws no interface of Blender's, so the same text is read by the
 * system's own Markdown reader and drawn by the system's text drawing: a block of styled text in
 * white (it is tinted when drawn, as the canvas' labels are), wrapped to a width.
 *
 * Blender's style is followed where the system has the means: its heading sizes and weights, its
 * list indent, a monospaced font for code. Left out: a quote's bar and a horizontal rule (the
 * system's reader keeps no characters for them).
 * Compiled with ARC.
 */

#import <UIKit/UIKit.h>

#include <algorithm>
#include <cmath>
#include <string>
#include <vector>

#include "BLI_math_vector_types.hh"

#include "sharit_node_intern.hh"

namespace blender::ed::sharit::node {

namespace {

/** Blender's heading styles (`md_style::headers`): the size against the text's, the weight. */
struct HeaderStyle {
  CGFloat size_factor;
  UIFontWeight weight;
  CGFloat margin_top;
};

HeaderStyle header_style(const NSInteger level)
{
  switch (level) {
    case 1:
      return {1.5, UIFontWeightBold, 1.0};
    case 2:
      return {1.4, UIFontWeightSemibold, 0.5};
    case 3:
      return {1.2, UIFontWeightSemibold, 0.5};
    case 4:
      return {1.1, UIFontWeightSemibold, 0.5};
    case 5:
      return {1.0, UIFontWeightSemibold, 0.5};
    default:
      return {1.0, UIFontWeightMedium, 0.5};
  }
}

UIFont *font_for(const CGFloat size, const UIFontWeight weight, const bool italic, const bool mono)
{
  UIFont *font = mono ? [UIFont monospacedSystemFontOfSize:size weight:weight] :
                        [UIFont systemFontOfSize:size weight:weight];
  if (italic) {
    UIFontDescriptor *descriptor = [font.fontDescriptor
        fontDescriptorWithSymbolicTraits:font.fontDescriptor.symbolicTraits |
                                         UIFontDescriptorTraitItalic];
    if (descriptor != nil) {
      font = [UIFont fontWithDescriptor:descriptor size:size];
    }
  }
  return font;
}

/** The comment's text as styled text at `px` pixels a line of plain text; nil when the system
 * can't read it as Markdown. */
NSAttributedString *styled_text(const std::string &text, const int px)
{
  NSString *source = [[NSString alloc] initWithBytes:text.data()
                                              length:text.size()
                                            encoding:NSUTF8StringEncoding];
  if (source == nil) {
    return nil;
  }
  NSAttributedStringMarkdownParsingOptions *options =
      [[NSAttributedStringMarkdownParsingOptions alloc] init];
  options.interpretedSyntax = NSAttributedStringMarkdownInterpretedSyntaxFull;
  options.failurePolicy = NSAttributedStringMarkdownParsingFailureReturnPartiallyParsedIfPossible;
  NSError *error = nil;
  NSAttributedString *parsed = [[NSAttributedString alloc] initWithMarkdownString:source
                                                                          options:options
                                                                          baseURL:nil
                                                                            error:&error];
  if (parsed == nil || parsed.length == 0) {
    return nil;
  }
  const CGFloat base = CGFloat(px);
  /* (Blender's list indent is 18 px at a text of 11 points.) */
  const CGFloat indent = std::round(base * 18.0 / 11.0);
  NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
  __block NSInteger last_block = NSNotFound;
  __block NSInteger last_item = NSNotFound;
  [parsed
      enumerateAttribute:NSPresentationIntentAttributeName
                 inRange:NSMakeRange(0, parsed.length)
                 options:0
              usingBlock:^(id value, NSRange range, BOOL * /*stop*/) {
                NSPresentationIntent *intent = value;
                /* What the block is, from its own kind outward through what holds it. */
                NSInteger header = 0, ordinal = 0, item = NSNotFound;
                int list_depth = 0;
                bool code_block = false, quote = false, ordered = false;
                for (NSPresentationIntent *i = intent; i != nil; i = i.parentIntent) {
                  switch (i.intentKind) {
                    case NSPresentationIntentKindHeader:
                      header = i.headerLevel;
                      break;
                    case NSPresentationIntentKindCodeBlock:
                      code_block = true;
                      break;
                    case NSPresentationIntentKindBlockQuote:
                      quote = true;
                      break;
                    case NSPresentationIntentKindListItem:
                      if (item == NSNotFound) {
                        item = i.identity;
                        ordinal = i.ordinal;
                      }
                      break;
                    case NSPresentationIntentKindOrderedList:
                      if (list_depth == 0) {
                        ordered = true;
                      }
                      list_depth++;
                      break;
                    case NSPresentationIntentKindUnorderedList:
                      list_depth++;
                      break;
                    default:
                      break;
                  }
                }
                const NSInteger block = intent ? intent.identity : -1;
                const bool new_block = block != last_block;
                last_block = block;

                const HeaderStyle heading = header_style(header);
                const CGFloat size = header > 0 ? std::round(base * heading.size_factor) : base;
                NSMutableParagraphStyle *paragraph = [[NSMutableParagraphStyle alloc] init];
                paragraph.lineBreakMode = NSLineBreakByWordWrapping;
                const CGFloat level_indent = indent * CGFloat(list_depth) + (quote ? indent : 0.0);
                paragraph.headIndent = level_indent;
                paragraph.firstLineHeadIndent = level_indent;
                /* (Blender's margins are in lines of text; a list item's are a quarter line.) */
                CGFloat margin_top = header > 0 ? heading.margin_top :
                                                  (list_depth > 0 ? 0.25 : 0.5);
                if (out.length == 0) {
                  margin_top = 0.0;
                }
                paragraph.paragraphSpacingBefore = std::round(margin_top * base);

                if (new_block && out.length > 0) {
                  [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"]];
                }
                NSString *marker = nil;
                if (item != NSNotFound && item != last_item) {
                  /* A list item's marker, hanging before its text. */
                  marker = ordered ? [NSString stringWithFormat:@"%ld.\t", long(ordinal)] : @"•\t";
                  paragraph.firstLineHeadIndent = level_indent - indent;
                  paragraph.tabStops = @[ [[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft
                                                                         location:level_indent
                                                                          options:@{}] ];
                }
                last_item = item;
                if (marker != nil) {
                  [out appendAttributedString:[[NSAttributedString alloc]
                                                  initWithString:marker
                                                      attributes:@{
                                                        NSFontAttributeName : font_for(
                                                            size, UIFontWeightRegular, false, false),
                                                        NSForegroundColorAttributeName : UIColor.whiteColor,
                                                        NSParagraphStyleAttributeName : paragraph,
                                                      }]];
                }
                [parsed
                    enumerateAttributesInRange:range
                                       options:0
                                    usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attributes,
                                                 NSRange piece,
                                                 BOOL * /*stop_piece*/) {
                                      const NSUInteger style = [attributes[NSInlinePresentationIntentAttributeName]
                                          unsignedIntegerValue];
                                      const bool strong = style & NSInlinePresentationIntentStronglyEmphasized;
                                      const bool emphasized = style & NSInlinePresentationIntentEmphasized;
                                      const bool code = code_block || (style & NSInlinePresentationIntentCode);
                                      NSString *string = [parsed.string substringWithRange:piece];
                                      if (style & NSInlinePresentationIntentSoftBreak) {
                                        string = @" ";
                                      }
                                      else if (style & NSInlinePresentationIntentLineBreak) {
                                        string = @"\n";
                                      }
                                      UIFontWeight weight = header > 0 ? heading.weight : UIFontWeightRegular;
                                      if (strong) {
                                        weight = UIFontWeightBold;
                                      }
                                      NSMutableDictionary<NSAttributedStringKey, id> *made = [@{
                                        NSFontAttributeName : font_for(
                                            code ? std::round(size * 0.92) : size, weight, emphasized || quote, code),
                                        NSForegroundColorAttributeName : UIColor.whiteColor,
                                        NSParagraphStyleAttributeName : paragraph,
                                      } mutableCopy];
                                      if (code) {
                                        /* (A lighter ground under code; tinted with the text.) */
                                        made[NSBackgroundColorAttributeName] = [UIColor colorWithWhite:1.0
                                                                                                 alpha:0.14];
                                      }
                                      if (attributes[NSLinkAttributeName] != nil) {
                                        made[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
                                      }
                                      if (style & NSInlinePresentationIntentStrikethrough) {
                                        made[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
                                      }
                                      [out appendAttributedString:[[NSAttributedString alloc]
                                                                      initWithString:string
                                                                          attributes:made]];
                                    }];
              }];
  return out.length > 0 ? out : nil;
}

}  // namespace

bool markdown_render(const std::string &text,
                     const int px,
                     const int width_px,
                     const int max_height_px,
                     std::vector<uint8_t> &r_pixels,
                     int2 &r_size)
{
  if (text.empty() || px <= 0 || width_px <= 0 || max_height_px <= 0) {
    return false;
  }
  @autoreleasepool {
    NSAttributedString *styled = styled_text(text, px);
    if (styled == nil) {
      return false;
    }
    const int w = std::max(8, width_px);
    const NSStringDrawingOptions drawing = NSStringDrawingUsesLineFragmentOrigin |
                                           NSStringDrawingUsesFontLeading;
    const CGRect bounds = [styled boundingRectWithSize:CGSizeMake(CGFloat(w), CGFloat(max_height_px))
                                               options:drawing
                                               context:nil];
    const int h = std::clamp(int(std::ceil(CGRectGetMaxY(bounds))) + 2, 1, max_height_px);
    r_pixels.assign(size_t(w) * size_t(h) * 4, 0);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(
        r_pixels.data(), w, h, 8, size_t(w) * 4, space, kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (context == nullptr) {
      return false;
    }
    /* UIKit draws from the top left: the bitmap's first row is the text's top, as the labels'. */
    CGContextTranslateCTM(context, 0.0, CGFloat(h));
    CGContextScaleCTM(context, 1.0, -1.0);
    UIGraphicsPushContext(context);
    [styled drawWithRect:CGRectMake(0.0, 0.0, CGFloat(w), CGFloat(h)) options:drawing context:nil];
    UIGraphicsPopContext();
    CGContextRelease(context);
    r_size = int2(w, h);
    return true;
  }
}

}  // namespace blender::ed::sharit::node
