/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas: development checks of the native rows, see `sharit_node_dev.hh`.
 * Compiled with ARC.
 */

#import "sharit_node_dev.hh"

namespace blender::ed::sharit::node {

void dev_walk(UIView *view, NSMutableArray<NSString *> *texts, NSMutableArray<UIControl *> *controls)
{
  if (view == nil || view.hidden) {
    return;
  }
  if ([view isKindOfClass:UIControl.class]) {
    [controls addObject:(UIControl *)view];
  }
  if ([view isKindOfClass:UILabel.class]) {
    NSString *text = ((UILabel *)view).text;
    if (text.length > 0) {
      [texts addObject:text];
    }
  }
  for (UIView *sub in view.subviews) {
    dev_walk(sub, texts, controls);
  }
}

NSString *dev_touch(UIControl *control)
{
  UIWindow *window = control.window;
  if (window == nil) {
    return @"not in a window";
  }
  const CGRect on_screen = [control convertRect:control.bounds toView:window];
  UIView *hit = [window hitTest:CGPointMake(CGRectGetMidX(on_screen), CGRectGetMidY(on_screen))
                      withEvent:nil];
  bool reaches = false;
  for (UIView *v = hit; v != nil; v = v.superview) {
    if (v == control) {
      reaches = true;
      break;
    }
  }
  /* How high its touch area is (the kit's controls are lower than their row and take touches
   * over at least 44 pt: `pointInside` says so), on screen. */
  const CGFloat mid_x = CGRectGetMidX(control.bounds), mid_y = CGRectGetMidY(control.bounds);
  CGFloat up = 0.0, down = 0.0;
  while (up < 100.0 && [control pointInside:CGPointMake(mid_x, mid_y - up - 1.0) withEvent:nil]) {
    up += 1.0;
  }
  while (down < 100.0 && [control pointInside:CGPointMake(mid_x, mid_y + down + 1.0) withEvent:nil]) {
    down += 1.0;
  }
  const CGFloat on_screen_scale = control.bounds.size.height > 0.0 ?
                                      on_screen.size.height / control.bounds.size.height :
                                      1.0;
  return [NSString
      stringWithFormat:@"%.0fx%.0f pt, touch %.0f pt high, a touch at its middle %@",
                       on_screen.size.width,
                       on_screen.size.height,
                       (up + down) * on_screen_scale,
                       reaches ? @"reaches it" :
                                 [@"reaches " stringByAppendingString:NSStringFromClass(hit.class) ?:
                                                                          @"nothing"]];
}

NSString *dev_view_lines(UIView *view, NSString *indent)
{
  NSMutableArray<NSString *> *texts = [NSMutableArray array];
  NSMutableArray<UIControl *> *controls = [NSMutableArray array];
  dev_walk(view, texts, controls);
  NSMutableString *out = [NSMutableString string];
  [out appendFormat:@"%@texts [%@]\n", indent, [texts componentsJoinedByString:@" | "]];
  for (UIControl *control in controls) {
    [out appendFormat:@"%@%@ '%@' value '%@' %@\n",
                      indent,
                      NSStringFromClass(control.class),
                      control.accessibilityLabel ?: @"",
                      control.accessibilityValue ?: @"",
                      dev_touch(control)];
  }
  return out;
}

NSString *dev_toggle_first_switch(UIView *view)
{
  NSMutableArray<NSString *> *texts = [NSMutableArray array];
  NSMutableArray<UIControl *> *controls = [NSMutableArray array];
  dev_walk(view, texts, controls);
  for (UIControl *control in controls) {
    if (![control isKindOfClass:NSClassFromString(@"SKSwitch")]) {
      continue;
    }
    const bool before = [[control valueForKey:@"value"] boolValue];
    NSString *touch = dev_touch(control);
    [control setValue:@(!before) forKey:@"value"];
    [control sendActionsForControlEvents:UIControlEventValueChanged];
    return [NSString stringWithFormat:@"toggled '%@': %d -> %d; %@",
                                      control.accessibilityLabel ?: @"",
                                      before ? 1 : 0,
                                      before ? 0 : 1,
                                      touch];
  }
  return nil;
}

NSString *dev_toggle_section(UIView *view, NSString *title)
{
  NSMutableArray<NSString *> *texts = [NSMutableArray array];
  NSMutableArray<UIControl *> *controls = [NSMutableArray array];
  dev_walk(view, texts, controls);
  for (UIControl *control in controls) {
    if (![control isKindOfClass:NSClassFromString(@"SKSectionHeader")] ||
        ![control.accessibilityLabel isEqualToString:title])
    {
      continue;
    }
    NSString *before = [control.accessibilityValue copy] ?: @"";
    NSString *touch = dev_touch(control);
    [control sendActionsForControlEvents:UIControlEventTouchUpInside];
    return [NSString stringWithFormat:@"section '%@': %@ -> %@; %@",
                                      title,
                                      before,
                                      control.accessibilityValue ?: @"",
                                      touch];
  }
  return nil;
}

NSString *dev_type_text(UIView *view, NSString *label, NSString *text)
{
  NSMutableArray<NSString *> *texts = [NSMutableArray array];
  NSMutableArray<UIControl *> *controls = [NSMutableArray array];
  dev_walk(view, texts, controls);
  for (UIControl *control in controls) {
    if (![control isKindOfClass:NSClassFromString(@"SKTextField")] ||
        ![control.accessibilityLabel isEqualToString:label])
    {
      continue;
    }
    NSString *before = [[control valueForKey:@"text"] copy] ?: @"";
    NSString *touch = dev_touch(control);
    [control setValue:text forKey:@"text"];
    [control sendActionsForControlEvents:UIControlEventEditingDidEnd];
    return [NSString stringWithFormat:@"typed into '%@': '%@' -> '%@'; %@", label, before, text, touch];
  }
  return nil;
}

}  // namespace blender::ed::sharit::node
