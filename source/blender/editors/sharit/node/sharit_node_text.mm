/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas: labels in the system font (SF, as the HIG asks), rendered by Core
 * Text into small GPU textures (white, premultiplied alpha, tinted when drawn) and cached per
 * string, pixel size and weight. Entries not used for a while are dropped at the end of a frame;
 * the cache is bounded.
 */

#include <CoreGraphics/CoreGraphics.h>
#include <CoreText/CoreText.h>
#import <UIKit/UIKit.h>

#include <algorithm>
#include <cmath>
#include <string>
#include <vector>

#include "BLI_map.hh"

#include "GPU_texture.hh"

#include "sharit_node_intern.hh"

namespace blender::ed::sharit::node {

namespace {

struct TextEntry {
  gpu::Texture *texture = nullptr;
  int2 size{0, 0};
  uint64_t last_used = 0;
};

struct TextCache {
  Map<std::string, TextEntry> entries;
  uint64_t frame = 0;
};

TextCache &cache()
{
  static TextCache c;
  return c;
}

constexpr int64_t max_entries = 2048;
constexpr uint64_t max_idle_frames = 120;

TextEntry render(const std::string &text, const int px, const bool bold)
{
  TextEntry entry;
  CTFontRef font = CTFontCreateUIFontForLanguage(
      bold ? kCTFontUIFontEmphasizedSystem : kCTFontUIFontSystem, CGFloat(px), nullptr);
  if (font == nullptr) {
    return entry;
  }
  CFStringRef string = CFStringCreateWithBytes(nullptr,
                                               reinterpret_cast<const UInt8 *>(text.data()),
                                               CFIndex(text.size()),
                                               kCFStringEncodingUTF8,
                                               false);
  if (string == nullptr) {
    CFRelease(font);
    return entry;
  }
  CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
  const CGFloat white[4] = {1, 1, 1, 1};
  CGColorRef color = CGColorCreate(space, white);
  const void *keys[] = {kCTFontAttributeName, kCTForegroundColorAttributeName};
  const void *values[] = {font, color};
  CFDictionaryRef attributes = CFDictionaryCreate(nullptr,
                                                  keys,
                                                  values,
                                                  2,
                                                  &kCFTypeDictionaryKeyCallBacks,
                                                  &kCFTypeDictionaryValueCallBacks);
  CFAttributedStringRef attributed = CFAttributedStringCreate(nullptr, string, attributes);
  CTLineRef line = CTLineCreateWithAttributedString(attributed);
  CGFloat ascent = 0, descent = 0, leading = 0;
  const double width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading);
  const int w = std::max(1, int(std::ceil(width)) + 2);
  const int h = std::max(1, int(std::ceil(ascent + descent)) + 2);
  std::vector<uint8_t> pixels(size_t(w) * h * 4, 0);
  CGContextRef context = CGBitmapContextCreate(
      pixels.data(), w, h, 8, w * 4, space, kCGImageAlphaPremultipliedLast);
  if (context) {
    CGContextSetShouldAntialias(context, true);
    CGContextSetTextPosition(context, 1.0, std::ceil(descent) + 1.0);
    CTLineDraw(line, context);
    CGContextRelease(context);
    entry.texture = GPU_texture_create_2d("sharit_node_label",
                                          w,
                                          h,
                                          1,
                                          gpu::TextureFormat::UNORM_8_8_8_8,
                                          GPU_TEXTURE_USAGE_SHADER_READ,
                                          nullptr);
    if (entry.texture) {
      GPU_texture_update(entry.texture, GPU_DATA_UBYTE, pixels.data());
      entry.size = int2(w, h);
    }
  }
  CFRelease(line);
  CFRelease(attributed);
  CFRelease(attributes);
  CGColorRelease(color);
  CGColorSpaceRelease(space);
  CFRelease(string);
  CFRelease(font);
  return entry;
}

/** `text` in the system font at `px` pixels, wrapped to `width_px` (its own line breaks kept),
 * white, as the labels are. At most `max_height_px` high (the rest is cut). */
TextEntry render_block(const std::string &text, const int px, const int width_px)
{
  TextEntry entry;
  constexpr int max_height_px = 4096;
  {
    /* As Markdown first, as Blender shows a comment's text (headings, strong and emphasized
     * text, code, lists); as plain wrapped text when the system can't read it so. */
    std::vector<uint8_t> pixels;
    int2 size(0);
    if (markdown_render(text, px, std::max(8, width_px), max_height_px, pixels, size)) {
      entry.texture = GPU_texture_create_2d("sharit_node_text_block",
                                            size.x,
                                            size.y,
                                            1,
                                            gpu::TextureFormat::UNORM_8_8_8_8,
                                            GPU_TEXTURE_USAGE_SHADER_READ,
                                            nullptr);
      if (entry.texture) {
        GPU_texture_update(entry.texture, GPU_DATA_UBYTE, pixels.data());
        entry.size = size;
        return entry;
      }
    }
  }
  CTFontRef font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, CGFloat(px), nullptr);
  if (font == nullptr) {
    return entry;
  }
  CFStringRef string = CFStringCreateWithBytes(nullptr,
                                               reinterpret_cast<const UInt8 *>(text.data()),
                                               CFIndex(text.size()),
                                               kCFStringEncodingUTF8,
                                               false);
  if (string == nullptr) {
    CFRelease(font);
    return entry;
  }
  CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
  const CGFloat white[4] = {1, 1, 1, 1};
  CGColorRef color = CGColorCreate(space, white);
  const void *keys[] = {kCTFontAttributeName, kCTForegroundColorAttributeName};
  const void *values[] = {font, color};
  CFDictionaryRef attributes = CFDictionaryCreate(nullptr,
                                                  keys,
                                                  values,
                                                  2,
                                                  &kCFTypeDictionaryKeyCallBacks,
                                                  &kCFTypeDictionaryValueCallBacks);
  CFAttributedStringRef attributed = CFAttributedStringCreate(nullptr, string, attributes);
  CTFramesetterRef framesetter = CTFramesetterCreateWithAttributedString(attributed);
  const int w = std::max(8, width_px);
  CGSize fit = CTFramesetterSuggestFrameSizeWithConstraints(
      framesetter, CFRangeMake(0, 0), nullptr, CGSizeMake(CGFloat(w), CGFloat(max_height_px)), nullptr);
  const int h = std::clamp(int(std::ceil(fit.height)) + 2, 1, max_height_px);
  std::vector<uint8_t> pixels(size_t(w) * h * 4, 0);
  CGContextRef context = CGBitmapContextCreate(
      pixels.data(), w, h, 8, w * 4, space, kCGImageAlphaPremultipliedLast);
  if (context) {
    CGContextSetShouldAntialias(context, true);
    CGMutablePathRef path = CGPathCreateMutable();
    CGPathAddRect(path, nullptr, CGRectMake(0, 0, CGFloat(w), CGFloat(h)));
    CTFrameRef frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, nullptr);
    /* (Core Text's origin is the bottom left and it fills the rectangle from its top: the bitmap's
     * first row is the block's top, as the labels'.) */
    CTFrameDraw(frame, context);
    CFRelease(frame);
    CGPathRelease(path);
    CGContextRelease(context);
    entry.texture = GPU_texture_create_2d("sharit_node_text_block",
                                          w,
                                          h,
                                          1,
                                          gpu::TextureFormat::UNORM_8_8_8_8,
                                          GPU_TEXTURE_USAGE_SHADER_READ,
                                          nullptr);
    if (entry.texture) {
      GPU_texture_update(entry.texture, GPU_DATA_UBYTE, pixels.data());
      entry.size = int2(w, h);
    }
  }
  CFRelease(framesetter);
  CFRelease(attributed);
  CFRelease(attributes);
  CGColorRelease(color);
  CGColorSpaceRelease(space);
  CFRelease(string);
  CFRelease(font);
  return entry;
}

/** A system symbol (SF Symbols) at `px` pixels, white, as the labels are. */
TextEntry render_symbol(const std::string &name, const int px)
{
  TextEntry entry;
  @autoreleasepool {
    UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration
        configurationWithPointSize:CGFloat(px)
                            weight:UIImageSymbolWeightSemibold];
    UIImage *symbol = [UIImage systemImageNamed:[NSString stringWithUTF8String:name.c_str()]
                              withConfiguration:configuration];
    symbol = [symbol imageWithTintColor:UIColor.whiteColor
                          renderingMode:UIImageRenderingModeAlwaysOriginal];
    if (symbol == nil) {
      return entry;
    }
    /* (The symbol's points are taken as pixels: `px` is already on-screen pixels.) */
    const CGSize size = symbol.size;
    const int w = std::max(1, int(std::ceil(size.width)) + 2);
    const int h = std::max(1, int(std::ceil(size.height)) + 2);
    std::vector<uint8_t> pixels(size_t(w) * h * 4, 0);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(
        pixels.data(), w, h, 8, w * 4, space, kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (context == nullptr) {
      return entry;
    }
    /* UIKit draws from the top left: the bitmap's first row is the symbol's top, as the labels'. */
    CGContextTranslateCTM(context, 0.0, CGFloat(h));
    CGContextScaleCTM(context, 1.0, -1.0);
    UIGraphicsPushContext(context);
    [symbol drawInRect:CGRectMake(1.0, 1.0, size.width, size.height)];
    UIGraphicsPopContext();
    CGContextRelease(context);
    entry.texture = GPU_texture_create_2d("sharit_node_symbol",
                                          w,
                                          h,
                                          1,
                                          gpu::TextureFormat::UNORM_8_8_8_8,
                                          GPU_TEXTURE_USAGE_SHADER_READ,
                                          nullptr);
    if (entry.texture) {
      GPU_texture_update(entry.texture, GPU_DATA_UBYTE, pixels.data());
      entry.size = int2(w, h);
    }
  }
  return entry;
}

}  // namespace

gpu::Texture *text_block_texture(const std::string &text,
                                 const int px,
                                 const int width_px,
                                 int2 &r_size)
{
  if (text.empty() || px <= 0 || width_px <= 0) {
    return nullptr;
  }
  const int px_q = px <= 16 ? px : (px / 2) * 2;
  /* (The width in steps of 8 px, so a pinch doesn't wrap the text anew at every size.) */
  const int width_q = std::max(8, (width_px / 8) * 8);
  const std::string key = text + "\x04" + std::to_string(px_q) + "x" + std::to_string(width_q);
  TextCache &c = cache();
  TextEntry *entry = c.entries.lookup_ptr(key);
  if (entry == nullptr) {
    if (c.entries.size() >= max_entries) {
      return nullptr;
    }
    entry = &c.entries.lookup_or_add(key, render_block(text, px_q, width_q));
  }
  entry->last_used = c.frame;
  r_size = entry->size;
  return entry->texture;
}

gpu::Texture *symbol_texture(const std::string &name, const int px, int2 &r_size)
{
  if (name.empty() || px <= 0) {
    return nullptr;
  }
  const int px_q = px <= 16 ? px : (px / 2) * 2;
  const std::string key = name + "\x03" + std::to_string(px_q);
  TextCache &c = cache();
  TextEntry *entry = c.entries.lookup_ptr(key);
  if (entry == nullptr) {
    if (c.entries.size() >= max_entries) {
      return nullptr;
    }
    entry = &c.entries.lookup_or_add(key, render_symbol(name, px_q));
  }
  entry->last_used = c.frame;
  r_size = entry->size;
  return entry->texture;
}

gpu::Texture *text_texture(const std::string &text, const int px, const bool bold, int2 &r_size)
{
  if (text.empty() || px <= 0) {
    return nullptr;
  }
  /* Sizes in steps of 2 px above 16, so a pinch doesn't render every size on the way. */
  const int px_q = px <= 16 ? px : (px / 2) * 2;
  const std::string key = text + (bold ? "\x01" : "\x02") + std::to_string(px_q);
  TextCache &c = cache();
  TextEntry *entry = c.entries.lookup_ptr(key);
  if (entry == nullptr) {
    if (c.entries.size() >= max_entries) {
      return nullptr;
    }
    entry = &c.entries.lookup_or_add(key, render(text, px_q, bold));
  }
  entry->last_used = c.frame;
  r_size = entry->size;
  return entry->texture;
}

void text_frame_end()
{
  TextCache &c = cache();
  c.frame++;
  c.entries.remove_if([&](auto item) {
    if (c.frame - item.value.last_used > max_idle_frames) {
      if (item.value.texture) {
        GPU_texture_free(item.value.texture);
      }
      return true;
    }
    return false;
  });
}

}  // namespace blender::ed::sharit::node
