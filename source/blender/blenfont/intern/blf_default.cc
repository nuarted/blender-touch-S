/* SPDX-FileCopyrightText: 2009 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup blf
 *
 * Default API, that uses Blender's user preferences for the default size.
 */

#include "DNA_userdef_types.h"

#include "BLI_assert.hh"

#include "BLF_api.hh"

namespace blender {

/* call BLF_default_set first! */
#define ASSERT_DEFAULT_SET BLI_assert(global_font_default != -1)

/* Default size and dpi, for BLF_draw_default. */
static int global_font_default = -1;
/* Keep in sync with `UI_DEFAULT_TEXT_POINTS` */
static float global_font_size = 11.0f;

void BLF_default_size(const float size)
{
  global_font_size = size;
}

void BLF_default_set(const int fontid)
{
  if ((fontid == -1) || BLF_is_loaded_id(fontid)) {
    global_font_default = fontid;
  }
}

int BLF_default()
{
  ASSERT_DEFAULT_SET;
  return global_font_default;
}

int BLF_set_default()
{
  ASSERT_DEFAULT_SET;

  BLF_size(global_font_default, global_font_size * UI_SCALE_FAC);

  return global_font_default;
}

#if defined(WITH_APPLE_CROSSPLATFORM) || defined(WITH_GHOST_ANDROID)
static BLFDrawDefaultCapture blf_draw_default_capture = nullptr;

void BLF_draw_default_capture_set(BLFDrawDefaultCapture fn)
{
  /* (Set only while none is: a capture left set would swallow every later default draw.) */
  BLI_assert(fn == nullptr || blf_draw_default_capture == nullptr);
  blf_draw_default_capture = fn;
}
#endif

void BLF_draw_default(
    const float x, const float y, const float z, const char *str, const size_t str_len)
{
#if defined(WITH_APPLE_CROSSPLATFORM) || defined(WITH_GHOST_ANDROID)
  /* SHARiT (Touch): the text read for a native readout, not drawn. */
  if (blf_draw_default_capture) {
    unsigned char rgba[4];
    BLF_color_get(global_font_default, rgba);
    blf_draw_default_capture(x, y, str, str_len, rgba);
    return;
  }
#endif
  ASSERT_DEFAULT_SET;
  BLF_size(global_font_default, global_font_size * UI_SCALE_FAC);
  BLF_position(global_font_default, x, y, z);
  BLF_draw(global_font_default, str, str_len);
}

}  // namespace blender
