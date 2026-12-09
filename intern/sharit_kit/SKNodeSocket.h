/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Node socket glyph (`NodeSocket`, interface_drawing.md section 4 kind 15): the socket dot Blender
 * draws beside Geometry Nodes modifier inputs (`widget_nodesocket` → `node_draw_nodesocket`), in
 * the socket type's color with the node editor's wire color as outline. Decorative: hidden from
 * VoiceOver (the row's label says what it is).
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/** Blender's `eNodeSocketDisplayShape` (same values). */
typedef NS_ENUM(NSInteger, SKSocketShape) {
  SKSocketShapeCircle = 0,
  SKSocketShapeSquare = 1,
  SKSocketShapeDiamond = 2,
  SKSocketShapeCircleDot = 3,
  SKSocketShapeSquareDot = 4,
  SKSocketShapeDiamondDot = 5,
  SKSocketShapeLine = 6,       /* A vertical bar. */
  SKSocketShapeVolumeGrid = 7, /* A 2 × 2 grid of cells. */
  SKSocketShapeList = 8,       /* Stacked bars. */
};

/** Blender's default socket colors (`std_node_socket_colors`), by socket type. */
typedef NS_ENUM(NSInteger, SKSocketType) {
  SKSocketTypeFloat,
  SKSocketTypeInt,
  SKSocketTypeBool,
  SKSocketTypeVector,
  SKSocketTypeRotation,
  SKSocketTypeMatrix,
  SKSocketTypeColor,
  SKSocketTypeString,
  SKSocketTypeShader,
  SKSocketTypeGeometry,
  SKSocketTypeObject,
  SKSocketTypeCollection,
  SKSocketTypeImage,
  SKSocketTypeTexture,
  SKSocketTypeMaterial,
  SKSocketTypeMenu,
  SKSocketTypeBundle,
  SKSocketTypeClosure,
};

@interface SKNodeSocket : UIView

+ (UIColor *)colorForSocketType:(SKSocketType)type;
+ (instancetype)socketWithType:(SKSocketType)type shape:(SKSocketShape)shape;

@property(nonatomic) SKSocketShape shape;
@property(nonatomic, copy) UIColor *socketColor;
/** Field inputs drawn with a dashed outline (Blender draws field links dashed). */
@property(nonatomic, getter=isDashed) BOOL dashed;

@end

NS_ASSUME_NONNULL_END
