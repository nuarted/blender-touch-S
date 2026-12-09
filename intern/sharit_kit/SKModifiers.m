/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKModifiers.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

NSNotificationName const SKModifiersDidChangeNotification = @"SKModifiersDidChangeNotification";

/** Counts direct touches in a window; never recognizes, never delays or cancels a touch. */
@interface SKFingerCounter : UIGestureRecognizer <UIGestureRecognizerDelegate>
@property(nonatomic) NSMutableSet<UITouch *> *fingers;
@end

@implementation SKFingerCounter

- (instancetype)init
{
  if (!(self = [super initWithTarget:nil action:nil])) {
    return nil;
  }
  _fingers = [NSMutableSet set];
  self.cancelsTouchesInView = NO;
  self.delaysTouchesBegan = NO;
  self.delaysTouchesEnded = NO;
  self.delegate = self;
  return self;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b
{
  return YES;
}

- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other
{
  return NO;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  for (UITouch *t in touches) {
    if (t.type == UITouchTypeDirect) {
      [_fingers addObject:t];
    }
  }
}

- (void)sk_drop:(NSSet<UITouch *> *)touches
{
  for (UITouch *t in touches) {
    [_fingers removeObject:t];
  }
  if (_fingers.count == 0) {
    /* Stay in Possible: fail only to reset between sequences. */
    self.state = UIGestureRecognizerStateFailed;
  }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [self sk_drop:touches];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  [self sk_drop:touches];
}

- (void)reset
{
  [super reset];
  [_fingers removeAllObjects];
}

@end

@implementation SKModifiers {
  NSHashTable<SKFingerCounter *> *_counters;
}

- (void)observeTouchesInWindow:(UIWindow *)window
{
  if (_counters == nil) {
    _counters = [NSHashTable weakObjectsHashTable];
  }
  for (SKFingerCounter *c in _counters) {
    if (c.view == window) {
      return;
    }
  }
  SKFingerCounter *counter = [[SKFingerCounter alloc] init];
  [window addGestureRecognizer:counter];
  [_counters addObject:counter];
}

- (NSInteger)fingerCount
{
  NSInteger n = 0;
  for (SKFingerCounter *c in _counters) {
    n += (NSInteger)c.fingers.count;
  }
  return n;
}

+ (SKModifiers *)shared
{
  static SKModifiers *shared = nil;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    shared = [[SKModifiers alloc] init];
  });
  return shared;
}

- (SKModifierFlags)active
{
  return _latched | _locked | _held;
}

- (SKModifierFlags)flagsForEvent:(UIEvent *)event
{
  SKModifierFlags flags = self.active;
  if (self.fingerCount >= 2) {
    flags |= SKModifierShift; /* G2: a second finger resting. */
  }
  if (event) {
    const UIKeyModifierFlags hw = event.modifierFlags;
    if (hw & UIKeyModifierShift) {
      flags |= SKModifierShift;
    }
    if (hw & UIKeyModifierControl) {
      flags |= SKModifierCtrl;
    }
    if (hw & UIKeyModifierAlternate) {
      flags |= SKModifierAlt;
    }
    if (hw & UIKeyModifierCommand) {
      flags |= SKModifierCmd;
    }
  }
  return flags;
}

- (void)sk_changed
{
  [NSNotificationCenter.defaultCenter postNotificationName:SKModifiersDidChangeNotification
                                                    object:self];
}

- (void)tapKey:(SKModifierFlags)key
{
  if ((_latched | _locked) & key) {
    _latched &= ~key;
    _locked &= ~key;
  }
  else {
    _latched |= key;
  }
  [self sk_changed];
}

- (void)lockKey:(SKModifierFlags)key
{
  _latched &= ~key;
  _locked |= key;
  [self sk_changed];
}

- (void)setKey:(SKModifierFlags)key held:(BOOL)held
{
  if (held) {
    _held |= key;
  }
  else {
    _held &= ~key;
  }
  [self sk_changed];
}

- (void)consumeLatched
{
  if (_latched == SKModifierNone) {
    return;
  }
  _latched = SKModifierNone;
  [self sk_changed];
}

- (void)reset
{
  _latched = _locked = _held = SKModifierNone;
  [self sk_changed];
}

@end
