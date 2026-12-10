/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- Touch on Android: drag feedback, as the iPad's `sharit_drag_feedback.mm`. While one of
 * Blender's drags lasts (`wmDrag`), Blender draws its feedback at its cursor (the drag's
 * picture, the item's name, the drop tip): under a finger that is hidden. In Touch the hook in
 * `wm_drags_draw` calls #drag_feedback instead, and a native view (`SharitDrag.java`) shows the
 * same things from the same data, lifted above the finger:
 *  - the picture: the drag's image buffer, the ID's preview once it is finished, the documents
 *    symbol with the count for several files, else the drag's icon;
 *  - the item's name (not for several files);
 *  - the drop tip: the operator a drop would run, or the reason a drop is refused (in red).
 * Per dropbox, as Blender's: no `draw_droptip`, all three; `WM_drag_draw_item_name_fn`, the name
 * only; any other droptip, Blender's own.
 *
 * - Blender -> Java: `drag\t<x>\t<y>\t<picture png>\t<count>\t<name>\t<tip>\t<refused 0|1>\t
 *   <name only 0|1>` (window pixels, top-left origin), `drag_hide` once Blender has no drag.
 */

#include <cstring>
#include <string>

#include "BLI_listbase.hh"

#include "BKE_context.hh"
#include "BKE_preview_image.hh"
#include "BKE_wm_runtime.hh"

#include "DNA_windowmanager_types.h"

#include "IMB_imbuf.hh"
#include "IMB_imbuf_types.hh"

#include "UI_interface_c.hh"
#include "UI_resources.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "../../interface/interface_intern.hh"

#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"
#include "sharit_internal.hh"

extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit {

namespace android {
std::string icon_png_id(int icon);
std::string icon_png_name(const std::string &name);
std::string icons_dir_path();
bool png_save(ImBuf *ibuf, const std::string &path);
}  // namespace android

static std::string g_sent;
static bool g_shown = false;
/** The picture of the drag being shown (one file per drag, written once). */
static const void *g_picture_of = nullptr;
static std::string g_picture;

static std::string clean(std::string text)
{
  for (char &c : text) {
    if (c == '\t' || c == '\n' || c == '\r') {
      c = ' ';
    }
  }
  return text;
}

/** Pixels (Blender's RGBA bytes, bottom-left origin) as a PNG in the icons' cache. */
static std::string pixels_png(const uint8_t *pixels, const int w, const int h, const char *name)
{
  const std::string dir = android::icons_dir_path();
  if (dir.empty() || pixels == nullptr || w <= 0 || h <= 0) {
    return "";
  }
  ImBuf *ibuf = IMB_allocImBuf(w, h, ImBufFlags::ByteData);
  if (ibuf == nullptr) {
    return "";
  }
  memcpy(ibuf->byte_data_for_write(), pixels, size_t(w) * h * 4);
  const std::string path = dir + name;
  const bool ok = android::png_save(ibuf, path);
  IMB_freeImBuf(ibuf);
  return ok ? path : "";
}

bool drag_feedback(bContext *C, wmWindow *win, wmDrag *drag, const int xy[2])
{
  if (C == nullptr || win == nullptr || drag == nullptr || !frame_active()) {
    return false;
  }
  wmWindowManager *wm = CTX_wm_manager(C);
  if (wm == nullptr || win != wm->windows.first()) {
    return false;
  }
  bool name_only = false;
  const wmDropBox *box = drag->drop_state.active_dropbox;
  if (box && box->draw_droptip) {
    if (box->draw_droptip != WM_drag_draw_item_name_fn) {
      return false;
    }
    name_only = true;
  }
  /* The picture, as `wm_drag_draw_icon` picks it. */
  int count = 0;
  const int64_t paths = WM_drag_get_paths(drag).size();
  if (drag != g_picture_of) {
    g_picture_of = drag;
    g_picture.clear();
  }
  std::string picture;
  if (paths > 1) {
    picture = android::icon_png_name("DOCUMENTS");
    count = int(paths);
  }
  else if (drag->imb && drag->imb->byte_buffer.data && drag->imb->x > 0 && drag->imb->y > 0) {
    if (g_picture.empty()) {
      g_picture = pixels_png(drag->imb->byte_buffer.data, drag->imb->x, drag->imb->y,
                             "drag_picture.png");
    }
    picture = g_picture;
  }
  else if (drag->preview_icon_id) {
    PreviewImage *prv = ui::icon_to_preview(drag->preview_icon_id);
    const int size = ICON_SIZE_PREVIEW;
    if (prv && BKE_previewimg_is_finished(prv, size) && prv->rect[size] && prv->w[size] &&
        prv->h[size])
    {
      if (g_picture.empty()) {
        g_picture = pixels_png(reinterpret_cast<const uint8_t *>(prv->rect[size]),
                               int(prv->w[size]), int(prv->h[size]), "drag_preview.png");
      }
      picture = g_picture;
    }
    else if (drag->icon) {
      picture = android::icon_png_id(drag->icon);
    }
  }
  else if (drag->icon) {
    picture = android::icon_png_id(drag->icon);
  }
  std::string tip;
  bool refused = false;
  if (!drag->drop_state.tooltip.empty()) {
    tip = drag->drop_state.tooltip;
  }
  else if (drag->drop_state.disabled_info && !drag->drop_state.disabled_info->empty()) {
    tip = *drag->drop_state.disabled_info;
    refused = true;
  }
  const int height = WM_window_native_pixel_y(win);
  const std::string out = "drag\t" + std::to_string(xy[0]) + "\t" +
                          std::to_string(height - xy[1]) + "\t" + clean(picture) + "\t" +
                          std::to_string(count) + "\t" + clean(WM_drag_get_item_name(drag)) +
                          "\t" + clean(tip) + "\t" + (refused ? "1" : "0") + "\t" +
                          (name_only ? "1" : "0");
  if (out != g_sent) {
    g_sent = out;
    GHOST_android_sharit_ui(out.c_str());
  }
  g_shown = true;
  return true;
}

namespace android {

void drag_tick(bContext *C)
{
  if (!g_shown) {
    return;
  }
  wmWindowManager *wm = CTX_wm_manager(C);
  if (wm == nullptr || BLI_listbase_is_empty(&wm->runtime->drags)) {
    g_shown = false;
    g_sent.clear();
    g_picture_of = nullptr;
    g_picture.clear();
    GHOST_android_sharit_ui("drag_hide");
  }
}

}  // namespace android

}  // namespace blender::ed::sharit
