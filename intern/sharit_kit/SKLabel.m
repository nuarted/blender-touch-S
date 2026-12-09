/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 */

#import "SKLabel.h"

#import "SKItems.h"
#import "SKMisc.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/* -------------------------------------------------------------------- */
/** \name Markdown
 * \{ */

static UIFont *style_font(SKLabelStyle style, UITraitCollection *traits)
{
  switch (style) {
    case SKLabelStyleSmall:
      return [SKTheme smallFontForTraits:traits];
    case SKLabelStyleTitle:
      return [SKTheme titleFontForTraits:traits];
    case SKLabelStyleBody:
    case SKLabelStyleSecondary:
      return [SKTheme bodyFontForTraits:traits];
  }
  return [SKTheme bodyFontForTraits:traits];
}

static UIColor *style_color(SKLabelStyle style)
{
  switch (style) {
    case SKLabelStyleSecondary:
    case SKLabelStyleSmall:
      return SKTheme.labelSecondary;
    case SKLabelStyleBody:
    case SKLabelStyleTitle:
      return SKTheme.labelPrimary;
  }
  return SKTheme.labelPrimary;
}

static UIFont *font_with_traits(UIFont *font, UIFontDescriptorSymbolicTraits add, CGFloat size)
{
  UIFontDescriptor *desc = [font.fontDescriptor
      fontDescriptorWithSymbolicTraits:font.fontDescriptor.symbolicTraits | add];
  return desc ? [UIFont fontWithDescriptor:desc size:size] : [font fontWithSize:size];
}

/** Inline Markdown (Foundation's parser, inline only) with SHARiT's fonts applied. */
static NSAttributedString *inline_markdown(NSString *text,
                                           UIFont *base,
                                           UIColor *color,
                                           UITraitCollection *traits)
{
  NSAttributedStringMarkdownParsingOptions *options =
      [[NSAttributedStringMarkdownParsingOptions alloc] init];
  options.interpretedSyntax = NSAttributedStringMarkdownInterpretedSyntaxInlineOnlyPreservingWhitespace;
  options.failurePolicy = NSAttributedStringMarkdownParsingFailureReturnPartiallyParsedIfPossible;
  NSAttributedString *parsed = [[NSAttributedString alloc] initWithMarkdownString:text
                                                                          options:options
                                                                          baseURL:nil
                                                                            error:nil];
  if (parsed == nil) {
    return [[NSAttributedString alloc] initWithString:text
                                           attributes:@{
                                             NSFontAttributeName : base,
                                             NSForegroundColorAttributeName : color,
                                           }];
  }
  NSMutableAttributedString *out = [[NSMutableAttributedString alloc]
      initWithString:parsed.string];
  UIFont *mono = [UIFont monospacedSystemFontOfSize:base.pointSize * 0.92
                                             weight:UIFontWeightRegular];
  [parsed enumerateAttributesInRange:NSMakeRange(0, parsed.length)
                             options:0
                          usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attrs,
                                       NSRange range,
                                       BOOL *stop) {
                            const NSUInteger intent =
                                [attrs[NSInlinePresentationIntentAttributeName]
                                    unsignedIntegerValue];
                            UIFontDescriptorSymbolicTraits add = 0;
                            if (intent & NSInlinePresentationIntentStronglyEmphasized) {
                              add |= UIFontDescriptorTraitBold;
                            }
                            if (intent & NSInlinePresentationIntentEmphasized) {
                              add |= UIFontDescriptorTraitItalic;
                            }
                            UIFont *font = (intent & NSInlinePresentationIntentCode) ?
                                               mono :
                                               (add ? font_with_traits(base, add, base.pointSize) :
                                                      base);
                            NSMutableDictionary *a = [NSMutableDictionary dictionary];
                            a[NSFontAttributeName] = font;
                            a[NSForegroundColorAttributeName] = color;
                            if (intent & NSInlinePresentationIntentCode) {
                              a[NSBackgroundColorAttributeName] = SKTheme.fieldFill;
                            }
                            if (intent & NSInlinePresentationIntentStrikethrough) {
                              a[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
                            }
                            id link = attrs[NSLinkAttributeName];
                            if (link) {
                              a[NSLinkAttributeName] = link;
                              a[NSForegroundColorAttributeName] = SKTheme.accent;
                            }
                            [out setAttributes:a range:range];
                          }];
  return out;
}

static NSParagraphStyle *indent_style(CGFloat indent, CGFloat spacing)
{
  NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
  para.firstLineHeadIndent = 0.0;
  para.headIndent = indent;
  para.tabStops = @[ [[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft
                                                     location:indent
                                                      options:@{}] ];
  para.defaultTabInterval = indent;
  para.paragraphSpacing = spacing;
  return para;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Label
 * \{ */

@interface SKLabel () <UITextViewDelegate>
@end

@implementation SKLabel {
  UIStackView *_row;
  UIImageView *_icon_view;
  UILabel *_label;
  UITextView *_text_view; /* Markdown with links. */
  NSLayoutConstraint *_icon_w;
  NSLayoutConstraint *_icon_h;
  BOOL _lines_set;
}

+ (instancetype)labelWithText:(NSString *)text icon:(NSString *)icon
{
  SKLabel *label = [[SKLabel alloc] initWithFrame:CGRectZero];
  label.text = text;
  label.icon = icon;
  return label;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _numberOfLines = 1;
  _textAlignment = NSTextAlignmentNatural;
  self.backgroundColor = UIColor.clearColor;
  self.accessibilityTraits = UIAccessibilityTraitStaticText;

  _icon_view = [[UIImageView alloc] init];
  _icon_view.contentMode = UIViewContentModeCenter;
  _icon_view.hidden = YES;
  _icon_view.translatesAutoresizingMaskIntoConstraints = NO;
  _icon_w = [_icon_view.widthAnchor constraintEqualToConstant:16.0];
  _icon_h = [_icon_view.heightAnchor constraintEqualToConstant:16.0];
  _icon_w.active = _icon_h.active = YES;
  [_icon_view setContentHuggingPriority:UILayoutPriorityRequired
                                forAxis:UILayoutConstraintAxisHorizontal];

  _label = [[UILabel alloc] init];
  _label.lineBreakMode = NSLineBreakByTruncatingTail;
  [_label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                          forAxis:UILayoutConstraintAxisHorizontal];

  _row = [[UIStackView alloc] initWithArrangedSubviews:@[ _icon_view, _label ]];
  _row.axis = UILayoutConstraintAxisHorizontal;
  _row.alignment = UIStackViewAlignmentCenter;
  _row.userInteractionEnabled = YES;
  _row.translatesAutoresizingMaskIntoConstraints = NO;
  [self addSubview:_row];
  [NSLayoutConstraint activateConstraints:@[
    [_row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
    [_row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
    [_row.topAnchor constraintEqualToAnchor:self.topAnchor],
    [_row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
  ]];
  [self sk_updateInteractivity];
  [self sk_traitsDidChange];
  return self;
}

/* -------------------------------------------------------------------- */
/* Properties. */

- (void)setText:(NSString *)text
{
  _text = [text copy];
  [self sk_rebuild];
}

- (void)setIcon:(NSString *)icon
{
  _icon = [icon copy];
  [self sk_traitsDidChange];
}

- (void)setStyle:(SKLabelStyle)style
{
  _style = style;
  [self sk_traitsDidChange];
}

- (void)setTextColor:(UIColor *)textColor
{
  _textColor = [textColor copy];
  [self sk_rebuild];
}

- (void)setIconColor:(UIColor *)iconColor
{
  _iconColor = [iconColor copy];
  [self sk_traitsDidChange];
}

- (void)setTextAlignment:(NSTextAlignment)textAlignment
{
  _textAlignment = textAlignment;
  [self sk_rebuild];
}

- (void)setNumberOfLines:(NSInteger)numberOfLines
{
  _numberOfLines = MAX(0, numberOfLines);
  _lines_set = YES;
  [self sk_rebuild];
}

- (void)setMarkdown:(BOOL)markdown
{
  _markdown = markdown;
  if (markdown && !_lines_set) {
    _numberOfLines = 0;
  }
  [self sk_rebuild];
}

- (void)setTooltip:(NSString *)tooltip
{
  [super setTooltip:tooltip];
  [self sk_updateInteractivity];
}

- (void)setContextMenuProvider:(SKContextMenuProvider)provider
{
  [super setContextMenuProvider:provider];
  [self sk_updateInteractivity];
}

/** A plain label lets touches through to what is behind it. */
- (void)sk_updateInteractivity
{
  self.userInteractionEnabled = (_text_view != nil) || self.tooltip.length > 0 ||
                                self.contextMenuProvider != nil;
}

/* -------------------------------------------------------------------- */
/* Building. */

+ (NSAttributedString *)attributedStringForMarkdown:(NSString *)markdown
                                              style:(SKLabelStyle)style
                                              color:(UIColor *)color
                                             traits:(UITraitCollection *)traits
{
  UIFont *base = style_font(style, traits);
  UIColor *text_color = color ?: style_color(style);
  const CGFloat size = base.pointSize;
  const CGFloat indent = round(size * 1.3);
  const CGFloat spacing = round(size * 0.35);
  NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
  NSArray<NSString *> *lines = [markdown componentsSeparatedByString:@"\n"];
  BOOL in_code = NO;
  NSCharacterSet *space = NSCharacterSet.whitespaceCharacterSet;

  for (NSUInteger li = 0; li < lines.count; li++) {
    NSString *raw = lines[li];
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:space];
    const BOOL last = (li + 1 == lines.count);
    NSString *newline = last ? @"" : @"\n";

    if ([trimmed hasPrefix:@"```"]) {
      in_code = !in_code;
      continue;
    }
    if (in_code) {
      UIFont *mono = [UIFont monospacedSystemFontOfSize:size * 0.92 weight:UIFontWeightRegular];
      [out appendAttributedString:[[NSAttributedString alloc]
                                      initWithString:[raw stringByAppendingString:newline]
                                          attributes:@{
                                            NSFontAttributeName : mono,
                                            NSForegroundColorAttributeName : text_color,
                                            NSBackgroundColorAttributeName : SKTheme.fieldFill,
                                          }]];
      continue;
    }

    /* Horizontal rule. */
    if ([trimmed isEqualToString:@"---"] || [trimmed isEqualToString:@"***"] ||
        [trimmed isEqualToString:@"___"])
    {
      [out appendAttributedString:[[NSAttributedString alloc]
                                      initWithString:[@"───────"
                                                     @"─────"
                                                         stringByAppendingString:newline]
                                          attributes:@{
                                            NSFontAttributeName : base,
                                            NSForegroundColorAttributeName : SKTheme.separator,
                                          }]];
      continue;
    }

    UIFont *font = base;
    UIColor *line_color = text_color;
    NSString *prefix = @"";
    NSString *content = raw;
    NSParagraphStyle *para = nil;

    /* Headings. */
    NSUInteger hashes = 0;
    while (hashes < trimmed.length && [trimmed characterAtIndex:hashes] == '#') {
      hashes++;
    }
    if (hashes >= 1 && hashes <= 6 && hashes < trimmed.length &&
        [trimmed characterAtIndex:hashes] == ' ')
    {
      const CGFloat scale = (hashes == 1) ? 1.3 : (hashes == 2) ? 1.15 : 1.0;
      font = font_with_traits(base, UIFontDescriptorTraitBold, round(size * scale));
      content = [trimmed substringFromIndex:hashes + 1];
      NSMutableParagraphStyle *p = [[NSMutableParagraphStyle alloc] init];
      p.paragraphSpacing = spacing;
      para = p;
    }
    else if ([trimmed hasPrefix:@"> "] || [trimmed isEqualToString:@">"]) {
      /* Quote: indented, secondary, with a bar. */
      content = (trimmed.length > 2) ? [trimmed substringFromIndex:2] : @"";
      prefix = @"▏\t";
      line_color = SKTheme.labelSecondary;
      para = indent_style(indent, spacing);
    }
    else {
      /* Lists: leading spaces nest (two per level). */
      const NSRange first = [raw rangeOfCharacterFromSet:space.invertedSet];
      const NSUInteger lead = (first.location == NSNotFound) ? 0 : first.location;
      const CGFloat level = (CGFloat)(lead / 2);
      if ([trimmed hasPrefix:@"- "] || [trimmed hasPrefix:@"* "] || [trimmed hasPrefix:@"+ "]) {
        content = [trimmed substringFromIndex:2];
        prefix = @"•\t";
        NSMutableParagraphStyle *p = [indent_style(indent * (level + 1.0), spacing * 0.5)
            mutableCopy];
        p.firstLineHeadIndent = indent * level;
        para = p;
      }
      else {
        NSScanner *scanner = [NSScanner scannerWithString:trimmed];
        NSInteger number = 0;
        if ([scanner scanInteger:&number] && scanner.scanLocation + 1 < trimmed.length &&
            [trimmed characterAtIndex:scanner.scanLocation] == '.' &&
            [trimmed characterAtIndex:scanner.scanLocation + 1] == ' ')
        {
          content = [trimmed substringFromIndex:scanner.scanLocation + 2];
          prefix = [NSString stringWithFormat:@"%ld.\t", (long)number];
          NSMutableParagraphStyle *p = [indent_style(indent * (level + 1.0), spacing * 0.5)
              mutableCopy];
          p.firstLineHeadIndent = indent * level;
          para = p;
        }
      }
    }

    NSMutableAttributedString *line = [[NSMutableAttributedString alloc]
        initWithString:prefix
            attributes:@{
              NSFontAttributeName : font,
              NSForegroundColorAttributeName : (prefix.length && line_color == text_color) ?
                                                    SKTheme.labelSecondary :
                                                    line_color,
            }];
    [line appendAttributedString:inline_markdown(content, font, line_color, traits)];
    [line appendAttributedString:[[NSAttributedString alloc]
                                     initWithString:newline
                                         attributes:@{NSFontAttributeName : font}]];
    if (para) {
      [line addAttribute:NSParagraphStyleAttributeName
                   value:para
                   range:NSMakeRange(0, line.length)];
    }
    [out appendAttributedString:line];
  }
  return out;
}

- (void)sk_rebuild
{
  UITraitCollection *traits = self.traitCollection;
  UIFont *font = style_font(_style, traits);
  UIColor *color = _textColor ?: style_color(_style);
  if (self.propertyState & SKPropertyStateRedAlert) {
    color = SKTheme.statusError;
  }

  NSAttributedString *attributed = nil;
  BOOL has_links = NO;
  if (_markdown && _text.length) {
    attributed = [SKLabel attributedStringForMarkdown:_text
                                                style:_style
                                                color:color
                                               traits:traits];
    __block BOOL found = NO;
    [attributed enumerateAttribute:NSLinkAttributeName
                           inRange:NSMakeRange(0, attributed.length)
                           options:0
                        usingBlock:^(id value, NSRange range, BOOL *stop) {
                          if (value) {
                            found = YES;
                            *stop = YES;
                          }
                        }];
    has_links = found;
  }

  if (has_links) {
    /* Links need a text view to be tappable (and read as links by VoiceOver). */
    if (_text_view == nil) {
      _text_view = [[UITextView alloc] init];
      _text_view.editable = NO;
      _text_view.scrollEnabled = NO;
      _text_view.selectable = YES;
      _text_view.backgroundColor = UIColor.clearColor;
      _text_view.textContainerInset = UIEdgeInsetsZero;
      _text_view.textContainer.lineFragmentPadding = 0.0;
      _text_view.delegate = self;
      _text_view.linkTextAttributes = @{NSForegroundColorAttributeName : SKTheme.accent};
      [_text_view setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                  forAxis:UILayoutConstraintAxisHorizontal];
      [_row addArrangedSubview:_text_view];
    }
    _text_view.attributedText = attributed;
    _text_view.textAlignment = _textAlignment;
    _text_view.hidden = NO;
    _label.hidden = YES;
  }
  else {
    if (_text_view) {
      [_text_view removeFromSuperview];
      _text_view = nil;
    }
    _label.hidden = NO;
    if (attributed) {
      _label.attributedText = attributed;
    }
    else {
      _label.attributedText = nil;
      _label.text = (self.propertyState & SKPropertyStateIndeterminate) ? @"–" : _text;
      _label.font = font;
      _label.textColor = color;
    }
    _label.textAlignment = _textAlignment;
    _label.numberOfLines = _numberOfLines;
    _label.lineBreakMode = (_numberOfLines == 1) ? NSLineBreakByTruncatingTail :
                                                   NSLineBreakByWordWrapping;
  }
  _row.alpha = self.sk_contentAlpha;
  _row.alignment = (_numberOfLines == 1) ? UIStackViewAlignmentCenter :
                                           UIStackViewAlignmentFirstBaseline;
  [self sk_updateInteractivity];
  [self invalidateIntrinsicContentSize];

  self.isAccessibilityElement = !has_links;
  self.accessibilityValue = nil;
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  UITraitCollection *traits = self.traitCollection;
  const CGFloat icon = [SKTheme iconSizeForTraits:traits];
  _icon_w.constant = icon;
  _icon_h.constant = icon;
  _row.spacing = round(6.0 * [SKTheme scaleForTraits:traits]);
  UIImage *image = _icon.length ? [SKIcons icon:_icon size:icon] : nil;
  _icon_view.image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
  _icon_view.tintColor = _iconColor ?: (_textColor ?: style_color(_style));
  _icon_view.hidden = (image == nil);
  [self sk_rebuild];
}

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  if (label.length) {
    return label;
  }
  return _markdown ? _label.attributedText.string : _text;
}

/* UITextViewDelegate. */

- (UIAction *)textView:(UITextView *)text_view
    primaryActionForTextItem:(UITextItem *)text_item
               defaultAction:(UIAction *)default_action
{
  if (text_item.contentType != UITextItemContentTypeLink || text_item.link == nil) {
    return default_action;
  }
  NSURL *url = text_item.link;
  BOOL (^handler)(NSURL *) = _linkHandler;
  if (handler == nil) {
    return default_action;
  }
  return [UIAction actionWithHandler:^(UIAction *action) {
    if (!handler(url)) {
      [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    }
  }];
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Decorator
 * \{ */

typedef NS_ENUM(NSInteger, SKDecorGlyph) {
  SKDecorGlyphNone,
  SKDecorGlyphAnimated,
  SKDecorGlyphChanged,
  SKDecorGlyphKeyed,
  SKDecorGlyphDriven,
  SKDecorGlyphOverridden,
};

@implementation SKDecorator

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.backgroundColor = UIColor.clearColor;
  self.opaque = NO;
  self.contentMode = UIViewContentModeRedraw;
  [NSNotificationCenter.defaultCenter
      addObserver:self
         selector:@selector(sk_traitsDidChange)
             name:UIAccessibilityShouldDifferentiateWithoutColorDidChangeNotification
           object:nil];
  [self sk_updateAccessibility];
  return self;
}

- (void)dealloc
{
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

/** Blender's order (`ui_but_anim_decorate_update_from_flag`): driven, key, animated,
 * override. */
- (SKDecorGlyph)sk_glyph
{
  const SKPropertyState s = self.propertyState;
  if (s & SKPropertyStateDriven) {
    return SKDecorGlyphDriven;
  }
  if (s & SKPropertyStateKeyed) {
    return (s & SKPropertyStateChanged) ? SKDecorGlyphChanged : SKDecorGlyphKeyed;
  }
  if (s & SKPropertyStateChanged) {
    return SKDecorGlyphChanged;
  }
  if (s & SKPropertyStateAnimated) {
    return SKDecorGlyphAnimated;
  }
  if (s & SKPropertyStateOverridden) {
    return SKDecorGlyphOverridden;
  }
  return SKDecorGlyphNone;
}

- (CGSize)intrinsicContentSize
{
  UITraitCollection *traits = self.traitCollection;
  const CGFloat icon = [SKTheme iconSizeForTraits:traits];
  return CGSizeMake(icon + round(8.0 * [SKTheme scaleForTraits:traits]),
                    [SKTheme controlHeightForTraits:traits]);
}

- (void)sk_traitsDidChange
{
  [super sk_traitsDidChange];
  [self sk_updateAccessibility];
}

- (void)setHighlighted:(BOOL)highlighted
{
  [super setHighlighted:highlighted];
  [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect
{
  const CGRect b = self.bounds;
  const CGFloat icon = [SKTheme iconSizeForTraits:self.traitCollection];
  const CGPoint c = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
  const SKDecorGlyph glyph = [self sk_glyph];
  /* Plain (non-selected) state colors, as Blender's decorator icons. */
  UIColor *tint = [SKTheme tintForState:self.propertyState selected:NO];
  UIColor *color = tint ?: SKTheme.labelTertiary;
  if (glyph == SKDecorGlyphNone && self.highlighted) {
    color = SKTheme.labelSecondary;
  }
  const BOOL outline = UIAccessibilityShouldDifferentiateWithoutColor();
  const CGFloat lw = MAX(1.25, round(icon * 0.09 * 2.0) / 2.0);

  CGContextRef ctx = UIGraphicsGetCurrentContext();
  CGContextSaveGState(ctx);
  CGContextSetAlpha(ctx, self.sk_contentAlpha * (self.highlighted ? 0.6 : 1.0));
  [color setFill];
  [color setStroke];

  const CGFloat r = icon * 0.32; /* Diamond half-diagonal. */
  UIBezierPath *diamond = [UIBezierPath bezierPath];
  [diamond moveToPoint:CGPointMake(c.x, c.y - r)];
  [diamond addLineToPoint:CGPointMake(c.x + r, c.y)];
  [diamond addLineToPoint:CGPointMake(c.x, c.y + r)];
  [diamond addLineToPoint:CGPointMake(c.x - r, c.y)];
  [diamond closePath];
  diamond.lineWidth = lw;
  diamond.lineJoinStyle = kCGLineJoinRound;

  UIBezierPath *shape = nil;
  switch (glyph) {
    case SKDecorGlyphNone: {
      const CGFloat d = round(icon * 0.25);
      shape = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(c.x - d * 0.5, c.y - d * 0.5, d,
                                                                d)];
      [shape fill];
      break;
    }
    case SKDecorGlyphAnimated:
      shape = diamond;
      [diamond stroke];
      break;
    case SKDecorGlyphKeyed:
      shape = diamond;
      [diamond fill];
      [diamond stroke];
      break;
    case SKDecorGlyphChanged: {
      /* Changed since the key: the left half filled. */
      shape = diamond;
      [diamond stroke];
      CGContextSaveGState(ctx);
      CGContextClipToRect(ctx, CGRectMake(c.x - r - lw, c.y - r - lw, r + lw, 2.0 * (r + lw)));
      [diamond fill];
      CGContextRestoreGState(ctx);
      break;
    }
    case SKDecorGlyphDriven: {
      /* A ring with a dot: a driver's target. */
      const CGFloat rr = icon * 0.3;
      shape = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(c.x - rr, c.y - rr, 2.0 * rr,
                                                                2.0 * rr)];
      shape.lineWidth = lw;
      [shape stroke];
      const CGFloat d = round(icon * 0.2);
      [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(c.x - d * 0.5, c.y - d * 0.5, d, d)]
          fill];
      break;
    }
    case SKDecorGlyphOverridden: {
      const CGFloat s = round(icon * 0.5);
      shape = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(c.x - s * 0.5, c.y - s * 0.5, s,
                                                                 s)
                                         cornerRadius:s * 0.22];
      [shape fill];
      break;
    }
  }
  if (outline && tint && shape) {
    /* Differentiate Without Color: a light outline so the shape reads on any background. */
    UIBezierPath *edge = [shape copy];
    edge.lineWidth = 1.0;
    [SKTheme.labelPrimary setStroke];
    [edge stroke];
  }
  CGContextRestoreGState(ctx);
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event
{
  [super endTrackingWithTouch:touch withEvent:event];
  if (touch &&
      CGRectContainsPoint(CGRectInset(self.bounds, -24.0, -24.0), [touch locationInView:self]))
  {
    [self sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
  }
}

- (NSString *)accessibilityLabel
{
  NSString *label = [super accessibilityLabel];
  return label.length ? label : NSLocalizedString(@"Animate Property", nil);
}

- (void)sk_updateAccessibility
{
  UIAccessibilityTraits traits = UIAccessibilityTraitButton;
  if (!self.enabled) {
    traits |= UIAccessibilityTraitNotEnabled;
  }
  self.accessibilityTraits = traits;
  switch ([self sk_glyph]) {
    case SKDecorGlyphNone:
      self.accessibilityValue = NSLocalizedString(@"Not animated", nil);
      break;
    case SKDecorGlyphAnimated:
      self.accessibilityValue = NSLocalizedString(@"Animated", nil);
      break;
    case SKDecorGlyphChanged:
      self.accessibilityValue = NSLocalizedString(@"Changed since keyframe", nil);
      break;
    case SKDecorGlyphKeyed:
      self.accessibilityValue = NSLocalizedString(@"Keyed", nil);
      break;
    case SKDecorGlyphDriven:
      self.accessibilityValue = NSLocalizedString(@"Driven", nil);
      break;
    case SKDecorGlyphOverridden:
      self.accessibilityValue = NSLocalizedString(@"Overridden", nil);
      break;
  }
  if (self.tooltip.length == 0) {
    self.accessibilityHint = NSLocalizedString(@"Inserts or removes a keyframe", nil);
  }
}

- (BOOL)accessibilityActivate
{
  if (!self.enabled) {
    return NO;
  }
  [self sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
  return YES;
}

@end

/** \} */
