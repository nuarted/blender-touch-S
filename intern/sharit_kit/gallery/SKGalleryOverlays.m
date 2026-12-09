/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit_gallery
 *
 * The "Overlays" page (part C): popovers, system menus and the glass menu, search lists, the
 * pie, the number pad, the color picker, rich tooltips, the puck, tab rails, and the UI list
 * and tree inside a pinch-to-scale host. Every demo is titled with the Blender popup kind or
 * ButtonType it covers and uses Blender's names; a status line shows what each one sends.
 */

#import <objc/runtime.h>

#import <UIKit/UIKit.h>

#import "../SKColorPicker.h"
#import "../SKColorViews.h"
#import "../SKHaptics.h"
#import "../SKItems.h"
#import "../SKListView.h"
#import "../SKMenus.h"
#import "../SKModifiers.h"
#import "../SKNumberField.h"
#import "../SKNumberPad.h"
#import "../SKPieMenu.h"
#import "../SKPinchScaleHost.h"
#import "../SKPopover.h"
#import "../SKPuck.h"
#import "../SKSearchList.h"
#import "../SKTabRail.h"
#import "../SKTheme.h"
#import "../SKTooltip.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

/* -------------------------------------------------------------------- */
/** \name Helpers
 * \{ */

static SKEnumItem *item(NSString *ident, NSString *name, NSString *icon)
{
  return [SKEnumItem itemWithIdentifier:ident name:name icon:icon];
}

static SKEnumItem *sep(NSString *heading)
{
  return [SKEnumItem separatorWithName:heading];
}

static SKEnumItem *sub(NSString *name, NSString *icon, NSArray<SKEnumItem *> *children)
{
  SKEnumItem *i = item(name.uppercaseString, name, icon);
  i.children = children;
  return i;
}

static SKEnumItem *with_shortcut(SKEnumItem *i, NSString *shortcut)
{
  i.shortcut = shortcut;
  return i;
}

static UILabel *section_title(NSString *text, UITraitCollection *traits)
{
  UILabel *l = [[UILabel alloc] init];
  l.text = text;
  l.font = [SKTheme titleFontForTraits:traits];
  l.textColor = SKTheme.labelPrimary;
  l.numberOfLines = 0;
  return l;
}

static UILabel *note(NSString *text, UITraitCollection *traits)
{
  UILabel *l = [[UILabel alloc] init];
  l.text = text;
  l.font = [SKTheme smallFontForTraits:traits];
  l.textColor = SKTheme.labelSecondary;
  l.numberOfLines = 0;
  return l;
}

static UIButton *demo_button(NSString *title, NSString *icon, void (^handler)(UIButton *button))
{
  UIButtonConfiguration *config = [UIButtonConfiguration grayButtonConfiguration];
  config.title = title;
  config.image = icon ? [SKIcons icon:icon size:16.0] : nil;
  config.imagePadding = 6.0;
  config.baseForegroundColor = SKTheme.labelPrimary;
  UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:nil];
  __weak UIButton *weak_button = button;
  [button addAction:[UIAction actionWithHandler:^(UIAction *a) {
            handler(weak_button);
          }]
      forControlEvents:UIControlEventPrimaryActionTriggered];
  button.pointerInteractionEnabled = YES;
  [button.heightAnchor constraintGreaterThanOrEqualToConstant:SKTheme.minimumHitSize].active = YES;
  return button;
}

static UIStackView *row(NSArray<UIView *> *views)
{
  UIStackView *s = [[UIStackView alloc] initWithArrangedSubviews:views];
  s.axis = UILayoutConstraintAxisHorizontal;
  s.spacing = 10.0;
  s.alignment = UIStackViewAlignmentCenter;
  s.distribution = UIStackViewDistributionFill;
  UIView *spacer = [[UIView alloc] init];
  [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow
                            forAxis:UILayoutConstraintAxisHorizontal];
  [s addArrangedSubview:spacer];
  return s;
}

static UIView *section(NSString *title,
                       NSString *text,
                       NSArray<UIView *> *content,
                       UITraitCollection *traits)
{
  UIStackView *s = [[UIStackView alloc] init];
  s.axis = UILayoutConstraintAxisVertical;
  s.spacing = 8.0;
  [s addArrangedSubview:section_title(title, traits)];
  if (text.length) {
    [s addArrangedSubview:note(text, traits)];
  }
  for (UIView *v in content) {
    [s addArrangedSubview:v];
  }
  return s;
}

/** Removes a notification observer when the page goes away. */
@interface SKGalleryObserverBox : NSObject
@property(nonatomic, strong) id token;
@end

@implementation SKGalleryObserverBox
- (void)dealloc
{
  if (_token) {
    [NSNotificationCenter.defaultCenter removeObserver:_token];
  }
}
@end

/** Press-drag-release demo: opens a glass menu on touch down and forwards the same touch. */
@interface SKGalleryPressMenuButton : UIControl
@property(nonatomic, copy) NSArray<SKEnumItem *> *items;
@property(nonatomic, copy) NSString *title;
@property(nonatomic, copy) void (^onPick)(SKEnumItem *item);
@end

@implementation SKGalleryPressMenuButton {
  __weak SKMenuPopover *_menu;
  CGPoint _start;
  BOOL _moved;
  UILabel *_label;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.backgroundColor = SKTheme.fieldFill;
  self.layer.cornerRadius = SKTheme.fieldCornerRadius;
  self.layer.cornerCurve = kCACornerCurveContinuous;
  _label = [[UILabel alloc] init];
  _label.textAlignment = NSTextAlignmentCenter;
  _label.textColor = SKTheme.labelPrimary;
  _label.font = [SKTheme bodyFontForTraits:self.traitCollection];
  _label.translatesAutoresizingMaskIntoConstraints = NO;
  [self addSubview:_label];
  [NSLayoutConstraint activateConstraints:@[
    [_label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14.0],
    [_label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14.0],
    [_label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
    [self.heightAnchor constraintEqualToConstant:SKTheme.minimumHitSize],
  ]];
  self.isAccessibilityElement = YES;
  self.accessibilityTraits = UIAccessibilityTraitButton;
  return self;
}

- (void)setTitle:(NSString *)title
{
  _title = [title copy];
  _label.text = [title stringByAppendingString:@"  ⌄"];
  self.accessibilityLabel = title;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  _start = [touches.anyObject locationInView:nil];
  _moved = NO;
  _menu = [SKMenuPopover presentItems:_items
                                title:nil
                             fromView:self
                              handler:^(SKEnumItem *picked) {
                                if (self.onPick) {
                                  self.onPick(picked);
                                }
                              }];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  const CGPoint p = [touches.anyObject locationInView:nil];
  if (hypot(p.x - _start.x, p.y - _start.y) > 8.0) {
    _moved = YES;
  }
  if (_moved) {
    [_menu trackPointInWindow:p];
  }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
  /* A tap leaves the menu open; a drag picks where it lifts. */
  if (_moved) {
    [_menu releaseAtPointInWindow:[touches.anyObject locationInView:nil]];
  }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
}

- (BOOL)accessibilityActivate
{
  [SKMenuPopover presentItems:_items
                        title:nil
                     fromView:self
                      handler:^(SKEnumItem *picked) {
                        if (self.onPick) {
                          self.onPick(picked);
                        }
                      }];
  return YES;
}

@end

/** \} */

/* -------------------------------------------------------------------- */
/** \name Blender's menus
 * \{ */

static NSArray<SKEnumItem *> *add_menu(void)
{
  NSArray *mesh = @[
    item(@"PLANE", @"Plane", @"MESH_PLANE"),
    item(@"CUBE", @"Cube", @"MESH_CUBE"),
    item(@"CIRCLE", @"Circle", @"MESH_CIRCLE"),
    item(@"UV_SPHERE", @"UV Sphere", @"MESH_UVSPHERE"),
    item(@"ICO_SPHERE", @"Ico Sphere", @"MESH_ICOSPHERE"),
    item(@"CYLINDER", @"Cylinder", @"MESH_CYLINDER"),
    item(@"CONE", @"Cone", @"MESH_CONE"),
    item(@"TORUS", @"Torus", @"MESH_TORUS"),
    sep(nil),
    item(@"GRID", @"Grid", @"MESH_GRID"),
    item(@"MONKEY", @"Monkey", @"MESH_MONKEY"),
  ];
  NSArray *curve = @[
    item(@"BEZIER", @"Bezier", @"CURVE_BEZCURVE"),
    item(@"BEZIER_CIRCLE", @"Circle", @"CURVE_BEZCIRCLE"),
    item(@"NURBS", @"Nurbs Curve", @"CURVE_NCURVE"),
    item(@"NURBS_CIRCLE", @"Nurbs Circle", @"CURVE_NCIRCLE"),
    item(@"PATH", @"Path", @"CURVE_PATH"),
  ];
  NSArray *light = @[
    item(@"POINT", @"Point", @"LIGHT_POINT"),
    item(@"SUN", @"Sun", @"LIGHT_SUN"),
    item(@"SPOT", @"Spot", @"LIGHT_SPOT"),
    item(@"AREA", @"Area", @"LIGHT_AREA"),
  ];
  SKEnumItem *metaball = item(@"METABALL", @"Metaball", @"OUTLINER_OB_META");
  SKEnumItem *speaker = item(@"SPEAKER", @"Speaker", @"OUTLINER_OB_SPEAKER");
  speaker.enabled = NO;
  speaker.itemDescription = @"Disabled in this demo, to show the state";
  return @[
    sub(@"Mesh", @"OUTLINER_OB_MESH", mesh),
    sub(@"Curve", @"OUTLINER_OB_CURVE", curve),
    item(@"SURFACE", @"Surface", @"OUTLINER_OB_SURFACE"),
    metaball,
    item(@"TEXT", @"Text", @"OUTLINER_OB_FONT"),
    item(@"VOLUME", @"Volume", @"OUTLINER_OB_VOLUME"),
    item(@"GREASEPENCIL", @"Grease Pencil", @"OUTLINER_OB_GREASEPENCIL"),
    sep(nil),
    item(@"ARMATURE", @"Armature", @"OUTLINER_OB_ARMATURE"),
    item(@"LATTICE", @"Lattice", @"OUTLINER_OB_LATTICE"),
    sep(nil),
    item(@"EMPTY", @"Empty", @"OUTLINER_OB_EMPTY"),
    item(@"IMAGE", @"Image", @"OUTLINER_OB_IMAGE"),
    sep(nil),
    sub(@"Light", @"OUTLINER_OB_LIGHT", light),
    item(@"LIGHT_PROBE", @"Light Probe", @"OUTLINER_OB_LIGHTPROBE"),
    sep(nil),
    item(@"CAMERA", @"Camera", @"OUTLINER_OB_CAMERA"),
    speaker,
    sep(nil),
    item(@"FORCE_FIELD", @"Force Field", @"OUTLINER_OB_FORCE_FIELD"),
    item(@"COLLECTION_INSTANCE", @"Collection Instance", @"OUTLINER_OB_GROUP_INSTANCE"),
  ];
}

static NSArray<SKEnumItem *> *select_menu(void)
{
  SKEnumItem *mirror = with_shortcut(item(@"SELECT_MIRROR", @"Select Mirror", nil),
                                     @"Shift Ctrl M");
  mirror.enabled = NO;
  return @[
    with_shortcut(item(@"ALL", @"All", nil), @"A"),
    with_shortcut(item(@"NONE", @"None", nil), @"Alt A"),
    with_shortcut(item(@"INVERT", @"Invert", nil), @"Ctrl I"),
    sep(nil),
    with_shortcut(item(@"BOX", @"Box Select", @"SELECT_SET"), @"B"),
    with_shortcut(item(@"CIRCLE", @"Circle Select", @"MESH_CIRCLE"), @"C"),
    sep(@"Random"),
    item(@"RANDOM", @"Select Random", nil),
    item(@"CHECKER", @"Checker Deselect", nil),
    sep(nil),
    with_shortcut(item(@"ALL_BY_TYPE", @"Select All by Type", nil), @""),
    with_shortcut(item(@"GROUPED", @"Select Grouped", nil), @"Shift G"),
    with_shortcut(item(@"LINKED", @"Select Linked", nil), @"Shift L"),
    mirror,
  ];
}

static NSArray<SKEnumItem *> *pivot_menu(NSString *current)
{
  NSArray *defs = @[
    @[ @"BOUNDING_BOX_CENTER", @"Bounding Box Center", @"PIVOT_BOUNDBOX" ],
    @[ @"CURSOR", @"3D Cursor", @"PIVOT_CURSOR" ],
    @[ @"INDIVIDUAL_ORIGINS", @"Individual Origins", @"PIVOT_INDIVIDUAL" ],
    @[ @"MEDIAN_POINT", @"Median Point", @"PIVOT_MEDIAN" ],
    @[ @"ACTIVE_ELEMENT", @"Active Element", @"PIVOT_ACTIVE" ],
  ];
  NSMutableArray *out = [NSMutableArray arrayWithObject:sep(@"Pivot Point")];
  for (NSArray *d in defs) {
    SKEnumItem *i = item(d[0], d[1], d[2]);
    i.checked = [d[0] isEqualToString:current];
    [out addObject:i];
  }
  return out;
}

static NSArray<SKEnumItem *> *add_modifier_menu(void)
{
  NSArray *(^names)(NSArray *) = ^NSArray *(NSArray *pairs) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSArray *p in pairs) {
      [out addObject:item([p[0] uppercaseString], p[0], p[1])];
    }
    return out;
  };
  return @[
    sub(@"Edit", @"EDITMODE_HLT", names(@[
      @[ @"Data Transfer", @"MOD_DATA_TRANSFER" ], @[ @"Mesh Cache", @"MOD_MESHDEFORM" ],
      @[ @"Mesh Sequence Cache", @"MOD_MESHDEFORM" ], @[ @"UV Project", @"MOD_UVPROJECT" ],
      @[ @"UV Warp", @"MOD_UVPROJECT" ], @[ @"Vertex Weight Edit", @"MOD_VERTEX_WEIGHT" ],
      @[ @"Vertex Weight Mix", @"MOD_VERTEX_WEIGHT" ],
      @[ @"Vertex Weight Proximity", @"MOD_VERTEX_WEIGHT" ]
    ])),
    sub(@"Generate", @"FILE_3D", names(@[
      @[ @"Array", @"MOD_ARRAY" ], @[ @"Bevel", @"MOD_BEVEL" ], @[ @"Boolean", @"MOD_BOOLEAN" ],
      @[ @"Build", @"MOD_BUILD" ], @[ @"Decimate", @"MOD_DECIM" ],
      @[ @"Edge Split", @"MOD_EDGESPLIT" ], @[ @"Geometry Nodes", @"GEOMETRY_NODES" ],
      @[ @"Mask", @"MOD_MASK" ], @[ @"Mirror", @"MOD_MIRROR" ],
      @[ @"Multiresolution", @"MOD_MULTIRES" ], @[ @"Remesh", @"MOD_REMESH" ],
      @[ @"Screw", @"MOD_SCREW" ], @[ @"Skin", @"MOD_SKIN" ], @[ @"Solidify", @"MOD_SOLIDIFY" ],
      @[ @"Subdivision Surface", @"MOD_SUBSURF" ], @[ @"Triangulate", @"MOD_TRIANGULATE" ],
      @[ @"Volume to Mesh", @"VOLUME_DATA" ], @[ @"Weld", @"AUTOMERGE_OFF" ],
      @[ @"Wireframe", @"MOD_WIREFRAME" ]
    ])),
    sub(@"Deform", @"STROKE", names(@[
      @[ @"Armature", @"MOD_ARMATURE" ], @[ @"Cast", @"MOD_CAST" ], @[ @"Curve", @"MOD_CURVE" ],
      @[ @"Displace", @"MOD_DISPLACE" ], @[ @"Hook", @"HOOK" ],
      @[ @"Laplacian Deform", @"MOD_MESHDEFORM" ], @[ @"Lattice", @"MOD_LATTICE" ],
      @[ @"Mesh Deform", @"MOD_MESHDEFORM" ], @[ @"Shrinkwrap", @"MOD_SHRINKWRAP" ],
      @[ @"Simple Deform", @"MOD_SIMPLEDEFORM" ], @[ @"Smooth", @"MOD_SMOOTH" ],
      @[ @"Smooth Corrective", @"MOD_SMOOTH" ], @[ @"Smooth Laplacian", @"MOD_SMOOTH" ],
      @[ @"Surface Deform", @"MOD_MESHDEFORM" ], @[ @"Warp", @"MOD_WARP" ],
      @[ @"Wave", @"MOD_WAVE" ]
    ])),
    sub(@"Normals", @"NORMALS_VERTEX_FACE", names(@[
      @[ @"Normal Edit", @"MOD_NORMALEDIT" ], @[ @"Weighted Normal", @"MOD_NORMALEDIT" ],
      @[ @"Smooth by Angle", @"MOD_NORMALEDIT" ]
    ])),
    sub(@"Physics", @"PHYSICS", names(@[
      @[ @"Cloth", @"MOD_CLOTH" ], @[ @"Collision", @"MOD_PHYSICS" ],
      @[ @"Dynamic Paint", @"MOD_DYNAMICPAINT" ], @[ @"Explode", @"MOD_EXPLODE" ],
      @[ @"Fluid", @"MOD_FLUIDSIM" ], @[ @"Ocean", @"MOD_OCEAN" ],
      @[ @"Particle Instance", @"MOD_PARTICLE_INSTANCE" ],
      @[ @"Particle System", @"MOD_PARTICLES" ], @[ @"Soft Body", @"MOD_SOFT" ]
    ])),
  ];
}

/** `VIEW3D_MT_view_pie`: `operator_enum("view3d.view_axis", "type")` fills W, E, S, N, NW,
 * NE, then View Camera (SW) and View Selected (SE). */
static NSArray<SKEnumItem *> *view_pie(void)
{
  return @[
    item(@"LEFT", @"Left", @"TRIA_LEFT"),
    item(@"RIGHT", @"Right", @"TRIA_RIGHT"),
    item(@"BOTTOM", @"Bottom", @"TRIA_DOWN"),
    item(@"TOP", @"Top", @"TRIA_UP"),
    item(@"FRONT", @"Front", nil),
    item(@"BACK", @"Back", nil),
    item(@"VIEW_CAMERA", @"View Camera", @"CAMERA_DATA"),
    item(@"VIEW_SELECTED", @"View Selected", @"ZOOM_SELECTED"),
  ];
}

/** `VIEW3D_MT_shading_pie`: the shading types (W, E, S, N), then X-ray and overlays. */
static NSArray<SKEnumItem *> *shading_pie(NSString *current)
{
  NSArray *defs = @[
    @[ @"WIREFRAME", @"Wireframe", @"SHADING_WIRE" ],
    @[ @"SOLID", @"Solid", @"SHADING_SOLID" ],
    @[ @"MATERIAL", @"Material Preview", @"SHADING_TEXTURE" ],
    @[ @"RENDERED", @"Rendered", @"SHADING_RENDERED" ],
    @[ @"XRAY", @"Toggle X-Ray", @"XRAY" ],
    @[ @"OVERLAYS", @"Overlays", @"OVERLAY" ],
  ];
  NSMutableArray *out = [NSMutableArray array];
  for (NSArray *d in defs) {
    SKEnumItem *i = item(d[0], d[1], d[2]);
    i.checked = [d[0] isEqualToString:current];
    [out addObject:i];
  }
  return out;
}

/** The Object mode's pie (`VIEW3D_MT_object_mode_pie`), for the puck's Quick Menu hold. */
static NSArray<SKEnumItem *> *mode_pie(void)
{
  SKEnumItem *object = item(@"OBJECT", @"Object Mode", @"OBJECT_DATAMODE");
  object.checked = YES;
  return @[
    object,
    item(@"EDIT", @"Edit Mode", @"EDITMODE_HLT"),
    item(@"SCULPT", @"Sculpt Mode", @"SCULPTMODE_HLT"),
    item(@"VERTEX_PAINT", @"Vertex Paint", @"VPAINT_HLT"),
    item(@"WEIGHT_PAINT", @"Weight Paint", @"WPAINT_HLT"),
    item(@"TEXTURE_PAINT", @"Texture Paint", @"TPAINT_HLT"),
  ];
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name The page
 * \{ */

static NSString *modifiers_text(void)
{
  SKModifiers *m = SKModifiers.shared;
  NSMutableArray *parts = [NSMutableArray array];
  NSArray *keys = @[ @[ @(SKModifierShift), @"Shift" ], @[ @(SKModifierCtrl), @"Ctrl" ],
                     @[ @(SKModifierAlt), @"Alt" ] ];
  for (NSArray *k in keys) {
    const SKModifierFlags f = [k[0] unsignedIntegerValue];
    if (m.locked & f) {
      [parts addObject:[NSString stringWithFormat:@"%@ locked", k[1]]];
    }
    else if (m.held & f) {
      [parts addObject:[NSString stringWithFormat:@"%@ held", k[1]]];
    }
    else if (m.latched & f) {
      [parts addObject:[NSString stringWithFormat:@"%@ latched", k[1]]];
    }
  }
  return parts.count ? [parts componentsJoinedByString:@" · "] : @"No keys on";
}

static UIImage *preview_image(void)
{
  /* A stand-in brush preview for the tooltip image. */
  UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc]
      initWithSize:CGSizeMake(96, 96)];
  return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
    NSArray *colors = @[
      (id)[UIColor colorWithRed:0.95 green:0.6 blue:0.2 alpha:1].CGColor,
      (id)[UIColor colorWithRed:0.25 green:0.1 blue:0.35 alpha:1].CGColor,
    ];
    CGGradientRef g = CGGradientCreateWithColors(NULL, (__bridge CFArrayRef)colors, NULL);
    CGContextDrawRadialGradient(ctx.CGContext, g, CGPointMake(40, 40), 0, CGPointMake(48, 48), 50,
                                kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(g);
  }];
}

UIView *SKGalleryBuildOverlays(UIViewController *host);

UIView *SKGalleryBuildOverlays(UIViewController *host)
{
  [SKNumberPad install];
  UITraitCollection *traits = host.view.traitCollection ?: UITraitCollection.currentTraitCollection;

  UIStackView *page = [[UIStackView alloc] init];
  page.axis = UILayoutConstraintAxisVertical;
  page.spacing = 28.0;
  page.layoutMargins = UIEdgeInsetsMake(16, 16, 32, 16);
  page.layoutMarginsRelativeArrangement = YES;

  /* Status line: what each control sent. */
  UILabel *status = [[UILabel alloc] init];
  status.font = [SKTheme monoFontForTraits:traits];
  status.textColor = SKTheme.labelSecondary;
  status.numberOfLines = 2;
  status.text = @"Open something: its events show here.";
  status.accessibilityTraits = UIAccessibilityTraitUpdatesFrequently;
  __weak UILabel *weak_status = status;
  void (^say)(NSString *) = ^(NSString *text) {
    weak_status.text = text;
  };
  [page addArrangedSubview:status];

  /* 1. Popover (Popover, popup block, invoke_props_popup). */
  {
    UIButton *open = demo_button(@"Viewport Overlays", @"OVERLAY", ^(UIButton *b) {
      UIStackView *content = [[UIStackView alloc] init];
      content.axis = UILayoutConstraintAxisVertical;
      content.spacing = 2.0;
      content.layoutMargins = UIEdgeInsetsMake(14, 14, 14, 14);
      content.layoutMarginsRelativeArrangement = YES;
      [content addArrangedSubview:section_title(@"Viewport Overlays", b.traitCollection)];
      [content setCustomSpacing:10.0 afterView:content.arrangedSubviews.lastObject];
      NSArray *defs = @[
        @[ @"Grid Scale", @1.0, @"" ], @[ @"Subdivisions", @10.0, @"" ],
        @[ @"Fade Inactive Geometry", @0.5, @"" ]
      ];
      for (NSArray *d in defs) {
        SKNumberField *f = [[SKNumberField alloc] initWithFrame:CGRectZero];
        f.label = d[0];
        f.accessibilityLabel = d[0];
        f.value = [d[1] doubleValue];
        f.softMin = f.hardMin = 0.0;
        f.softMax = [d[0] isEqualToString:@"Fade Inactive Geometry"] ? 1.0 : 100.0;
        f.hardMax = f.softMax;
        f.integer = [d[0] isEqualToString:@"Subdivisions"];
        f.showsSlider = [d[0] isEqualToString:@"Fade Inactive Geometry"];
        f.precision = f.integer ? 0 : 3;
        [f.heightAnchor constraintEqualToConstant:[SKTheme controlHeightForTraits:traits]]
            .active = YES;
        [f addAction:[UIAction actionWithHandler:^(UIAction *a) {
             SKNumberField *field = (SKNumberField *)a.sender;
             say([NSString stringWithFormat:@"%@ = %@", field.label, field.displayText]);
           }]
            forControlEvents:UIControlEventValueChanged];
        [content addArrangedSubview:f];
      }
      [SKPopover presentContent:content
                  preferredSize:CGSizeMake(300, 190)
                       fromView:b
                      onDismiss:^{
                        say(@"Popover closed (tap outside or Escape)");
                      }];
    });
    [page addArrangedSubview:section(
        @"Popover · Popover, popup block, invoke_props_popup",
        @"Glass, grows out of the button, one at a time; tap outside or Escape closes it.",
        @[ row(@[ open ]) ],
        traits)];
  }

  /* 2. System menus (Menu, Pulldown, context menu). */
  {
    UIButtonConfiguration *c = [UIButtonConfiguration grayButtonConfiguration];
    c.title = @"Add";
    c.baseForegroundColor = SKTheme.labelPrimary;
    UIButton *add = [UIButton buttonWithConfiguration:c primaryAction:nil];
    [SKMenuBuilder configureButton:add
                             title:nil
                             items:^NSArray<SKEnumItem *> * {
                               return add_menu();
                             }
                           handler:^(SKEnumItem *i) {
                             say([NSString stringWithFormat:@"Add ▸ %@ (%@)", i.name,
                                                            i.identifier]);
                           }];

    UIButton *select = [UIButton buttonWithConfiguration:c primaryAction:nil];
    UIButtonConfiguration *c2 = [c copy];
    c2.title = @"Select";
    select.configuration = c2;
    [SKMenuBuilder configureButton:select
                             title:nil
                             items:^NSArray<SKEnumItem *> * {
                               return select_menu();
                             }
                           handler:^(SKEnumItem *i) {
                             say([NSString stringWithFormat:@"Select ▸ %@", i.name]);
                           }];

    __block NSString *pivot = @"MEDIAN_POINT";
    UIButtonConfiguration *c3 = [c copy];
    c3.title = nil;
    c3.image = [SKIcons icon:@"PIVOT_MEDIAN" size:16.0];
    UIButton *pivot_button = [UIButton buttonWithConfiguration:c3 primaryAction:nil];
    pivot_button.accessibilityLabel = @"Transform Pivot Point";
    __weak UIButton *weak_pivot = pivot_button;
    [SKMenuBuilder configureButton:pivot_button
                             title:nil
                             items:^NSArray<SKEnumItem *> * {
                               return pivot_menu(pivot);
                             }
                           handler:^(SKEnumItem *i) {
                             pivot = i.identifier;
                             UIButtonConfiguration *cc = weak_pivot.configuration;
                             cc.image = [SKIcons icon:i.icon size:16.0];
                             weak_pivot.configuration = cc;
                             say([NSString stringWithFormat:@"Pivot Point = %@", i.name]);
                           }];
    for (UIButton *b in @[ add, select, pivot_button ]) {
      [b.heightAnchor constraintGreaterThanOrEqualToConstant:SKTheme.minimumHitSize].active = YES;
    }
    [page addArrangedSubview:section(
        @"Menu → UIMenu · Menu, Pulldown",
        @"Plain items become the system menu: sections, headings, check marks (Pivot Point), "
        @"a disabled item (Speaker, Select Mirror), submenus (Mesh, Curve, Light). Shortcuts "
        @"show only with a hardware keyboard.",
        @[ row(@[ add, select, pivot_button ]) ],
        traits)];
  }

  /* 3. Glass menu with search, press-drag-release. */
  {
    UIButton *mods = demo_button(@"Add Modifier", @"ADD", ^(UIButton *b) {
      SKMenuPopover *menu = [SKMenuPopover presentItems:add_modifier_menu()
                                                  title:nil
                                               fromView:b
                                                handler:^(SKEnumItem *i) {
                                                  say([NSString stringWithFormat:
                                                                    @"Add Modifier ▸ %@",
                                                                    i.name]);
                                                }];
      menu.onCancel = ^{
        say(@"Add Modifier: closed without a pick");
      };
    });
    SKGalleryPressMenuButton *press = [[SKGalleryPressMenuButton alloc] init];
    press.title = @"Select (press, drag, lift)";
    press.items = select_menu();
    press.onPick = ^(SKEnumItem *i) {
      say([NSString stringWithFormat:@"Press-drag-release ▸ %@", i.name]);
    };
    [page addArrangedSubview:section(
        @"Glass menu · Menu with search, SEARCH_ON_KEY_PRESS",
        @"Type to search (all levels, with the menu path); submenus slide in to the side, one "
        @"level at a time; ↑ ↓ ← → Return on a keyboard. The second button opens on touch down: "
        @"slide onto an item and lift.",
        @[ row(@[ mods, press ]) ],
        traits)];
  }

  /* 4. Search lists (template_ID browse, prop_search, operator search). */
  {
    NSMutableArray<SKSearchItem *> *materials = [NSMutableArray array];
    NSArray *defs = @[
      @[ @"Material", @"2" ], @[ @"Material.001", @"1" ], @[ @"Brushed Metal", @"3" ],
      @[ @"Glass Clear", @"1" ], @[ @"Oak Wood", @"F" ], @[ @"Rubber Black", @"0" ],
      @[ @"Skin SSS", @"1" ], @[ @"Plastic Red", @"2" ], @[ @"Concrete Rough", @"1" ],
      @[ @"Car Paint Blue", @"1" ], @[ @"Emission Warm", @"1" ], @[ @"Fabric Linen", @"1" ],
      @[ @"Gold Polished", @"1" ], @[ @"Water Ocean", @"1" ]
    ];
    for (NSArray *d in defs) {
      SKSearchItem *m = [SKSearchItem itemWithIdentifier:d[0] name:d[0] icon:@"MATERIAL"];
      m.detail = d[1];
      [materials addObject:m];
    }
    __block NSString *current = @"Material";
    UIButton *browse = demo_button(@"Material", @"MATERIAL", ^(UIButton *b) {
      SKSearchList *list = [[SKSearchList alloc] initWithItems:materials];
      list.title = @"Browse Material";
      list.currentIdentifier = current;
      list.createItemTitle = @"New";
      __weak UIButton *weak_b = b;
      list.onPick = ^(SKSearchItem *picked) {
        current = picked.identifier;
        UIButtonConfiguration *cc = weak_b.configuration;
        cc.title = picked.name;
        weak_b.configuration = cc;
        say([NSString stringWithFormat:@"Material = %@ (%@ users)", picked.name,
                                       picked.detail]);
      };
      list.onNew = ^(NSString *query) {
        NSString *name = query.length ?
                             query :
                             [NSString stringWithFormat:@"Material.%03lu",
                                                        (unsigned long)materials.count];
        SKSearchItem *m = [SKSearchItem itemWithIdentifier:name name:name icon:@"MATERIAL"];
        m.detail = @"1";
        [materials addObject:m];
        current = name;
        UIButtonConfiguration *cc = weak_b.configuration;
        cc.title = name;
        weak_b.configuration = cc;
        say([NSString stringWithFormat:@"New material “%@”", name]);
      };
      [list presentFromView:b];
    });

    NSArray *ops = @[
      @[ @"mesh.primitive_cube_add", @"Cube", @"Add ▸ Mesh", @"MESH_CUBE" ],
      @[ @"mesh.subdivide", @"Subdivide", @"Edge", @"" ],
      @[ @"object.shade_smooth", @"Shade Smooth", @"Object", @"" ],
      @[ @"object.shade_auto_smooth", @"Shade Auto Smooth", @"Object", @"" ],
      @[ @"object.modifier_add", @"Add Modifier", @"Properties ▸ Modifiers", @"MODIFIER" ],
      @[ @"object.transform_apply", @"Apply Scale", @"Object ▸ Apply", @"" ],
      @[ @"object.origin_set", @"Origin to Geometry", @"Object ▸ Set Origin", @"" ],
      @[ @"mesh.bevel", @"Bevel Edges", @"Edge", @"MOD_BEVEL" ],
      @[ @"mesh.extrude_region_move", @"Extrude Region", @"Mesh ▸ Extrude", @"" ],
      @[ @"mesh.loopcut_slide", @"Loop Cut and Slide", @"Edge", @"" ],
      @[ @"render.render", @"Render Image", @"Render", @"RENDER_STILL" ],
      @[ @"wm.save_mainfile", @"Save", @"File", @"FILE_TICK" ],
    ];
    NSMutableArray<SKSearchItem *> *op_items = [NSMutableArray array];
    for (NSArray *o in ops) {
      SKSearchItem *s = [SKSearchItem itemWithIdentifier:o[0]
                                                    name:o[1]
                                                    icon:[o[3] length] ? o[3] : nil];
      s.detail = o[2];
      s.hint = [NSString stringWithFormat:@"bpy.ops.%@()", o[0]];
      [op_items addObject:s];
    }
    UIButton *f3 = demo_button(@"Search (F3)", nil, ^(UIButton *b) {
      SKSearchList *list = [[SKSearchList alloc] initWithItems:op_items];
      list.placeholder = @"Search operators";
      list.focusesSearchOnPresent = YES;
      list.onPick = ^(SKSearchItem *picked) {
        say([NSString stringWithFormat:@"Run bpy.ops.%@()", picked.identifier]);
      };
      [list presentFromView:b];
    });
    [page addArrangedSubview:section(
        @"Search list · template_ID, prop_search, operator search",
        @"Word prefixes first, then substrings, then letters in order (try “bvl”). "
        @"User counts at the right, a New row, the current one checked.",
        @[ row(@[ browse, f3 ]) ],
        traits)];
  }

  /* 5. Pie menus. */
  {
    __block NSString *shading = @"SOLID";
    UIButton *z = demo_button(@"Shading pie (Z)", @"SHADING_SOLID", ^(UIButton *b) {
      UIView *v = b.window;
      const CGPoint p = [v convertPoint:CGPointMake(CGRectGetMidX(b.bounds),
                                                    CGRectGetMidY(b.bounds))
                               fromView:b];
      [SKPieMenu presentItems:shading_pie(shading)
                        title:@"Shading"
                      atPoint:p
                       inView:v
                      handler:^(SKEnumItem *i) {
                        if (![i.identifier isEqualToString:@"XRAY"] &&
                            ![i.identifier isEqualToString:@"OVERLAYS"])
                        {
                          shading = i.identifier;
                        }
                        say([NSString stringWithFormat:@"Shading pie ▸ %@", i.name]);
                      }];
    });
    UIButton *view = demo_button(@"View pie (`)", @"VIEW_CAMERA", ^(UIButton *b) {
      UIView *v = b.window;
      const CGPoint p = [v convertPoint:CGPointMake(CGRectGetMidX(b.bounds),
                                                    CGRectGetMidY(b.bounds))
                               fromView:b];
      SKPieMenu *pie = [SKPieMenu presentItems:view_pie()
                                         title:@"View"
                                       atPoint:p
                                        inView:v
                                       handler:^(SKEnumItem *i) {
                                         say([NSString stringWithFormat:@"View pie ▸ %@",
                                                                        i.name]);
                                       }];
      pie.onCancel = ^{
        say(@"View pie: cancelled");
      };
    });
    [page addArrangedSubview:section(
        @"Pie menu · menu_pie (W, E, S, N, NW, NE, SW, SE)",
        @"Drag from the center toward an item and lift, or tap an item. The puck below opens "
        @"the mode pie when you hold Quick Menu. Keyboard: 1–9 as Blender's number pad.",
        @[ row(@[ z, view ]) ],
        traits)];
  }

  /* 6. Number pad, with every property state on the fields. */
  {
    UIStackView *fields = [[UIStackView alloc] init];
    fields.axis = UILayoutConstraintAxisVertical;
    fields.spacing = 6.0;
    NSArray *defs = @[
      @[ @"Location X", @0.25, @"m", @(SKPropertyStateNone) ],
      @[ @"Location Y (keyed)", @-1.5, @"m", @(SKPropertyStateKeyed) ],
      @[ @"Location Z (animated)", @0.0, @"m", @(SKPropertyStateAnimated) ],
      @[ @"Rotation X (driven)", @90.0, @"°", @(SKPropertyStateDriven) ],
      @[ @"Rotation Y (overridden)", @0.0, @"°", @(SKPropertyStateOverridden) ],
      @[ @"Rotation Z (changed)", @45.0, @"°", @(SKPropertyStateChanged) ],
      @[ @"Scale X (red alert)", @0.0, @"", @(SKPropertyStateRedAlert) ],
      @[ @"Bevel Width (inactive)", @0.1, @"m", @(SKPropertyStateInactive) ],
      @[ @"Scale Y (mixed)", @1.0, @"", @(SKPropertyStateIndeterminate) ],
      @[ @"Opacity (percent)", @80.0, @"%", @(SKPropertyStateNone) ],
    ];
    for (NSArray *d in defs) {
      SKNumberField *f = [[SKNumberField alloc] initWithFrame:CGRectZero];
      f.label = d[0];
      f.accessibilityLabel = d[0];
      f.value = [d[1] doubleValue];
      f.unitSuffix = [d[2] length] ? d[2] : nil;
      f.precision = 3;
      f.step = 10.0;
      f.propertyState = [d[3] unsignedIntegerValue];
      if ([d[2] isEqualToString:@"%"]) {
        f.hardMin = f.softMin = 0.0;
        f.hardMax = f.softMax = 100.0;
        f.showsSlider = YES;
        f.precision = 0;
      }
      [f.heightAnchor constraintEqualToConstant:[SKTheme controlHeightForTraits:traits]].active =
          YES;
      [f addAction:[UIAction actionWithHandler:^(UIAction *a) {
           SKNumberField *field = (SKNumberField *)a.sender;
           say([NSString stringWithFormat:@"%@ = %@ (ValueChanged)", field.label,
                                          field.displayText]);
         }]
          forControlEvents:UIControlEventValueChanged];
      [f addAction:[UIAction actionWithHandler:^(UIAction *a) {
           SKNumberField *field = (SKNumberField *)a.sender;
           say([NSString stringWithFormat:@"%@: edit cancelled, value restored", field.label]);
         }]
          forControlEvents:SKControlEventEditingCancelled];
      [fields addArrangedSubview:f];
    }
    SKNumberField *disabled = [[SKNumberField alloc] initWithFrame:CGRectZero];
    disabled.label = @"Subdivision Levels (disabled)";
    disabled.integer = YES;
    disabled.precision = 0;
    disabled.value = 2.0;
    disabled.enabled = NO;
    [disabled.heightAnchor constraintEqualToConstant:[SKTheme controlHeightForTraits:traits]]
        .active = YES;
    [fields addArrangedSubview:disabled];
    [fields.widthAnchor constraintLessThanOrEqualToConstant:420.0].active = YES;
    [page addArrangedSubview:section(
        @"Number pad · tap a NumButton or NumSlider",
        @"Opens beside the field: digits, + − × ÷, brackets, ±, π and the field's units "
        @"(m, cm, mm; °, rad; %). Live result; Done or Return applies, Cancel or Escape "
        @"restores, tapping outside applies. A hardware keyboard types into it. "
        @"Fields show every property state.",
        @[ row(@[ fields ]) ],
        traits)];
  }

  /* 7. Color picker. */
  {
    SKColorPicker.eyedropperHandler = ^(SKColorSwatch *swatch,
                                        void (^completion)(UIColor *_Nullable)) {
      say(@"Eyedropper: the host samples a color (simulated in 0.6 s)");
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                     dispatch_get_main_queue(),
                     ^{
                       completion([UIColor colorWithRed:0.86 green:0.42 blue:0.16 alpha:1.0]);
                     });
    };
    NSMutableArray *swatches = [NSMutableArray array];
    NSArray *defs = @[
      @[ @"Base Color", [UIColor colorWithRed:0.8 green:0.8 blue:0.8 alpha:1.0], @NO ],
      @[ @"Viewport Display Color", [UIColor colorWithRed:0.2 green:0.5 blue:0.9 alpha:0.6],
         @YES ],
    ];
    for (NSArray *d in defs) {
      SKColorSwatch *swatch = [[SKColorSwatch alloc] initWithFrame:CGRectZero];
      swatch.color = d[1];
      swatch.showsAlpha = [d[2] boolValue];
      swatch.accessibilityLabel = d[0];
      swatch.tooltip = d[0];
      [NSLayoutConstraint activateConstraints:@[
        [swatch.widthAnchor constraintEqualToConstant:120.0],
        [swatch.heightAnchor constraintEqualToConstant:[SKTheme controlHeightForTraits:traits]],
      ]];
      [swatch addAction:[UIAction actionWithHandler:^(UIAction *a) {
                [SKColorPicker presentFromSwatch:(SKColorSwatch *)a.sender];
              }]
          forControlEvents:UIControlEventPrimaryActionTriggered];
      NSString *name = d[0];
      [swatch addAction:[UIAction actionWithHandler:^(UIAction *a) {
                CGFloat r = 0, g = 0, b = 0, al = 1;
                [((SKColorSwatch *)a.sender).color getRed:&r green:&g blue:&b alpha:&al];
                say([NSString stringWithFormat:@"%@ = (%.3f, %.3f, %.3f, %.3f)", name, r, g, b,
                                               al]);
              }]
          forControlEvents:UIControlEventValueChanged];
      [swatch addAction:[UIAction actionWithHandler:^(UIAction *a) {
                say([NSString stringWithFormat:@"%@: EditingDidEnd (undo push)", name]);
              }]
          forControlEvents:UIControlEventEditingDidEnd];
      [swatches addObject:swatch];
    }
    [page addArrangedSubview:section(
        @"Color picker · Color, HsvCircle, HsvCube",
        @"Wheel, value strip, alpha strip (second swatch), RGB / HSV / Hex, eyedropper, "
        @"previous and new colors (tap the previous to go back). Fields open the pad inside "
        @"the picker, so popovers never stack.",
        @[ row(swatches) ],
        traits)];
  }

  /* 8. Tooltips. */
  {
    SKTooltipContent *tip = [SKTooltipContent contentWithTitle:@"Cube"
                                                   description:@"Construct a cube mesh"];
    tip.pythonPath = @"bpy.ops.mesh.primitive_cube_add()";
    tip.shortcut = @"Shift A";
    UIButton *hover = demo_button(@"Hover me (trackpad, Pencil)", @"MESH_CUBE", ^(UIButton *b) {
      say(@"Add ▸ Mesh ▸ Cube");
    });
    [SKTooltip attachToView:hover
                   provider:^SKTooltipContent * {
                     return tip;
                   }];

    SKTooltipContent *brush = [SKTooltipContent
        contentWithTitle:@"Brush"
             description:@"The brush asset used by the active paint tool"];
    brush.pythonPath = @"bpy.context.tool_settings.sculpt.brush";
    brush.image = preview_image();
    brush.disabledReason = @"Disabled: the brush is linked from a library";
    UIButton *with_image = demo_button(@"Brush (image)", @"BRUSH_DATA", ^(UIButton *b) {
      say(@"Brush");
    });
    [SKTooltip attachToView:with_image
                   provider:^SKTooltipContent * {
                     return brush;
                   }];

    /* Finger: the same text heads the long-press menu. */
    SKTooltipContent *loc = [SKTooltipContent contentWithTitle:@"Location"
                                                   description:@"Location of the object"];
    loc.pythonPath = @"bpy.data.objects[\"Cube\"].location";
    UIButtonConfiguration *lc = [UIButtonConfiguration grayButtonConfiguration];
    lc.title = @"Hold me (finger)";
    lc.baseForegroundColor = SKTheme.labelPrimary;
    UIButton *hold = [UIButton buttonWithConfiguration:lc primaryAction:nil];
    hold.menu = [SKTooltip
        menuWithContent:loc
               children:@[
                 [UIAction actionWithTitle:@"Insert Keyframes"
                                     image:nil
                                identifier:nil
                                   handler:^(UIAction *a) {
                                     say(@"Insert Keyframes");
                                   }],
                 [UIAction actionWithTitle:@"Copy Data Path"
                                     image:nil
                                identifier:nil
                                   handler:^(UIAction *a) {
                                     say(@"Copy Data Path");
                                   }],
               ]];
    hold.showsMenuAsPrimaryAction = NO;
    [hold.heightAnchor constraintGreaterThanOrEqualToConstant:SKTheme.minimumHitSize].active = YES;
    [page addArrangedSubview:section(
        @"Tooltip · rich tooltips (title, description, Python, shortcut, image)",
        @"Glass, after Blender's half-second rest; any touch hides it. With a finger the same "
        @"text is the header of the long-press menu.",
        @[ row(@[ hover, with_image, hold ]) ],
        traits)];
  }

  /* 9. The puck, inline over a viewport stand-in. */
  {
    UIView *area = [[UIView alloc] init];
    area.clipsToBounds = YES;
    area.layer.cornerRadius = SKTheme.cardCornerRadius;
    area.layer.cornerCurve = kCACornerCurveContinuous;
    CAGradientLayer *gradient = [CAGradientLayer layer];
    gradient.colors = @[ (id)SKTheme.viewportTop.CGColor, (id)SKTheme.viewportBottom.CGColor ];
    [area.layer addSublayer:gradient];
    [area.heightAnchor constraintEqualToConstant:300.0].active = YES;

    UILabel *keys = note(modifiers_text(), traits);
    keys.textColor = SKTheme.labelPrimary;
    keys.translatesAutoresizingMaskIntoConstraints = NO;
    [area addSubview:keys];

    SKPuck *puck = [[SKPuck alloc] init];
    puck.positionDefaultsKey = @"gallery.overlays.puck";
    puck.hidesWithHardwareKeyboard = NO; /* The gallery always shows it. */
    puck.translatesAutoresizingMaskIntoConstraints = NO;
    [area addSubview:puck];
    __block __weak SKPieMenu *pie = nil;
    puck.quickMenuHandler = ^(SKPuck *p) {
      [SKMenuPopover
          presentItems:@[
            sep(@"Quick Favorites"), item(@"SHADE_SMOOTH", @"Shade Smooth", nil),
            item(@"APPLY_SCALE", @"Apply Scale", nil),
            item(@"ORIGIN_GEOMETRY", @"Origin to Geometry", nil)
          ]
                 title:nil
              fromView:p
               handler:^(SKEnumItem *i) {
                 say([NSString stringWithFormat:@"Quick Favorites ▸ %@", i.name]);
               }];
      say(@"Quick Menu tapped: Quick Favorites");
    };
    puck.quickMenuHoldHandler = ^(SKPuck *p, CGPoint point) {
      UIWindow *w = p.window;
      pie = [SKPieMenu presentItems:mode_pie()
                              title:@"Mode"
                            atPoint:[w convertPoint:point fromView:nil]
                             inView:w
                            handler:^(SKEnumItem *i) {
                              say([NSString stringWithFormat:@"Mode pie ▸ %@", i.name]);
                            }];
    };
    puck.quickMenuDragHandler = ^(CGPoint point, BOOL ended) {
      if (ended) {
        [pie releaseAtPointInWindow:point];
      }
      else {
        [pie trackPointInWindow:point];
      }
    };

    UIButton *use = demo_button(@"Touch the canvas (uses latched keys)", nil, ^(UIButton *b) {
      say([NSString stringWithFormat:@"Canvas touch with: %@", modifiers_text()]);
      [SKModifiers.shared consumeLatched];
    });
    use.translatesAutoresizingMaskIntoConstraints = NO;
    [area addSubview:use];

    [NSLayoutConstraint activateConstraints:@[
      [keys.topAnchor constraintEqualToAnchor:area.topAnchor constant:12.0],
      [keys.leadingAnchor constraintEqualToAnchor:area.leadingAnchor constant:14.0],
      [use.topAnchor constraintEqualToAnchor:keys.bottomAnchor constant:8.0],
      [use.leadingAnchor constraintEqualToAnchor:area.leadingAnchor constant:14.0],
      [puck.centerXAnchor constraintEqualToAnchor:area.centerXAnchor],
      [puck.bottomAnchor constraintEqualToAnchor:area.bottomAnchor constant:-16.0],
    ]];

    SKGalleryObserverBox *box = [[SKGalleryObserverBox alloc] init];
    __weak UILabel *weak_keys = keys;
    box.token = [NSNotificationCenter.defaultCenter
        addObserverForName:SKModifiersDidChangeNotification
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *n) {
                  weak_keys.text = modifiers_text();
                }];
    static char box_key;
    objc_setAssociatedObject(area, &box_key, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    /* Wider than any page; the area clips it. */
    gradient.frame = CGRectMake(0, 0, 2000, 300);

    [page addArrangedSubview:section(
        @"The puck · N1 (Shift, Ctrl, Alt, Quick Menu)",
        @"Tap a key: on for the next touch (blue). Double-tap: locked (lock glyph). Hold: on "
        @"while held. Quick Menu: tap for Quick Favorites, hold for the mode pie (keep "
        @"dragging into it). Drag the center to move it (remembered); tap the center to shrink "
        @"it to a dot.",
        @[ area ],
        traits)];
  }

  /* 10. Tab rails. */
  {
    NSArray *props = @[
      item(@"TOOL", @"Tool", @"TOOL_SETTINGS"),
      sep(nil),
      item(@"RENDER", @"Render", @"SCENE"),
      item(@"OUTPUT", @"Output", @"OUTPUT"),
      item(@"VIEW_LAYER", @"View Layer", @"RENDERLAYERS"),
      item(@"SCENE", @"Scene", @"SCENE_DATA"),
      item(@"WORLD", @"World", @"WORLD"),
      sep(nil),
      item(@"COLLECTION", @"Collection", @"OUTLINER_COLLECTION"),
      sep(nil),
      item(@"OBJECT", @"Object", @"OBJECT_DATA"),
      item(@"MODIFIER", @"Modifiers", @"MODIFIER"),
      item(@"PARTICLES", @"Particles", @"PARTICLES"),
      item(@"PHYSICS", @"Physics", @"PHYSICS"),
      item(@"CONSTRAINT", @"Object Constraints", @"CONSTRAINT"),
      item(@"DATA", @"Data", @"MESH_DATA"),
      item(@"MATERIAL", @"Material", @"MATERIAL"),
      item(@"TEXTURE", @"Texture", @"TEXTURE"),
    ];
    ((SKEnumItem *)props[12]).enabled = NO; /* Particles: disabled, to show the state. */
    SKTabRail *rail = [[SKTabRail alloc] initWithItems:props vertical:YES];
    rail.selectedIdentifier = @"MODIFIER";
    rail.onSelect = ^(SKEnumItem *i) {
      say([NSString stringWithFormat:@"Properties tab = %@", i.name]);
    };

    NSArray *cats = @[
      item(@"ITEM", @"Item", nil), item(@"TOOL", @"Tool", nil), item(@"VIEW", @"View", nil),
      sep(nil), item(@"EDIT", @"Edit", nil)
    ];
    SKTabRail *vertical_text = [[SKTabRail alloc] initWithItems:cats vertical:YES];
    vertical_text.selectedIdentifier = @"ITEM";
    vertical_text.onSelect = ^(SKEnumItem *i) {
      say([NSString stringWithFormat:@"Sidebar category = %@", i.name]);
    };
    SKTabRail *horizontal = [[SKTabRail alloc] initWithItems:cats vertical:NO];
    horizontal.selectedIdentifier = @"VIEW";
    horizontal.onSelect = ^(SKEnumItem *i) {
      say([NSString stringWithFormat:@"Category (horizontal) = %@", i.name]);
    };
    UIStackView *rails = row(@[ rail, vertical_text, horizontal ]);
    rails.alignment = UIStackViewAlignmentTop;
    [page addArrangedSubview:section(
        @"Tab rail · Properties tabs, region category tabs",
        @"Tap a tab, or swipe along the rail for the next or previous one. Groups are "
        @"separated as in Blender; Particles is disabled here.",
        @[ rails ],
        traits)];
  }

  /* 11. Lists and trees in a pinch-to-scale host. */
  {
    SKPinchScaleHost *pinch = [[SKPinchScaleHost alloc] init];
    pinch.scale = [NSUserDefaults.standardUserDefaults doubleForKey:@"gallery.overlays.scale"] ?:
                                                                                              1.0;
    pinch.onScaleChanged = ^(CGFloat s) {
      [NSUserDefaults.standardUserDefaults setDouble:s forKey:@"gallery.overlays.scale"];
      say([NSString stringWithFormat:@"Pinch scale = %.2f (remembered for this list)", s]);
    };
    UIStackView *lists = [[UIStackView alloc] init];
    lists.axis = UILayoutConstraintAxisVertical;
    lists.spacing = 14.0;
    lists.translatesAutoresizingMaskIntoConstraints = NO;
    [pinch addSubview:lists];
    [NSLayoutConstraint activateConstraints:@[
      [lists.topAnchor constraintEqualToAnchor:pinch.topAnchor],
      [lists.bottomAnchor constraintEqualToAnchor:pinch.bottomAnchor],
      [lists.leadingAnchor constraintEqualToAnchor:pinch.leadingAnchor],
      [lists.trailingAnchor constraintEqualToAnchor:pinch.trailingAnchor],
      [lists.widthAnchor constraintLessThanOrEqualToConstant:460.0],
    ]];

    /* Vertex groups (`MESH_UL_vgroups`): lock toggles, rename, reorder, filter. */
    NSMutableArray<SKListItem *> *groups = [NSMutableArray array];
    NSArray *names = @[ @"Group", @"Arm.L", @"Arm.R", @"Spine", @"Head", @"Leg.L", @"Leg.R",
                        @"Pinned" ];
    for (NSString *n in names) {
      SKListItem *g = [SKListItem itemWithIdentifier:n name:n icon:@"GROUP_VERTEX"];
      SKListToggle *lock = [SKListToggle toggleWithIdentifier:@"lock_weight"
                                                         name:@"Lock Weight"
                                                       onIcon:@"LOCKED"
                                                      offIcon:@"UNLOCKED"];
      lock.on = [n isEqualToString:@"Pinned"];
      g.toggles = @[ lock ];
      [groups addObject:g];
    }
    groups[7].inactive = YES;
    SKListView *vgroups = [[SKListView alloc] init];
    vgroups.items = groups;
    vgroups.activeIdentifier = @"Spine";
    vgroups.visibleRows = 5;
    vgroups.onActivate = ^(SKListItem *i) {
      say([NSString stringWithFormat:@"Active vertex group = %@", i.name]);
    };
    vgroups.onRename = ^BOOL(SKListItem *i, NSString *name) {
      say([NSString stringWithFormat:@"Renamed to %@", name]);
      return YES;
    };
    vgroups.onToggle = ^(SKListItem *i, SKListToggle *t) {
      say([NSString stringWithFormat:@"%@ ▸ %@ = %@", i.name, t.name, t.on ? @"on" : @"off"]);
    };
    vgroups.onMove = ^(SKListItem *i, NSInteger index, SKListItem *parent) {
      say([NSString stringWithFormat:@"Moved %@ to %ld", i.name, (long)index]);
    };
    vgroups.onRowsChanged = ^(NSInteger rows) {
      say([NSString stringWithFormat:@"List rows = %ld", (long)rows]);
    };
    vgroups.rowMenuItems = ^NSArray<SKEnumItem *> *(SKListItem *i) {
      return @[
        item(@"SORT_NAME", @"Sort by Name", @"SORTALPHA"),
        item(@"COPY", @"Copy Vertex Group", @"DUPLICATE"),
        sep(nil),
        item(@"LOCK_ALL", @"Lock All", @"LOCKED"),
        item(@"UNLOCK_ALL", @"Unlock All", @"UNLOCKED"),
        sep(nil),
        item(@"DELETE_ALL", @"Delete All Groups", @"X"),
      ];
    };
    vgroups.onRowMenuPick = ^(SKListItem *i, SKEnumItem *pick) {
      say([NSString stringWithFormat:@"%@ ▸ %@", i.name, pick.name]);
    };
    [lists addArrangedSubview:section_title(@"Vertex Groups · UIList (ListRow, ListBox)",
                                            traits)];
    [lists addArrangedSubview:vgroups];

    /* Bone collections (`ViewItem` tree): visibility toggles, expand, reorder siblings. */
    SKListItem *(^bc)(NSString *, NSArray *) = ^SKListItem *(NSString *n, NSArray *children) {
      SKListItem *c = [SKListItem itemWithIdentifier:n name:n icon:nil];
      SKListToggle *vis = [SKListToggle toggleWithIdentifier:@"is_visible"
                                                        name:@"Visible"
                                                      onIcon:@"HIDE_OFF"
                                                     offIcon:@"HIDE_ON"];
      vis.on = YES;
      c.toggles = @[ vis ];
      c.children = children;
      c.expanded = children.count > 0;
      return c;
    };
    NSArray *tree = @[
      bc(@"Body", @[
        bc(@"Arms", @[ bc(@"Arm.L", nil), bc(@"Arm.R", nil) ]),
        bc(@"Legs", @[ bc(@"Leg.L", nil), bc(@"Leg.R", nil) ]),
        bc(@"Spine", nil),
      ]),
      bc(@"Face", @[ bc(@"Eyes", nil), bc(@"Jaw", nil) ]),
      bc(@"Mechanism", nil),
    ];
    ((SKListItem *)tree[2]).inactive = YES;
    SKListView *bones = [[SKListView alloc] init];
    bones.items = tree;
    bones.activeIdentifier = @"Arms";
    bones.visibleRows = 7;
    bones.onActivate = ^(SKListItem *i) {
      say([NSString stringWithFormat:@"Active bone collection = %@", i.name]);
    };
    bones.onToggle = ^(SKListItem *i, SKListToggle *t) {
      say([NSString stringWithFormat:@"%@ visible = %@", i.name, t.on ? @"yes" : @"no"]);
    };
    bones.onExpand = ^(SKListItem *i, BOOL expanded) {
      say([NSString stringWithFormat:@"%@ %@", i.name, expanded ? @"expanded" : @"collapsed"]);
    };
    bones.onMove = ^(SKListItem *i, NSInteger index, SKListItem *parent) {
      say([NSString stringWithFormat:@"Moved %@ to %ld in %@", i.name, (long)index,
                                     parent ? parent.name : @"the top level"]);
    };
    [lists addArrangedSubview:section_title(@"Bone Collections · tree view (ViewItem)",
                                            traits)];
    [lists addArrangedSubview:bones];

    [page addArrangedSubview:section(
        @"Lists and trees · pinch to scale",
        @"Pinch with two fingers over these lists: text, icons and rows scale live and the row "
        @"under your fingers stays put. Tap activates, double-tap renames, hold then drag "
        @"reorders, hold then lift (or right-click) opens the row menu, the triangle at the "
        @"bottom opens the filter options, the grip changes the row count.",
        @[ pinch ],
        traits)];
  }

  return page;
}

/** \} */
