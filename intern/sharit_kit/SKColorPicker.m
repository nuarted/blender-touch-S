/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKColorPicker.h"
#import "SKControl.h"
#import "SKHaptics.h"
#import "SKItems.h"
#import "SKNumberPad.h"
#import "SKPopover.h"
#import "SKTheme.h"

#if __has_include("SKColorViews.h")
#  import "SKColorViews.h"
#endif
#if __has_include("SKNumberField.h")
#  import "SKNumberField.h"
#endif

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

static const CGFloat k_pad = 12.0;
static const CGFloat k_gap = 10.0;
static const CGFloat k_width = 300.0;

static SKEyedropperHandler g_eyedropper = nil;
static SKColorPickerMode g_last_mode = SKColorPickerModeRGB;

/* -------------------------------------------------------------------- */
/** \name Previous / new comparison
 * \{ */

static void draw_checkerboard(CGContextRef ctx, CGRect rect, CGFloat cell)
{
  CGContextSaveGState(ctx);
  CGContextClipToRect(ctx, rect);
  [[UIColor colorWithWhite:0.75 alpha:1.0] setFill];
  CGContextFillRect(ctx, rect);
  [[UIColor colorWithWhite:0.45 alpha:1.0] setFill];
  for (CGFloat y = rect.origin.y, row = 0; y < CGRectGetMaxY(rect); y += cell, row++) {
    for (CGFloat x = rect.origin.x + ((int)row % 2) * cell; x < CGRectGetMaxX(rect);
         x += 2.0 * cell)
    {
      CGContextFillRect(ctx, CGRectMake(x, y, cell, cell));
    }
  }
  CGContextRestoreGState(ctx);
}

@interface SKColorCompareView : UIControl
@property(nonatomic, copy) UIColor *previous;
@property(nonatomic, copy) UIColor *current;
@property(nonatomic) BOOL showsAlpha;
@property(nonatomic, copy) void (^onRevert)(void);
@end

@implementation SKColorCompareView {
  UIAccessibilityElement *_prev_element;
  UIAccessibilityElement *_cur_element;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  _previous = UIColor.blackColor;
  _current = UIColor.blackColor;
  return self;
}

- (void)setPrevious:(UIColor *)previous
{
  _previous = [previous copy];
  [self setNeedsDisplay];
}

- (void)setCurrent:(UIColor *)current
{
  _current = [current copy];
  [self setNeedsDisplay];
  [self sk_updateAccessibility];
}

- (void)drawRect:(CGRect)rect
{
  CGContextRef ctx = UIGraphicsGetCurrentContext();
  const CGRect b = self.bounds;
  UIBezierPath *clip = [UIBezierPath bezierPathWithRoundedRect:b
                                                  cornerRadius:SKTheme.fieldCornerRadius];
  [clip addClip];
  if (_showsAlpha) {
    draw_checkerboard(ctx, b, 6.0);
  }
  const CGRect left = CGRectMake(0, 0, floor(b.size.width * 0.5), b.size.height);
  const CGRect right = CGRectMake(CGRectGetMaxX(left), 0, b.size.width - left.size.width,
                                  b.size.height);
  [_previous setFill];
  UIRectFillUsingBlendMode(left, kCGBlendModeNormal);
  [_current setFill];
  UIRectFillUsingBlendMode(right, kCGBlendModeNormal);
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  const CGPoint p = [touches.anyObject locationInView:self];
  if (p.x < self.bounds.size.width * 0.5 && CGRectContainsPoint(self.bounds, p) && _onRevert) {
    _onRevert();
  }
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  const CGFloat dy = MAX(0.0, (SKTheme.minimumHitSize - self.bounds.size.height) * 0.5);
  return CGRectContainsPoint(CGRectInset(self.bounds, 0, -dy), point);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  [self sk_updateAccessibility];
}

static NSString *describe_color(UIColor *c)
{
  CGFloat r = 0, g = 0, b = 0, a = 1;
  [c getRed:&r green:&g blue:&b alpha:&a];
  return [NSString stringWithFormat:@"R %.2f, G %.2f, B %.2f", r, g, b];
}

- (void)sk_updateAccessibility
{
  if (_prev_element == nil) {
    _prev_element = [[UIAccessibilityElement alloc] initWithAccessibilityContainer:self];
    _prev_element.accessibilityLabel = NSLocalizedString(@"Previous color", nil);
    _prev_element.accessibilityHint = NSLocalizedString(@"Goes back to this color", nil);
    _prev_element.accessibilityTraits = UIAccessibilityTraitButton;
    _cur_element = [[UIAccessibilityElement alloc] initWithAccessibilityContainer:self];
    _cur_element.accessibilityLabel = NSLocalizedString(@"New color", nil);
    _cur_element.accessibilityTraits = UIAccessibilityTraitStaticText;
  }
  const CGRect b = self.bounds;
  _prev_element.accessibilityFrameInContainerSpace = CGRectMake(0, 0, b.size.width * 0.5,
                                                                b.size.height);
  _cur_element.accessibilityFrameInContainerSpace = CGRectMake(b.size.width * 0.5, 0,
                                                               b.size.width * 0.5, b.size.height);
  _prev_element.accessibilityValue = describe_color(_previous);
  _cur_element.accessibilityValue = describe_color(_current);
  self.accessibilityElements = @[ _prev_element, _cur_element ];
}

- (BOOL)accessibilityActivate
{
  if (_onRevert) {
    _onRevert();
  }
  return YES;
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name The picker
 * \{ */

@interface SKColorPicker () <UITextFieldDelegate>
@end

@implementation SKColorPicker {
  __weak SKColorSwatch *_swatch;
  CGFloat _h, _s, _v, _a;
  UIColor *_previous;
  UIColor *_edit_start;
  NSInteger _edit_depth;
  BOOL _syncing;

  UIStackView *_stack;
  SKColorCompareView *_compare;
  UIButton *_eyedropper;
  SKColorWheel *_wheel;
  SKColorStrip *_value_strip;
  SKColorStrip *_alpha_strip;
  UISegmentedControl *_modes;
  UIStackView *_fields_stack;
  NSArray<SKNumberField *> *_fields; /* 3 or 4. */
  UITextField *_hex;
  NSMutableArray<NSLayoutConstraint *> *_height_constraints;

  SKNumberPad *_pad;
  void (^_previous_pad_presenter)(SKNumberField *);
}

+ (SKEyedropperHandler)eyedropperHandler
{
  return g_eyedropper;
}

+ (void)setEyedropperHandler:(SKEyedropperHandler)handler
{
  g_eyedropper = [handler copy];
}

+ (SKColorPickerMode)lastMode
{
  return g_last_mode;
}

+ (void)setLastMode:(SKColorPickerMode)mode
{
  g_last_mode = mode;
}

+ (instancetype)presentFromSwatch:(SKColorSwatch *)swatch
{
  if (swatch.window == nil) {
    return nil;
  }
  SKColorPicker *picker = [[SKColorPicker alloc] initWithSwatch:swatch];
  [picker sk_setDensity:[SKTheme densityForTraits:swatch.traitCollection]];
  picker.traitOverrides.preferredContentSizeCategory =
      swatch.traitCollection.preferredContentSizeCategory;
  __weak SKColorPicker *weak_picker = picker;
  [SKPopover presentContent:picker
              preferredSize:[picker sk_preferredSize]
                   fromRect:swatch.bounds
                     inView:swatch
                    options:SKPopoverOptionNone
                  onDismiss:^(SKPopoverDismissReason reason) {
                    [weak_picker sk_dismissed];
                  }];
  /* After presenting: an older picker closing restores the presenter first. */
  [picker sk_installPadPresenter];
  return picker;
}

- (instancetype)initWithSwatch:(SKColorSwatch *)swatch
{
  if (!(self = [super initWithFrame:CGRectMake(0, 0, k_width, 480)])) {
    return nil;
  }
  _swatch = swatch;
  _previous = swatch.color ?: UIColor.whiteColor;
  CGFloat h = 0, s = 0, v = 0, a = 1;
  [_previous getHue:&h saturation:&s brightness:&v alpha:&a];
  _h = h;
  _s = s;
  _v = v;
  _a = a;
  _mode = g_last_mode;
  _height_constraints = [NSMutableArray array];
  self.accessibilityLabel = swatch.accessibilityLabel.length ?
                                swatch.accessibilityLabel :
                                NSLocalizedString(@"Color", nil);

  _stack = [[UIStackView alloc] init];
  _stack.axis = UILayoutConstraintAxisVertical;
  _stack.spacing = k_gap;
  _stack.translatesAutoresizingMaskIntoConstraints = NO;
  [self addSubview:_stack];
  [NSLayoutConstraint activateConstraints:@[
    [_stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:k_pad],
    [_stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-k_pad],
    [_stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:k_pad],
  ]];

  /* Previous / new, and the eyedropper. */
  UIStackView *top = [[UIStackView alloc] init];
  top.axis = UILayoutConstraintAxisHorizontal;
  top.spacing = k_gap;
  top.alignment = UIStackViewAlignmentCenter;
  _compare = [[SKColorCompareView alloc] init];
  _compare.previous = _previous;
  _compare.showsAlpha = swatch.showsAlpha;
  __weak SKColorPicker *weak_self = self;
  _compare.onRevert = ^{
    [weak_self sk_revert];
  };
  [top addArrangedSubview:_compare];
  _eyedropper = [UIButton buttonWithType:UIButtonTypeSystem];
  [_eyedropper addTarget:self
                  action:@selector(sk_eyedropper)
        forControlEvents:UIControlEventPrimaryActionTriggered];
  _eyedropper.accessibilityLabel = NSLocalizedString(@"Eyedropper", nil);
  _eyedropper.accessibilityHint = NSLocalizedString(@"Samples a color from the screen", nil);
  _eyedropper.toolTip = NSLocalizedString(@"Sample a color from the screen", nil);
  _eyedropper.tintColor = SKTheme.labelPrimary;
  _eyedropper.pointerInteractionEnabled = YES;
  _eyedropper.hidden = g_eyedropper == nil;
  [top addArrangedSubview:_eyedropper];
  [_stack addArrangedSubview:top];
  [NSLayoutConstraint activateConstraints:@[
    [_eyedropper.widthAnchor constraintEqualToConstant:SKTheme.minimumHitSize],
    [_eyedropper.heightAnchor constraintEqualToConstant:SKTheme.minimumHitSize],
  ]];

  /* Wheel and value strip. */
  UIStackView *disc = [[UIStackView alloc] init];
  disc.axis = UILayoutConstraintAxisHorizontal;
  disc.spacing = k_gap + 4.0;
  _wheel = [[SKColorWheel alloc] initWithFrame:CGRectZero];
  _wheel.accessibilityLabel = NSLocalizedString(@"Hue and saturation", nil);
  [self sk_observe:_wheel action:@selector(sk_wheelChanged)];
  [disc addArrangedSubview:_wheel];
  _value_strip = [[SKColorStrip alloc] initWithFrame:CGRectZero];
  _value_strip.kind = SKColorStripValue;
  _value_strip.vertical = YES;
  _value_strip.accessibilityLabel = NSLocalizedString(@"Value", nil);
  [self sk_observe:_value_strip action:@selector(sk_valueStripChanged)];
  [disc addArrangedSubview:_value_strip];
  [_stack addArrangedSubview:disc];
  [NSLayoutConstraint activateConstraints:@[
    [_wheel.heightAnchor constraintEqualToAnchor:_wheel.widthAnchor],
    [_value_strip.widthAnchor constraintEqualToConstant:28.0],
  ]];

  if (swatch.showsAlpha) {
    _alpha_strip = [[SKColorStrip alloc] initWithFrame:CGRectZero];
    _alpha_strip.kind = SKColorStripAlpha;
    _alpha_strip.accessibilityLabel = NSLocalizedString(@"Alpha", nil);
    [self sk_observe:_alpha_strip action:@selector(sk_alphaStripChanged)];
    [_stack addArrangedSubview:_alpha_strip];
    [_alpha_strip.heightAnchor constraintEqualToConstant:24.0].active = YES;
  }

  /* Modes. */
  _modes = [[UISegmentedControl alloc] initWithItems:@[ @"RGB", @"HSV", @"Hex" ]];
  _modes.selectedSegmentIndex = _mode;
  _modes.accessibilityLabel = NSLocalizedString(@"Color mode", nil);
  [_modes addTarget:self
                action:@selector(sk_modeChanged)
      forControlEvents:UIControlEventValueChanged];
  [_stack addArrangedSubview:_modes];

  _fields_stack = [[UIStackView alloc] init];
  _fields_stack.axis = UILayoutConstraintAxisVertical;
  _fields_stack.spacing = 2.0;
  [_stack addArrangedSubview:_fields_stack];
  NSMutableArray<SKNumberField *> *fields = [NSMutableArray array];
  const NSInteger count = swatch.showsAlpha ? 4 : 3;
  for (NSInteger i = 0; i < count; i++) {
    SKNumberField *f = [[SKNumberField alloc] initWithFrame:CGRectZero];
    f.hardMin = 0.0;
    f.hardMax = 1.0;
    f.softMin = 0.0;
    f.softMax = 1.0;
    f.step = 1.0;
    f.precision = 3;
    f.showsSlider = YES;
    [self sk_observe:f action:@selector(sk_fieldChanged:)];
    [_fields_stack addArrangedSubview:f];
    [fields addObject:f];
  }
  _fields = fields;

  _hex = [[UITextField alloc] init];
  _hex.delegate = self;
  _hex.backgroundColor = SKTheme.fieldFill;
  _hex.layer.cornerRadius = SKTheme.fieldCornerRadius;
  _hex.layer.cornerCurve = kCACornerCurveContinuous;
  _hex.textColor = SKTheme.labelPrimary;
  _hex.autocorrectionType = UITextAutocorrectionTypeNo;
  _hex.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
  _hex.spellCheckingType = UITextSpellCheckingTypeNo;
  _hex.keyboardType = UIKeyboardTypeASCIICapable;
  _hex.returnKeyType = UIReturnKeyDone;
  _hex.accessibilityLabel = NSLocalizedString(@"Hex", nil);
  _hex.accessibilityHint = NSLocalizedString(@"Gamma corrected hexadecimal color", nil);
  UILabel *hash = [[UILabel alloc] init];
  hash.text = @"  Hex  ";
  hash.textColor = SKTheme.labelSecondary;
  _hex.leftView = hash;
  _hex.leftViewMode = UITextFieldViewModeAlways;
  [_stack addArrangedSubview:_hex];

  /* Bottom inset (the stack decides the height). */
  NSLayoutConstraint *bottom = [_stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor
                                                                   constant:-k_pad];
  bottom.priority = UILayoutPriorityDefaultHigh;
  bottom.active = YES;

  [self sk_registerForKitTraitChanges:@selector(sk_traitsChanged)];
  [self sk_traitsChanged];
  [self sk_applyMode];
  [self sk_syncAll];
  return self;
}

- (SKColorSwatch *)swatch
{
  return _swatch;
}

- (void)sk_observe:(UIControl *)control action:(SEL)action
{
  [control addTarget:self action:action forControlEvents:UIControlEventValueChanged];
  [control addTarget:self
                action:@selector(sk_childBegan:)
      forControlEvents:UIControlEventEditingDidBegin];
  [control addTarget:self
                action:@selector(sk_childEnded:)
      forControlEvents:UIControlEventEditingDidEnd];
  [control addTarget:self
                action:@selector(sk_childCancelled:)
      forControlEvents:SKControlEventEditingCancelled];
}

- (void)sk_traitsChanged
{
  UITraitCollection *traits = self.traitCollection;
  const CGFloat ch = [SKTheme controlHeightForTraits:traits];
  [NSLayoutConstraint deactivateConstraints:_height_constraints];
  [_height_constraints removeAllObjects];
  [_height_constraints addObject:[_compare.heightAnchor constraintEqualToConstant:ch]];
  [_height_constraints addObject:[_modes.heightAnchor constraintEqualToConstant:ch]];
  [_height_constraints addObject:[_hex.heightAnchor constraintEqualToConstant:ch]];
  for (SKNumberField *f in _fields) {
    [_height_constraints addObject:[f.heightAnchor constraintEqualToConstant:ch]];
  }
  [NSLayoutConstraint activateConstraints:_height_constraints];
  _hex.font = [SKTheme monoFontForTraits:traits];
  ((UILabel *)_hex.leftView).font = [SKTheme smallFontForTraits:traits];
  [((UILabel *)_hex.leftView) sizeToFit];
  [_modes setTitleTextAttributes:@{NSFontAttributeName : [SKTheme smallFontForTraits:traits]}
                        forState:UIControlStateNormal];
  UIImage *dropper = [SKIcons icon:@"EYEDROPPER" size:[SKTheme iconSizeForTraits:traits]];
  [_eyedropper setImage:dropper forState:UIControlStateNormal];
  if (SKPopover.currentContent == self && _pad == nil) {
    [SKPopover setCurrentPreferredSize:[self sk_preferredSize] animated:NO];
  }
}

- (CGSize)sk_preferredSize
{
  [self layoutIfNeeded];
  const CGSize fit = [self systemLayoutSizeFittingSize:CGSizeMake(k_width, 0)
                         withHorizontalFittingPriority:UILayoutPriorityRequired
                               verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
  return CGSizeMake(k_width, ceil(fit.height));
}

/* Model. */

- (UIColor *)sk_color
{
  return [UIColor colorWithHue:_h saturation:_s brightness:_v alpha:_a];
}

- (void)sk_rgb:(CGFloat *)r g:(CGFloat *)g b:(CGFloat *)b
{
  CGFloat a;
  [[self sk_color] getRed:r green:g blue:b alpha:&a];
}

- (void)sk_setRGB:(CGFloat)r g:(CGFloat)g b:(CGFloat)b
{
  CGFloat h = 0, s = 0, v = 0, a = 1;
  [[UIColor colorWithRed:r green:g blue:b alpha:1.0] getHue:&h saturation:&s brightness:&v
                                                       alpha:&a];
  /* Grey or black has no hue (or saturation): keep the last, as Blender does. */
  if (v > 0.0 && s > 0.0) {
    _h = h;
  }
  if (v > 0.0) {
    _s = s;
  }
  _v = v;
}

static NSString *hex_string(CGFloat r, CGFloat g, CGFloat b)
{
  return [NSString stringWithFormat:@"%02X%02X%02X",
                                    (int)lround(MAX(0.0, MIN(1.0, r)) * 255.0),
                                    (int)lround(MAX(0.0, MIN(1.0, g)) * 255.0),
                                    (int)lround(MAX(0.0, MIN(1.0, b)) * 255.0)];
}

/** Pushes the model into every control (no events). */
- (void)sk_syncAll
{
  _syncing = YES;
  _wheel.hue = _h;
  _wheel.saturation = _s;
  _wheel.value = _v;
  _value_strip.hue = _h;
  _value_strip.saturation = _s;
  _value_strip.value = _v;
  _value_strip.colorAlpha = 1.0;
  _alpha_strip.hue = _h;
  _alpha_strip.saturation = _s;
  _alpha_strip.value = _v;
  _alpha_strip.colorAlpha = _a;
  CGFloat r, g, b;
  [self sk_rgb:&r g:&g b:&b];
  const double rgb[3] = {r, g, b};
  const double hsv[3] = {_h, _s, _v};
  const BOOL is_hsv = _mode == SKColorPickerModeHSV;
  for (NSInteger i = 0; i < 3 && i < (NSInteger)_fields.count; i++) {
    _fields[i].value = is_hsv ? hsv[i] : rgb[i];
  }
  if (_fields.count > 3) {
    _fields[3].value = _a;
  }
  if (!_hex.isEditing) {
    _hex.text = hex_string(r, g, b);
  }
  _compare.current = [self sk_color];
  _syncing = NO;
}

- (void)sk_applyMode
{
  static NSString *const rgb_names[4] = {@"R", @"G", @"B", @"A"};
  static NSString *const hsv_names[4] = {@"H", @"S", @"V", @"A"};
  static NSString *const rgb_spoken[4] = {@"Red", @"Green", @"Blue", @"Alpha"};
  static NSString *const hsv_spoken[4] = {@"Hue", @"Saturation", @"Value", @"Alpha"};
  const BOOL is_hsv = _mode == SKColorPickerModeHSV;
  for (NSInteger i = 0; i < (NSInteger)_fields.count; i++) {
    _fields[i].label = is_hsv ? hsv_names[i] : rgb_names[i];
    _fields[i].accessibilityLabel = NSLocalizedString(is_hsv ? hsv_spoken[i] : rgb_spoken[i],
                                                      nil);
  }
  const BOOL hex = _mode == SKColorPickerModeHex;
  _fields_stack.hidden = NO;
  for (NSInteger i = 0; i < (NSInteger)_fields.count; i++) {
    /* Hex mode keeps the alpha field (hex has no alpha in Blender). */
    _fields[i].hidden = hex && i < 3;
  }
  _fields_stack.hidden = hex && _fields.count <= 3;
  _hex.hidden = !hex;
  [self sk_syncAll];
}

- (void)sk_modeChanged
{
  _mode = (SKColorPickerMode)_modes.selectedSegmentIndex;
  g_last_mode = _mode;
  [SKHaptics play:SKHapticEventSelection
           inView:_modes
               at:CGPointMake(CGRectGetMidX(_modes.bounds), CGRectGetMidY(_modes.bounds))];
  [SKTheme animate:^{
    [self sk_applyMode];
    [self layoutIfNeeded];
  }
        completion:nil];
  if (SKPopover.currentContent == self) {
    [SKPopover setCurrentPreferredSize:[self sk_preferredSize] animated:YES];
  }
}

- (void)setMode:(SKColorPickerMode)mode
{
  _mode = mode;
  _modes.selectedSegmentIndex = mode;
  [self sk_applyMode];
}

/* Edits: one swatch edit per drag or typed value (undo at the end). */

- (void)sk_beginEdit
{
  SKColorSwatch *swatch = _swatch;
  if (_edit_depth++ == 0) {
    _edit_start = swatch.color;
    [swatch sendActionsForControlEvents:UIControlEventEditingDidBegin];
  }
}

- (void)sk_endEdit
{
  if (_edit_depth == 0) {
    return;
  }
  if (--_edit_depth == 0) {
    [_swatch sendActionsForControlEvents:UIControlEventEditingDidEnd];
  }
}

/** The model changed: show it everywhere and tell the swatch. */
- (void)sk_commitModel
{
  [self sk_syncAll];
  SKColorSwatch *swatch = _swatch;
  const BOOL wrap = _edit_depth == 0;
  if (wrap) {
    [self sk_beginEdit];
  }
  swatch.color = [self sk_color];
  [swatch sendActionsForControlEvents:UIControlEventValueChanged];
  if (wrap) {
    [self sk_endEdit];
  }
}

- (void)sk_childBegan:(id)sender
{
  [self sk_beginEdit];
}

- (void)sk_childEnded:(id)sender
{
  [self sk_endEdit];
}

- (void)sk_childCancelled:(id)sender
{
  /* The child restored its value: go back to the color the edit started from. */
  SKColorSwatch *swatch = _swatch;
  if (_edit_depth > 0 && _edit_start) {
    CGFloat h = 0, s = 0, v = 0, a = 1;
    [_edit_start getHue:&h saturation:&s brightness:&v alpha:&a];
    if (s > 0.0 && v > 0.0) {
      _h = h;
    }
    _s = s;
    _v = v;
    _a = a;
    swatch.color = _edit_start;
    [self sk_syncAll];
    _edit_depth = 0;
    [swatch sendActionsForControlEvents:SKControlEventEditingCancelled];
  }
}

- (void)sk_wheelChanged
{
  if (_syncing) {
    return;
  }
  _h = _wheel.hue;
  _s = _wheel.saturation;
  [self sk_commitModel];
}

- (void)sk_valueStripChanged
{
  if (_syncing) {
    return;
  }
  _v = _value_strip.value;
  [self sk_commitModel];
}

- (void)sk_alphaStripChanged
{
  if (_syncing) {
    return;
  }
  _a = _alpha_strip.colorAlpha;
  [self sk_commitModel];
}

- (void)sk_fieldChanged:(SKNumberField *)field
{
  if (_syncing) {
    return;
  }
  const NSUInteger i = [_fields indexOfObject:field];
  if (i == 3) {
    _a = field.value;
  }
  else if (_mode == SKColorPickerModeHSV) {
    if (i == 0) {
      _h = field.value;
    }
    else if (i == 1) {
      _s = field.value;
    }
    else if (i == 2) {
      _v = field.value;
    }
  }
  else {
    CGFloat rgb[3];
    [self sk_rgb:&rgb[0] g:&rgb[1] b:&rgb[2]];
    if (i < 3) {
      rgb[i] = field.value;
    }
    [self sk_setRGB:rgb[0] g:rgb[1] b:rgb[2]];
  }
  [self sk_commitModel];
}

- (void)sk_revert
{
  CGFloat h = 0, s = 0, v = 0, a = 1;
  [_previous getHue:&h saturation:&s brightness:&v alpha:&a];
  if (s > 0.0 && v > 0.0) {
    _h = h;
  }
  _s = s;
  _v = v;
  _a = a;
  [SKHaptics play:SKHapticEventSelection
           inView:_compare
               at:CGPointMake(CGRectGetMidX(_compare.bounds) * 0.5,
                              CGRectGetMidY(_compare.bounds))];
  [self sk_commitModel];
}

/* Hex. */

- (void)textFieldDidBeginEditing:(UITextField *)field
{
  [self sk_beginEdit];
}

- (BOOL)textFieldShouldReturn:(UITextField *)field
{
  [field resignFirstResponder];
  return NO;
}

- (void)textFieldDidEndEditing:(UITextField *)field
{
  NSString *t = [[field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]
      stringByReplacingOccurrencesOfString:@"#"
                                withString:@""];
  if (t.length == 3) {
    /* "F80" → "FF8800", as Blender accepts. */
    t = [NSString stringWithFormat:@"%C%C%C%C%C%C",
                                   [t characterAtIndex:0], [t characterAtIndex:0],
                                   [t characterAtIndex:1], [t characterAtIndex:1],
                                   [t characterAtIndex:2], [t characterAtIndex:2]];
  }
  unsigned int value = 0;
  NSScanner *scanner = [NSScanner scannerWithString:t];
  const BOOL ok = t.length == 6 && [scanner scanHexInt:&value] && scanner.isAtEnd;
  if (ok) {
    [self sk_setRGB:((value >> 16) & 0xff) / 255.0
                  g:((value >> 8) & 0xff) / 255.0
                  b:(value & 0xff) / 255.0];
    [self sk_commitModel];
  }
  else {
    [SKHaptics play:SKHapticEventError
             inView:field
                 at:CGPointMake(CGRectGetMidX(field.bounds), CGRectGetMidY(field.bounds))];
    [self sk_syncAll];
  }
  [self sk_endEdit];
}

/* Eyedropper. */

- (void)sk_eyedropper
{
  SKEyedropperHandler handler = g_eyedropper;
  SKColorSwatch *swatch = _swatch;
  if (handler == nil || swatch == nil) {
    return;
  }
  /* Close first, so the next touch reaches the canvas. */
  [SKPopover dismissCurrentAnimated:YES];
  __weak SKColorSwatch *weak_swatch = swatch;
  handler(swatch, ^(UIColor *color) {
    SKColorSwatch *s = weak_swatch;
    if (s == nil || color == nil) {
      return;
    }
    [s sendActionsForControlEvents:UIControlEventEditingDidBegin];
    s.color = color;
    [s sendActionsForControlEvents:UIControlEventValueChanged];
    [s sendActionsForControlEvents:UIControlEventEditingDidEnd];
  });
}

/* Number fields open the pad inside this popover (one popover at a time). */

- (void)sk_installPadPresenter
{
  void (^previous)(SKNumberField *) = SKNumberField.padPresenter;
  if (previous == nil) {
    return; /* Fields edit inline with the system keyboard. */
  }
  _previous_pad_presenter = previous;
  __weak SKColorPicker *weak_self = self;
  SKNumberField.padPresenter = ^(SKNumberField *field) {
    SKColorPicker *picker = weak_self;
    if (picker && [field isDescendantOfView:picker]) {
      [picker sk_showPadForField:field];
    }
    else {
      previous(field);
    }
  };
}

- (void)sk_restorePadPresenter
{
  if (_previous_pad_presenter) {
    SKNumberField.padPresenter = _previous_pad_presenter;
    _previous_pad_presenter = nil;
  }
}

- (void)sk_showPadForField:(SKNumberField *)field
{
  if (_pad) {
    return;
  }
  __weak SKColorPicker *weak_self = self;
  _pad = [SKNumberPad embeddedPadForField:field
                                 onFinish:^{
                                   [weak_self sk_hidePad];
                                 }];
  _pad.frame = self.bounds;
  _pad.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  _pad.alpha = 0.0;
  [self addSubview:_pad];
  [_pad becomeFirstResponder];
  [SKTheme animate:^{
    self->_pad.alpha = 1.0;
    self->_stack.alpha = 0.0;
  }
        completion:nil];
  if (SKPopover.currentContent == self) {
    [SKPopover setCurrentPreferredSize:[_pad sizeThatFits:CGSizeZero] animated:YES];
  }
  UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, _pad);
}

- (void)sk_hidePad
{
  SKNumberPad *pad = _pad;
  _pad = nil;
  if (pad == nil) {
    return;
  }
  [SKTheme animate:^{
    pad.alpha = 0.0;
    self->_stack.alpha = 1.0;
  }
        completion:^(BOOL finished) {
          [pad removeFromSuperview];
        }];
  if (SKPopover.currentContent == self) {
    [SKPopover setCurrentPreferredSize:[self sk_preferredSize] animated:YES];
    [self becomeFirstResponder];
  }
  UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, self);
}

- (BOOL)canBecomeFirstResponder
{
  return YES;
}

- (void)sk_dismissed
{
  [self sk_restorePadPresenter];
  if (_pad) {
    SKNumberPad *pad = _pad;
    _pad = nil;
    [pad applyFromOutside];
  }
  if (_hex.isEditing) {
    [_hex resignFirstResponder];
  }
  while (_edit_depth > 0) {
    [self sk_endEdit];
  }
}

@end

/** \} */
