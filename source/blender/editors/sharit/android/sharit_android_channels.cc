/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Android: the animation editors' channels as a native list in Touch (the iPad's A1b,
 * `sharit_action_editor.mm`): the Dope Sheet's and Timeline's channels, the Graph Editor's and
 * the Drivers', the NLA's tracks. Blender's channels region draws its ground alone (the hooks
 * `action_channels_region_draw` and its kin, called first in Blender's draw); one row a channel of
 * Blender's own filtered list at Blender's own place and pitch for it, with its name, indent,
 * expand triangle, colour, and the toggles Blender's list draws for it (their icons as Blender's
 * own buttons draw them), said to Java (`chan\t...`), which draws the column over the region.
 * Java's touches come back (`chan\t<slot>\t<verb>...`): a toggle runs Blender's own button for its
 * setting, a tap on a row is Blender's `anim.channels_click` there, a hold its channel menu, a drag
 * scrolls the list (and the editor's view with it), a rename and the filter set Blender's own
 * properties.
 */

#include <cmath>
#include <cstdio>
#include <sstream>
#include <string>
#include <vector>

#include "DNA_anim_types.h"
#include "DNA_movieclip_types.h"
#include "DNA_sequence_types.h"
#include "DNA_tracking_types.h"
#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"

#include "BLI_listbase.hh"
#include "BLI_rect.hh"

#include "BKE_context.hh"
#include "BKE_global.hh"
#include "BKE_main.hh"
#include "BKE_screen.hh"
#include "BKE_tracking.hh"

#include "ED_anim_api.hh"
#include "ED_clip.hh"
#include "ED_sharit_clip.hh"
#include "ED_undo.hh"
#include "ED_markers.hh"
#include "ED_screen.hh"
#include "ED_sharit_action.hh"
#include "ED_sharit_android.hh"
#include "ED_sharit_frame.hh"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "UI_interface_c.hh"
#include "UI_resources.hh"
#include "UI_view2d.hh"

#include "../space_action/action_intern.hh"
#include "../space_graph/graph_intern.hh"
#include "../space_nla/nla_intern.hh"
#include "../space_clip/clip_intern.hh"
#include "../space_sequencer/sequencer_intern.hh"

#include "SEQ_channels.hh"
#include "SEQ_sequencer.hh"
#include "SEQ_time.hh"

#include "interface_intern.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "sharit_door.hh"

extern "C" void GHOST_android_sharit_ui(const char *message);

namespace blender::ed::sharit {

namespace android {
std::string icon_png_id(int icon);
}
void trace(const char *fmt, ...);

namespace {

/** An extra toggle that is Push Down (the NLA's action line), not a setting. */
constexpr int k_toggle_pushdown = -1;

/** The toggles Blender's list draws for a row besides the triangle, lock and mute, in its own
 * order and on its own conditions (`ANIM_channel_draw_widgets`; the iPad's `anim_row_toggles`). */
void row_toggles(bAnimContext &ac,
                 bAnimListElem &ale,
                 const bAnimChannelType &acf,
                 std::vector<int> &left,
                 std::vector<int> &extras)
{
  const bool gp_layer = ELEM(ale.type,
                             ANIMTYPE_GPLAYER,
                             ANIMTYPE_DSGPENCIL,
                             ANIMTYPE_GREASE_PENCIL_LAYER,
                             ANIMTYPE_GREASE_PENCIL_LAYER_GROUP);
  if (ac.sl && ELEM(ac.spacetype, SPACE_ACTION, SPACE_GRAPH) && !gp_layer) {
    if (acf.has_setting(&ac, &ale, ACHANNEL_SETTING_ALWAYS_VISIBLE)) {
      left.push_back(ACHANNEL_SETTING_ALWAYS_VISIBLE);
    }
    if (acf.has_setting(&ac, &ale, ACHANNEL_SETTING_VISIBLE)) {
      left.push_back(ACHANNEL_SETTING_VISIBLE);
    }
  }
  if (ac.spacetype == SPACE_NLA && acf.has_setting(&ac, &ale, ACHANNEL_SETTING_SOLO)) {
    extras.push_back(ACHANNEL_SETTING_SOLO);
  }
  if (ale.type == ANIMTYPE_NLAACTION && ale.adt && ale.adt->action &&
      !(ale.adt->flag & ADT_NLA_EDIT_ON))
  {
    extras.push_back(k_toggle_pushdown);
  }
  if (ELEM(ale.type,
           ANIMTYPE_GPLAYER,
           ANIMTYPE_GREASE_PENCIL_LAYER,
           ANIMTYPE_GREASE_PENCIL_LAYER_GROUP))
  {
    extras.push_back(ACHANNEL_SETTING_VISIBLE);
  }
  if (acf.has_setting(&ac, &ale, ACHANNEL_SETTING_MOD_OFF)) {
    extras.push_back(ACHANNEL_SETTING_MOD_OFF);
  }
  if (acf.has_setting(&ac, &ale, ACHANNEL_SETTING_PINNED)) {
    extras.push_back(ACHANNEL_SETTING_PINNED);
  }
}

/** What differs between the editors' lists: Blender's own filter, row places and height. */
struct Spec {
  short spacetype = SPACE_ACTION;

  eAnimFilter_Flags filter() const
  {
    if (spacetype == SPACE_ACTION) {
      return eAnimFilter_Flags(ANIMFILTER_DATA_VISIBLE | ANIMFILTER_LIST_VISIBLE |
                               ANIMFILTER_LIST_CHANNELS);
    }
    return eAnimFilter_Flags(ANIMFILTER_DATA_VISIBLE | ANIMFILTER_LIST_VISIBLE |
                             ANIMFILTER_LIST_CHANNELS | ANIMFILTER_FCURVESONLY);
  }
  float first_top(bAnimContext &ac, View2D *v2d) const
  {
    return spacetype == SPACE_NLA ? NLATRACK_FIRST_TOP(&ac) : ANIM_UI_get_first_channel_top(v2d);
  }
  float step(bAnimContext &ac) const
  {
    return spacetype == SPACE_NLA ? NLATRACK_STEP(reinterpret_cast<SpaceNla *>(ac.sl)) :
                                    ANIM_UI_get_channel_step();
  }
  float height(bAnimContext &ac) const
  {
    return spacetype == SPACE_NLA ? NLATRACK_HEIGHT(reinterpret_cast<SpaceNla *>(ac.sl)) :
                                    ANIM_UI_get_channel_height();
  }
  void set_height(const bContext &C, ARegion *region, bAnimContext &ac, size_t count) const
  {
    if (spacetype == SPACE_ACTION) {
      action_channel_region_v2d_height_sharit(&region->v2d, count, !ac.markers->is_empty());
    }
    else if (spacetype == SPACE_GRAPH) {
      graph_channel_region_v2d_height_sharit(&region->v2d, count);
    }
    else {
      nla_track_region_height_sharit(&C, region);
    }
  }
  const char *context_menu() const
  {
    return spacetype == SPACE_NLA ? "NLA_MT_channel_context_menu" :
                                    "DOPESHEET_MT_channel_context_menu";
  }
};

void draw_widgets_hidden(
    const bContext &C, bAnimContext &ac, bAnimListElem *ale, ui::Block *block, rctf &rect, int index)
{
  const int rename0 = ac.ads ? ac.ads->renameIndex : 0;
  if (ac.ads) {
    ac.ads->renameIndex = 0;
  }
  ANIM_channel_draw_widgets(&C, &ac, ale, block, &rect, size_t(index));
  if (ac.ads) {
    ac.ads->renameIndex = rename0;
  }
}

ui::Block *widgets_block(const bContext &C,
                         bAnimContext &ac,
                         const Spec &spec,
                         ARegion &region,
                         bAnimListElem *ale,
                         const int index,
                         const char *name)
{
  ui::Block *block = ui::block_begin(
      &C, CTX_data_scene(&C), CTX_wm_window(&C), nullptr, name, ui::EmbossType::Emboss);
  block->flag &= ~ui::BLOCK_LOOP;
  block->auto_open = false;
  const float ymax = spec.first_top(ac, &region.v2d) - float(index) * spec.step(ac);
  rctf rect;
  BLI_rctf_init(&rect, 0, region.v2d.cur.xmax, ymax - spec.height(ac), ymax);
  draw_widgets_hidden(C, ac, ale, block, rect, index);
  for (int64_t b = 0; b < block->buttons_ptrs.size(); b++) {
    ui::button_update(block->buttons_ptrs[b].get());
  }
  return block;
}

/** Blender's own button for `setting` in a block of the row's widgets, or null. */
ui::Button *setting_button(bAnimContext &ac, bAnimListElem *ale, ui::Block *block, int setting)
{
  const bAnimChannelType *acf = ANIM_channel_get_typeinfo(ale);
  if (acf == nullptr || setting == k_toggle_pushdown) {
    return nullptr;
  }
  bool negflag = false;
  const int flag = acf->setting_flag(&ac, eAnimChannel_Settings(setting), &negflag);
  short ptrsize = 0;
  void *ptr = acf->setting_ptr(ale, eAnimChannel_Settings(setting), &ptrsize);
  if (ptr == nullptr || flag == 0) {
    return nullptr;
  }
  for (int64_t b = 0; b < block->buttons_ptrs.size(); b++) {
    ui::Button *bt = block->buttons_ptrs[b].get();
    if (bt->poin == static_cast<char *>(ptr) && bt->bit &&
        (int64_t(1) << bt->bitnr) == int64_t(flag))
    {
      return bt;
    }
  }
  return nullptr;
}

/** A native toggle runs Blender's own button for its setting (the iPad's
 * `anim_channel_run_setting_button`): its callback, notifier and undo step, as a click. */
bool run_setting_button(bContext &C,
                        bAnimContext &ac,
                        const Spec &spec,
                        ARegion &region,
                        bAnimListElem *ale,
                        const int index,
                        const int setting)
{
  ui::Block *block = widgets_block(C, ac, spec, region, ale, index, "sharit_anim_channel_buttons");
  ui::Button *but = setting_button(ac, ale, block, setting);
  bool ran = false;
  if (but != nullptr && !(but->flag & ui::BUT_DISABLED)) {
    BLI_addtail(&region.runtime->uiblocks, block);
    ui::button_execute(&C, &region, but);
    ui::button_undo_queue(but);
    BLI_remlink(&region.runtime->uiblocks, block);
    ui::button_funcs_after_apply(&C);
    ran = true;
  }
  ui::block_free(&C, block);
  return ran;
}

/** The end of a native rename: what Blender's own rename field does when applied. */
void rename_apply(bContext &C,
                  const Spec &spec,
                  const int index,
                  const std::string &name,
                  const std::string &text)
{
  bAnimContext ac;
  ARegion *region = CTX_wm_region(&C);
  if (region == nullptr || !ANIM_animdata_get_context(&C, &ac) || ac.ads == nullptr) {
    return;
  }
  ac.ads->renameIndex = 0;
  ListBaseT<bAnimListElem> anim_data = {nullptr, nullptr};
  ANIM_animdata_filter(&ac, &anim_data, spec.filter(), ac.data, eAnimCont_Types(ac.datatype));
  bAnimListElem *ale = index >= 0 ?
                           static_cast<bAnimListElem *>(BLI_findlink(
                               reinterpret_cast<ListBase *>(&anim_data), index)) :
                           nullptr;
  const bAnimChannelType *acf = ale ? ANIM_channel_get_typeinfo(ale) : nullptr;
  char current[256] = "";
  if (acf && acf->name) {
    acf->name(ale, current);
  }
  PointerRNA ptr = {};
  PropertyRNA *prop = nullptr;
  if (acf && acf->name_prop && name == current && acf->name_prop(ale, &ptr, &prop)) {
    ui::Block *block = ui::block_begin(&C,
                                       CTX_data_scene(&C),
                                       CTX_wm_window(&C),
                                       nullptr,
                                       "sharit_anim_channel_rename",
                                       ui::EmbossType::Emboss);
    block->flag &= ~ui::BLOCK_LOOP;
    block->auto_open = false;
    ui::Button *but = uiDefButR(block,
                                ui::ButtonType::Text,
                                "",
                                0,
                                0,
                                200,
                                20,
                                &ptr,
                                RNA_property_identifier(prop),
                                -1,
                                0,
                                0,
                                std::nullopt);
    if (but != nullptr && ui::button_string_set(&C, but, text.c_str())) {
      ui::button_update_edited(but);
      ui::button_undo_queue(but);
      RNA_property_update(&C, &ptr, prop);
      ui::button_funcs_after_apply(&C);
    }
    ui::block_free(&C, block);
  }
  ANIM_animdata_freelist(&anim_data);
  WM_event_add_notifier(&C, NC_ANIMATION | ND_ANIMCHAN | NA_RENAME, nullptr);
  ED_region_tag_redraw(region);
}

std::string clean(std::string s)
{
  for (char &c : s) {
    if (c == '\t' || c == '\n' || c == '\x1f' || c == '\x1e') {
      c = ' ';
    }
  }
  return s;
}

/** Which of Touch's two editors the area is: the main one ('m'), the drawer's ('d'), or none. */
char slot_of_area(const ScrArea *area)
{
  wmWindowManager *wm = static_cast<wmWindowManager *>(G_MAIN->wm.first());
  wmWindow *win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  if (screen == nullptr || area == nullptr) {
    return 0;
  }
  if (area == frame_main_area(screen)) {
    return 'm';
  }
  rcti rect;
  if (area == frame_drawer_area(screen, nullptr) && frame_drawer_rect(&rect) &&
      !frame_shelf_shown())
  {
    return 'd';
  }
  return 0;
}

/** The last list each slot's region said, and what was sent. */
std::string g_list[2], g_sent[2];
const ARegion *g_list_region[2] = {nullptr, nullptr};

int slot_index(const char slot)
{
  return slot == 'm' ? 0 : 1;
}

/** The Movie Clip editor's Dopesheet channels (`clip_draw_dopesheet_channels` without its
 * drawing): one row a track, its name (dim when hidden), selected as in the Dopesheet, and the
 * track's lock at the row's right end; Blender's own place for each row. */
bool clip_channels_draw(const bContext *C, ARegion *region)
{
  if (!frame_active()) {
    return false;
  }
  ui::theme::frame_buffer_clear(TH_BACK);
  ScrArea *area = CTX_wm_area(C);
  SpaceClip *sc = CTX_wm_space_clip(C);
  const char slot = slot_of_area(area);
  if (slot == 0 || sc == nullptr) {
    return true;
  }
  wmWindow *win = CTX_wm_window(C);
  const int win_h = win ? WM_window_native_pixel_y(win) : 0;
  std::ostringstream rows;
  if (MovieClip *clip = ED_space_clip_get_clip(sc)) {
    View2D *v2d = &region->v2d;
    BKE_tracking_dopesheet_update(&clip->tracking);
    MovieTrackingDopesheet *dopesheet = &clip->tracking.dopesheet;
    const int height = (dopesheet->tot_channel * CHANNEL_STEP) + CHANNEL_HEIGHT;
    if (height > BLI_rcti_size_y(&v2d->mask)) {
      v2d->tot.ymin = float(-height);
    }
    ui::view2d_sync(nullptr, area, v2d, V2D_LOCK_COPY);
    float y = CHANNEL_FIRST;
    int row_index = -1;
    for (MovieTrackingDopesheetChannel &channel : dopesheet->channels) {
      row_index++;
      const float top_px = ui::view2d_view_to_region_y(v2d, y + CHANNEL_HEIGHT_HALF);
      const float bottom_px = ui::view2d_view_to_region_y(v2d, y - CHANNEL_HEIGHT_HALF);
      y -= CHANNEL_STEP;
      if (top_px < 0.0f || bottom_px > float(region->winy)) {
        continue;
      }
      const MovieTrackingTrack *track = channel.track;
      const bool selected = track && (track->flag & TRACK_DOPE_SEL);
      const bool locked = track && (track->flag & TRACK_LOCKED);
      const bool dim = track && (track->flag & TRACK_HIDDEN);
      rows << "\nR\t" << row_index << '\t' << int(float(region->winy) - top_px) << '\t'
           << int(top_px - bottom_px) << "\t0\t" << (selected ? "s" : "") << (dim ? "d" : "")
           << '\t' << clean(channel.name) << "\t-\t-\tR:0:" << (locked ? 1 : 0) << ':'
           << android::icon_png_id(locked ? ICON_LOCKED : ICON_UNLOCKED);
    }
  }
  const rcti &r = region->winrct;
  std::ostringstream head;
  head << "chan\t" << slot << "\t1\t" << r.xmin << '\t' << (win_h - r.ymax - 1) << '\t'
       << (BLI_rcti_size_x(&r) + 1) << '\t' << (BLI_rcti_size_y(&r) + 1) << "\t0\t"
       << int(UI_SCALE_FAC * 100.0f) << '\t';
  g_list[slot_index(slot)] = head.str() + rows.str();
  g_list_region[slot_index(slot)] = region;
  return true;
}

/** The Video Sequencer's channels (`draw_channels` without its drawing): one row a channel, its
 * name and its lock and mute at the row's right end (lock outermost, as Blender's), at Blender's
 * own place for it (from the timeline's view). */
bool seq_channels_draw(const bContext *C, ARegion *region)
{
  if (!frame_active()) {
    return false;
  }
  ui::theme::frame_buffer_clear(TH_BACK);
  ScrArea *area = CTX_wm_area(C);
  SpaceSeq *sseq = CTX_wm_space_seq(C);
  const char slot = slot_of_area(area);
  if (slot == 0 || sseq == nullptr) {
    return true;
  }
  wmWindow *win = CTX_wm_window(C);
  const int win_h = win ? WM_window_native_pixel_y(win) : 0;
  std::ostringstream rows;
  Scene *scene = CTX_data_sequencer_scene(C);
  Editing *ed = scene ? seq::editing_get(scene) : nullptr;
  ARegion *timeline = BKE_area_find_region_type(area, RGN_TYPE_WINDOW);
  if (ed != nullptr && timeline != nullptr) {
    const View2D *tv2d = &timeline->v2d;
    ListBaseT<SeqTimelineChannel> *channels = seq::channels_displayed_get(ed);
    int range[2] = {std::max(1, int(floorf(tv2d->cur.ymin))), int(ceilf(tv2d->cur.ymax))};
    rctf box;
    BLI_rctf_init(&box, 0.0f, 0.0f, 1.0f, float(range[1]));
    seq::timeline_expand_boundbox(scene, seq::active_seqbase_get(ed), &box);
    CLAMP(range[0], int(box.ymin), int(box.ymax));
    CLAMP(range[1], int(box.ymin), seq::MAX_CHANNELS);
    for (int index = range[0]; index <= range[1]; index++) {
      SeqTimelineChannel *channel = seq::channel_get_by_index(channels, index);
      if (channel == nullptr) {
        continue;
      }
      const float bottom_px = ui::view2d_view_to_region_y(tv2d, float(index));
      const float top_px = ui::view2d_view_to_region_y(tv2d, float(index + 1));
      if (top_px < 0.0f || bottom_px > float(region->winy) || top_px - bottom_px < 1.0f) {
        continue;
      }
      const bool renaming = sseq->runtime && sseq->runtime->rename_channel_index == index;
      const bool locked = channel->is_locked(), muted = channel->is_muted();
      rows << "\nR\t" << index << '\t' << int(float(region->winy) - top_px) << '\t'
           << int(top_px - bottom_px) << "\t0\t" << (renaming ? "r" : "") << '\t'
           << clean(channel->name) << "\t-\t-\tR:1:" << (locked ? 1 : 0) << ':'
           << android::icon_png_id(locked ? ICON_LOCKED : ICON_UNLOCKED) << ",R:2:"
           << (muted ? 1 : 0) << ':'
           << android::icon_png_id(muted ? ICON_CHECKBOX_DEHLT : ICON_CHECKBOX_HLT);
    }
  }
  const rcti &r = region->winrct;
  std::ostringstream head;
  head << "chan\t" << slot << "\t1\t" << r.xmin << '\t' << (win_h - r.ymax - 1) << '\t'
       << (BLI_rcti_size_x(&r) + 1) << '\t' << (BLI_rcti_size_y(&r) + 1) << "\t0\t"
       << int(UI_SCALE_FAC * 100.0f) << '\t';
  g_list[slot_index(slot)] = head.str() + rows.str();
  g_list_region[slot_index(slot)] = region;
  return true;
}

/** As Blender's channels draw without its drawing: the View2D's height for the channels, then
 * the rows said to Java, each at Blender's own place for it. */
bool channels_draw(const bContext *C, ARegion *region, const short spacetype)
{
  if (!frame_active()) {
    return false;
  }
  ui::theme::frame_buffer_clear(TH_BACK);
  ScrArea *area = CTX_wm_area(C);
  const char slot = slot_of_area(area);
  if (slot == 0) {
    return true;
  }
  wmWindow *win = CTX_wm_window(C);
  const int win_h = win ? WM_window_native_pixel_y(win) : 0;
  Spec spec;
  spec.spacetype = spacetype;
  std::ostringstream rows;
  std::string filter;
  bool invert = false;
  bAnimContext ac;
  int count_rows = 0;
  if (ANIM_animdata_get_context(C, &ac)) {
    if (ac.ads) {
      filter = ac.ads->searchstr;
      invert = (ac.ads->flag & ADS_FLAG_INVERT_FILTER) != 0;
    }
    View2D *v2d = &region->v2d;
    ListBaseT<bAnimListElem> anim_data = {nullptr, nullptr};
    const size_t count = ANIM_animdata_filter(
        &ac, &anim_data, spec.filter(), ac.data, eAnimCont_Types(ac.datatype));
    spec.set_height(*C, region, ac, count);
    const float height = spec.height(ac);
    float ymax = spec.first_top(ac, v2d);
    int row_index = -1;
    for (bAnimListElem &ale : anim_data) {
      row_index++;
      const float ymin = ymax - height;
      const float top_px = ui::view2d_view_to_region_y(v2d, ymax);
      const float bottom_px = ui::view2d_view_to_region_y(v2d, ymin);
      ymax -= spec.step(ac);
      if (bottom_px > float(region->winy) || top_px < 0.0f) {
        continue; /* (Out of the region's sight.) */
      }
      const bAnimChannelType *acf = ANIM_channel_get_typeinfo(&ale);
      if (acf == nullptr) {
        continue;
      }
      char name[256] = "";
      if (acf->name) {
        acf->name(&ale, name);
      }
      bool renaming = false;
      if (ac.ads && ac.ads->renameIndex == row_index + 1) {
        PointerRNA name_ptr = {};
        PropertyRNA *name_prop = nullptr;
        renaming = acf->name_prop && acf->name_prop(&ale, &name_ptr, &name_prop);
        if (!renaming) {
          ac.ads->renameIndex = 0;
        }
      }
      const int indent = acf->get_offset ? acf->get_offset(&ac, &ale) : 0;
      const bool expandable = acf->has_setting(&ac, &ale, ACHANNEL_SETTING_EXPAND);
      const bool expanded = expandable &&
                            ANIM_channel_setting_get(&ac, &ale, ACHANNEL_SETTING_EXPAND);
      const bool selected = acf->has_setting(&ac, &ale, ACHANNEL_SETTING_SELECT) &&
                            ANIM_channel_setting_get(&ac, &ale, ACHANNEL_SETTING_SELECT);
      uint8_t color[3] = {0, 0, 0};
      const bool has_color = (U.animation_flag & USER_ANIM_SHOW_CHANNEL_GROUP_COLORS) &&
                             acf->get_channel_color && acf->get_channel_color(&ale, color);
      std::vector<int> left, extras;
      row_toggles(ac, ale, *acf, left, extras);
      /* The toggles: side (L left, R right from the end: lock, mute, then the extras), setting,
       * value, icon as Blender's own button draws it. */
      std::vector<std::pair<char, int>> toggles;
      if (acf->has_setting(&ac, &ale, ACHANNEL_SETTING_PROTECT)) {
        bool drawn = true;
        if (ale.type == ANIMTYPE_FCURVE && ale.data) {
          drawn = static_cast<FCurve *>(ale.data)->bezt != nullptr;
        }
        /* (A baked F-Curve's lock keeps its place, undrawn, as Blender's.) */
        toggles.emplace_back(drawn ? 'R' : 'r', ACHANNEL_SETTING_PROTECT);
      }
      if (acf->has_setting(&ac, &ale, ACHANNEL_SETTING_MUTE)) {
        toggles.emplace_back('R', ACHANNEL_SETTING_MUTE);
      }
      for (const int s : extras) {
        toggles.emplace_back('R', s);
      }
      for (const int s : left) {
        toggles.emplace_back('L', s);
      }
      ui::Block *block = widgets_block(
          *C, ac, spec, *region, &ale, row_index, "sharit_anim_channel_icons");
      std::string toggles_s;
      for (const auto &t : toggles) {
        int icon = 0;
        int value = 0;
        if (t.second == k_toggle_pushdown) {
          icon = ICON_NLA_PUSHDOWN;
        }
        else if (t.first != 'r') {
          value = ANIM_channel_setting_get(&ac, &ale, eAnimChannel_Settings(t.second)) == 1;
          if (ui::Button *bt = setting_button(ac, &ale, block, t.second)) {
            icon = int(bt->icon) + int(bt->iconadd);
          }
        }
        if (!toggles_s.empty()) {
          toggles_s += ',';
        }
        toggles_s += std::string(1, t.first) + ':' + std::to_string(t.second) + ':' +
                     std::to_string(value) + ':' +
                     (icon ? android::icon_png_id(icon) : std::string());
      }
      ui::block_free(C, block);
      std::string band = "-";
      if (ELEM(ac.spacetype, SPACE_ACTION, SPACE_GRAPH) && !left.empty() &&
          ELEM(ale.type, ANIMTYPE_FCURVE, ANIMTYPE_NLACURVE) && ale.data)
      {
        const FCurve *fcu = static_cast<const FCurve *>(ale.data);
        char hex[16];
        snprintf(hex,
                 sizeof(hex),
                 "%02X%02X%02X%02X",
                 int((fcu->flag & FCURVE_VISIBLE) ? 255 : 77),
                 int(fcu->color[0] * 255.0f),
                 int(fcu->color[1] * 255.0f),
                 int(fcu->color[2] * 255.0f));
        band = hex;
      }
      std::string col = "-";
      if (has_color) {
        char hex[8];
        snprintf(hex, sizeof(hex), "%02X%02X%02X", color[0], color[1], color[2]);
        col = hex;
      }
      {
        /* (Development: each row's toggles as they were found, once per change.) */
        static std::string traced;
        const std::string t = std::string(name) + " " + toggles_s;
        if (traced.find(t) == std::string::npos && traced.size() < 4000) {
          traced += t + "|";
          trace("channels: %s", t.c_str());
        }
      }
      rows << "\nR\t" << row_index << '\t' << int(float(region->winy) - top_px) << '\t'
           << int(top_px - bottom_px) << '\t' << indent << '\t' << (expandable ? "e" : "")
           << (expanded ? "E" : "") << (selected ? "s" : "") << (renaming ? "r" : "") << '\t'
           << clean(name) << '\t' << col << '\t' << band << '\t' << toggles_s;
      count_rows++;
    }
    ANIM_animdata_freelist(&anim_data);
  }
  const rcti &r = region->winrct;
  std::ostringstream head;
  head << "chan\t" << slot << "\t1\t" << r.xmin << '\t' << (win_h - r.ymax - 1) << '\t'
       << (BLI_rcti_size_x(&r) + 1) << '\t' << (BLI_rcti_size_y(&r) + 1) << '\t'
       << int(UI_TIME_SCRUB_MARGIN_Y) << '\t' << int(UI_SCALE_FAC * 100.0f) << '\t'
       << clean(filter) << '\t' << (invert ? 1 : 0);
  g_list[slot_index(slot)] = head.str() + rows.str();
  g_list_region[slot_index(slot)] = region;
  return true;
}

/** The channels region of a slot's editor, when it is one of the animation editors'. */
struct Place {
  wmWindow *win = nullptr;
  ScrArea *area = nullptr;
  ARegion *region = nullptr;
};

Place place_of(const char slot)
{
  Place p;
  wmWindowManager *wm = static_cast<wmWindowManager *>(G_MAIN->wm.first());
  p.win = wm ? static_cast<wmWindow *>(wm->windows.first()) : nullptr;
  bScreen *screen = p.win ? WM_window_get_active_screen(p.win) : nullptr;
  if (screen == nullptr || !frame_active()) {
    return p;
  }
  ScrArea *area = nullptr;
  if (slot == 'm') {
    area = frame_main_area(screen);
  }
  else {
    rcti rect;
    ScrArea *drawer = frame_drawer_area(screen, nullptr);
    if (drawer && frame_drawer_rect(&rect) && !frame_shelf_shown()) {
      area = drawer;
    }
  }
  if (area == nullptr || !ELEM(area->spacetype, SPACE_ACTION, SPACE_GRAPH, SPACE_NLA, SPACE_CLIP, SPACE_SEQ)) {
    return p;
  }
  if (area->spacetype == SPACE_CLIP &&
      reinterpret_cast<const SpaceClip *>(area->spacedata.first())->view != SC_VIEW_DOPESHEET)
  {
    return p;
  }
  ARegion *region = BKE_area_find_region_type(area, RGN_TYPE_CHANNELS);
  if (region == nullptr || !region->runtime->visible || region->winx < 2 ||
      (region->flag & RGN_FLAG_HIDDEN))
  {
    return p;
  }
  p.area = area;
  p.region = region;
  return p;
}

int g_scroll_key = 0;

}  // namespace

bool action_channels_region_draw(const bContext *C, ARegion *region)
{
  return channels_draw(C, region, SPACE_ACTION);
}

bool graph_channels_region_draw(const bContext *C, ARegion *region)
{
  return channels_draw(C, region, SPACE_GRAPH);
}

bool nla_tracks_region_draw(const bContext *C, ARegion *region)
{
  return channels_draw(C, region, SPACE_NLA);
}

bool seq_channels_region_draw_android(const bContext *C, ARegion *region)
{
  return seq_channels_draw(C, region);
}

bool clip_editor_channels_region_draw(const bContext *C, ARegion *region)
{
  return clip_channels_draw(C, region);
}

/* (Android: Blender draws the Clip view and its Graph and Dopesheet views itself.) */
bool clip_editor_region_draw(const bContext * /*C*/, ARegion * /*region*/)
{
  return false;
}

bool clip_editor_preview_region_draw(const bContext * /*C*/, ARegion * /*region*/)
{
  return false;
}

namespace android {

void channels_tick(bContext * /*C*/)
{
  for (int i = 0; i < 2; i++) {
    const char slot = i == 0 ? 'm' : 'd';
    const Place p = place_of(slot);
    std::string msg = std::string("chan\t") + slot + "\t0";
    if (p.region != nullptr && p.region == g_list_region[i] && !g_list[i].empty()) {
      msg = g_list[i];
    }
    if (msg != g_sent[i]) {
      g_sent[i] = msg;
      GHOST_android_sharit_ui(msg.c_str());
    }
  }
}

bool channels_command(bContext *C, const std::string &command)
{
  /* `chan\t<slot>\t<verb>\t...` */
  if (command.compare(0, 5, "chan\t") != 0) {
    return false;
  }
  std::vector<std::string> f;
  size_t start = 0;
  while (start <= command.size()) {
    const size_t tab = std::min(command.find('\t', start), command.size());
    f.push_back(command.substr(start, tab - start));
    start = tab + 1;
  }
  if (f.size() < 3 || f[1].empty()) {
    return true;
  }
  const Place p = place_of(f[1][0]);
  if (p.region == nullptr) {
    return true;
  }
  Spec spec;
  spec.spacetype = p.area->spacetype;
  const std::string verb = f[2];
  const door::Where where = door::Where::region_of(p.win, p.area, p.region);
  auto num = [&](const size_t i) { return i < f.size() ? std::atoi(f[i].c_str()) : 0; };

  if (p.area->spacetype == SPACE_SEQ) {
    const int a = num(3), b = num(4);
    const std::string name = f.size() > 4 ? f[4] : std::string();
    const std::string text = f.size() > 5 ? f[5] : std::string();
    auto channel_rna = [](bContext *C2, const int index, PointerRNA *r_ptr) {
      Scene *scene = CTX_data_sequencer_scene(C2);
      Editing *ed = scene ? seq::editing_get(scene) : nullptr;
      SeqTimelineChannel *channel = ed ? seq::channel_get_by_index(
                                             seq::channels_displayed_get(ed), index) :
                                         nullptr;
      if (channel == nullptr) {
        return false;
      }
      *r_ptr = RNA_pointer_create_discrete(&scene->id, RNA_SequenceTimelineChannel, channel);
      return true;
    };
    door::run(
        where,
        [verb, a, b, name, text, channel_rna](bContext *C2) {
          ScrArea *area = CTX_wm_area(C2);
          ARegion *region = CTX_wm_region(C2);
          SpaceSeq *sseq = CTX_wm_space_seq(C2);
          ARegion *timeline = area ? BKE_area_find_region_type(area, RGN_TYPE_WINDOW) : nullptr;
          if (region == nullptr || sseq == nullptr || timeline == nullptr) {
            return;
          }
          View2D *tv2d = &timeline->v2d;
          if (verb == "scroll") {
            /* The timeline's view, which the channels follow (Blender's channels region scrolls
             * the timeline the same way). */
            const float per_px = BLI_rctf_size_y(&tv2d->cur) /
                                 float(std::max(BLI_rcti_size_y(&tv2d->mask) + 1, 1));
            tv2d->cur.ymin += float(a) * per_px;
            tv2d->cur.ymax += float(a) * per_px;
            ui::view2d_curRect_validate(tv2d);
            ui::view2d_sync(CTX_wm_screen(C2), area, tv2d, V2D_LOCK_COPY);
          }
          else if (verb == "set") {
            PointerRNA ptr;
            if (channel_rna(C2, a, &ptr)) {
              PropertyRNA *prop = RNA_struct_find_property(&ptr, b == 1 ? "lock" : "mute");
              if (prop != nullptr) {
                const bool value = !RNA_property_boolean_get(&ptr, prop);
                RNA_property_boolean_set(&ptr, prop, value);
                RNA_property_update(C2, &ptr, prop);
                ED_undo_push(C2, b == 1 ? (value ? "Lock Channel" : "Unlock Channel") :
                                          (value ? "Mute Channel" : "Unmute Channel"));
              }
            }
          }
          else if (verb == "name" || verb == "menu") {
            /* (A double tap or a long press: the row's name to edit, as Blender's double click.) */
            float vx, vy;
            ui::view2d_region_to_view(tv2d, 0.0f, float(region->winy - b), &vx, &vy);
            if (sseq->runtime) {
              sseq->runtime->rename_channel_index = int(floorf(vy));
            }
          }
          else if (verb == "rename") {
            PointerRNA ptr;
            if (channel_rna(C2, a, &ptr)) {
              if (PropertyRNA *prop = RNA_struct_name_property(ptr.type)) {
                RNA_property_string_set(&ptr, prop, text.c_str());
                RNA_property_update(C2, &ptr, prop);
                ED_undo_push(C2, "Rename Channel");
              }
            }
            if (sseq->runtime) {
              sseq->runtime->rename_channel_index = 0;
            }
          }
          else if (verb == "renamecancel") {
            if (sseq->runtime) {
              sseq->runtime->rename_channel_index = 0;
            }
          }
          ED_area_tag_redraw(area);
        },
        verb == "scroll" ? &g_scroll_key : nullptr);
    return true;
  }
  if (verb == "scroll") {
    /* `scroll <dy px>`: the list (and the editor's view, synced) by a finger's drag. */
    /* (Waiting deltas add up: a later scroll replaces the action still waiting.) */
    static float pending_dy = 0.0f;
    pending_dy += float(num(3));
    door::run(
        where,
        [](bContext *C2) {
          const float dy = pending_dy;
          pending_dy = 0.0f;
          ARegion *region = CTX_wm_region(C2);
          ScrArea *area = CTX_wm_area(C2);
          if (region == nullptr || area == nullptr) {
            return;
          }
          View2D *v2d = &region->v2d;
          const float per_px = BLI_rctf_size_y(&v2d->cur) /
                               float(std::max(BLI_rcti_size_y(&v2d->mask) + 1, 1));
          v2d->cur.ymin += dy * per_px;
          v2d->cur.ymax += dy * per_px;
          ui::view2d_curRect_validate(v2d);
          ui::view2d_sync(CTX_wm_screen(C2), area, v2d, V2D_LOCK_COPY);
          ED_area_tag_redraw(area);
        },
        &g_scroll_key);
    return true;
  }
  if (p.area->spacetype == SPACE_CLIP) {
    /* `set <index> <0>`: the track's lock; `click <x> <y> <extend>`: select the row's track. */
    const int a = num(3), b = num(4), c = num(5);
    if (verb == "set") {
      door::run(where, [a](bContext *C2) {
        SpaceClip *sc = CTX_wm_space_clip(C2);
        MovieClip *clip = sc ? ED_space_clip_get_clip(sc) : nullptr;
        if (clip == nullptr) {
          return;
        }
        MovieTrackingDopesheetChannel *channel = static_cast<MovieTrackingDopesheetChannel *>(
            BLI_findlink(reinterpret_cast<ListBase *>(&clip->tracking.dopesheet.channels), a));
        if (channel == nullptr || channel->track == nullptr) {
          return;
        }
        /* Through RNA, as Blender's own lock button in this list: its update, then an undo
         * step. */
        PointerRNA ptr = RNA_pointer_create_discrete(
            &clip->id, RNA_MovieTrackingTrack, channel->track);
        if (PropertyRNA *prop = RNA_struct_find_property(&ptr, "lock")) {
          const bool lock = !RNA_property_boolean_get(&ptr, prop);
          RNA_property_boolean_set(&ptr, prop, lock);
          RNA_property_update(C2, &ptr, prop);
          ED_undo_push(C2, lock ? "Lock Track" : "Unlock Track");
          ED_area_tag_redraw(CTX_wm_area(C2));
        }
      });
    }
    else if (verb == "click" || verb == "menu") {
      door::run(where, [a, b, c](bContext *C2) {
        ARegion *region = CTX_wm_region(C2);
        if (region == nullptr) {
          return;
        }
        float view_x, view_y;
        ui::view2d_region_to_view(
            &region->v2d, float(a), float(region->winy - b), &view_x, &view_y);
        if (wmOperatorType *ot = WM_operatortype_find("CLIP_OT_dopesheet_select_channel", true))
        {
          PointerRNA ptr = WM_operator_properties_create_ptr(ot);
          const float location[2] = {view_x, view_y};
          RNA_float_set_array(&ptr, "location", location);
          RNA_boolean_set(&ptr, "extend", c != 0);
          WM_operator_name_call_ptr(C2, ot, wm::OpCallContext::ExecDefault, &ptr, nullptr);
          WM_operator_properties_free(&ptr);
        }
        ED_area_tag_redraw(CTX_wm_area(C2));
      });
    }
    return true;
  }
  if (verb == "invert") {
    /* -=S=- 1.04 (12-07): the channel search's Invert (`DopeSheet.use_filter_invert`). */
    door::run(where, [](bContext *C2) {
      bAnimContext ac;
      if (!ANIM_animdata_get_context(C2, &ac) || ac.ads == nullptr) {
        return;
      }
      PointerRNA ptr = RNA_pointer_create_discrete(nullptr, RNA_DopeSheet, ac.ads);
      PropertyRNA *prop = RNA_struct_find_property(&ptr, "use_filter_invert");
      if (prop != nullptr) {
        RNA_property_boolean_set(&ptr, prop, !RNA_property_boolean_get(&ptr, prop));
        RNA_property_update(C2, &ptr, prop);
        ED_area_tag_redraw(CTX_wm_area(C2));
      }
    });
    return true;
  }
  if (verb == "filter") {
    const std::string value = f.size() > 3 ? f[3] : std::string();
    door::run(where, [value](bContext *C2) {
      bAnimContext ac;
      if (!ANIM_animdata_get_context(C2, &ac) || ac.ads == nullptr) {
        return;
      }
      PointerRNA ptr = RNA_pointer_create_discrete(nullptr, RNA_DopeSheet, ac.ads);
      PropertyRNA *prop = RNA_struct_find_property(&ptr, "filter_text");
      if (prop != nullptr) {
        RNA_property_string_set(&ptr, prop, value.c_str());
        RNA_property_update(C2, &ptr, prop);
        ED_area_tag_redraw(CTX_wm_area(C2));
      }
    });
    return true;
  }
  if (verb == "rename") {
    /* `rename <index> <name> <text>` */
    const int index = num(3);
    const std::string name = f.size() > 4 ? f[4] : std::string();
    const std::string text = f.size() > 5 ? f[5] : std::string();
    door::run(where, [spec, index, name, text](bContext *C2) {
      rename_apply(*C2, spec, index, name, text);
    });
    return true;
  }
  if (verb == "renamecancel") {
    door::run(where, [](bContext *C2) {
      bAnimContext ac;
      if (ANIM_animdata_get_context(C2, &ac) && ac.ads) {
        ac.ads->renameIndex = 0;
        ED_region_tag_redraw(CTX_wm_region(C2));
      }
    });
    return true;
  }
  /* `set <index> <setting>`, `click <x> <y> <extend 0|1>`, `menu <x> <y>`, `name <x> <y>`
   * (region pixels from its top left). */
  const int a = num(3), b = num(4), c = num(5);
  door::run(where, [verb, a, b, c, spec](bContext *C2) {
    ARegion *region = CTX_wm_region(C2);
    ScrArea *area = CTX_wm_area(C2);
    wmWindow *win = CTX_wm_window(C2);
    bAnimContext ac;
    if (region == nullptr || area == nullptr || !ANIM_animdata_get_context(C2, &ac)) {
      return;
    }
    if (verb == "set") {
      ListBaseT<bAnimListElem> anim_data = {nullptr, nullptr};
      ANIM_animdata_filter(&ac, &anim_data, spec.filter(), ac.data, eAnimCont_Types(ac.datatype));
      bAnimListElem *ale = static_cast<bAnimListElem *>(
          BLI_findlink(reinterpret_cast<ListBase *>(&anim_data), a));
      if (ale != nullptr) {
        if (b == k_toggle_pushdown) {
          if (wmOperatorType *ot = WM_operatortype_find("NLA_OT_action_pushdown", true)) {
            PointerRNA ptr = WM_operator_properties_create_ptr(ot);
            RNA_int_set(&ptr, "track_index", a);
            WM_operator_name_call_ptr(C2, ot, wm::OpCallContext::ExecDefault, &ptr, nullptr);
            WM_operator_properties_free(&ptr);
          }
        }
        else {
          run_setting_button(*C2, ac, spec, *region, ale, a, b);
        }
        ED_area_tag_redraw(area);
      }
      ANIM_animdata_freelist(&anim_data);
      return;
    }
    /* Blender's own operators of the region's keymap, with its mouse at the place. */
    if (win != nullptr && win->runtime->eventstate != nullptr) {
      win->runtime->eventstate->xy[0] = region->winrct.xmin + a;
      win->runtime->eventstate->xy[1] = region->winrct.ymax - b;
    }
    if (verb == "click") {
      if (wmOperatorType *ot = WM_operatortype_find("ANIM_OT_channels_click", true)) {
        door::operator_call(C2, ot, true, {{"extend", c ? "True" : "False"}});
      }
    }
    else if (verb == "name") {
      if (wmOperatorType *ot = WM_operatortype_find("ANIM_OT_channels_rename", true)) {
        door::operator_call(C2, ot, true);
      }
    }
    else if (verb == "menu") {
      if (wmOperatorType *ot = WM_operatortype_find("ANIM_OT_channels_click", true)) {
        door::operator_call(C2, ot, true);
      }
      WM_menu_name_call(C2, spec.context_menu(), wm::OpCallContext::InvokeRegionWin);
    }
    ED_area_tag_redraw(area);
  });
  return true;
}

}  // namespace android

}  // namespace blender::ed::sharit
