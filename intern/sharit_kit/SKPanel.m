/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKPanel.h"

#import "SKControl.h"
#import "SKHaptics.h"
#import "SKItems.h"
#import "SKMisc.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/* -------------------------------------------------------------------- */
/** \name Property Row
 * \{ */

/** (editors, 12-07: F5 "cut") How wide `view` would be to show all of its content: a kit
 * control's own measure (#sk_fittingWidth), a horizontal stack's items side by side (an
 * equal-width stack: its widest item for each), else the intrinsic width; 0 for no preference. */
static CGFloat sk_content_width(UIView *view, int depth)
{
  if (view == nil || view.hidden || depth > 3) {
    return 0.0;
  }
  if ([view isKindOfClass:[SKControl class]]) {
    return [(SKControl *)view sk_fittingWidth];
  }
  if ([view isKindOfClass:[UIStackView class]]) {
    UIStackView *stack = (UIStackView *)view;
    if (stack.axis != UILayoutConstraintAxisHorizontal) {
      CGFloat widest = 0.0;
      for (UIView *v in stack.arrangedSubviews) {
        widest = MAX(widest, sk_content_width(v, depth + 1));
      }
      return widest;
    }
    CGFloat sum = 0.0, widest = 0.0;
    int n = 0;
    for (UIView *v in stack.arrangedSubviews) {
      if (v.hidden) {
        continue;
      }
      const CGFloat w = sk_content_width(v, depth + 1);
      sum += w;
      widest = MAX(widest, w);
      n++;
    }
    if (n == 0 || widest <= 0.0) {
      return 0.0;
    }
    const CGFloat items = stack.distribution == UIStackViewDistributionFillEqually ? widest * n :
                                                                                     sum;
    return ceil(items + stack.spacing * (n - 1));
  }
  const CGFloat w = view.intrinsicContentSize.width;
  return (w > 0.0 && w != UIViewNoIntrinsicMetric) ? ceil(w) : 0.0;
}

@implementation SKPropertyRow {
  UILabel *_label_view;
  /** (editors, 12-07: F5 "cut") The height the row's content needs at its last width beyond
   * the standard (a label on two lines; a label above the control), for #intrinsicContentSize;
   * 0 when the standard row holds it. */
  CGFloat _label_needed_h;
}

- (instancetype)initWithLabel:(NSString *)label control:(UIView *)control decorator:(UIView *)decorator
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  _control = control;
  _decorator = decorator;
  _splitFraction = 0.4;
  _reservesDecoratorSpace = YES;
  _contentAlpha = 1.0;

  _label_view = [[UILabel alloc] init];
  _label_view.textAlignment = NSTextAlignmentRight;
  _label_view.textColor = SKTheme.labelSecondary;
  _label_view.lineBreakMode = NSLineBreakByTruncatingMiddle;
  _label_view.isAccessibilityElement = NO; /* The control carries the name. */
  [self addSubview:_label_view];
  [self addSubview:control];
  if (decorator) {
    [self addSubview:decorator];
  }
  self.label = label;
  [self sk_registerForKitTraitChanges:@selector(sk_traitsChanged)];
  [self sk_traitsChanged];
  return self;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  return [self initWithLabel:nil control:[[UIView alloc] init] decorator:nil];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
  return [self initWithLabel:nil control:[[UIView alloc] init] decorator:nil];
}

- (void)setLabel:(NSString *)label
{
  _label = [label copy];
  _label_view.text = _labelHidden ? nil : label;
  if (_control.accessibilityLabel.length == 0 && label.length) {
    _control.accessibilityLabel = SKSpoken(label);
  }
}

- (void)setLabelHidden:(BOOL)labelHidden
{
  _labelHidden = labelHidden;
  _label_view.text = labelHidden ? nil : _label;
}

- (void)setSplitFraction:(CGFloat)splitFraction
{
  _splitFraction = splitFraction;
  [self setNeedsLayout];
}

- (void)setContentAlpha:(CGFloat)contentAlpha
{
  _contentAlpha = contentAlpha;
  _label_view.alpha = contentAlpha;
}

- (void)sk_traitsChanged
{
  _label_view.font = [SKTheme bodyFontForTraits:self.traitCollection];
  _label_view.textColor = SKTheme.labelSecondary;
  [self invalidateIntrinsicContentSize];
  [self setNeedsLayout];
}

- (CGFloat)sk_controlHeight
{
  const CGFloat standard = [SKTheme controlHeightForTraits:self.traitCollection];
  const CGSize intrinsic = _control.intrinsicContentSize;
  if (intrinsic.height > 0.0 && intrinsic.height != UIViewNoIntrinsicMetric) {
    return MAX(standard, intrinsic.height);
  }
  return standard;
}

- (CGSize)intrinsicContentSize
{
  const CGFloat row = [SKTheme rowHeightForTraits:self.traitCollection];
  const CGFloat control = [self sk_controlHeight];
  const CGFloat pad = row - [SKTheme controlHeightForTraits:self.traitCollection];
  return CGSizeMake(UIViewNoIntrinsicMetric, MAX(MAX(row, control + pad), _label_needed_h + pad));
}

/** (editors, 12-07: F5 "cut"; HIG "Typography": text that doesn't fit wraps, it is not clipped)
 * Fits the label in its column `width` wide: one line when it fits; else two lines broken between
 * words (right-aligned as before), when every word fits the width; else (a word wider than the
 * column) the text shrinks to fit, down to 80 %; past that, the middle is cut as before. Returns
 * the height the label needs. */
- (CGFloat)sk_fitLabelToWidth:(CGFloat)width
{
  UIFont *font = _label_view.font;
  NSString *text = _label_view.text;
  _label_view.numberOfLines = 1;
  _label_view.lineBreakMode = NSLineBreakByTruncatingMiddle;
  _label_view.adjustsFontSizeToFitWidth = NO;
  const CGFloat one = font ? ceil(font.lineHeight) : 0.0;
  if (text.length == 0 || font == nil || width <= 0.0) {
    return one;
  }
  NSDictionary *attrs = @{NSFontAttributeName : font};
  CGFloat (^width_of)(NSString *) = ^CGFloat(NSString *t) {
    return ceil([t sizeWithAttributes:attrs].width);
  };
  if (width_of(text) <= width) {
    return one;
  }
  BOOL words_fit = YES;
  for (NSString *word in [text componentsSeparatedByCharactersInSet:NSCharacterSet
                                                                        .whitespaceCharacterSet])
  {
    words_fit = words_fit && width_of(word) <= width;
  }
  if (words_fit) {
    const CGRect wrapped = [text boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX)
                                              options:NSStringDrawingUsesLineFragmentOrigin
                                           attributes:attrs
                                              context:nil];
    if (ceil(wrapped.size.height) <= ceil(font.lineHeight * 2.0) + 1.0) {
      _label_view.numberOfLines = 2;
      _label_view.lineBreakMode = NSLineBreakByWordWrapping;
      return ceil(wrapped.size.height);
    }
  }
  const CGFloat k_min_scale = 0.8;
  if (width_of(text) * k_min_scale <= width) {
    _label_view.adjustsFontSizeToFitWidth = YES;
    _label_view.minimumScaleFactor = k_min_scale;
  }
  return one;
}

/** (editors, 12-07: F5 "cut") How wide the control would be to show all of its content (a
 * pull-down's value, a data-block's name, a row of toggles' titles): its intrinsic width, else
 * the width its constraints need; 0 when it has no preference (a number field, a slider). */
- (CGFloat)sk_controlFittingWidth
{
  return sk_content_width(_control, 0);
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGRect b = self.bounds;
  const CGFloat gap = 8.0;
  /* The decorator column: one icon wide, or the decorator's own width (lock toggles and
   * keyframe dots side by side). */
  CGFloat deco_w = (_decorator || _reservesDecoratorSpace) ?
                       [SKTheme iconSizeForTraits:self.traitCollection] + 12.0 :
                       0.0;
  if (_decorator) {
    const CGFloat w = [_decorator systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].width;
    if (w > 0.0) {
      deco_w = MAX(deco_w, w);
    }
  }
  const CGFloat standard = [SKTheme controlHeightForTraits:self.traitCollection];
  const CGFloat pad = MAX(0.0, [SKTheme rowHeightForTraits:self.traitCollection] - standard);
  const CGFloat label_w = round(b.size.width * _splitFraction);
  const BOOL has_label = _splitFraction > 0.0 && !_labelHidden && _label.length > 0;
  /* (editors, 12-07: F5 "cut"; HIG "Layout": when a control's content can't fit beside its
   * label, the label goes above it and the control takes the row's whole width, as iOS's own
   * settings rows do at large text sizes; never a clipped value.) */
  const CGFloat fitting = has_label ? [self sk_controlFittingWidth] : 0.0;
  const BOOL stacked = has_label &&
                       fitting > MAX(0.0, b.size.width - label_w - deco_w) + 0.5 &&
                       b.size.width - deco_w > b.size.width - label_w - deco_w + 0.5;
  CGFloat want = 0.0;

  if (stacked) {
    _label_view.hidden = NO;
    _label_view.textAlignment = NSTextAlignmentNatural;
    const CGFloat width = MAX(0.0, b.size.width - deco_w);
    const CGFloat label_h = [self sk_fitLabelToWidth:width];
    const CGFloat control_h = [self sk_controlHeight];
    const CGFloat top = round(pad * 0.5);
    _label_view.frame = CGRectMake(0.0, top, width, label_h);
    const CGFloat cy = top + label_h + 2.0;
    _control.frame = CGRectMake(0.0, cy, width, control_h);
    if (_decorator) {
      _decorator.frame = CGRectMake(b.size.width - deco_w, cy, deco_w, control_h);
    }
    want = label_h + 2.0 + control_h;
  }
  else {
    _label_view.textAlignment = NSTextAlignmentRight;
    const CGFloat control_h = MIN(b.size.height, [self sk_controlHeight]);
    const CGFloat y = round((b.size.height - control_h) * 0.5);
    CGFloat x = 0.0;
    if (_splitFraction > 0.0) {
      _label_view.hidden = NO;
      /* The label sits on the control's first line (vector stacks are taller); two lines of it
       * centred on that line, the row taller when they need it (#sk_fitLabelToWidth). */
      const CGFloat line = MIN(standard, control_h);
      const CGFloat needed = [self sk_fitLabelToWidth:label_w - gap];
      const CGFloat label_h = MAX(line, needed);
      _label_view.frame = CGRectMake(
          0.0, MAX(0.0, round(y + (line - label_h) * 0.5)), label_w - gap, label_h);
      x = label_w;
      want = needed > line + 0.5 ? needed : 0.0;
    }
    else {
      _label_view.hidden = YES;
    }
    const CGFloat control_w = MAX(0.0, b.size.width - x - deco_w);
    _control.frame = CGRectMake(x, y, control_w, control_h);
    if (_decorator) {
      /* The decorator column spans the control: one glyph per line of a vector stack (the
       * stacks inside fill equally), a single glyph centered on a one-line control. */
      _decorator.frame = CGRectMake(b.size.width - deco_w, y, deco_w, control_h);
    }
  }
  if (fabs(want - _label_needed_h) > 0.5) {
    _label_needed_h = want;
    [self invalidateIntrinsicContentSize];
  }
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Section
 * \{ */

@interface SKSectionHeader : UIControl
@property(nonatomic, strong) UIImageView *chevron;
@property(nonatomic, strong) UILabel *titleLabel;
@property(nonatomic, strong) UIImageView *grip;
@property(nonatomic, copy) NSArray<UIView *> *accessories;
@property(nonatomic, strong, nullable) UIView *leading;
@property(nonatomic) BOOL subsection;
@end

@implementation SKSectionHeader

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _chevron = [[UIImageView alloc] init];
  _chevron.tintColor = SKTheme.labelSecondary;
  _chevron.contentMode = UIViewContentModeCenter;
  [self addSubview:_chevron];
  _titleLabel = [[UILabel alloc] init];
  _titleLabel.textColor = SKTheme.labelPrimary;
  [self addSubview:_titleLabel];
  _grip = [[UIImageView alloc] init];
  _grip.tintColor = SKTheme.labelTertiary;
  _grip.contentMode = UIViewContentModeCenter;
  _grip.hidden = YES;
  [self addSubview:_grip];
  _accessories = @[];
  self.isAccessibilityElement = YES;
  self.accessibilityTraits = UIAccessibilityTraitButton | UIAccessibilityTraitHeader;
  return self;
}

/** A header is as tall as a row of its density (36 pt in a compact set): its touch area is the
 * 44 pt the HIG asks of every control all the same, the missing height shared above and below
 * it, as the kit's other controls do (#SKControl). Where a row lies under that margin the row is
 * hit first (it is in front), so nothing of a row's own area is taken. Found by the node
 * inspector's check (brushes, 11-24: "touch 36 pt high"). */
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  if (self.hidden || self.alpha < 0.01) {
    return NO;
  }
  const CGFloat dy = MAX(0.0, (SKTheme.minimumHitSize - self.bounds.size.height) * 0.5);
  return CGRectContainsPoint(CGRectInset(self.bounds, 0.0, -dy), point);
}

- (void)setAccessories:(NSArray<UIView *> *)accessories
{
  for (UIView *v in _accessories) {
    [v removeFromSuperview];
  }
  _accessories = [accessories copy];
  for (UIView *v in _accessories) {
    [self addSubview:v];
  }
  [self setNeedsLayout];
}

- (void)setLeading:(UIView *)leading
{
  [_leading removeFromSuperview];
  _leading = leading;
  if (leading) {
    [self addSubview:leading];
  }
  [self setNeedsLayout];
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  UITraitCollection *traits = self.traitCollection;
  const CGRect b = self.bounds;
  const CGFloat pad = [SKTheme paddingForDensity:[SKTheme densityForTraits:traits]];
  const CGFloat icon = [SKTheme iconSizeForTraits:traits];
  const CGFloat control_h = [SKTheme controlHeightForTraits:traits];

  _titleLabel.font = _subsection ? [SKTheme bodyFontForTraits:traits] :
                                   [SKTheme titleFontForTraits:traits];
  _chevron.image = [SKIcons symbol:@"chevron.right" size:icon * 0.85];
  _grip.image = [SKIcons symbol:@"line.3.horizontal" size:icon];

  CGFloat x = pad;
  _chevron.frame = CGRectMake(x, 0.0, icon, b.size.height);
  x += icon + 6.0;
  /* (The leading view is placed after the accessories: with no title it takes the width they
   * leave, a modifier header's type icon and name field.) */
  const CGFloat leading_x = x;

  CGFloat right = b.size.width - pad;
  if (!_grip.hidden) {
    _grip.frame = CGRectMake(right - 28.0, 0.0, 28.0, b.size.height);
    right -= 34.0;
  }
  for (UIView *v in _accessories.reverseObjectEnumerator) {
    CGSize s = v.intrinsicContentSize;
    if (s.width <= 0.0 || s.width == UIViewNoIntrinsicMetric) {
      s.width = control_h;
    }
    s.width = MIN(s.width, b.size.width * 0.45);
    v.frame = CGRectMake(right - s.width,
                         round((b.size.height - control_h) * 0.5),
                         s.width,
                         control_h);
    right -= s.width + 6.0;
  }
  if (_leading) {
    /* Its own size first: a frame-laid control (a switch, whose track sits at its trailing
     * edge) measures nothing through Auto Layout, and a frame narrower than its track drew the
     * track back over the chevron (Sculpt's Dyntopo header). */
    CGSize s = _leading.intrinsicContentSize;
    if (s.width <= 0.0 || s.width == UIViewNoIntrinsicMetric) {
      s = [_leading systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
    }
    const BOOL untitled = _titleLabel.text.length == 0;
    const CGFloat room = MAX(0.0, right - leading_x);
    const CGFloat w = untitled ? room :
                                 ((s.width > 0.0) ? MIN(s.width, b.size.width * 0.3) : control_h);
    _leading.frame = CGRectMake(leading_x, round((b.size.height - control_h) * 0.5), w, control_h);
    x = leading_x + w + 6.0;
  }
  _titleLabel.frame = CGRectMake(x, 0.0, MAX(0.0, right - x), b.size.height);
}

@end

@implementation SKSection {
  SKSectionHeader *_header;
  UIView *_background;
  UIStackView *_body;
  NSLayoutConstraint *_header_height;
  NSMutableArray<UIView *> *_rows;
}

- (instancetype)initWithTitle:(NSString *)title identifier:(NSString *)identifier
{
  if (!(self = [super initWithFrame:CGRectZero])) {
    return nil;
  }
  _title = [title copy];
  _identifier = [identifier copy];
  /* (Its identifier names it for UI tests too: a modifier's card, a panel's section.) */
  self.accessibilityIdentifier = identifier;
  _expanded = YES;
  _rows = [NSMutableArray array];

  _background = [[UIView alloc] init];
  _background.backgroundColor = SKTheme.section;
  _background.layer.cornerRadius = SKTheme.sectionCornerRadius;
  _background.layer.cornerCurve = kCACornerCurveContinuous;
  _background.translatesAutoresizingMaskIntoConstraints = NO;
  [self addSubview:_background];

  _header = [[SKSectionHeader alloc] init];
  _header.titleLabel.text = title;
  _header.accessibilityLabel = SKSpoken(title);
  _header.translatesAutoresizingMaskIntoConstraints = NO;
  [_header addTarget:self
                action:@selector(sk_headerTapped)
      forControlEvents:UIControlEventTouchUpInside];
  [self addSubview:_header];

  _body = [[UIStackView alloc] init];
  _body.axis = UILayoutConstraintAxisVertical;
  _body.spacing = 2.0;
  _body.translatesAutoresizingMaskIntoConstraints = NO;
  _body.layoutMarginsRelativeArrangement = YES;
  [self addSubview:_body];

  _header_height = [_header.heightAnchor constraintEqualToConstant:44.0];
  NSLayoutConstraint *body_bottom = [_body.bottomAnchor constraintEqualToAnchor:self.bottomAnchor];
  body_bottom.priority = UILayoutPriorityDefaultHigh;
  [NSLayoutConstraint activateConstraints:@[
    [_background.topAnchor constraintEqualToAnchor:self.topAnchor],
    [_background.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
    [_background.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
    [_background.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    [_header.topAnchor constraintEqualToAnchor:self.topAnchor],
    [_header.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
    [_header.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
    _header_height,
    [_body.topAnchor constraintEqualToAnchor:_header.bottomAnchor],
    [_body.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
    [_body.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
    body_bottom,
  ]];
  [self sk_registerForKitTraitChanges:@selector(sk_traitsChanged)];
  [self sk_traitsChanged];
  [self sk_updateChevronAnimated:NO];
  return self;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  return [self initWithTitle:@"" identifier:@""];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
  return [self initWithTitle:@"" identifier:@""];
}

- (void)setHeaderHidden:(BOOL)headerHidden
{
  if (_headerHidden != headerHidden) {
    _headerHidden = headerHidden;
    _header.hidden = headerHidden;
    [self sk_traitsChanged];
  }
}

- (UIView *)headerView
{
  return _header;
}

- (NSArray<UIView *> *)rows
{
  return [_rows copy];
}

- (void)setTitle:(NSString *)title
{
  _title = [title copy];
  _header.titleLabel.text = title;
  _header.accessibilityLabel = SKSpoken(title);
}

/** The card behind the section: solid on a page, a faint fill on glass (#onGlass). */
- (void)sk_applyBackground
{
  if (_onGlass) {
    _background.backgroundColor = [UIColor colorWithWhite:1.0 alpha:_subsection ? 0.04 : 0.06];
    _background.layer.cornerRadius = _subsection ? SKTheme.fieldCornerRadius :
                                                   SKTheme.sectionCornerRadius;
    const BOOL border = SKTheme.increaseContrast;
    _background.layer.borderWidth = border ? 1.0 : 0.0;
    _background.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.3].CGColor;
    return;
  }
  _background.layer.borderWidth = 0.0;
  /* Sub-panels sit inside their parent's body: a lighter fill, indented by the parent's body
   * margins. */
  _background.backgroundColor = _subsection ? [UIColor colorWithWhite:1.0 alpha:0.04] :
                                              SKTheme.section;
  _background.layer.cornerRadius = _subsection ? SKTheme.fieldCornerRadius + 2.0 :
                                                 SKTheme.sectionCornerRadius;
}

- (void)setOnGlass:(BOOL)onGlass
{
  _onGlass = onGlass;
  [self sk_applyBackground];
  for (UIView *row in _rows) {
    if ([row isKindOfClass:SKSection.class]) {
      ((SKSection *)row).onGlass = onGlass;
    }
  }
}

- (void)setSubsection:(BOOL)subsection
{
  _subsection = subsection;
  _header.subsection = subsection;
  [self sk_applyBackground];
  [self sk_traitsChanged];
}

- (void)setHeaderAccessoryViews:(NSArray<UIView *> *)views
{
  _headerAccessoryViews = [views copy];
  _header.accessories = _headerAccessoryViews;
}

- (void)setHeaderLeadingView:(UIView *)view
{
  _headerLeadingView = view;
  _header.leading = view;
}

- (void)setShowsReorderGrip:(BOOL)showsReorderGrip
{
  _showsReorderGrip = showsReorderGrip;
  _header.grip.hidden = !showsReorderGrip;
  [_header setNeedsLayout];
}

- (UIView *)sk_gripView
{
  return _showsReorderGrip ? _header.grip : nil;
}

- (void)sk_traitsChanged
{
  UITraitCollection *traits = self.traitCollection;
  const SKDensity density = [SKTheme densityForTraits:traits];
  const CGFloat pad = [SKTheme paddingForDensity:density];
  _header_height.constant = _headerHidden ?
                                0.0 :
                                [SKTheme rowHeightForTraits:traits] + (_subsection ? 0.0 : 4.0);
  /* (No header: the same padding above the first row as below the last.) */
  const CGFloat below = _expanded ? pad * 0.75 : 0.0;
  _body.directionalLayoutMargins = _plain ?
                                       NSDirectionalEdgeInsetsZero :
                                       NSDirectionalEdgeInsetsMake(_headerHidden ? below : 0.0, pad,
                                                                   below, pad);
  _body.spacing = _plain ? 0.0 : 2.0;
  [self sk_applyBackground]; /* (Increase Contrast's border.) */
  [_header setNeedsLayout];
}

/** The header's touch margin reaches above the section's own top edge (#SKSectionHeader): a
 * touch there is the header's, so the section says it is inside. */
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
  if ([super pointInside:point withEvent:event]) {
    return YES;
  }
  if (_headerHidden || _header.hidden || self.hidden || self.alpha < 0.01) {
    return NO;
  }
  return [_header pointInside:[self convertPoint:point toView:_header] withEvent:event];
}

- (void)setPlain:(BOOL)plain
{
  _plain = plain;
  _background.hidden = plain;
  for (UIView *row in _rows) {
    if ([row isKindOfClass:SKPropertyRow.class]) {
      ((SKPropertyRow *)row).reservesDecoratorSpace = !plain;
    }
  }
  [self sk_traitsChanged];
}

- (void)addRow:(UIView *)row
{
  [self insertRow:row atIndex:_rows.count];
}

- (void)insertRow:(UIView *)row atIndex:(NSUInteger)index
{
  index = MIN(index, _rows.count);
  [_rows insertObject:row atIndex:index];
  [_body insertArrangedSubview:row atIndex:index];
  row.hidden = !_expanded;
  if (_onGlass && [row isKindOfClass:SKSection.class]) {
    ((SKSection *)row).onGlass = YES; /* (A sub-panel on glass too.) */
  }
  if (_plain && [row isKindOfClass:SKPropertyRow.class]) {
    ((SKPropertyRow *)row).reservesDecoratorSpace = NO;
  }
}

- (void)removeAllRows
{
  for (UIView *row in _rows) {
    [row removeFromSuperview];
  }
  [_rows removeAllObjects];
}

- (void)sk_headerTapped
{
  [self setExpanded:!_expanded animated:YES];
  [SKHaptics play:SKHapticEventSelection inView:_header at:_header.chevron.center];
  if (_onToggle) {
    _onToggle(self, _expanded);
  }
}

- (void)setExpanded:(BOOL)expanded
{
  [self setExpanded:expanded animated:NO];
}

- (void)setExpanded:(BOOL)expanded animated:(BOOL)animated
{
  if (_expanded == expanded && animated) {
    return;
  }
  _expanded = expanded;
  _header.accessibilityValue = expanded ? @"Expanded" : @"Collapsed";
  void (^apply)(void) = ^{
    for (UIView *row in self->_rows) {
      row.hidden = !expanded;
      row.alpha = expanded ? 1.0 : 0.0;
    }
    [self sk_traitsChanged];
    [self sk_updateChevronAnimated:NO];
    [self.superview layoutIfNeeded];
  };
  if (animated) {
    [SKTheme animate:apply completion:nil];
  }
  else {
    apply();
  }
}

- (void)sk_updateChevronAnimated:(BOOL)animated
{
  _header.chevron.transform = _expanded ? CGAffineTransformMakeRotation(M_PI_2) :
                                          CGAffineTransformIdentity;
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Section Stack
 * \{ */

@interface SKSection (SKPrivate)
- (nullable UIView *)sk_gripView;
@end

@interface SKSectionStack () <UIGestureRecognizerDelegate>
@end

@implementation SKSectionStack {
  /* The stack's margins in its scroll view: top, bottom, leading, trailing (none when plain). */
  NSArray<NSLayoutConstraint *> *_margins;
  UIScrollView *_scroll;
  UIStackView *_stack;
  NSMutableArray<SKSection *> *_sections;
  UILongPressGestureRecognizer *_hold;

  /* Reorder. */
  SKSection *_drag_section;
  UIView *_drag_snapshot;
  NSUInteger _drag_from;
  CGFloat _drag_offset;

  /* Drag-collapse. */
  BOOL _collapse_drag;
  BOOL _collapse_target;
  NSMutableSet<SKSection *> *_collapse_done;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _sections = [NSMutableArray array];
  _allowsDragCollapse = YES;

  _scroll = [[SKScrollView alloc] init];
  _scroll.translatesAutoresizingMaskIntoConstraints = NO;
  _scroll.alwaysBounceVertical = YES;
  _scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
  [self addSubview:_scroll];

  _stack = [[UIStackView alloc] init];
  _stack.axis = UILayoutConstraintAxisVertical;
  _stack.spacing = 6.0;
  _stack.translatesAutoresizingMaskIntoConstraints = NO;
  [_scroll addSubview:_stack];

  UILayoutGuide *content = _scroll.contentLayoutGuide;
  UILayoutGuide *frame_guide = _scroll.frameLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [_scroll.topAnchor constraintEqualToAnchor:self.topAnchor],
    [_scroll.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
    [_scroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
    [_scroll.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
  ]];
  _margins = @[
    [_stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:8.0],
    [_stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-16.0],
    [_stack.leadingAnchor constraintEqualToAnchor:frame_guide.leadingAnchor constant:8.0],
    [_stack.trailingAnchor constraintEqualToAnchor:frame_guide.trailingAnchor constant:-8.0],
  ];
  [NSLayoutConstraint activateConstraints:_margins];

  _hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                        action:@selector(sk_hold:)];
  _hold.minimumPressDuration = 0.3;
  _hold.delegate = self;
  [self addGestureRecognizer:_hold];
  return self;
}

- (UIScrollView *)scrollView
{
  return _scroll;
}

- (NSArray<SKSection *> *)sections
{
  return [_sections copy];
}

- (void)setPlain:(BOOL)plain
{
  _plain = plain;
  const CGFloat margins[4] = {8.0, -16.0, 8.0, -8.0};
  for (NSUInteger i = 0; i < _margins.count && i < 4; i++) {
    _margins[i].constant = plain ? 0.0 : margins[i];
  }
  _stack.spacing = plain ? 0.0 : 6.0;
}

- (void)setOnGlass:(BOOL)onGlass
{
  _onGlass = onGlass;
  for (SKSection *section in _sections) {
    section.onGlass = onGlass;
  }
}

- (void)addSection:(SKSection *)section
{
  if (_onGlass) {
    section.onGlass = YES;
  }
  [_sections addObject:section];
  [_stack addArrangedSubview:section];
}

- (void)addView:(UIView *)view
{
  [_stack addArrangedSubview:view];
}

- (void)removeAllSections
{
  for (UIView *v in _stack.arrangedSubviews) {
    [v removeFromSuperview];
  }
  [_sections removeAllObjects];
}

/** The top-level section whose header is under `point` (in self), or nil. */
- (SKSection *)sk_sectionWithHeaderAt:(CGPoint)point
{
  for (SKSection *s in _sections) {
    const CGRect r = [s.headerView convertRect:s.headerView.bounds toView:self];
    if (CGRectContainsPoint(r, point)) {
      return s;
    }
  }
  return nil;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture
{
  if (gesture != _hold) {
    return YES;
  }
  const CGPoint p = [gesture locationInView:self];
  SKSection *s = [self sk_sectionWithHeaderAt:p];
  if (s == nil) {
    return NO;
  }
  UIView *grip = [s sk_gripView];
  if (grip && _onReorder) {
    const CGRect g = CGRectInset([grip convertRect:grip.bounds toView:self], -12.0, -6.0);
    if (CGRectContainsPoint(g, p)) {
      return YES;
    }
  }
  return _allowsDragCollapse;
}

- (void)sk_hold:(UILongPressGestureRecognizer *)gesture
{
  const CGPoint p = [gesture locationInView:self];
  switch (gesture.state) {
    case UIGestureRecognizerStateBegan: {
      SKSection *s = [self sk_sectionWithHeaderAt:p];
      UIView *grip = [s sk_gripView];
      const BOOL on_grip = grip && _onReorder &&
                           CGRectContainsPoint(
                               CGRectInset([grip convertRect:grip.bounds toView:self], -12.0, -6.0),
                               p);
      if (on_grip) {
        [self sk_beginReorder:s at:p];
      }
      else if (s) {
        _collapse_drag = YES;
        _collapse_target = !s.expanded;
        _collapse_done = [NSMutableSet setWithObject:s];
        [s setExpanded:_collapse_target animated:YES];
        if (s.onToggle) {
          s.onToggle(s, _collapse_target);
        }
        [SKHaptics play:SKHapticEventPickUp inView:self at:p];
      }
      break;
    }
    case UIGestureRecognizerStateChanged:
      if (_drag_section) {
        [self sk_moveReorderTo:p];
      }
      else if (_collapse_drag) {
        SKSection *s = [self sk_sectionWithHeaderAt:p];
        if (s && ![_collapse_done containsObject:s]) {
          [_collapse_done addObject:s];
          [s setExpanded:_collapse_target animated:YES];
          if (s.onToggle) {
            s.onToggle(s, _collapse_target);
          }
          [SKHaptics play:SKHapticEventSelection inView:self at:p];
        }
      }
      break;
    default:
      if (_drag_section) {
        [self sk_endReorder];
      }
      _collapse_drag = NO;
      _collapse_done = nil;
      break;
  }
}

- (void)sk_beginReorder:(SKSection *)section at:(CGPoint)p
{
  _drag_section = section;
  _drag_from = [_sections indexOfObject:section];
  _drag_snapshot = [section snapshotViewAfterScreenUpdates:NO];
  _drag_snapshot.frame = [section convertRect:section.bounds toView:self];
  _drag_snapshot.layer.shadowColor = UIColor.blackColor.CGColor;
  _drag_snapshot.layer.shadowOpacity = 0.4f;
  _drag_snapshot.layer.shadowRadius = 12.0;
  _drag_offset = p.y - _drag_snapshot.frame.origin.y;
  [self addSubview:_drag_snapshot];
  section.alpha = 0.0;
  [SKTheme animate:^{
    self->_drag_snapshot.transform = CGAffineTransformMakeScale(1.02, 1.02);
  }
        completion:nil];
  [SKHaptics play:SKHapticEventPickUp inView:self at:p];
}

- (void)sk_moveReorderTo:(CGPoint)p
{
  CGRect f = _drag_snapshot.frame;
  f.origin.y = p.y - _drag_offset;
  _drag_snapshot.center = CGPointMake(_drag_snapshot.center.x, f.origin.y + f.size.height * 0.5);

  /* Find the slot whose midpoint the dragged section's middle has passed. */
  const CGFloat mid = [self convertPoint:_drag_snapshot.center toView:_stack].y;
  NSUInteger target = 0;
  for (SKSection *s in _sections) {
    if (s == _drag_section) {
      continue;
    }
    if (mid > CGRectGetMidY(s.frame)) {
      target++;
    }
  }
  const NSUInteger current = [_sections indexOfObject:_drag_section];
  if (target != current) {
    [_sections removeObjectAtIndex:current];
    [_sections insertObject:_drag_section atIndex:target];
    /* Arranged index: sections may share the stack with other views; keep their relative order
     * by moving the dragged section next to its new neighbour. */
    NSUInteger arranged_index;
    if (target + 1 < _sections.count) {
      arranged_index = [_stack.arrangedSubviews indexOfObject:_sections[target + 1]];
      if ([_stack.arrangedSubviews indexOfObject:_drag_section] < arranged_index) {
        arranged_index--;
      }
    }
    else {
      arranged_index = _stack.arrangedSubviews.count - 1;
    }
    [SKTheme animate:^{
      [self->_stack removeArrangedSubview:self->_drag_section];
      [self->_stack insertArrangedSubview:self->_drag_section atIndex:arranged_index];
      [self->_stack layoutIfNeeded];
    }
          completion:nil];
    [SKHaptics play:SKHapticEventSelection inView:self at:p];
  }
}

- (void)sk_endReorder
{
  SKSection *section = _drag_section;
  UIView *snapshot = _drag_snapshot;
  const NSUInteger from = _drag_from;
  const NSUInteger to = [_sections indexOfObject:section];
  _drag_section = nil;
  _drag_snapshot = nil;
  const CGRect final_frame = [section convertRect:section.bounds toView:self];
  [SKTheme animate:^{
    snapshot.transform = CGAffineTransformIdentity;
    snapshot.frame = final_frame;
  }
      completion:^(BOOL finished) {
        section.alpha = 1.0;
        [snapshot removeFromSuperview];
      }];
  [SKHaptics play:SKHapticEventDrop inView:self at:snapshot.center];
  if (from != to && _onReorder) {
    _onReorder(from, to);
  }
}

@end

/** \} */
