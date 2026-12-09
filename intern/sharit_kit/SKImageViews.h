/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit
 *
 * Image kinds (interface_drawing.md section 4 kinds 10–13):
 *  - #SKImageView: `Image` (`draw_but_IMAGE`: the splash, an image in a layout).
 *  - #SKRenderPreview: `Extra` (`template_preview` / `ED_preview_draw`: a material or texture
 *    preview render behind a rounded mask).
 *  - #SKTrackPreview: `TrackPreview` (`draw_but_TRACKPREVIEW`: a tracking marker's patch with its
 *    cross; dragging slides the marker as `numedit_but_TRACKPREVIEW`, Shift at 1/5).
 *  - #SKPreviewTile and #SKPreviewTileCell: `PreviewTile` (`widget_preview_tile`: thumbnail and
 *    caption in asset, file and `template_icon_view` grids), with a deferred-loading placeholder.
 *
 * Images are drawn in the display's sRGB as given; color management is the host's job.
 */

#pragma once

#import <UIKit/UIKit.h>

#import "SKControl.h"

NS_ASSUME_NONNULL_BEGIN

/* -------------------------------------------------------------------- */
/* Image. */

/** A non-interactive image (aspect fit by default). VoiceOver: an image, label "Image" unless
 * set. */
@interface SKImageView : UIImageView
/** Continuous rounded corners (default 0). */
@property(nonatomic) CGFloat cornerRadius;
@end

/* -------------------------------------------------------------------- */
/* Render preview. */

@interface SKRenderPreview : UIView
@property(nonatomic, nullable, strong) UIImage *image;
/** A render is in progress: a spinner over the last image (or the placeholder). */
@property(nonatomic, getter=isRendering) BOOL rendering;
/** Transparency checkerboard behind the image (default YES). */
@property(nonatomic) BOOL showsCheckerboard;
@property(nonatomic, nullable, copy) NSString *tooltip;
@end

/* -------------------------------------------------------------------- */
/* Track preview. */

@interface SKTrackPreview : SKControl
/** The clip frame (or any image holding the marker). */
@property(nonatomic, nullable, strong) UIImage *image;
/** Marker position in `image` pixels (origin top left). Changes while dragging. */
@property(nonatomic) CGPoint markerPosition;
/** Size of the patch shown, in image pixels (default 31 × 31). */
@property(nonatomic) CGSize patchSize;
/** Blender's `track_locked`: no sliding. */
@property(nonatomic, getter=isLocked) BOOL locked;
/** Blender's `track_disabled`: the patch is drawn dimmed with a red frame. */
@property(nonatomic, getter=isMarkerDisabled) BOOL markerDisabled;
@end

/* -------------------------------------------------------------------- */
/* Preview tile. */

/**
 * Thumbnail and caption. Tap selects it (selection haptic, `ValueChanged`) and sends
 * `PrimaryActionTriggered`; exclusive selection in a grid is the host's. With #dragItemsProvider
 * set, hold then drag drags it out (asset drag). Long press opens #contextMenuProvider.
 */
@interface SKPreviewTile : SKControl
@property(nonatomic, nullable, strong) UIImage *image;
@property(nonatomic, nullable, copy) NSString *title;
/** Blender icon shown while there is no image (default "FILE_BLANK"). */
@property(nonatomic, nullable, copy) NSString *placeholderIcon;
/** The thumbnail is being made (deferred loading): a shimmering placeholder. */
@property(nonatomic, getter=isLoading) BOOL loading;
/** Drag out (hold then drag); nil disables dragging. */
@property(nonatomic, nullable, copy) NSArray<UIDragItem *> * (^dragItemsProvider)(SKPreviewTile *tile);

/** Tile size for traits (thumbnail 96 pt at Balanced, scale 1, plus two caption lines). */
+ (CGSize)tileSizeForTraits:(UITraitCollection *)traits;
@end

/** A collection view cell holding a #SKPreviewTile (the collection view handles selection, drag
 * and menus; the cell mirrors `selected` onto the tile). */
@interface SKPreviewTileCell : UICollectionViewCell
@property(class, nonatomic, readonly) NSString *reuseIdentifier;
@property(nonatomic, readonly) SKPreviewTile *tile;

/** Shows `image` now, or the loading placeholder and calls `loader`, whose `deliver` may run on
 * any thread; a reused cell ignores late deliveries. */
- (void)configureWithTitle:(NSString *)title
                     image:(nullable UIImage *)image
                    loader:(nullable void (^)(void (^deliver)(UIImage *_Nullable image)))loader;
@end

NS_ASSUME_NONNULL_END
