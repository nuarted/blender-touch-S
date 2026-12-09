/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit_gallery
 *
 * Two gallery pages by the shell's author:
 * - "Panels": the Properties editor's Object tab as SHARiT's own panels (decision 15) show it,
 *   built from the kit's sections and property rows with sample values (inside Blender the same
 *   structure comes from the panel description and is bound to RNA). Sections collapse, drag
 *   across headers opens or closes several, the modifier-style stack reorders by its grip.
 * - "Glass": the touch layout's floating controls over the moving viewport: header groups, the
 *   tool column, the dock with the Properties tab rail, the puck. For judging glass over a
 *   moving picture and measuring what it costs.
 */

#import <UIKit/UIKit.h>

#import "../SKButton.h"
#import "../SKGlass.h"
#import "../SKLabel.h"
#import "../SKNumberField.h"
#import "../SKPanel.h"
#import "../SKPuck.h"
#import "../SKPullDown.h"
#import "../SKSegmented.h"
#import "../SKSwitch.h"
#import "../SKTabRail.h"
#import "../SKTextField.h"
#import "../SKTheme.h"
#import "SKGalleryViewport.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/* -------------------------------------------------------------------- */
/** \name Panels Page
 * \{ */

static SKEnumItem *item(NSString *identifier, NSString *name, NSString *icon)
{
  return [SKEnumItem itemWithIdentifier:identifier name:name icon:icon];
}

static UIView *vector_row(NSString *label,
                          NSArray<NSString *> *axes,
                          NSArray<NSNumber *> *values,
                          NSString *unit,
                          double step,
                          SKPropertyState state,
                          BOOL locks)
{
  SKFieldStack *stack = [SKFieldStack vectorStackWithLabels:axes];
  stack.multiEditEnabled = YES;
  NSInteger i = 0;
  for (SKNumberField *f in stack.fields) {
    f.value = values[i].doubleValue;
    f.step = step;
    f.precision = [unit isEqualToString:@"°"] ? 0 : 3;
    f.unitSuffix = unit;
    f.softMin = -1000.0;
    f.softMax = 1000.0;
    f.hardMin = -1e9;
    f.hardMax = 1e9;
    f.propertyState = (i == 0) ? state : SKPropertyStateNone;
    f.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", label, axes[i]];
    f.tooltip = [NSString stringWithFormat:@"%@ of the object", label];
    i++;
  }
  UIStackView *deco = [[UIStackView alloc] init];
  deco.axis = UILayoutConstraintAxisHorizontal;
  if (locks) {
    UIStackView *col = [[UIStackView alloc] init];
    col.axis = UILayoutConstraintAxisVertical;
    col.distribution = UIStackViewDistributionFillEqually;
    for (NSString *axis in axes) {
      SKToggleButton *lock = [SKToggleButton buttonWithTitle:nil
                                                        icon:@"DECORATE_UNLOCKED"
                                                       style:SKButtonStyleBareIcon];
      lock.onIcon = @"DECORATE_LOCKED";
      lock.tintsWhenOn = NO;
      lock.dragToggleEnabled = YES;
      lock.accessibilityLabel = [NSString stringWithFormat:@"Lock %@ %@", label, axis];
      [col addArrangedSubview:lock];
    }
    [deco addArrangedSubview:col];
  }
  UIStackView *dots = [[UIStackView alloc] init];
  dots.axis = UILayoutConstraintAxisVertical;
  dots.distribution = UIStackViewDistributionFillEqually;
  for (NSUInteger a = 0; a < axes.count; a++) {
    SKDecorator *dot = [[SKDecorator alloc] init];
    dot.propertyState = (a == 0) ? state : SKPropertyStateNone;
    [dots addArrangedSubview:dot];
  }
  [deco addArrangedSubview:dots];
  [deco.widthAnchor constraintEqualToConstant:locks ? 56.0 : 28.0].active = YES;
  return [[SKPropertyRow alloc] initWithLabel:label control:stack decorator:deco];
}

static UIView *switch_row(NSString *label, BOOL value, NSString *heading)
{
  /* Blender's split layout: the heading in the label column, the item's name beside its
   * switch in the value column. */
  SKSwitch *sw = [SKSwitch switchWithLabel:label style:SKCheckStyleSwitch];
  sw.value = value;
  sw.dragToggleEnabled = YES;
  sw.accessibilityLabel = label;
  SKDecorator *dot = [[SKDecorator alloc] init];
  return [[SKPropertyRow alloc] initWithLabel:heading control:sw decorator:dot];
}

static UIView *enum_row(NSString *label, NSArray<SKEnumItem *> *items, NSString *current)
{
  SKPullDownButton *pull = [SKPullDownButton menuButtonWithItems:items];
  pull.selectedIdentifier = current;
  pull.menuTitle = label;
  pull.accessibilityLabel = label;
  return [[SKPropertyRow alloc] initWithLabel:label control:pull decorator:[[SKDecorator alloc] init]];
}

UIView *SKGalleryBuildPanels(UIViewController *host)
{
  UIStackView *page = [[UIStackView alloc] init];
  page.axis = UILayoutConstraintAxisVertical;
  page.spacing = 12.0;

  SKLabel *intro = [SKLabel
      labelWithText:@"Properties › Object, as SHARiT's own panels show it (decision 15). Inside "
                    @"Blender the rows come from the panel description, bound to RNA. Pinch "
                    @"anywhere on the card to scale text and icons."
               icon:nil];
  intro.style = SKLabelStyleSecondary;
  intro.numberOfLines = 0;
  [page addArrangedSubview:intro];

  /* The tab rail beside the panels, as in the dock. */
  SKTabRail *rail = [[SKTabRail alloc] initWithItems:@[
    item(@"TOOL", @"Tool", @"TOOL_SETTINGS"),
    item(@"RENDER", @"Render", @"SCENE"),
    item(@"OUTPUT", @"Output", @"OUTPUT"),
    item(@"VIEW_LAYER", @"View Layer", @"RENDERLAYERS"),
    item(@"SCENE", @"Scene", @"SCENE_DATA"),
    item(@"WORLD", @"World", @"WORLD"),
    [SKEnumItem separatorWithName:nil],
    item(@"OBJECT", @"Object", @"OBJECT_DATA"),
    item(@"MODIFIER", @"Modifiers", @"MODIFIER"),
    item(@"PARTICLES", @"Particles", @"PARTICLES"),
    item(@"PHYSICS", @"Physics", @"PHYSICS"),
    item(@"CONSTRAINT", @"Object Constraints", @"CONSTRAINT"),
    item(@"DATA", @"Data", @"MESH_DATA"),
    item(@"MATERIAL", @"Material", @"MATERIAL"),
  ]
                                                   vertical:YES];
  rail.selectedIdentifier = @"OBJECT";
  rail.showsGlass = YES;
  rail.translatesAutoresizingMaskIntoConstraints = NO;

  SKSectionStack *stack = [[SKSectionStack alloc] init];
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  stack.scrollView.scrollEnabled = NO; /* The gallery card scrolls. */

  /* Object name (template_ID). */
  SKTextField *name = [[SKTextField alloc] init];
  name.text = @"Cube";
  name.icon = @"OBJECT_DATA";
  name.accessibilityLabel = @"Object name";
  SKPropertyRow *name_row = [[SKPropertyRow alloc] initWithLabel:nil control:name decorator:nil];
  name_row.splitFraction = 0.0;
  name_row.reservesDecoratorSpace = NO;
  [stack addView:name_row];

  SKSection *transform = [[SKSection alloc] initWithTitle:@"Transform"
                                               identifier:@"OBJECT_PT_transform"];
  [transform addRow:vector_row(@"Location",
                               @[ @"X", @"Y", @"Z" ],
                               @[ @0.0, @1.2, @0.5 ],
                               @"m",
                               10.0,
                               SKPropertyStateKeyed,
                               YES)];
  [transform addRow:vector_row(@"Rotation",
                               @[ @"X", @"Y", @"Z" ],
                               @[ @0.0, @0.0, @45.0 ],
                               @"°",
                               100.0,
                               SKPropertyStateAnimated,
                               YES)];
  [transform addRow:enum_row(@"Mode",
                             @[
                               item(@"QUATERNION", @"Quaternion (WXYZ)", nil),
                               item(@"XYZ", @"XYZ Euler", nil),
                               item(@"XZY", @"XZY Euler", nil),
                               item(@"YXZ", @"YXZ Euler", nil),
                               item(@"YZX", @"YZX Euler", nil),
                               item(@"ZXY", @"ZXY Euler", nil),
                               item(@"ZYX", @"ZYX Euler", nil),
                               item(@"AXIS_ANGLE", @"Axis Angle", nil),
                             ],
                             @"XYZ")];
  [transform addRow:vector_row(@"Scale",
                               @[ @"X", @"Y", @"Z" ],
                               @[ @1.0, @1.0, @1.0 ],
                               @"",
                               1.0,
                               SKPropertyStateDriven,
                               YES)];
  SKSection *delta = [[SKSection alloc] initWithTitle:@"Delta Transform"
                                           identifier:@"OBJECT_PT_delta_transform"];
  delta.subsection = YES;
  delta.expanded = NO;
  [delta addRow:vector_row(@"Location",
                           @[ @"X", @"Y", @"Z" ],
                           @[ @0.0, @0.0, @0.0 ],
                           @"m",
                           10.0,
                           SKPropertyStateNone,
                           NO)];
  [transform addRow:delta];
  [stack addSection:transform];

  SKSection *relations = [[SKSection alloc] initWithTitle:@"Relations"
                                               identifier:@"OBJECT_PT_relations"];
  SKSearchField *parent = [[SKSearchField alloc] init];
  parent.placeholder = @"Object";
  parent.icon = @"OBJECT_DATA";
  parent.showsClearButton = YES;
  parent.accessibilityLabel = @"Parent";
  [relations addRow:[[SKPropertyRow alloc] initWithLabel:@"Parent"
                                                 control:parent
                                               decorator:nil]];
  [relations addRow:enum_row(@"Parent Type",
                             @[
                               item(@"OBJECT", @"Object", nil),
                               item(@"ARMATURE", @"Armature", nil),
                               item(@"LATTICE", @"Lattice", nil),
                               item(@"VERTEX", @"Vertex", nil),
                               item(@"VERTEX_3", @"3 Vertices", nil),
                               item(@"BONE", @"Bone", nil),
                             ],
                             @"OBJECT")];
  SKNumberField *pass = [[SKNumberField alloc] init];
  pass.integer = YES;
  pass.step = 1.0;
  pass.softMin = 0;
  pass.softMax = 100;
  pass.hardMin = 0;
  pass.hardMax = 32767;
  pass.accessibilityLabel = @"Pass Index";
  [relations addRow:[[SKPropertyRow alloc] initWithLabel:@"Pass Index"
                                                 control:pass
                                               decorator:[[SKDecorator alloc] init]]];
  relations.expanded = NO;
  [stack addSection:relations];

  SKSection *instancing = [[SKSection alloc] initWithTitle:@"Instancing"
                                                identifier:@"OBJECT_PT_instancing"];
  SKSegmentedControl *inst = [[SKSegmentedControl alloc] initWithItems:@[
    item(@"NONE", @"None", nil),
    item(@"VERTS", @"Vertices", nil),
    item(@"FACES", @"Faces", nil),
  ]];
  inst.selectedIdentifier = @"NONE";
  inst.accessibilityLabel = @"Instancing";
  SKPropertyRow *inst_row = [[SKPropertyRow alloc] initWithLabel:nil control:inst decorator:nil];
  inst_row.splitFraction = 0.0;
  [instancing addRow:inst_row];
  instancing.expanded = NO;
  [stack addSection:instancing];

  SKSection *visibility = [[SKSection alloc] initWithTitle:@"Visibility"
                                                identifier:@"OBJECT_PT_visibility"];
  [visibility addRow:switch_row(@"Selectable", YES, nil)];
  [visibility addRow:switch_row(@"Viewports", YES, @"Show In")];
  [visibility addRow:switch_row(@"Renders", YES, nil)];
  [visibility addRow:switch_row(@"Camera", YES, @"Ray Visibility")];
  [visibility addRow:switch_row(@"Shadow", NO, nil)];
  [stack addSection:visibility];

  SKSection *display = [[SKSection alloc] initWithTitle:@"Viewport Display"
                                             identifier:@"OBJECT_PT_display"];
  [display addRow:switch_row(@"Name", NO, @"Show")];
  [display addRow:switch_row(@"Axes", NO, nil)];
  [display addRow:switch_row(@"Wireframe", NO, nil)];
  SKSegmentedControl *display_as = [[SKSegmentedControl alloc] initWithItems:@[
    item(@"BOUNDS", @"Bounds", nil),
    item(@"WIRE", @"Wire", nil),
    item(@"SOLID", @"Solid", nil),
    item(@"TEXTURED", @"Textured", nil),
  ]];
  display_as.selectedIdentifier = @"TEXTURED";
  display_as.accessibilityLabel = @"Display As";
  [display addRow:[[SKPropertyRow alloc] initWithLabel:@"Display As"
                                               control:display_as
                                             decorator:[[SKDecorator alloc] init]]];
  display.expanded = NO;
  [stack addSection:display];

  /* A modifier-style stack: reorder by the grip (instanced panels). */
  for (NSString *title in @[ @"Subdivision", @"Bevel", @"Mirror" ]) {
    SKSection *mod = [[SKSection alloc] initWithTitle:title identifier:title];
    mod.showsReorderGrip = YES;
    SKToggleButton *viewport = [SKToggleButton buttonWithTitle:nil
                                                          icon:@"RESTRICT_VIEW_ON"
                                                         style:SKButtonStyleBareIcon];
    viewport.onIcon = @"RESTRICT_VIEW_OFF";
    viewport.value = YES;
    viewport.accessibilityLabel = [NSString stringWithFormat:@"%@ in viewport", title];
    mod.headerAccessoryViews = @[ viewport ];
    SKNumberField *levels = [[SKNumberField alloc] init];
    levels.integer = YES;
    levels.value = 2;
    levels.step = 1;
    levels.softMin = 0;
    levels.softMax = 6;
    levels.hardMin = 0;
    levels.hardMax = 11;
    levels.showsSlider = YES;
    levels.accessibilityLabel = @"Levels Viewport";
    [mod addRow:[[SKPropertyRow alloc] initWithLabel:@"Levels Viewport"
                                             control:levels
                                           decorator:[[SKDecorator alloc] init]]];
    mod.expanded = NO;
    [stack addSection:mod];
  }
  stack.onReorder = ^(NSUInteger from, NSUInteger to) {
    NSLog(@"gallery: moved section %lu to %lu", (unsigned long)from, (unsigned long)to);
  };

  UIView *pair = [[UIView alloc] init];
  [pair addSubview:rail];
  [pair addSubview:stack];
  [NSLayoutConstraint activateConstraints:@[
    [rail.topAnchor constraintEqualToAnchor:pair.topAnchor],
    [rail.leadingAnchor constraintEqualToAnchor:pair.leadingAnchor],
    [rail.widthAnchor constraintEqualToConstant:44.0],
    [rail.bottomAnchor constraintLessThanOrEqualToAnchor:pair.bottomAnchor],
    [stack.topAnchor constraintEqualToAnchor:pair.topAnchor],
    [stack.leadingAnchor constraintEqualToAnchor:rail.trailingAnchor constant:10.0],
    [stack.trailingAnchor constraintEqualToAnchor:pair.trailingAnchor],
    [stack.bottomAnchor constraintEqualToAnchor:pair.bottomAnchor],
    [stack.heightAnchor constraintGreaterThanOrEqualToConstant:1400.0],
  ]];
  [page addArrangedSubview:pair];
  return page;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Glass Page
 * \{ */

static UIView *glass_group(NSArray<UIView *> *views, SKGlassStyle style)
{
  SKGlassView *glass = [[SKGlassView alloc] initWithStyle:style shape:SKGlassShapeCapsule];
  glass.translatesAutoresizingMaskIntoConstraints = NO;
  UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:views];
  row.spacing = 2.0;
  row.alignment = UIStackViewAlignmentCenter;
  row.translatesAutoresizingMaskIntoConstraints = NO;
  [glass.contentView addSubview:row];
  [NSLayoutConstraint activateConstraints:@[
    [row.topAnchor constraintEqualToAnchor:glass.contentView.topAnchor constant:2.0],
    [row.bottomAnchor constraintEqualToAnchor:glass.contentView.bottomAnchor constant:-2.0],
    [row.leadingAnchor constraintEqualToAnchor:glass.contentView.leadingAnchor constant:4.0],
    [row.trailingAnchor constraintEqualToAnchor:glass.contentView.trailingAnchor constant:-4.0],
  ]];
  return glass;
}

static SKButton *icon_button(NSString *icon, NSString *name)
{
  SKButton *b = [SKButton buttonWithTitle:nil icon:icon style:SKButtonStyleBareIcon];
  b.accessibilityLabel = name;
  [b.widthAnchor constraintEqualToConstant:44.0].active = YES;
  [b.heightAnchor constraintEqualToConstant:44.0].active = YES;
  return b;
}

static SKToggleButton *icon_toggle(NSString *icon, NSString *name, BOOL on)
{
  SKToggleButton *b = [SKToggleButton buttonWithTitle:nil icon:icon style:SKButtonStyleBareIcon];
  b.value = on;
  b.tintsWhenOn = YES;
  b.accessibilityLabel = name;
  [b.widthAnchor constraintEqualToConstant:44.0].active = YES;
  [b.heightAnchor constraintEqualToConstant:44.0].active = YES;
  return b;
}

UIView *SKGalleryBuildGlass(UIViewController *host, SKGalleryViewport *viewport)
{
  UIView *page = [[UIView alloc] init];

  /* Top left: mode and the ≡ menu. */
  SKPullDownButton *mode = [SKPullDownButton menuButtonWithItems:@[
    item(@"OBJECT", @"Object Mode", @"OBJECT_DATAMODE"),
    item(@"EDIT", @"Edit Mode", @"EDITMODE_HLT"),
    item(@"SCULPT", @"Sculpt Mode", @"SCULPTMODE_HLT"),
    item(@"VERTEX_PAINT", @"Vertex Paint", @"VPAINT_HLT"),
    item(@"WEIGHT_PAINT", @"Weight Paint", @"WPAINT_HLT"),
    item(@"TEXTURE_PAINT", @"Texture Paint", @"TPAINT_HLT"),
  ]];
  mode.selectedIdentifier = @"OBJECT";
  mode.style = SKPullDownStyleGlass;
  mode.menuTitle = @"Mode";
  UIView *left = glass_group(@[ icon_button(@"COLLAPSEMENU", @"Menus"), mode ],
                             SKGlassStyleClear);

  /* Top centre: orientation, pivot, snapping, proportional (prototype's four groups). */
  UIView *orient = glass_group(@[ icon_button(@"ORIENTATION_GLOBAL", @"Transform Orientation") ],
                               SKGlassStyleClear);
  UIView *pivot = glass_group(@[ icon_button(@"PIVOT_MEDIAN", @"Pivot Point") ],
                              SKGlassStyleClear);
  UIView *snap = glass_group(@[
    icon_toggle(@"SNAP_OFF", @"Snap", NO), icon_button(@"SNAP_INCREMENT", @"Snap Target")
  ],
                             SKGlassStyleClear);
  UIView *prop = glass_group(@[
    icon_toggle(@"PROP_OFF", @"Proportional Editing", NO),
    icon_button(@"SMOOTHCURVE", @"Proportional Falloff")
  ],
                             SKGlassStyleClear);
  UIStackView *center = [[UIStackView alloc] initWithArrangedSubviews:@[ orient, pivot, snap, prop ]];
  center.spacing = 8.0;

  /* Top right: visibility, gizmos, overlays, x-ray, shading. */
  UIView *vis = glass_group(@[
    icon_toggle(@"HIDE_OFF", @"Selectability and Visibility", YES),
    icon_toggle(@"GIZMO", @"Gizmos", YES),
    icon_toggle(@"OVERLAY", @"Overlays", YES)
  ],
                            SKGlassStyleClear);
  SKSegmentedControl *shading = [[SKSegmentedControl alloc] initWithItems:@[
    item(@"WIREFRAME", @"Wireframe", @"SHADING_WIRE"),
    item(@"SOLID", @"Solid", @"SHADING_SOLID"),
    item(@"MATERIAL", @"Material Preview", @"SHADING_TEXTURE"),
    item(@"RENDERED", @"Rendered", @"SHADING_RENDERED"),
  ]];
  shading.content = SKSegmentContentIcon;
  shading.selectedIdentifier = @"SOLID";
  shading.accessibilityLabel = @"Viewport Shading";
  UIView *shade = glass_group(@[ icon_toggle(@"XRAY", @"X-Ray", NO), shading ],
                              SKGlassStyleClear);
  UIStackView *right = [[UIStackView alloc] initWithArrangedSubviews:@[ vis, shade ]];
  right.spacing = 8.0;

  /* Left: the tool column, as separate groups. */
  UIStackView *tools = [[UIStackView alloc] init];
  tools.axis = UILayoutConstraintAxisVertical;
  tools.spacing = 8.0;
  NSArray *groups = @[
    @[ @[ @"RESTRICT_SELECT_OFF", @"Select Box" ], @[ @"PIVOT_CURSOR", @"Cursor" ] ],
    @[ @[ @"ORIENTATION_GLOBAL", @"Transform" ], @[ @"MOD_SIMPLEDEFORM", @"Annotate" ] ],
    @[ @[ @"MESH_CUBE", @"Add Cube" ], @[ @"MEASURE", @"Measure" ] ],
  ];
  for (NSArray *group in groups) {
    UIStackView *col = [[UIStackView alloc] init];
    col.axis = UILayoutConstraintAxisVertical;
    for (NSArray *tool in group) {
      [col addArrangedSubview:icon_toggle(tool[0], tool[1], [tool[1] isEqualToString:@"Select Box"])];
    }
    SKGlassView *glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleClear
                                                      shape:SKGlassShapeConcentric];
    glass.minimumCornerRadius = 22.0;
    col.translatesAutoresizingMaskIntoConstraints = NO;
    [glass.contentView addSubview:col];
    [NSLayoutConstraint activateConstraints:@[
      [col.topAnchor constraintEqualToAnchor:glass.contentView.topAnchor constant:2.0],
      [col.bottomAnchor constraintEqualToAnchor:glass.contentView.bottomAnchor constant:-2.0],
      [col.leadingAnchor constraintEqualToAnchor:glass.contentView.leadingAnchor constant:2.0],
      [col.trailingAnchor constraintEqualToAnchor:glass.contentView.trailingAnchor constant:-2.0],
    ]];
    [tools addArrangedSubview:glass];
  }

  /* Right: the dock (search, Outliner, Properties, sidebar, ⋮). */
  UIStackView *dock = [[UIStackView alloc] init];
  dock.axis = UILayoutConstraintAxisVertical;
  dock.spacing = 8.0;
  [dock addArrangedSubview:glass_group(@[ icon_button(@"VIEWZOOM", @"Search") ], SKGlassStyleClear)];
  UIStackView *editors = [[UIStackView alloc] initWithArrangedSubviews:@[
    icon_toggle(@"OUTLINER", @"Outliner", NO), icon_toggle(@"PROPERTIES", @"Properties", NO),
    icon_toggle(@"MENU_PANEL", @"Sidebar", NO)
  ]];
  editors.axis = UILayoutConstraintAxisVertical;
  SKGlassView *editors_glass = [[SKGlassView alloc] initWithStyle:SKGlassStyleClear
                                                            shape:SKGlassShapeConcentric];
  editors_glass.minimumCornerRadius = 22.0;
  editors.translatesAutoresizingMaskIntoConstraints = NO;
  [editors_glass.contentView addSubview:editors];
  [NSLayoutConstraint activateConstraints:@[
    [editors.topAnchor constraintEqualToAnchor:editors_glass.contentView.topAnchor constant:2.0],
    [editors.bottomAnchor constraintEqualToAnchor:editors_glass.contentView.bottomAnchor
                                         constant:-2.0],
    [editors.leadingAnchor constraintEqualToAnchor:editors_glass.contentView.leadingAnchor
                                          constant:2.0],
    [editors.trailingAnchor constraintEqualToAnchor:editors_glass.contentView.trailingAnchor
                                           constant:-2.0],
  ]];
  [dock addArrangedSubview:editors_glass];

  /* Bottom: a dimming toggle for the clear glass (Apple: 35% over bright content), and a stress
   * toggle that adds 24 more glass groups, to measure what glass costs over the moving view. */
  SKSwitch *dim = [SKSwitch switchWithLabel:@"Dim clear glass" style:SKCheckStyleSwitch];
  SKSwitch *stress = [SKSwitch switchWithLabel:@"24 more groups" style:SKCheckStyleSwitch];
  UIView *controls = glass_group(@[ dim, stress ], SKGlassStyleRegular);

  UIView *stress_layer = [[UIView alloc] init];
  stress_layer.userInteractionEnabled = NO;
  stress_layer.hidden = YES;
  stress_layer.translatesAutoresizingMaskIntoConstraints = NO;
  for (int i = 0; i < 24; i++) {
    UIView *g = glass_group(@[ icon_button(@"MESH_CUBE", @"Stress") ], SKGlassStyleClear);
    g.translatesAutoresizingMaskIntoConstraints = YES;
    g.frame = CGRectMake(80 + (i % 6) * 110, 220 + (i / 6) * 110, 52, 48);
    [stress_layer addSubview:g];
  }

  SKPuck *puck = [[SKPuck alloc] init];
  puck.positionDefaultsKey = @"gallery.puck";
  puck.translatesAutoresizingMaskIntoConstraints = NO;

  /* Centered when there is room; pushed aside by the side groups when there isn't. */
  NSLayoutConstraint *centered = [center.centerXAnchor constraintEqualToAnchor:page.centerXAnchor];
  centered.priority = UILayoutPriorityDefaultHigh;
  for (UIView *v in @[ stress_layer, left, center, right, tools, dock, controls, puck ]) {
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [page addSubview:v];
  }
  [NSLayoutConstraint activateConstraints:@[
    [stress_layer.topAnchor constraintEqualToAnchor:page.topAnchor],
    [stress_layer.leadingAnchor constraintEqualToAnchor:page.leadingAnchor],
    [stress_layer.trailingAnchor constraintEqualToAnchor:page.trailingAnchor],
    [stress_layer.bottomAnchor constraintEqualToAnchor:page.bottomAnchor],
    [left.topAnchor constraintEqualToAnchor:page.topAnchor],
    [left.leadingAnchor constraintEqualToAnchor:page.leadingAnchor],
    [center.topAnchor constraintEqualToAnchor:page.topAnchor],
    [center.leadingAnchor constraintGreaterThanOrEqualToAnchor:left.trailingAnchor constant:12.0],
    [right.leadingAnchor constraintGreaterThanOrEqualToAnchor:center.trailingAnchor constant:12.0],
    [right.topAnchor constraintEqualToAnchor:page.topAnchor],
    [right.trailingAnchor constraintEqualToAnchor:page.trailingAnchor],
    [tools.topAnchor constraintEqualToAnchor:left.bottomAnchor constant:16.0],
    [tools.leadingAnchor constraintEqualToAnchor:page.leadingAnchor],
    [dock.topAnchor constraintEqualToAnchor:right.bottomAnchor constant:16.0],
    [dock.trailingAnchor constraintEqualToAnchor:page.trailingAnchor],
    [controls.bottomAnchor constraintEqualToAnchor:page.bottomAnchor],
    [controls.centerXAnchor constraintEqualToAnchor:page.centerXAnchor],
    [puck.trailingAnchor constraintEqualToAnchor:page.trailingAnchor constant:-40.0],
    [puck.bottomAnchor constraintEqualToAnchor:page.bottomAnchor constant:-80.0],
    centered,
  ]];

  NSMutableArray<SKGlassView *> *clear = [NSMutableArray array];
  NSMutableArray *queue = [NSMutableArray arrayWithObject:page];
  while (queue.count) {
    UIView *v = queue.firstObject;
    [queue removeObjectAtIndex:0];
    if ([v isKindOfClass:SKGlassView.class] && ((SKGlassView *)v).style == SKGlassStyleClear) {
      [clear addObject:(SKGlassView *)v];
    }
    [queue addObjectsFromArray:v.subviews];
  }
  [dim addAction:[UIAction actionWithHandler:^(UIAction *action) {
         for (SKGlassView *g in clear) {
           g.dimmed = dim.value;
         }
       }]
      forControlEvents:UIControlEventValueChanged];
  __weak SKGalleryViewport *weak_viewport = viewport;
  [stress addAction:[UIAction actionWithHandler:^(UIAction *action) {
            stress_layer.hidden = !stress.value;
            [weak_viewport resetStatistics];
          }]
      forControlEvents:UIControlEventValueChanged];
  return page;
}

/** \} */
