/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit
 *
 * The 3D view's asset shelf as SHARiT's own view (see `sharit_asset_shelf.mm`).
 */

#pragma once

#ifdef __OBJC__

#  import <UIKit/UIKit.h>

namespace blender {
struct bContext;
}

/** The shelf in the drawer's slot: a rounded card, its bar (catalog chips, the catalogs menu,
 * search) in Liquid Glass, the assets as a grid of tiles with the active one ringed. */
@interface SHAssetShelfView : UIView
/** Each tick while it shows: Blender's shelf read again when something changed, previews made. */
- (void)refreshWithContext:(blender::bContext *)C;
/** After a tap on a tile made its asset active (the brush popover closes then, as Blender's). */
@property(nonatomic, nullable, copy) void (^onActivate)(void);
/** Shown in a popover (the tool column's brushes), not in the drawer's slot: the columns fill
 * its width (the tiles widened to share it evenly), the current asset is scrolled into view
 * when it opens, and the drawer's row metrics are left alone. */
@property(nonatomic) BOOL inPopover;
/** It shows Blender's own shelf for the asset shelf popover (the popup's instance, its catalog
 * and search its own: found each time it is used, `popover_asset_shelf_now`), else the main 3D
 * view's shelf (the drawer's). */
@property(nonatomic) BOOL popupShelf;
/** The popover's width for `columns` tiles of the kit's size, with the grid's insets. */
+ (CGFloat)popoverWidthForColumns:(NSInteger)columns traits:(UITraitCollection *)traits;
/** The popover's height for `rows` rows of tiles under the bar (a part row hints the scroll). */
+ (CGFloat)popoverHeightForRows:(CGFloat)rows traits:(UITraitCollection *)traits;

/* Development (the shelf check). */
/** Tabs, tiles, the active tile, the search text, loading; then the bar's chips (scrolling,
 * the active one in view), the grid's columns and the gap between them, and whether the active
 * tile is in view. */
- (NSString *)checkState;
/** As a tap on tile `index`, on tab `index` (0: All), text typed in the search field. */
- (BOOL)checkTapTile:(NSInteger)index;
- (BOOL)checkTapTab:(NSInteger)index;
- (void)checkSearch:(NSString *)text;
@end

/** The main 3D view has a shelf for its mode (the brushes of Sculpt and the paint modes): the
 * native grid can show it. */
bool asset_shelf_native_available(blender::bContext *C);
/** Development: the main 3D view's own shelf (the drawer's): its active catalog and search. */
std::string asset_shelf_main_settings(blender::bContext *C);

#endif
