/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Gallery page for Part A, the basic controls: every control with realistic Blender names and
 * values, each demo titled with the ButtonType(s) it covers. A status line at the top shows the
 * last event. Every property state appears somewhere: keyed, animated, driven, overridden,
 * changed, red alert, inactive, disabled, mixed.
 */

#import <UIKit/UIKit.h>

#import "../SKButton.h"
#import "../SKLabel.h"
#import "../SKMisc.h"
#import "../SKNumberField.h"
#import "../SKPullDown.h"
#import "../SKSegmented.h"
#import "../SKSwitch.h"
#import "../SKTextField.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

UIView *SKGalleryBuildBasic(UIViewController *host);

/* -------------------------------------------------------------------- */
/** \name Helpers
 * \{ */

typedef NSString *_Nullable (^SKGalleryValue)(void);

static NSString *event_name(UIControlEvents event)
{
  if (event == UIControlEventValueChanged) {
    return @"ValueChanged";
  }
  if (event == UIControlEventEditingDidBegin) {
    return @"EditingDidBegin";
  }
  if (event == UIControlEventEditingDidEnd) {
    return @"EditingDidEnd";
  }
  if (event == UIControlEventPrimaryActionTriggered) {
    return @"PrimaryActionTriggered";
  }
  if (event == SKControlEventEditingCancelled) {
    return @"EditingCancelled";
  }
  if (event == SKControlEventHoldTriggered) {
    return @"HoldTriggered";
  }
  if (event == SKControlEventUnlink) {
    return @"Unlink";
  }
  return @"?";
}

/** Shows the control's events on the status line. */
static void watch(UIControl *control, SKLabel *status, NSString *name, SKGalleryValue value)
{
  __weak SKLabel *weak_status = status;
  const UIControlEvents events[] = {
      UIControlEventValueChanged,
      UIControlEventEditingDidBegin,
      UIControlEventEditingDidEnd,
      UIControlEventPrimaryActionTriggered,
      SKControlEventEditingCancelled,
      SKControlEventHoldTriggered,
      SKControlEventUnlink,
  };
  for (size_t i = 0; i < sizeof(events) / sizeof(events[0]); i++) {
    const UIControlEvents event = events[i];
    [control addAction:[UIAction actionWithHandler:^(UIAction *action) {
               NSString *v = value ? value() : nil;
               NSString *line = v.length ?
                                    [NSString stringWithFormat:@"%@ · %@ · %@",
                                                               name,
                                                               event_name(event),
                                                               v] :
                                    [NSString stringWithFormat:@"%@ · %@", name, event_name(event)];
               weak_status.text = line;
             }]
      forControlEvents:event];
  }
}

static SKLabel *label(NSString *text, SKLabelStyle style)
{
  SKLabel *l = [SKLabel labelWithText:text icon:nil];
  l.style = style;
  return l;
}

static UIStackView *hstack(NSArray<UIView *> *views, CGFloat spacing)
{
  UIStackView *s = [[UIStackView alloc] initWithArrangedSubviews:views];
  s.axis = UILayoutConstraintAxisHorizontal;
  s.spacing = spacing;
  s.alignment = UIStackViewAlignmentCenter;
  return s;
}

static UIStackView *vstack(NSArray<UIView *> *views, CGFloat spacing)
{
  UIStackView *s = [[UIStackView alloc] initWithArrangedSubviews:views];
  s.axis = UILayoutConstraintAxisVertical;
  s.spacing = spacing;
  s.alignment = UIStackViewAlignmentFill;
  return s;
}

/** A horizontal row that keeps its views at their natural width, left-aligned. */
static UIStackView *flow(NSArray<UIView *> *views)
{
  NSMutableArray<UIView *> *all = [views mutableCopy];
  [all addObject:[SKSeparator separatorWithKind:SKSeparatorKindFlexible
                                           axis:UILayoutConstraintAxisHorizontal]];
  return hstack(all, 8.0);
}

/** Blender's `use_property_split` row: the label right-aligned in the left 40 %, the control,
 * then an optional decorator. */
static UIView *prop_row(NSString *name, UIView *control, UIView *decorator)
{
  SKLabel *l = label(name, SKLabelStyleSecondary);
  l.textAlignment = NSTextAlignmentRight;
  UIStackView *row = hstack(decorator ? @[ l, control, decorator ] : @[ l, control ], 8.0);
  [l.widthAnchor constraintEqualToAnchor:row.widthAnchor multiplier:0.36].active = YES;
  [control setContentHuggingPriority:UILayoutPriorityDefaultLow
                             forAxis:UILayoutConstraintAxisHorizontal];
  return row;
}

/** A titled demo: the ButtonType names, a one-line note, then the content on a section card. */
static UIView *section(NSString *title, NSString *note, NSArray<UIView *> *rows)
{
  SKLabel *t = label(title, SKLabelStyleTitle);
  SKLabel *n = label(note, SKLabelStyleSmall);
  n.numberOfLines = 0;
  UIStackView *content = vstack(rows, 8.0);
  content.translatesAutoresizingMaskIntoConstraints = NO;
  UIView *card = [[UIView alloc] init];
  card.backgroundColor = SKTheme.section;
  card.layer.cornerRadius = SKTheme.sectionCornerRadius;
  card.layer.cornerCurve = kCACornerCurveContinuous;
  [card addSubview:content];
  [NSLayoutConstraint activateConstraints:@[
    [content.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12.0],
    [content.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12.0],
    [content.topAnchor constraintEqualToAnchor:card.topAnchor constant:12.0],
    [content.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12.0],
  ]];
  return vstack(@[ t, n, card ], 6.0);
}

static NSString *on_off(BOOL on)
{
  return on ? @"on" : @"off";
}

static SKEnumItem *item(NSString *identifier, NSString *name, NSString *icon)
{
  return [SKEnumItem itemWithIdentifier:identifier name:name icon:icon];
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Sections
 * \{ */

static UIView *build_buttons(SKLabel *status)
{
  SKButton *render = [SKButton buttonWithTitle:@"Render" icon:@"RENDER_STILL"
                                         style:SKButtonStyleGlass];
  render.tooltip = @"Render the active scene";
  SKButton *camera = [SKButton buttonWithTitle:nil icon:@"VIEW_CAMERA" style:SKButtonStyleGlass];
  camera.accessibilityLabel = @"Toggle Camera View";
  SKButton *tool = [SKButton buttonWithTitle:nil icon:@"SELECT_SET" style:SKButtonStyleGlass];
  tool.accessibilityLabel = @"Select Box";
  tool.tooltip = @"Select Box. Hold for Select Circle and Select Lasso";
  tool.holdAction = ^(SKButton *button) {
    status.text = @"Select Box · hold · would open the tool variants (Tweak, Circle, Lasso)";
  };
  SKButton *apply = [SKButton buttonWithTitle:@"Apply" icon:@"CHECKMARK" style:SKButtonStyleField];
  apply.tooltip = @"Apply modifier and remove from the stack";
  SKButton *apply_off = [SKButton buttonWithTitle:@"Apply" icon:nil style:SKButtonStyleField];
  apply_off.enabled = NO;
  SKButton *remove = [SKButton buttonWithTitle:nil icon:nil style:SKButtonStyleBareIcon];
  remove.symbol = @"xmark";
  remove.accessibilityLabel = @"Delete Modifier";
  SKButton *add = [SKButton buttonWithTitle:nil icon:nil style:SKButtonStyleBareIcon];
  add.symbol = @"plus";
  add.accessibilityLabel = @"Add Material Slot";
  SKButton *link = [SKButton buttonWithTitle:@"Open Manual" icon:nil style:SKButtonStyleLink];
  SKButton *cancel = [SKButton buttonWithTitle:@"Cancel" icon:nil style:SKButtonStyleGlass];
  SKButton *ok = [SKButton buttonWithTitle:@"Delete" icon:nil style:SKButtonStyleProminent];
  ok.tooltip = @"Delete selected objects";

  NSArray<SKButton *> *all = @[ render, camera, tool, apply, apply_off, remove, add, link, cancel,
                                ok ];
  for (SKButton *b in all) {
    watch(b, status, b.accessibilityLabel ?: b.title, nil);
  }

  /* `ButToggle`: flips a value but shows no state. */
  SKToggleButton *edit = [[SKToggleButton alloc] init];
  edit.style = SKButtonStyleGlass;
  edit.icon = @"EDITMODE_HLT";
  edit.title = @"Toggle Edit Mode";
  edit.showsOnState = NO;
  __weak SKToggleButton *weak_edit = edit;
  watch(edit, status, @"Toggle Edit Mode", ^{
    return weak_edit.value ? @"Edit Mode" : @"Object Mode";
  });

  return section(@"But · ButToggle",
                 @"Glass capsule, icon glass button, field button (panels), bare icon, link, "
                 @"prominent default. Hold the select tool for its variants (corner triangle).",
                 @[
                   flow(@[ render, camera, tool, edit ]),
                   flow(@[ apply, apply_off, remove, add, link ]),
                   flow(@[ cancel, ok ]),
                 ]);
}

static SKToggleButton *field_toggle(NSString *title, BOOL value, SKLabel *status, NSString *name)
{
  SKToggleButton *t = [[SKToggleButton alloc] init];
  t.style = SKButtonStyleField;
  t.title = title;
  t.value = value;
  __weak SKToggleButton *weak_t = t;
  watch(t, status, name, ^{
    return on_off(weak_t.on);
  });
  return t;
}

static UIView *build_toggles(SKLabel *status)
{
  /* Mirror modifier: Axis, Bisect, Flip as aligned rows of toggles. */
  UIStackView *axis = hstack(@[ field_toggle(@"X", YES, status, @"Mirror Axis X"),
                                field_toggle(@"Y", NO, status, @"Mirror Axis Y"),
                                field_toggle(@"Z", NO, status, @"Mirror Axis Z") ],
                             4.0);
  axis.distribution = UIStackViewDistributionFillEqually;
  UIStackView *bisect = hstack(@[ field_toggle(@"X", NO, status, @"Bisect X"),
                                  field_toggle(@"Y", NO, status, @"Bisect Y"),
                                  field_toggle(@"Z", YES, status, @"Bisect Z") ],
                               4.0);
  bisect.distribution = UIStackViewDistributionFillEqually;

  /* Header toggles (controls layer): snapping and proportional editing. */
  SKToggleButton *snap = [[SKToggleButton alloc] init];
  snap.style = SKButtonStyleGlass;
  snap.icon = @"SNAP_OFF";
  snap.onIcon = @"SNAP_ON";
  snap.accessibilityLabel = @"Snap";
  snap.value = YES;
  SKToggleButton *prop = [[SKToggleButton alloc] init];
  prop.style = SKButtonStyleGlass;
  prop.icon = @"PROP_OFF";
  prop.onIcon = @"PROP_ON";
  prop.accessibilityLabel = @"Proportional Editing";
  SKToggleButton *xray = [[SKToggleButton alloc] init];
  xray.style = SKButtonStyleGlass;
  xray.icon = @"XRAY";
  xray.accessibilityLabel = @"Toggle X-Ray";
  for (SKToggleButton *t in @[ snap, prop, xray ]) {
    __weak SKToggleButton *weak_t = t;
    watch(t, status, t.accessibilityLabel, ^{
      return on_off(weak_t.on);
    });
  }

  /* `ToggleN`: shows "Show in Viewport" while the property is `hide_viewport`. */
  SKToggleButton *viewport = field_toggle(@"Show in Viewport", YES, status, @"hide_viewport");
  viewport.inverted = YES;
  viewport.value = NO;
  viewport.icon = @"RESTRICT_VIEW_ON";
  viewport.onIcon = @"RESTRICT_VIEW_OFF";
  __weak SKToggleButton *weak_viewport = viewport;
  watch(viewport, status, @"hide_viewport (ToggleN)", ^{
    return weak_viewport.value ? @"True (hidden)" : @"False (shown)";
  });

  /* States on toggles. */
  SKToggleButton *keyed = field_toggle(@"Keyed", YES, status, @"Keyed toggle");
  keyed.propertyState = SKPropertyStateKeyed;
  SKToggleButton *mixed = field_toggle(@"Mixed", NO, status, @"Mixed toggle");
  mixed.propertyState = SKPropertyStateIndeterminate;
  SKToggleButton *disabled = field_toggle(@"Disabled", YES, status, @"Disabled toggle");
  disabled.enabled = NO;

  return section(@"Toggle · ToggleN",
                 @"Tinted when on. Hold, then drag across the X/Y/Z toggles (or down the columns "
                 @"below) to set them all to the first one's new state.",
                 @[
                   prop_row(@"Axis", axis, nil),
                   prop_row(@"Bisect", bisect, nil),
                   prop_row(@"Visibility", viewport, nil),
                   flow(@[ snap, prop, xray ]),
                   flow(@[ keyed, mixed, disabled ]),
                 ]);
}

static SKToggleButton *icon_toggle(NSString *off, NSString *on, NSString *name, BOOL value,
                                   BOOL inverted, SKLabel *status)
{
  SKToggleButton *t = [[SKToggleButton alloc] init];
  t.style = SKButtonStyleBareIcon;
  t.icon = off;
  t.onIcon = on;
  t.inverted = inverted;
  t.value = value;
  t.tintsWhenOn = NO;
  t.accessibilityLabel = name;
  __weak SKToggleButton *weak_t = t;
  watch(t, status, name, ^{
    return on_off(weak_t.on);
  });
  return t;
}

static UIView *build_icon_toggles(SKLabel *status)
{
  /* An Outliner-like list: eye (`hide_viewport`, inverted), camera (`hide_render`, inverted),
   * arrow (`hide_select`, inverted). Blender's icons: *_OFF is the open state. */
  NSArray<NSString *> *objects = @[ @"Cube", @"Camera", @"Light", @"Suzanne" ];
  NSArray<NSString *> *icons = @[ @"MESH_CUBE", @"CAMERA_DATA", @"LIGHT", @"MESH_MONKEY" ];
  NSMutableArray<UIView *> *rows = [NSMutableArray array];
  for (NSUInteger i = 0; i < objects.count; i++) {
    SKLabel *name = [SKLabel labelWithText:objects[i] icon:icons[i]];
    name.iconColor = UIColor.systemOrangeColor;
    SKToggleButton *eye = icon_toggle(@"HIDE_ON", @"HIDE_OFF",
                                      [objects[i] stringByAppendingString:@" Visible"],
                                      i == 2, YES, status);
    SKToggleButton *render = icon_toggle(@"RESTRICT_RENDER_ON", @"RESTRICT_RENDER_OFF",
                                         [objects[i] stringByAppendingString:@" Renders"], NO,
                                         YES, status);
    SKToggleButton *select = icon_toggle(@"RESTRICT_SELECT_ON", @"RESTRICT_SELECT_OFF",
                                         [objects[i] stringByAppendingString:@" Selectable"],
                                         i == 1, YES, status);
    if (i == 3) {
      eye.propertyState = SKPropertyStateAnimated;
    }
    UIView *spacer = [SKSeparator separatorWithKind:SKSeparatorKindFlexible
                                               axis:UILayoutConstraintAxisHorizontal];
    [rows addObject:hstack(@[ name, spacer, select, eye, render ], 2.0)];
  }

  /* Header icon toggle that tints when on (`IconToggle` with emboss). */
  SKToggleButton *pin = [[SKToggleButton alloc] init];
  pin.style = SKButtonStyleBareIcon;
  pin.icon = @"UNPINNED";
  pin.onIcon = @"PINNED";
  pin.accessibilityLabel = @"Pin";
  __weak SKToggleButton *weak_pin = pin;
  watch(pin, status, @"Pin", ^{
    return on_off(weak_pin.on);
  });
  SKToggleButton *lock = icon_toggle(@"UNLOCKED", @"LOCKED", @"Lock Location X", NO, NO, status);
  lock.tintsWhenOn = YES;
  [rows addObject:flow(@[ pin, lock ])];

  return section(@"IconToggle · IconToggleN",
                 @"Bare icons that swap (eye open / closed). Hold on an eye, then drag down the "
                 @"column to hide or show them all. The last eye is animated (green).",
                 rows);
}

static UIView *build_checkboxes(SKLabel *status)
{
  NSMutableArray<UIView *> *rows = [NSMutableArray array];
  struct {
    NSString *name;
    BOOL value;
    SKPropertyState state;
    BOOL inverted;
  } items[] = {
      {@"Shadow", YES, SKPropertyStateNone, NO},
      {@"Cast Shadow", NO, SKPropertyStateKeyed, NO},
      {@"Auto Smooth", YES, SKPropertyStateDriven, NO},
      {@"Show in Renders", NO, SKPropertyStateNone, YES}, /* CheckboxN of hide_render. */
      {@"Smooth Shading", NO, SKPropertyStateIndeterminate, NO},
      {@"Use Nodes", YES, SKPropertyStateInactive, NO},
  };
  for (size_t i = 0; i < sizeof(items) / sizeof(items[0]); i++) {
    SKSwitch *sw = [SKSwitch switchWithLabel:items[i].name style:SKCheckStyleSwitch];
    sw.inverted = items[i].inverted;
    sw.value = items[i].value;
    sw.propertyState = items[i].state;
    __weak SKSwitch *weak_sw = sw;
    watch(sw, status, items[i].name, ^{
      return on_off(weak_sw.on);
    });
    [rows addObject:sw];
  }
  SKSwitch *disabled = [SKSwitch switchWithLabel:@"Denoise (needs OptiX)"
                                           style:SKCheckStyleSwitch];
  disabled.enabled = NO;
  [rows addObject:disabled];

  /* Menu style: check marks. */
  NSMutableArray<UIView *> *menu = [NSMutableArray array];
  NSArray<NSString *> *overlays = @[ @"Wireframe", @"Face Orientation", @"Statistics" ];
  for (NSUInteger i = 0; i < overlays.count; i++) {
    SKSwitch *check = [SKSwitch switchWithLabel:overlays[i] style:SKCheckStyleCheckmark];
    check.value = (i != 1);
    if (i == 2) {
      check.propertyState = SKPropertyStateIndeterminate;
    }
    __weak SKSwitch *weak_check = check;
    watch(check, status, overlays[i], ^{
      return on_off(weak_check.on);
    });
    [menu addObject:check];
  }
  [rows addObject:label(@"Check marks (menus):", SKLabelStyleSmall)];
  [rows addObjectsFromArray:menu];

  return section(@"Checkbox · CheckboxN",
                 @"Switches in property rows; check marks in menus. Keyed, driven, mixed, "
                 @"inactive and disabled shown. \"Show in Renders\" is inverted (CheckboxN). "
                 @"Hold and drag down the switches to set them all.",
                 rows);
}

static UIView *build_rows(SKLabel *status)
{
  SKSegmentedControl *limit = [[SKSegmentedControl alloc] initWithItems:@[
    item(@"NONE", @"None", nil), item(@"ANGLE", @"Angle", nil), item(@"WEIGHT", @"Weight", nil),
    item(@"VGROUP", @"Vertex Group", nil)
  ]];
  limit.selectedIdentifier = @"ANGLE";
  limit.accessibilityLabel = @"Limit Method";
  __weak SKSegmentedControl *weak_limit = limit;
  watch(limit, status, @"Limit Method", ^{
    return weak_limit.selectedIdentifier;
  });

  SKSegmentedControl *affect = [[SKSegmentedControl alloc] initWithItems:@[
    item(@"VERTICES", @"Vertices", @"VERTEXSEL"), item(@"EDGES", @"Edges", @"EDGESEL")
  ]];
  affect.selectedIdentifier = @"EDGES";
  affect.accessibilityLabel = @"Affect";
  affect.propertyState = SKPropertyStateOverridden;
  __weak SKSegmentedControl *weak_affect = affect;
  watch(affect, status, @"Affect", ^{
    return weak_affect.selectedIdentifier;
  });

  /* Mesh select mode: icon-only, several on (shift-click in Blender, tap here). */
  SKSegmentedControl *select_mode = [[SKSegmentedControl alloc] initWithItems:@[
    item(@"VERT", @"Vertex", @"VERTEXSEL"), item(@"EDGE", @"Edge", @"EDGESEL"),
    item(@"FACE", @"Face", @"FACESEL")
  ]];
  select_mode.content = SKSegmentContentIcon;
  select_mode.allowsMultipleSelection = YES;
  select_mode.selectedIndexes = [NSIndexSet indexSetWithIndex:0];
  select_mode.glassBackground = YES;
  select_mode.equalWidths = YES;
  select_mode.accessibilityLabel = @"Select Mode";
  __weak SKSegmentedControl *weak_mode = select_mode;
  watch(select_mode, status, @"Select Mode", ^{
    NSMutableArray<NSString *> *on = [NSMutableArray array];
    [weak_mode.selectedIndexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
      [on addObject:weak_mode.items[i].name];
    }];
    return [on componentsJoinedByString:@" + "];
  });

  SKSegmentedControl *shading = [[SKSegmentedControl alloc] initWithItems:@[
    item(@"WIREFRAME", @"Wireframe", @"SHADING_WIRE"), item(@"SOLID", @"Solid", @"SHADING_SOLID"),
    item(@"MATERIAL", @"Material Preview", @"SHADING_TEXTURE"),
    item(@"RENDERED", @"Rendered", @"SHADING_RENDERED")
  ]];
  shading.content = SKSegmentContentIcon;
  shading.glassBackground = YES;
  shading.selectedIdentifier = @"SOLID";
  shading.accessibilityLabel = @"Viewport Shading";
  __weak SKSegmentedControl *weak_shading = shading;
  watch(shading, status, @"Viewport Shading", ^{
    return weak_shading.selectedIdentifier;
  });

  SKSegmentedControl *mixed = [[SKSegmentedControl alloc] initWithItems:@[
    item(@"OFFSET", @"Offset", nil), item(@"WIDTH", @"Width", nil), item(@"DEPTH", @"Depth", nil)
  ]];
  mixed.propertyState = SKPropertyStateIndeterminate;
  mixed.accessibilityLabel = @"Width Type";

  return section(@"Row",
                 @"An aligned row of radio items is one segmented control. Drag across the "
                 @"segments to pick. Text, icon-only (glass, header) and icon + text; "
                 @"overridden (teal) and mixed shown.",
                 @[
                   prop_row(@"Limit Method", limit, nil),
                   prop_row(@"Affect", affect, nil),
                   prop_row(@"Width Type", mixed, nil),
                   flow(@[ select_mode, shading ]),
                 ]);
}

static SKNumberField *number(NSString *name, double value, SKLabel *status)
{
  SKNumberField *f = [[SKNumberField alloc] init];
  f.value = value;
  f.accessibilityLabel = name;
  __weak SKNumberField *weak_f = f;
  watch(f, status, name, ^{
    return [weak_f displayText];
  });
  return f;
}

static SKDecorator *decorator(SKPropertyState state, SKLabel *status, NSString *name)
{
  SKDecorator *d = [[SKDecorator alloc] init];
  d.propertyState = state;
  watch(d, status, [name stringByAppendingString:@" keyframe"], nil);
  return d;
}

static UIView *build_numbers(SKLabel *status)
{
  /* Bevel modifier. */
  SKNumberField *amount = number(@"Amount", 0.1, status);
  amount.unitSuffix = @"m";
  amount.step = 1.0;
  amount.precision = 3;
  amount.hardMin = 0.0;
  amount.softMin = 0.0;
  amount.softMax = 100.0;
  amount.tooltip = @"Bevel amount";
  SKNumberField *segments = number(@"Segments", 3, status);
  segments.integer = YES;
  segments.hardMin = 1;
  segments.hardMax = 1000;
  segments.softMin = 1;
  segments.softMax = 100;
  segments.tooltip = @"Number of segments for round edges/verts";
  SKNumberField *angle = number(@"Angle", 30.0, status);
  angle.unitSuffix = @"°";
  angle.hardMin = 0.0;
  angle.hardMax = 180.0;
  angle.softMin = 0.0;
  angle.softMax = 180.0;
  angle.step = 100.0;
  angle.precision = 0;
  /* Subdivision Surface. */
  SKNumberField *levels = number(@"Levels Viewport", 1, status);
  levels.integer = YES;
  levels.hardMin = 0;
  levels.hardMax = 11;
  levels.softMin = 0;
  levels.softMax = 6;
  levels.label = @"Levels Viewport";
  SKNumberField *voxel = number(@"Voxel Size", 0.1, status);
  voxel.scale = SKNumberScaleLog;
  voxel.unitSuffix = @"m";
  voxel.hardMin = 0.0001;
  voxel.softMin = 0.0001;
  voxel.softMax = 2.0;
  voxel.step = 1.0;
  voxel.precision = 4;
  SKNumberField *radius = number(@"Radius", 50.0, status);
  radius.scale = SKNumberScaleCubic;
  radius.integer = YES;
  radius.unitSuffix = @"px";
  radius.hardMin = 1;
  radius.hardMax = 5000;
  radius.softMin = 1;
  radius.softMax = 500;
  radius.label = @"Radius";

  /* NumSlider. */
  SKNumberField *factor = number(@"Factor", 0.5, status);
  factor.showsSlider = YES;
  factor.hardMin = factor.softMin = 0.0;
  factor.hardMax = factor.softMax = 1.0;
  factor.label = @"Factor";
  SKNumberField *strength = number(@"Strength", 0.75, status);
  strength.showsSlider = YES;
  strength.hardMin = strength.softMin = 0.0;
  strength.softMax = 1.0;
  strength.hardMax = 10.0;
  strength.propertyState = SKPropertyStateKeyed;
  SKNumberField *opacity = number(@"Opacity", 100.0, status);
  opacity.showsSlider = YES;
  opacity.unitSuffix = @"%";
  opacity.precision = 0;
  opacity.hardMin = opacity.softMin = 0.0;
  opacity.hardMax = opacity.softMax = 100.0;
  opacity.step = 100.0;

  /* Centered value (no label): resolution as a row. */
  SKNumberField *res_x = number(@"Resolution X", 1920, status);
  res_x.integer = YES;
  res_x.hardMin = 4;
  res_x.hardMax = 65536;
  res_x.softMin = 4;
  res_x.softMax = 65536;
  res_x.unitSuffix = @"px";
  SKNumberField *res_y = number(@"Resolution Y", 1080, status);
  res_y.integer = YES;
  res_y.hardMin = 4;
  res_y.hardMax = 65536;
  res_y.softMin = 4;
  res_y.softMax = 65536;
  res_y.unitSuffix = @"px";
  UIStackView *res = hstack(@[ res_x, res_y ], 4.0);
  res.distribution = UIStackViewDistributionFillEqually;

  return section(@"Num · NumSlider",
                 @"Drag sideways to scrub (Shift on the puck or keyboard: precise; Ctrl: snap). "
                 @"Tap to type: arithmetic works (\"0.1*3\", \"90/4\"). Soft limits stop the "
                 @"drag, hard limits clamp typing. Log (Voxel Size) and cubic (Radius) scales.",
                 @[
                   prop_row(@"Amount", amount, decorator(SKPropertyStateNone, status, @"Amount")),
                   prop_row(@"Segments", segments,
                            decorator(SKPropertyStateNone, status, @"Segments")),
                   prop_row(@"Angle", angle, decorator(SKPropertyStateNone, status, @"Angle")),
                   prop_row(@"Voxel Size", voxel, nil),
                   levels,
                   radius,
                   factor,
                   prop_row(@"Strength", strength,
                            decorator(SKPropertyStateKeyed, status, @"Strength")),
                   prop_row(@"Opacity", opacity, nil),
                   prop_row(@"Resolution", res, nil),
                 ]);
}

static UIView *build_states(SKLabel *status)
{
  struct {
    NSString *name;
    SKPropertyState state;
    BOOL disabled;
  } states[] = {
      {@"Keyed", SKPropertyStateKeyed, NO},
      {@"Animated", SKPropertyStateAnimated, NO},
      {@"Changed", SKPropertyStateAnimated | SKPropertyStateChanged, NO},
      {@"Driven", SKPropertyStateDriven, NO},
      {@"Overridden", SKPropertyStateOverridden, NO},
      {@"Red Alert", SKPropertyStateRedAlert, NO},
      {@"Inactive", SKPropertyStateInactive, NO},
      {@"Disabled", SKPropertyStateNone, YES},
      {@"Mixed", SKPropertyStateIndeterminate, NO},
  };
  NSMutableArray<UIView *> *rows = [NSMutableArray array];
  for (size_t i = 0; i < sizeof(states) / sizeof(states[0]); i++) {
    SKNumberField *f = number([NSString stringWithFormat:@"Influence (%@)", states[i].name], 0.8,
                              status);
    f.showsSlider = YES;
    f.hardMin = f.softMin = 0.0;
    f.hardMax = f.softMax = 1.0;
    f.propertyState = states[i].state;
    f.enabled = !states[i].disabled;
    SKDecorator *d = decorator(states[i].state, status, states[i].name);
    d.enabled = !states[i].disabled;
    [rows addObject:prop_row(states[i].name, f, d)];
  }
  return section(@"Property states",
                 @"Blender's state colors on the field and the decorator glyph beside it; "
                 @"inactive is dimmed but editable, disabled is not editable, mixed shows \"–\".",
                 rows);
}

static UIView *build_stacks(SKLabel *status)
{
  SKFieldStack *location = [SKFieldStack vectorStackWithLabels:@[ @"X", @"Y", @"Z" ]];
  location.title = @"Location";
  const double loc[3] = {0.0, 1.25, 2.5};
  SKFieldStack *rotation = [SKFieldStack vectorStackWithLabels:@[ @"X", @"Y", @"Z" ]];
  rotation.title = @"Rotation";
  SKFieldStack *scale = [SKFieldStack vectorStackWithLabels:@[ @"X", @"Y", @"Z" ]];
  scale.title = @"Scale";
  scale.proportional = YES;

  NSMutableArray<UIView *> *loc_decor = [NSMutableArray array];
  for (NSUInteger i = 0; i < 3; i++) {
    SKNumberField *l = location.fields[i];
    l.value = loc[i];
    l.unitSuffix = @"m";
    l.step = 1.0;
    l.precision = 5;
    __weak SKNumberField *weak_l = l;
    watch(l, status, [@"Location " stringByAppendingString:l.label], ^{
      return [weak_l displayText];
    });
    SKNumberField *r = rotation.fields[i];
    r.unitSuffix = @"°";
    r.step = 100.0;
    r.precision = 1;
    r.value = (i == 2) ? 45.0 : 0.0;
    __weak SKNumberField *weak_r = r;
    watch(r, status, [@"Rotation " stringByAppendingString:r.label], ^{
      return [weak_r displayText];
    });
    SKNumberField *s = scale.fields[i];
    s.value = 1.0;
    s.step = 1.0;
    s.precision = 3;
    __weak SKNumberField *weak_s = s;
    watch(s, status, [@"Scale " stringByAppendingString:s.label], ^{
      return [weak_s displayText];
    });
    const SKPropertyState state = (i == 1) ? SKPropertyStateKeyed : SKPropertyStateNone;
    l.propertyState = state;
    [loc_decor addObject:decorator(state, status,
                                   [@"Location " stringByAppendingString:l.label])];
  }
  rotation.fields[2].propertyState = SKPropertyStateDriven;
  UIStackView *decor = vstack(loc_decor, 0.0);

  return section(@"Grouped fields (Location X/Y/Z)",
                 @"One rounded group with axis-colored letters. Multi-edit: hold, drag down to "
                 @"select several, then drag sideways to change them together (Scale changes "
                 @"proportionally); lift after selecting to type one value for all.",
                 @[
                   prop_row(@"Location", location, decor),
                   prop_row(@"Rotation", rotation, nil),
                   prop_row(@"Scale", scale, nil),
                 ]);
}

static UIView *build_text(SKLabel *status)
{
  SKTextField *name = [[SKTextField alloc] init];
  name.text = @"Cube";
  name.icon = @"OBJECT_DATA";
  name.placeholder = @"Name";
  name.accessibilityLabel = @"Name";
  name.maximumLength = 63;
  name.validator = ^BOOL(NSString *text) {
    return text.length > 0;
  };
  __weak SKTextField *weak_name = name;
  watch(name, status, @"Name", ^{
    return weak_name.text;
  });

  SKTextField *filter = [[SKTextField alloc] init];
  filter.placeholder = @"Filter";
  filter.continuous = YES;
  filter.accessibilityLabel = @"Filter";
  __weak SKTextField *weak_filter = filter;
  watch(filter, status, @"Filter (continuous)", ^{
    return weak_filter.text;
  });

  SKTextBox *notes = [[SKTextBox alloc] init];
  notes.placeholder = @"Notes";
  notes.text = @"Bevel the outer edges before the Subdivision Surface.";
  notes.accessibilityLabel = @"Notes";
  __weak SKTextBox *weak_notes = notes;
  watch(notes, status, @"Notes", ^{
    return [NSString stringWithFormat:@"%lu characters", (unsigned long)weak_notes.text.length];
  });

  SKSearchField *material = [[SKSearchField alloc] init];
  material.icon = @"MATERIAL";
  material.text = @"Material.001";
  material.placeholder = @"Material";
  material.accessibilityLabel = @"Material";
  __weak SKSearchField *weak_material = material;
  material.clearAction = ^(SKSearchField *field) {
    field.text = nil;
  };
  [material addAction:[UIAction actionWithHandler:^(UIAction *action) {
              /* The host would open its search list here (Part C's popover). */
              weak_material.text = weak_material.text.length ? weak_material.text :
                                                               @"Material.002";
            }]
      forControlEvents:UIControlEventPrimaryActionTriggered];
  watch(material, status, @"Material", ^{
    return weak_material.text ?: @"(none)";
  });

  SKSearchField *parent = [[SKSearchField alloc] init];
  parent.icon = @"OBJECT_DATA";
  parent.placeholder = @"Parent";
  parent.accessibilityLabel = @"Parent";
  watch(parent, status, @"Parent", nil);

  SKKeyCaptureField *key = [[SKKeyCaptureField alloc] init];
  key.mode = SKKeyCaptureModeKey;
  key.keyCode = UIKeyboardHIDUsageKeyboardA;
  key.accessibilityLabel = @"Key";
  __weak SKKeyCaptureField *weak_key = key;
  watch(key, status, @"Key (KeyEvent)", ^{
    return [weak_key displayString];
  });
  SKKeyCaptureField *hotkey = [[SKKeyCaptureField alloc] init];
  hotkey.mode = SKKeyCaptureModeHotkey;
  hotkey.keyCode = UIKeyboardHIDUsageKeyboardA;
  hotkey.modifierFlags = UIKeyModifierControl | UIKeyModifierShift;
  hotkey.accessibilityLabel = @"Shortcut";
  __weak SKKeyCaptureField *weak_hotkey = hotkey;
  watch(hotkey, status, @"Shortcut (HotkeyEvent)", ^{
    return [weak_hotkey displayString];
  });

  return section(@"Text · TextBox · SearchMenu · KeyEvent · HotkeyEvent",
                 @"Inset fields with a clear button (Pencil Scribble works). The search field "
                 @"asks the host to open its list; its x unlinks. Key fields capture the next "
                 @"key on a hardware keyboard (Esc cancels).",
                 @[
                   prop_row(@"Name", name, nil),
                   prop_row(@"Filter", filter, nil),
                   prop_row(@"Notes", notes, nil),
                   prop_row(@"Material", material, nil),
                   prop_row(@"Parent", parent, nil),
                   prop_row(@"Key", key, nil),
                   prop_row(@"Shortcut", hotkey, nil),
                 ]);
}

static UIView *build_menus(SKLabel *status)
{
  SKPullDownButton *width_type = [SKPullDownButton menuButtonWithItems:@[
    item(@"OFFSET", @"Offset", nil), item(@"WIDTH", @"Width", nil), item(@"DEPTH", @"Depth", nil),
    item(@"PERCENT", @"Percent", nil), item(@"ABSOLUTE", @"Absolute", nil)
  ]];
  width_type.selectedIdentifier = @"OFFSET";
  width_type.menuTitle = @"Width Type";
  __weak SKPullDownButton *weak_width = width_type;
  watch(width_type, status, @"Width Type", ^{
    return weak_width.selectedIdentifier;
  });

  NSArray<SKEnumItem *> *modes = @[
    item(@"OBJECT", @"Object Mode", @"OBJECT_DATAMODE"),
    item(@"EDIT", @"Edit Mode", @"EDITMODE_HLT"),
    [SKEnumItem separatorWithName:@"Paint"],
    item(@"SCULPT", @"Sculpt Mode", @"SCULPTMODE_HLT"),
    item(@"VERTEX_PAINT", @"Vertex Paint", @"VPAINT_HLT"),
    item(@"WEIGHT_PAINT", @"Weight Paint", @"WPAINT_HLT"),
    item(@"TEXTURE_PAINT", @"Texture Paint", @"TPAINT_HLT"),
  ];
  modes[5].enabled = NO;
  SKPullDownButton *mode = [SKPullDownButton menuButtonWithItems:modes];
  mode.style = SKPullDownStyleGlass;
  mode.selectedIdentifier = @"OBJECT";
  mode.menuTitle = @"Mode";
  __weak SKPullDownButton *weak_mode = mode;
  watch(mode, status, @"Mode", ^{
    return weak_mode.selectedIdentifier;
  });

  SKPullDownButton *pivot = [SKPullDownButton menuButtonWithItems:@[
    item(@"BOUNDING_BOX_CENTER", @"Bounding Box Center", @"PIVOT_BOUNDBOX"),
    item(@"CURSOR", @"3D Cursor", @"PIVOT_CURSOR"),
    item(@"INDIVIDUAL_ORIGINS", @"Individual Origins", @"PIVOT_INDIVIDUAL"),
    item(@"MEDIAN_POINT", @"Median Point", @"PIVOT_MEDIAN"),
    item(@"ACTIVE_ELEMENT", @"Active Element", @"PIVOT_ACTIVE"),
  ]];
  pivot.style = SKPullDownStyleGlass;
  pivot.iconOnly = YES;
  pivot.selectedIdentifier = @"MEDIAN_POINT";
  pivot.menuTitle = @"Transform Pivot Point";
  __weak SKPullDownButton *weak_pivot = pivot;
  watch(pivot, status, @"Pivot Point", ^{
    return weak_pivot.selectedIdentifier;
  });

  SKPullDownButton *snapping = [SKPullDownButton popoverButtonWithTitle:nil
                                                                    icon:@"SNAP_INCREMENT"];
  snapping.style = SKPullDownStyleGlass;
  snapping.accessibilityLabel = @"Snapping";
  watch(snapping, status, @"Snapping (Popover)", ^{
    return @"the host opens the Snapping popover";
  });
  SKPullDownButton *options = [SKPullDownButton popoverButtonWithTitle:@"Options" icon:nil];
  options.style = SKPullDownStylePlain;
  watch(options, status, @"Options (Popover)", nil);
  SKPullDownButton *filter = [SKPullDownButton popoverButtonWithTitle:nil icon:@"FILTER"];
  filter.style = SKPullDownStyleField;
  filter.accessibilityLabel = @"Filter";
  watch(filter, status, @"Filter (Block)", ^{
    return @"the host opens its popup block";
  });

  /* Header menus. */
  UIAction *(^action)(NSString *, NSString *) = ^UIAction *(NSString *title, NSString *symbol) {
    return [UIAction actionWithTitle:title
                               image:symbol ? [UIImage systemImageNamed:symbol] : nil
                          identifier:nil
                             handler:^(UIAction *a) {
                               status.text = [NSString stringWithFormat:@"Menu · %@", title];
                             }];
  };
  UIMenu *file_menu = [UIMenu menuWithChildren:@[
    action(@"New", @"doc"), action(@"Open…", @"folder"), action(@"Save", nil),
    [UIMenu menuWithTitle:@""
                    image:nil
               identifier:nil
                  options:UIMenuOptionsDisplayInline
                 children:@[ action(@"Import", nil), action(@"Export", nil) ]],
  ]];
  UIMenu *edit_menu = [UIMenu menuWithChildren:@[
    action(@"Undo", @"arrow.uturn.backward"), action(@"Redo", @"arrow.uturn.forward"),
    action(@"Undo History", nil)
  ]];
  SKMenuBarItem *file = [SKMenuBarItem itemWithTitle:@"File" menu:file_menu];
  SKMenuBarItem *edit = [SKMenuBarItem itemWithTitle:@"Edit" menu:edit_menu];
  SKMenuBarItem *render = [SKMenuBarItem itemWithTitle:@"Render" menu:nil];
  render.menuProvider = ^UIMenu *(SKMenuBarItem *bar_item) {
    return [UIMenu menuWithChildren:@[
      action(@"Render Image", nil), action(@"Render Animation", nil), action(@"View Render", nil)
    ]];
  };
  SKMenuBarItem *help = [SKMenuBarItem itemWithTitle:@"Help" menu:nil];
  watch(help, status, @"Help (event, no menu)", nil);

  return section(@"Menu · Popover · Block · Pulldown",
                 @"Enum pull-downs (current item checked; press, drag and release to pick), an "
                 @"icon-only one, popover and block buttons that ask the host to open its "
                 @"popover, and header menu titles that turn glass when pressed.",
                 @[
                   prop_row(@"Width Type", width_type, nil),
                   flow(@[ mode, pivot, snapping, options, filter ]),
                   flow(@[ file, edit, render, help ]),
                 ]);
}

static UIView *build_labels(SKLabel *status)
{
  SKLabel *stats = [SKLabel labelWithText:@"Vertices 8 · Edges 12 · Faces 6" icon:@"MESH_DATA"];
  stats.iconColor = UIColor.systemGreenColor;
  SKLabel *title = label(@"Shading", SKLabelStyleTitle);
  SKLabel *alert = [SKLabel labelWithText:@"Modifier requires original data" icon:@"ERROR"];
  alert.propertyState = SKPropertyStateRedAlert;
  alert.iconColor = SKTheme.statusError;
  SKLabel *inactive = label(@"Inactive label (dimmed)", SKLabelStyleBody);
  inactive.propertyState = SKPropertyStateInactive;
  SKLabel *tip = label(@"Long-press or hover for a tooltip", SKLabelStyleSecondary);
  tip.tooltip = @"Labels show their tooltip on Pencil hover, trackpad hover, or long-press.";
  tip.contextMenuProvider = ^UIMenu *(SKLabel *control) {
    return [UIMenu menuWithChildren:@[ [UIAction actionWithTitle:@"Copy"
                                                           image:nil
                                                      identifier:nil
                                                         handler:^(UIAction *a) {
                                                           UIPasteboard.generalPasteboard.string =
                                                               control.text;
                                                         }] ]];
  };

  SKLabel *markdown = [[SKLabel alloc] init];
  markdown.markdown = YES;
  markdown.text = @"### Bevel\n"
                  @"**Bevel** rounds *edges* and _corners_. In Edit Mode use `Ctrl B`.\n"
                  @"- Works on **edges** and *vertices*\n"
                  @"- Limit by angle, weight or vertex group\n"
                  @"  - nested item\n"
                  @"1. Set the **Amount**\n"
                  @"2. Raise **Segments** for a round profile\n"
                  @"> Bevel before Subdivision Surface.\n"
                  @"---\n"
                  @"Read the [manual](https://docs.blender.org/manual/en/latest/modeling/"
                  @"modifiers/generate/bevel.html).";
  markdown.linkHandler = ^BOOL(NSURL *url) {
    status.text = [NSString stringWithFormat:@"Link · %@", url.absoluteString];
    return YES;
  };

  /* Separators in a header row. */
  SKButton *a = [SKButton buttonWithTitle:nil icon:@"ADD" style:SKButtonStyleBareIcon];
  a.accessibilityLabel = @"Add";
  SKButton *b = [SKButton buttonWithTitle:nil icon:@"REMOVE" style:SKButtonStyleBareIcon];
  b.accessibilityLabel = @"Remove";
  SKButton *c = [SKButton buttonWithTitle:nil icon:@"TRIA_UP" style:SKButtonStyleBareIcon];
  c.accessibilityLabel = @"Move Up";
  SKButton *d = [SKButton buttonWithTitle:nil icon:@"TRIA_DOWN" style:SKButtonStyleBareIcon];
  d.accessibilityLabel = @"Move Down";
  UIStackView *sep_row = hstack(@[
    a,
    [SKSeparator separatorWithKind:SKSeparatorKindSpace axis:UILayoutConstraintAxisHorizontal],
    b,
    [SKSeparator separatorWithKind:SKSeparatorKindLine axis:UILayoutConstraintAxisHorizontal],
    c,
    [SKSeparator separatorWithKind:SKSeparatorKindFlexible axis:UILayoutConstraintAxisHorizontal],
    d,
  ],
                                0.0);
  sep_row.alignment = UIStackViewAlignmentFill;

  /* A UI list resized by its grip. */
  NSMutableArray<UIView *> *list_rows = [NSMutableArray array];
  for (NSString *slot in @[ @"Material", @"Metal", @"Glass", @"Rubber", @"Paint", @"Emission" ]) {
    [list_rows addObject:[SKLabel labelWithText:slot icon:@"MATERIAL"]];
  }
  UIStackView *list_content = vstack(list_rows, 6.0);
  list_content.translatesAutoresizingMaskIntoConstraints = NO;
  UIView *list = [[UIView alloc] init];
  list.backgroundColor = SKTheme.contentCard;
  list.layer.cornerRadius = SKTheme.fieldCornerRadius;
  list.clipsToBounds = YES;
  [list addSubview:list_content];
  [NSLayoutConstraint activateConstraints:@[
    [list_content.leadingAnchor constraintEqualToAnchor:list.leadingAnchor constant:8.0],
    [list_content.trailingAnchor constraintEqualToAnchor:list.trailingAnchor constant:-8.0],
    [list_content.topAnchor constraintEqualToAnchor:list.topAnchor constant:6.0],
  ]];
  NSLayoutConstraint *list_h = [list.heightAnchor constraintEqualToConstant:80.0];
  list_h.active = YES;
  SKGrip *grip = [[SKGrip alloc] init];
  __weak SKGrip *weak_grip = grip;
  [grip addAction:[UIAction actionWithHandler:^(UIAction *action) {
          list_h.constant = MAX(30.0, MIN(220.0, list_h.constant + weak_grip.delta));
        }]
      forControlEvents:UIControlEventValueChanged];
  watch(grip, status, @"Resize list", ^{
    return [NSString stringWithFormat:@"%.0f pt", list_h.constant];
  });

  /* Progress. */
  SKProgressView *render = [[SKProgressView alloc] initWithStyle:SKProgressStyleBar];
  render.progress = 0.42;
  render.label = @"Rendering 27/64";
  SKProgressView *shaders = [[SKProgressView alloc] initWithStyle:SKProgressStyleBar];
  shaders.indeterminate = YES;
  shaders.label = @"Compiling shaders";
  SKProgressView *bake = [[SKProgressView alloc] initWithStyle:SKProgressStyleRing];
  bake.progress = 0.7;
  bake.label = @"Baking";
  SKProgressView *busy = [[SKProgressView alloc] initWithStyle:SKProgressStyleRing];
  busy.indeterminate = YES;
  busy.label = @"Loading";
  /* Live: the render bar and bake ring advance; the timer stops when the page goes away. */
  __weak SKProgressView *weak_render = render;
  __weak SKProgressView *weak_bake = bake;
  NSTimer *timer = [NSTimer
      timerWithTimeInterval:0.25
                    repeats:YES
                      block:^(NSTimer *t) {
                        SKProgressView *r = weak_render;
                        SKProgressView *k = weak_bake;
                        if (r == nil || k == nil) {
                          [t invalidate];
                          return;
                        }
                        const double p = fmod(r.progress + 0.01, 1.0);
                        r.progress = p;
                        r.label = [NSString stringWithFormat:@"Rendering %d/64", (int)(p * 64.0)];
                        k.progress = fmod(k.progress + 0.02, 1.0);
                      }];
  [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];

  return section(@"Label · Decorator · Sepr · SeprLine · SeprSpacer · Grip · Progress",
                 @"Labels with icons, red alert and inactive; a Markdown label (5.3); the "
                 @"decorator glyphs are in the states demo above. Separators: gap, line, "
                 @"flexible. Drag the grip to resize the list. Progress bars and rings.",
                 @[
                   stats, title, alert, inactive, tip, markdown, sep_row, list, grip,
                   render, shaders, flow(@[ bake, busy ]),
                 ]);
}

/** \} */

UIView *SKGalleryBuildBasic(UIViewController *host)
{
  SKLabel *status = label(@"Touch a control: its last event shows here.", SKLabelStyleSmall);
  status.textColor = SKTheme.accent;
  status.accessibilityTraits = UIAccessibilityTraitStaticText |
                               UIAccessibilityTraitUpdatesFrequently;

  UIStackView *page = vstack(@[
    status,
    build_buttons(status),
    build_toggles(status),
    build_icon_toggles(status),
    build_checkboxes(status),
    build_rows(status),
    build_numbers(status),
    build_states(status),
    build_stacks(status),
    build_text(status),
    build_menus(status),
    build_labels(status),
  ],
                             24.0);
  page.layoutMargins = UIEdgeInsetsMake(16.0, 16.0, 16.0, 16.0);
  page.layoutMarginsRelativeArrangement = YES;
  return page;
}
