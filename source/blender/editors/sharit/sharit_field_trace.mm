/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * See `sharit_field_trace.hh`.
 */

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

#import "SKNumberField.h"

#include <cstdarg>
#include <cstdio>
#include <deque>
#include <string>

#include "RNA_access.hh"

#include "sharit_door.hh"
#include "sharit_field_trace.hh"
#include "sharit_panel_bind.hh"

namespace blender::ed::sharit::field_trace {

static const size_t k_lines = 600;

static std::deque<std::string> &ring()
{
  static std::deque<std::string> lines;
  return lines;
}

static void write_soon()
{
  static bool waiting = false;
  if (waiting) {
    return;
  }
  waiting = true;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(0.4 * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   waiting = false;
                   NSString *dir = NSSearchPathForDirectoriesInDomains(
                                       NSDocumentDirectory, NSUserDomainMask, YES)
                                       .firstObject;
                   if (dir == nil) {
                     return;
                   }
                   std::string text;
                   for (const std::string &l : ring()) {
                     text += l;
                     text += '\n';
                   }
                   NSData *data = [NSData dataWithBytes:text.data() length:text.size()];
                   [data writeToFile:[dir stringByAppendingPathComponent:@"sharit_field_trace.txt"]
                          atomically:YES];
                 });
}

void line(const char *fmt, ...)
{
  if (!NSThread.isMainThread) {
    return;
  }
  char text[512];
  va_list args;
  va_start(args, fmt);
  vsnprintf(text, sizeof(text), fmt, args);
  va_end(args);
  static NSDateFormatter *clock = nil;
  if (clock == nil) {
    clock = [[NSDateFormatter alloc] init];
    clock.dateFormat = @"HH:mm:ss.SSS";
  }
  ring().push_back(std::string([clock stringFromDate:NSDate.date].UTF8String) + " " + text);
  while (ring().size() > k_lines) {
    ring().pop_front();
  }
  write_soon();
}

bool is_brush_setting(const Binding &binding)
{
  if (!binding.valid() || binding.ptr.type == nullptr) {
    return false;
  }
  const std::string owner = RNA_struct_identifier(binding.ptr.type);
  const std::string prop = RNA_property_identifier(binding.prop);
  return (owner == "Brush" || owner == "UnifiedPaintSettings") &&
         (prop == "size" || prop == "unprojected_size" || prop == "strength");
}

const char *describe(const Binding &binding)
{
  static char text[256];
  if (!binding.valid() || binding.ptr.type == nullptr) {
    snprintf(text, sizeof(text), "no owner (the setting is not there)");
    return text;
  }
  double hard_min = 0.0, hard_max = 0.0, soft_min = 0.0, soft_max = 0.0;
  prop_range_now(binding, &hard_min, &hard_max, &soft_min, &soft_max);
  PointerRNA ptr = binding.ptr;
  snprintf(text,
           sizeof(text),
           "%s.%s [%g..%g, soft %g..%g] = %g%s",
           RNA_struct_identifier(binding.ptr.type),
           RNA_property_identifier(binding.prop),
           hard_min,
           hard_max,
           soft_min,
           soft_max,
           get_number(binding, -1),
           RNA_property_editable(&ptr, binding.prop) ? "" : " NOT EDITABLE");
  return text;
}

static NSHashTable<SKNumberField *> *watched()
{
  static NSHashTable *table = nil;
  if (table == nil) {
    table = [NSHashTable weakObjectsHashTable];
  }
  return table;
}

void watch(SKNumberField *field, const char *who)
{
  if (field == nil) {
    return;
  }
  NSString *name = [NSString stringWithUTF8String:who];
  field.sk_traceHandler = ^(NSString *what) {
    line("%s: %s", name.UTF8String, what.UTF8String);
  };
  [watched() addObject:field];
  static bool hooked = false;
  if (!hooked) {
    hooked = true;
    door::drop_hook_set([](const void *coalesce_key, const char *why) {
      for (SKNumberField *f in watched()) {
        if ((__bridge const void *)f == coalesce_key) {
          line("%s: the door DROPPED its value: %s", f.accessibilityLabel.UTF8String ?: "?", why);
        }
      }
    });
  }
}

void touch_began(UITouch *touch)
{
  if (touch == nil || touch.window == nil) {
    return;
  }
  const CGPoint at = [touch locationInView:nil];
  for (SKNumberField *f in watched()) {
    if (f.window == nil || f.hidden) {
      continue;
    }
    const CGRect frame = [f convertRect:f.bounds toView:nil];
    if (f.window != touch.window || !CGRectContainsPoint(CGRectInset(frame, -12.0, -12.0), at)) {
      continue;
    }
    UIView *hit = touch.view;
    if (hit == f) {
      continue; /* (The field writes its own lines.) */
    }
    line("%s: a touch at %.0f,%.0f on the field's place went to %s, not the field "
         "(field alpha %.2f, enabled %d, interaction %d)",
         f.accessibilityLabel.UTF8String ?: "?",
         at.x,
         at.y,
         hit ? NSStringFromClass(hit.class).UTF8String : "no view",
         f.alpha,
         int(f.enabled),
         int(f.userInteractionEnabled));
  }
}

}  // namespace blender::ed::sharit::field_trace
