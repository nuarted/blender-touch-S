/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit_gallery
 *
 * The control kit's gallery screen: every control, the touch layout's glass over a moving scene,
 * and the open design questions with the user's answers. Used by the standalone gallery app and,
 * inside SHARiT, as a hidden developer screen.
 */

#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface SKGalleryViewController : UIViewController

/** When set, the top bar shows a close button that calls it (SHARiT dismisses the screen). */
@property(nonatomic, nullable, copy) void (^onClose)(void);

@end

/** Where the Questions page saves the user's answers: `Documents/sharit_gallery_answers.json`
 * (a dictionary of question id to answer and note), read back from the device. */
NSString *SKGalleryAnswersPath(void);

NS_ASSUME_NONNULL_END
