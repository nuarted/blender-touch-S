/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * The Divide panel of the SHARiT style's sculpting rail (`sharit_sculpt_rail.hh`): what the
 * style's subdivision controls had and nothing more, on Touch's dock card (the user's decision,
 * 12-03), with no words shown at all (the user's picture and words, 12-03,
 * `notes/sharit_divide_layout_user_1203.jpg`: "I don't need any words"). Top to bottom: Divide
 * (÷) and Reconstruct as two equal tiles; the level being sculpted, "n / total" alone, full
 * width; Delete Higher and Delete Lower, the trash with an arrow badge, larger, each centred in
 * half the width, destructive red, no alert. Each control's name is its VoiceOver label and its
 * tooltip.
 *
 * The kit's pieces as Touch's Properties uses them. Every change
 * goes through the door to SHARiT's shared sculpt actions (`ED_sharit_sculpt.hh`): each of the
 * four actions is one undo step of its own; the level pushes none (a property set in Sculpt
 * Mode is no undo step in Blender). Nothing of Blender's is kept between two refreshes.
 */

#import <UIKit/UIKit.h>

#include <cmath>

#include "BKE_context.hh"
#include "BKE_modifier.hh"

#include "DNA_modifier_types.h"
#include "DNA_object_types.h"
#include "DNA_space_types.h"

#include "ED_screen.hh"
#include "ED_sharit_sculpt.hh"

#include "sharit_door.hh"
#include "sharit_sculpt_rail.hh"

#import "SKButton.h"
#import "SKItems.h"
#import "SKNumberField.h"
#import "SKPanel.h"
#import "SKTheme.h"

using namespace blender;
using namespace blender::ed::sharit;

namespace {

/** What the panel shows, read from Blender at each refresh. */
struct DivideNow {
  /** The active object is a mesh that can be edited. */
  bool mesh = false;
  /** It has a Multires modifier (the first one, as the sculpt actions take it). */
  bool has = false;
  int level = 0;
  int total = 0;

  bool operator==(const DivideNow &other) const
  {
    return mesh == other.mesh && has == other.has && level == other.level && total == other.total;
  }
};

DivideNow divide_now(bContext *C)
{
  DivideNow now;
  Object *ob = CTX_data_active_object(C);
  if (ob == nullptr || ob->type != OB_MESH) {
    return now;
  }
  now.mesh = true;
  const MultiresModifierData *mmd = reinterpret_cast<const MultiresModifierData *>(
      BKE_modifiers_findby_type(ob, eModifierType_Multires));
  if (mmd == nullptr) {
    return now;
  }
  now.has = true;
  now.level = mmd->sculptlvl;
  now.total = mmd->totlvl;
  return now;
}

enum class DivideAction { Divide, Reconstruct, DeleteHigher, DeleteLower };

/** One of the four whole actions, on the object that is active when it runs. */
void divide_action_run(const DivideAction action)
{
  door::run(door::Where::main_view(SPACE_VIEW3D), [action](bContext *C) {
    Object *ob = CTX_data_active_object(C);
    if (ob == nullptr) {
      return;
    }
    switch (action) {
      case DivideAction::Divide:
        ed::sharit_sculpt::multires_divide(C, ob);
        break;
      case DivideAction::Reconstruct:
        ed::sharit_sculpt::multires_reconstruct(C, ob);
        break;
      case DivideAction::DeleteHigher:
        ed::sharit_sculpt::multires_delete_higher(C, ob);
        break;
      case DivideAction::DeleteLower:
        ed::sharit_sculpt::multires_delete_lower(C, ob);
        break;
    }
    ED_area_tag_redraw(CTX_wm_area(C));
    sculpt_rail::refresh_soon();
  });
}

}  // namespace

namespace blender::ed::sharit {

/* The rail finds the class below by its name at run time, and nothing else names anything in
 * this file: without one symbol used from a file that is always linked
 * (`sharit_sculpt_matcap.cc`), the linker leaves this whole file out of the app. */
void sculpt_divide_panel_keep() {}

}  // namespace blender::ed::sharit

/** Delete Higher or Delete Lower, without words: the trash with a round arrow badge at its foot
 * (up: the levels above, down: the levels below), the kit's destructive red, no alert (one Undo
 * takes it back). Not Apple's "arrow.up.trash", which is Put Back. An icon button in the card's
 * header, as Touch's modifier cards have theirs: the kit's bare icon; its name is its VoiceOver
 * label and its tooltip (a hovering Pencil shows it). */
@interface SHSculptDeleteLevelsButton : SKButton
+ (instancetype)buttonWithName:(NSString *)name up:(BOOL)up scale:(CGFloat)scale;
@end

@implementation SHSculptDeleteLevelsButton {
  UIImageView *_badge;
  /** The trash and its badge drawn this many times the theme's icon size. */
  CGFloat _scale;
}

+ (instancetype)buttonWithName:(NSString *)name up:(BOOL)up scale:(CGFloat)scale
{
  SHSculptDeleteLevelsButton *b = [self buttonWithTitle:nil
                                                   icon:nil
                                                  style:SKButtonStyleBareIcon];
  b.symbol = @"trash";
  b.destructive = YES;
  b.accessibilityLabel = name;
  b.tooltip = name;
  b.iconScale = scale;
  b->_scale = scale;
  /* The badge: a white arrow on a disc of the same tint, as much larger as the trash. */
  UIImageSymbolConfiguration *config = [[UIImageSymbolConfiguration
      configurationWithPointSize:10.0 * scale
                          weight:UIImageSymbolWeightBold]
      configurationByApplyingConfiguration:[UIImageSymbolConfiguration
                                               configurationWithPaletteColors:@[
                                                 UIColor.whiteColor, UIColor.systemRedColor
                                               ]]];
  b->_badge = [[UIImageView alloc]
      initWithImage:[UIImage systemImageNamed:up ? @"arrow.up.circle.fill" :
                                                   @"arrow.down.circle.fill"
                            withConfiguration:config]];
  b->_badge.userInteractionEnabled = NO;
  [b addSubview:b->_badge];
  [b sk_showBadge];
  return b;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  /* At the trash's foot, to its right (the icon is centred: the button has no title). */
  const CGRect bounds = self.bounds;
  const CGSize badge = _badge.image.size;
  _badge.frame = CGRectMake(round(CGRectGetMidX(bounds) + 3.0 * _scale),
                            round(CGRectGetMidY(bounds) + 10.0 * _scale - badge.height),
                            badge.width,
                            badge.height);
  [self bringSubviewToFront:_badge];
}

- (void)sk_showBadge
{
  _badge.alpha = self.sk_contentAlpha * (self.highlighted ? 0.6 : 1.0);
}

- (void)setEnabled:(BOOL)enabled
{
  [super setEnabled:enabled];
  [self sk_showBadge];
}

- (void)setHighlighted:(BOOL)highlighted
{
  [super setHighlighted:highlighted];
  [self sk_showBadge];
}

@end

@interface SHSculptDividePanel : UIView <SHSculptRailPanel>
@end

/** The level field: VoiceOver reads its "n / total" as "n of total". */
@interface SHSculptLevelField : SKNumberField
@end

@implementation SHSculptLevelField

- (NSString *)accessibilityValue
{
  return [[super accessibilityValue] stringByReplacingOccurrencesOfString:@" / "
                                                               withString:@" of "];
}

@end

/** The panel is Touch's dock card (the user's wish, 12-03: the rail's panels are Touch's dock
 * parts): the kit's section on the glass, with no header, and three rows (see the file's
 * comment). */
@implementation SHSculptDividePanel {
  SKSection *_card;
  SKButton *_divide;
  SKNumberField *_level;
  SKButton *_reconstruct;
  SHSculptDeleteLevelsButton *_delete_higher;
  SHSculptDeleteLevelsButton *_delete_lower;
  /** What the controls show now (compared at each refresh). */
  DivideNow _shown;
  BOOL _has_shown;
}

- (SKButton *)sk_buttonWithSymbol:(NSString *)symbol
                            title:(NSString *)title
                            ident:(NSString *)ident
                           action:(DivideAction)action
{
  /* A tile with its symbol alone: the name is VoiceOver's and the tooltip's. */
  SKButton *b = [SKButton buttonWithTitle:nil icon:nil style:SKButtonStyleField];
  b.symbol = symbol;
  b.iconScale = 1.3;
  b.accessibilityLabel = title;
  b.accessibilityIdentifier = ident;
  b.tooltip = title;
  [b.heightAnchor constraintEqualToConstant:44.0].active = YES;
  [b addAction:[UIAction actionWithHandler:^(UIAction *) {
       divide_action_run(action);
     }]
      forControlEvents:UIControlEventPrimaryActionTriggered];
  return b;
}

/** The deletes' size: larger than the theme's icon, as in the user's picture. */
static const CGFloat k_delete_scale = 1.6;
static const CGFloat k_delete_side = 56.0;

- (SHSculptDeleteLevelsButton *)sk_deleteButtonUp:(BOOL)up
                                             name:(NSString *)name
                                            ident:(NSString *)ident
                                           action:(DivideAction)action
{
  SHSculptDeleteLevelsButton *b = [SHSculptDeleteLevelsButton buttonWithName:name
                                                                         up:up
                                                                      scale:k_delete_scale];
  b.accessibilityIdentifier = ident;
  b.translatesAutoresizingMaskIntoConstraints = NO;
  [b.widthAnchor constraintEqualToConstant:k_delete_side].active = YES;
  [b.heightAnchor constraintEqualToConstant:k_delete_side].active = YES;
  [b addAction:[UIAction actionWithHandler:^(UIAction *) {
       divide_action_run(action);
     }]
      forControlEvents:UIControlEventPrimaryActionTriggered];
  return b;
}

- (instancetype)init
{
  self = [super initWithFrame:CGRectZero];
  if (self == nil) {
    return nil;
  }
  self.backgroundColor = UIColor.clearColor;
  self.accessibilityIdentifier = @"sculpt.divide";

  _card = [[SKSection alloc] initWithTitle:@"" identifier:@"sculpt.divide.card"];
  _card.onGlass = YES;
  _card.headerHidden = YES;
  _card.expanded = YES;

  /* 1. Divide and Reconstruct: two equal tiles, their symbols alone. */
  _divide = [self sk_buttonWithSymbol:@"divide"
                                title:@"Divide"
                                ident:@"sculpt.divide.divide"
                               action:DivideAction::Divide];
  _reconstruct = [self sk_buttonWithSymbol:@"arrow.triangle.2.circlepath"
                                     title:@"Reconstruct"
                                     ident:@"sculpt.divide.reconstruct"
                                    action:DivideAction::Reconstruct];
  UIStackView *tiles = [[UIStackView alloc] initWithArrangedSubviews:@[ _divide, _reconstruct ]];
  tiles.axis = UILayoutConstraintAxisHorizontal;
  tiles.distribution = UIStackViewDistributionFillEqually;
  tiles.spacing = 8.0;
  [_card addRow:tiles];

  /* 2. The level: "n / total" alone, full width; it drags and types as Touch's fields do. */
  _level = [[SHSculptLevelField alloc] init];
  _level.accessibilityLabel = @"Subdivision";
  _level.accessibilityIdentifier = @"sculpt.divide.level";
  _level.integer = YES;
  _level.precision = 0;
  _level.showsSlider = YES;
  _level.tooltip = @"Subdivision";
  [_level.heightAnchor constraintEqualToConstant:44.0].active = YES;
  __weak SKNumberField *weak_level = _level;
  /* "n / total", as the style has always shown the level. */
  _level.formatter = ^NSString *(double value) {
    SKNumberField *field = weak_level;
    return [NSString stringWithFormat:@"%d / %d",
                                      int(lround(value)),
                                      int(lround(field ? field.hardMax : value))];
  };
  [_level addAction:[UIAction actionWithHandler:^(UIAction *) {
            SKNumberField *field = weak_level;
            if (field == nil) {
              return;
            }
            const int value = int(lround(field.value));
            /* A drag's values: only the last one waiting is run. No undo step (see the file's
             * comment). */
            door::run(
                door::Where::main_view(SPACE_VIEW3D),
                [value](bContext *C) {
                  Object *ob = CTX_data_active_object(C);
                  if (ob == nullptr) {
                    return;
                  }
                  ed::sharit_sculpt::multires_set_level(C, ob, value);
                  ED_area_tag_redraw(CTX_wm_area(C));
                  sculpt_rail::refresh_soon();
                },
                (__bridge const void *)field);
          }]
      forControlEvents:UIControlEventValueChanged];
  [_card addRow:_level];

  /* 3. Delete Higher and Delete Lower, larger, each centred in half the width. */
  _delete_higher = [self sk_deleteButtonUp:YES
                                      name:@"Delete Higher"
                                     ident:@"sculpt.divide.delete_higher"
                                    action:DivideAction::DeleteHigher];
  _delete_lower = [self sk_deleteButtonUp:NO
                                     name:@"Delete Lower"
                                    ident:@"sculpt.divide.delete_lower"
                                   action:DivideAction::DeleteLower];
  NSMutableArray<UIView *> *halves = [NSMutableArray array];
  for (UIView *button in @[ _delete_higher, _delete_lower ]) {
    UIView *half = [[UIView alloc] init];
    [half addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
      [button.centerXAnchor constraintEqualToAnchor:half.centerXAnchor],
      [button.topAnchor constraintEqualToAnchor:half.topAnchor],
      [button.bottomAnchor constraintEqualToAnchor:half.bottomAnchor],
    ]];
    [halves addObject:half];
  }
  UIStackView *deletes = [[UIStackView alloc] initWithArrangedSubviews:halves];
  deletes.axis = UILayoutConstraintAxisHorizontal;
  deletes.distribution = UIStackViewDistributionFillEqually;
  [_card addRow:deletes];

  [self addSubview:_card];
  return self;
}

- (CGRect)sk_cardFrameForWidth:(CGFloat)width
{
  const CGFloat margin = sculpt_rail::k_panel_margin;
  const CGFloat inner = MAX(0.0, width - 2.0 * margin);
  const CGSize fit = [_card systemLayoutSizeFittingSize:CGSizeMake(inner, 0.0)
                          withHorizontalFittingPriority:UILayoutPriorityRequired
                                verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
  return CGRectMake(margin, margin, inner, ceil(fit.height));
}

/** As wide as Touch's Properties dock part (340): the card reads as its modifier card. */
- (CGFloat)panelWidth
{
  return 340.0;
}

- (CGFloat)heightForWidth:(CGFloat)width
{
  return CGRectGetHeight([self sk_cardFrameForWidth:width]) + 2.0 * sculpt_rail::k_panel_margin;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  _card.frame = [self sk_cardFrameForWidth:CGRectGetWidth(self.bounds)];
}

- (void)refreshWithContext:(bContext *)C
{
  DivideNow now;
  door::read(door::Where::main_view(SPACE_VIEW3D), [&](bContext *C_view) {
    now = divide_now(C_view);
  });
  (void)C;
  const BOOL editing = _level.isDragging || _level.isTypedEditing;
  if (_has_shown && now == _shown && !editing) {
    return;
  }
  /* With no mesh every control is dim. Without a Multires modifier Divide and Reconstruct stay
   * (each adds one); the level and the two deletes wait for one. The deletes are dim when there
   * is nothing to delete (already on the highest, or the lowest, level). */
  const BOOL can[5] = {
      now.mesh,
      now.has && now.total > 0,
      now.mesh,
      now.has && now.level < now.total,
      now.has && now.level > 0,
  };
  UIControl *controls[5] = {_divide, _level, _reconstruct, _delete_higher, _delete_lower};
  for (int i = 0; i < 5; i++) {
    if (controls[i].enabled != can[i]) {
      controls[i].enabled = can[i];
    }
  }
  if (!editing) {
    const double total = now.has ? now.total : 0;
    if (_level.hardMax != total || _level.hardMin != 0.0) {
      _level.hardMin = _level.softMin = 0.0;
      _level.hardMax = _level.softMax = total;
    }
    const double level = now.has ? now.level : 0;
    if (_level.value != level) {
      _level.value = level;
    }
    [_level setNeedsDisplay];
    _shown = now;
    _has_shown = YES;
  }
}

@end
