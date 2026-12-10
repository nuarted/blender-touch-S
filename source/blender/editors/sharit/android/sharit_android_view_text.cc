/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- Touch on Android: the main 3D view's info text as native readouts, as the iPad's
 * `sharit_view_text.mm`. Blender writes it in `view3d_draw_region_info`: the view's name (User
 * Perspective), the selection ("(1) Collection | Cube"), the grid unit, the engine's info, the
 * playback's frame rate, the performance figures and the statistics. Between
 * #view3d_info_native_begin and #view3d_info_native_end, Blender's own text calls
 * (`BLF_draw_default`) hand their text and place here instead of drawing it, so the readouts
 * say exactly what Blender would, in Blender's order, as Blender's overlay settings choose. They
 * show at Blender's own place, top left inside the view's visible rectangle, as labels over the
 * picture (`SharitViewText` in `SharitTouchUi.java`), a statistics row as its two columns. They
 * take no touches. Only the main window's main 3D view (not a quad view).
 *
 * - Blender -> Java: `vtext\t<x>\t<y>` (window pixels, top-left origin) then a line a readout
 *   (`<rgba hex>\t<text>[\t<value>]`); `vtext_hide`.
 */

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_screen.hh"

#include "BLF_api.hh"

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "ED_screen.hh"
#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"

#include "WM_api.hh"

extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit {

namespace {

struct Piece {
  float x = 0.0f, y = 0.0f;
  std::string text;
  uint32_t rgba = 0;
};

std::vector<Piece> g_pieces;
const ARegion *g_capturing = nullptr;
std::vector<std::string> g_lines;
std::vector<uint32_t> g_colors;
int g_x = 0, g_y = 0;
const ARegion *g_region = nullptr;
std::string g_sent;

void capture(const float x,
             const float y,
             const char *str,
             const size_t str_len,
             const unsigned char rgba[4])
{
  Piece p;
  p.x = x;
  p.y = y;
  p.text.assign(str, strnlen(str, str_len));
  p.rgba = (uint32_t(rgba[0]) << 24) | (uint32_t(rgba[1]) << 16) | (uint32_t(rgba[2]) << 8) |
           uint32_t(rgba[3]);
  g_pieces.push_back(std::move(p));
}

wmWindow *main_window()
{
  wmWindowManager *wm = G_MAIN ? static_cast<wmWindowManager *>(G_MAIN->wm.first()) : nullptr;
  return wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
}

bool is_main_view_region(const ARegion *region)
{
  if (region == nullptr || !frame_active() || region->regiontype != RGN_TYPE_WINDOW ||
      region->alignment == RGN_ALIGN_QSPLIT)
  {
    return false;
  }
  wmWindow *win = main_window();
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  ScrArea *main = screen ? frame_main_area(screen) : nullptr;
  if (main == nullptr || main->spacetype != SPACE_VIEW3D) {
    return false;
  }
  return BKE_area_find_region_type(main, RGN_TYPE_WINDOW) == region;
}

std::string clean(std::string text)
{
  for (char &c : text) {
    if (c == '\t' || c == '\n' || c == '\r') {
      c = ' ';
    }
  }
  return text;
}

void publish()
{
  std::string out;
  if (g_lines.empty()) {
    out = "vtext_hide";
  }
  else {
    out = "vtext\t" + std::to_string(g_x) + "\t" + std::to_string(g_y);
    for (size_t i = 0; i < g_lines.size(); i++) {
      char color[16];
      std::snprintf(color, sizeof(color), "%08x", unsigned(g_colors[i]));
      std::string line = g_lines[i];
      /* (The line's own tab between a statistics row's label and value stays.) */
      for (char &c : line) {
        if (c == '\n' || c == '\r') {
          c = ' ';
        }
      }
      out += "\n" + std::string(color) + "\t" + line;
    }
  }
  if (out != g_sent) {
    g_sent = out;
    GHOST_android_sharit_ui(out.c_str());
  }
}

void clear()
{
  if (g_lines.empty() && g_region == nullptr) {
    return;
  }
  g_lines.clear();
  g_colors.clear();
  g_region = nullptr;
  publish();
}

}  // namespace

bool view3d_info_native_takes(const ARegion *region)
{
  return is_main_view_region(region);
}

bool view3d_info_native_begin(const ARegion *region)
{
  if (!is_main_view_region(region)) {
    if (region == g_region) {
      clear();
    }
    return false;
  }
  g_pieces.clear();
  g_capturing = region;
  BLF_draw_default_capture_set(capture);
  return true;
}

void view3d_info_native_end(const ARegion *region)
{
  BLF_draw_default_capture_set(nullptr);
  if (g_capturing != region) {
    return;
  }
  g_capturing = nullptr;
  std::vector<Piece> pieces = std::move(g_pieces);
  std::stable_sort(pieces.begin(), pieces.end(), [](const Piece &a, const Piece &b) {
    if (std::fabs(a.y - b.y) > 0.5f) {
      return a.y > b.y;
    }
    return a.x < b.x;
  });
  std::vector<std::string> lines;
  std::vector<uint32_t> colors;
  float last_y = NAN;
  for (const Piece &p : pieces) {
    if (p.text.empty()) {
      continue;
    }
    if (!lines.empty() && std::fabs(p.y - last_y) <= 0.5f) {
      lines.back() += "\t" + clean(p.text);
    }
    else {
      lines.push_back(clean(p.text));
      colors.push_back(p.rgba);
    }
    last_y = p.y;
  }
  /* Blender's place: half a widget unit inside the visible rectangle's top left. */
  int x = 0, y = 0;
  if (wmWindow *win = main_window()) {
    const rcti *vis = ED_region_visible_rect(const_cast<ARegion *>(region));
    const int win_h = WM_window_native_pixel_y(win);
    x = int(region->winrct.xmin + vis->xmin + 0.5f * U.widget_unit);
    y = win_h - int(region->winrct.ymin + vis->ymax - 0.1f * U.widget_unit);
  }
  g_lines = std::move(lines);
  g_colors = std::move(colors);
  g_x = x;
  g_y = y;
  g_region = region;
  publish();
}

namespace android {

void view_text_tick()
{
  /* The main area is no longer that 3D view (another editor, a file load): no readouts left
   * over another editor. */
  if (g_region != nullptr && !is_main_view_region(g_region)) {
    clear();
  }
}

}  // namespace android

}  // namespace blender::ed::sharit
