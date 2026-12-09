/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native Video Sequencer timeline: the channels column (S2b). The canvas host on
 * Blender's channels region, its picture the column's ground alone; the list is a native column
 * above it: one row a channel, its name and its mute and lock as the kit's bare-icon toggles at the
 * row's right end. The rows keep Blender's own places and pitch (`draw_channels`: from the
 * timeline's view, so a name stays beside its strips' row and scrolls with it). The touches are
 * the canvas's own: a tap on a toggle's touch width turns it (the channel's "mute" or "lock"
 * through RNA, as Blender's own buttons there: the property's update, then an undo step); a row
 * too short for a finger (under 44 points) opens a glass popover beside it instead, with the
 * channel's name and both toggles; a long press on any row opens it too (renaming is there). A
 * one-finger drag scrolls the channels, the timeline with them (both views kept the same by
 * `view2d_sync`, as Blender's own view operators do).
 */

#import <UIKit/UIKit.h>

#include <cmath>
#include <fstream>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "BLI_fileops.hh"
#include "BLI_rect.hh"
#include "BLI_string.hh"

#include "BKE_context.hh"
#include "BKE_screen.hh"

#include "DNA_scene_types.h"
#include "DNA_screen_types.h"
#include "DNA_sequence_types.h"
#include "DNA_space_types.h"
#include "DNA_view2d_types.h"

#include "ED_screen.hh"
#include "ED_undo.hh"

#include "GPU_framebuffer.hh"

#include "RNA_access.hh"
#include "RNA_prototypes.hh"

#include "SEQ_channels.hh"
#include "SEQ_sequencer.hh"
#include "SEQ_time.hh"

#include "UI_resources.hh"
#include "UI_view2d.hh"

#include "WM_api.hh"

#include "BLI_sharit_dev_switch.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh" /* next_turn. */
#include "../node/sharit_node_intern.hh" /* find_region. */
#include "sharit_seq_intern.hh"

#import "SKButton.h"
#import "SKLabel.h"
#import "SKPopover.h"
#import "SKTextField.h"
#import "SKTheme.h"

using namespace blender;
using namespace blender::ed::sharit;

/** The touch width of each toggle at a row's right end, for a column `column_width` points wide:
 * 44 points, less in a narrow column so the name keeps most of the row. One number for where the
 * toggles are laid out and for where a tap turns them. */
static inline CGFloat sh_seq_channel_toggle_width(const CGFloat column_width)
{
  return MIN(44.0, column_width * 0.25);
}

/** A row shorter than this (points) opens the popover on a tap instead of turning a toggle. */
static constexpr float SH_SEQ_ROW_MIN_PT = 44.0f;

namespace blender::ed::sharit {

struct SeqChannelRow {
  int index = 0;
  std::string name;
  bool muted = false;
  bool locked = false;
  float top_pt = 0.0f; /* In the column, from its top. */
  float height_pt = 0.0f;
};

}  // namespace blender::ed::sharit

@interface SHSeqChannelRowView : UIView
@property(nonatomic, strong) SKLabel *name;
@property(nonatomic, strong) SKToggleButton *mute;
@property(nonatomic, strong) SKToggleButton *lock;
@end

@implementation SHSeqChannelRowView

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    self.userInteractionEnabled = NO; /* (The canvas's own tap takes the touches.) */
    _name = [SKLabel labelWithText:@"" icon:nil];
    _name.style = SKLabelStyleBody;
    [self addSubview:_name];
    /* Blender's own icons for them (`draw_channel_widget_mute`, `_lock`). */
    _mute = [SKToggleButton buttonWithTitle:nil icon:@"CHECKBOX_HLT" style:SKButtonStyleBareIcon];
    _mute.onIcon = @"CHECKBOX_DEHLT";
    _mute.tintsWhenOn = NO;
    _mute.dragToggleEnabled = NO;
    [self addSubview:_mute];
    _lock = [SKToggleButton buttonWithTitle:nil icon:@"UNLOCKED" style:SKButtonStyleBareIcon];
    _lock.onIcon = @"LOCKED";
    _lock.tintsWhenOn = NO;
    _lock.dragToggleEnabled = NO;
    [self addSubview:_lock];
    self.isAccessibilityElement = YES;
  }
  return self;
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGSize size = self.bounds.size;
  const CGFloat t = sh_seq_channel_toggle_width(size.width);
  _name.frame = CGRectMake(12.0, 0.0, MAX(size.width - 2.0 * t - 14.0, 0.0), size.height);
  _mute.frame = CGRectMake(size.width - 2.0 * t, 0.0, t, size.height);
  _lock.frame = CGRectMake(size.width - t, 0.0, t, size.height);
}

@end

/** The column. The host owns it once it is added (#canvas::overlay_view_add). */
@interface SHSeqChannelsView : UIView
- (void)setRows:(const std::vector<blender::ed::sharit::SeqChannelRow> &)rows;
/** The frame of channel `index`'s row (points), CGRectNull when it is not in view. */
- (CGRect)rowFrame:(int)index;
/** Development: "channels 3: 1 Channel 1 - - @12.0+24.0; ..." (each row's index, name, mute,
 * lock, top and height in points). */
- (NSString *)devState;
@end

@implementation SHSeqChannelsView {
  NSMutableArray<SHSeqChannelRowView *> *_rowViews;
  UIView *_hairline;
  std::vector<blender::ed::sharit::SeqChannelRow> _rows;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    self.backgroundColor = SKTheme.contentCard;
    self.clipsToBounds = YES;
    self.userInteractionEnabled = NO;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.accessibilityIdentifier = @"sequencer channels";
    self.accessibilityLabel = @"Channels";
    _rowViews = [NSMutableArray array];
    _hairline = [[UIView alloc] initWithFrame:CGRectZero];
    _hairline.backgroundColor = SKTheme.separator;
    [self addSubview:_hairline];
  }
  return self;
}

- (void)didMoveToSuperview
{
  [super didMoveToSuperview];
  if (self.superview != nil) {
    self.frame = self.superview.bounds;
  }
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  const CGFloat line = 1.0 / MAX(self.traitCollection.displayScale, 1.0);
  _hairline.frame = CGRectMake(self.bounds.size.width - line, 0.0, line, self.bounds.size.height);
  [self placeRows];
}

- (void)placeRows
{
  const CGFloat width = self.bounds.size.width;
  for (NSUInteger i = 0; i < _rowViews.count; i++) {
    const blender::ed::sharit::SeqChannelRow &row = _rows[i];
    _rowViews[i].frame = CGRectMake(0.0, row.top_pt, width, row.height_pt);
  }
}

- (void)setRows:(const std::vector<blender::ed::sharit::SeqChannelRow> &)rows
{
  _rows = rows;
  while (_rowViews.count < rows.size()) {
    SHSeqChannelRowView *view = [[SHSeqChannelRowView alloc] initWithFrame:CGRectZero];
    [self insertSubview:view belowSubview:_hairline];
    [_rowViews addObject:view];
  }
  while (_rowViews.count > rows.size()) {
    [_rowViews.lastObject removeFromSuperview];
    [_rowViews removeLastObject];
  }
  for (NSUInteger i = 0; i < _rowViews.count; i++) {
    const blender::ed::sharit::SeqChannelRow &row = rows[i];
    SHSeqChannelRowView *view = _rowViews[i];
    NSString *name = [NSString stringWithUTF8String:row.name.c_str()] ?: @"";
    if (![view.name.text isEqualToString:name]) {
      view.name.text = name;
    }
    view.name.style = row.muted ? SKLabelStyleSecondary : SKLabelStyleBody;
    /* (Small rows keep the toggles as a picture of the state; the popover turns them.) */
    view.mute.hidden = row.height_pt < 12.0f;
    view.lock.hidden = row.height_pt < 12.0f;
    if (view.mute.value != row.muted) {
      view.mute.value = row.muted;
    }
    if (view.lock.value != row.locked) {
      view.lock.value = row.locked;
    }
    view.accessibilityLabel = name;
    view.accessibilityValue = [NSString stringWithFormat:@"%@, %@",
                                                         row.muted ? @"Muted" : @"Not muted",
                                                         row.locked ? @"Locked" : @"Unlocked"];
  }
  [self placeRows];
}

- (CGRect)rowFrame:(int)index
{
  for (const blender::ed::sharit::SeqChannelRow &row : _rows) {
    if (row.index == index) {
      return CGRectMake(0.0, row.top_pt, self.bounds.size.width, row.height_pt);
    }
  }
  return CGRectNull;
}

- (NSString *)devState
{
  NSMutableString *state = [NSMutableString stringWithFormat:@"channels %d:", int(_rows.size())];
  for (const blender::ed::sharit::SeqChannelRow &row : _rows) {
    [state appendFormat:@" %d %s %s %s @%.1f+%.1f;",
                        row.index,
                        row.name.c_str(),
                        row.muted ? "mute" : "-",
                        row.locked ? "lock" : "-",
                        row.top_pt,
                        row.height_pt];
  }
  return state;
}

@end


namespace blender::ed::sharit {

namespace {

/* Development (`sharit_seq_log_`): the column's rows and the last popover, when they change
 * (Documents/run/sharit_seq_channels.txt), for the device checks. */
std::string &dev_rows()
{
  static std::string rows;
  return rows;
}
int &dev_popover()
{
  static int index = 0;
  return index;
}
void dev_write()
{
  if (!SHARIT_DEV_SWITCH("sharit_seq_log_")) {
    return;
  }
  const std::string text = dev_rows() + "\npopover: " + std::to_string(dev_popover()) + "\n";
  static std::string last;
  if (text == last) {
    return;
  }
  last = text;
  std::ofstream(documents_dir() + "/run/sharit_seq_channels.txt") << text;
}
void channels_state_note(const std::string &state)
{
  dev_rows() = state;
  dev_write();
}
void channel_popover_note(const int index)
{
  dev_popover() = index;
  dev_write();
}

using namespace canvas;

/** What the drawer, the gestures and the adapter of one channels canvas share. */
struct ChannelsShared {
  __strong SHSeqChannelsView *view = nil;
  float point_px = 2.0f; /* Pixels a point, as the host last said. */
};

ARegion *timeline_region_of(ScrArea *area)
{
  return area ? BKE_area_find_region_type(area, RGN_TYPE_WINDOW) : nullptr;
}

/** A channel's height in the channels region's pixels (Blender's `channel_height_pixelspace_get`:
 * from the timeline's view). */
float channel_height_px(const View2D &timeline_v2d)
{
  return ui::view2d_view_to_region_y(&timeline_v2d, 1.0f) -
         ui::view2d_view_to_region_y(&timeline_v2d, 0.0f);
}

/** The channel under a height of the channels region (pixels), as Blender places the rows
 * (`channel_index_y_min`: `(index - timeline.cur.ymin) * channel_height`). */
int channel_at(const View2D &timeline_v2d, const float region_y)
{
  const float h = channel_height_px(timeline_v2d);
  if (!(h > 0.0f)) {
    return 0;
  }
  return int(std::floor(timeline_v2d.cur.ymin + region_y / h));
}

/** The channels' 2D space is the timeline's in height (channels) and the region's pixels across;
 * a pan or a pinch moves the timeline's view, and `view2d_sync` gives the same to the channels
 * region (both are `V2D_VIEWSYNC_AREA_VERTICAL`), as Blender's own view operators do. */
class ChannelsAdapter : public SpaceAdapter {
 public:
  ScrArea *area = nullptr;

  float3x3 region_to_view(const ARegion & /*region*/) const override
  {
    float3x3 m = float3x3::identity();
    const ARegion *timeline = timeline_region_of(area);
    if (timeline == nullptr) {
      return m;
    }
    const float h = channel_height_px(timeline->v2d);
    if (h > 0.0f) {
      m[1][1] = 1.0f / h;
      m[2][1] = timeline->v2d.cur.ymin;
    }
    return m;
  }

  void pan(bContext &C, ARegion & /*region*/, const float2 delta_px) override
  {
    ARegion *timeline = timeline_region_of(area);
    if (timeline == nullptr) {
      return;
    }
    View2D &v2d = timeline->v2d;
    const float h = channel_height_px(v2d);
    if (!(h > 0.0f) || (v2d.keepofs & V2D_LOCKOFS_Y)) {
      return;
    }
    const float dy = -delta_px.y / h;
    v2d.cur.ymin += dy;
    v2d.cur.ymax += dy;
    this->changed(C, *timeline);
  }

  void zoom(bContext &C, ARegion &region, const float factor, const float2 about_px) override
  {
    ARegion *timeline = timeline_region_of(area);
    if (timeline == nullptr || !(factor > 0.0f)) {
      return;
    }
    View2D &v2d = timeline->v2d;
    if (v2d.keepzoom & V2D_LOCKZOOM_Y) {
      return;
    }
    const float ay = this->region_to_view(region)[1][1] * about_px.y + v2d.cur.ymin;
    v2d.cur.ymin = ay + (v2d.cur.ymin - ay) / factor;
    v2d.cur.ymax = ay + (v2d.cur.ymax - ay) / factor;
    this->changed(C, *timeline);
  }

 private:
  void changed(bContext &C, ARegion &timeline)
  {
    ui::view2d_curRect_validate(&timeline.v2d);
    ui::view2d_sync(CTX_wm_screen(&C), area, &timeline.v2d, V2D_LOCK_COPY);
    ED_area_tag_redraw(area);
  }
};

/** Sets a channel's boolean (`mute`, `lock`) or its name through RNA in `region`'s context, with
 * the property's update and an undo step, as Blender's own buttons in the channels region. */
void channel_set(bContext &C, const int index, const char *prop_name, const bool *value, const char *name)
{
  Scene *scene = CTX_data_sequencer_scene(&C);
  Editing *ed = scene ? seq::editing_get(scene) : nullptr;
  if (ed == nullptr) {
    return;
  }
  SeqTimelineChannel *channel = seq::channel_get_by_index(seq::channels_displayed_get(ed), index);
  if (channel == nullptr) {
    return;
  }
  PointerRNA ptr = RNA_pointer_create_discrete(&scene->id, RNA_SequenceTimelineChannel, channel);
  PropertyRNA *prop = RNA_struct_find_property(&ptr, prop_name);
  if (prop == nullptr) {
    return;
  }
  std::string undo;
  if (value != nullptr) {
    RNA_property_boolean_set(&ptr, prop, *value);
    if (STREQ(prop_name, "mute")) {
      undo = *value ? "Mute Channel" : "Unmute Channel";
    }
    else {
      undo = *value ? "Lock Channel" : "Unlock Channel";
    }
  }
  else if (name != nullptr) {
    RNA_property_string_set(&ptr, prop, name);
    undo = "Rename Channel";
  }
  RNA_property_update(&C, &ptr, prop);
  ED_undo_push(&C, undo.c_str());
  WM_event_add_notifier(&C, NC_SCENE | ND_SEQUENCER, scene);
}

/** `channel_set` on the next turn, in `region`'s window, area and region (a popover's control
 * runs outside Blender's event handling). */
void channel_set_later(const ARegion *region_ptr,
                       const int index,
                       const char *prop_name,
                       const std::optional<bool> value,
                       const std::string name)
{
  next_turn([region_ptr, index, prop_name, value, name](bContext *C) {
    wmWindow *win = nullptr;
    ScrArea *area = nullptr;
    if (!node::find_region(region_ptr, &win, &area) || area->spacetype != SPACE_SEQ) {
      return;
    }
    wmWindow *prev_win = CTX_wm_window(C);
    ScrArea *prev_area = CTX_wm_area(C);
    ARegion *prev_region = CTX_wm_region(C);
    CTX_wm_window_set(C, win);
    CTX_wm_area_set(C, area);
    CTX_wm_region_set(C, const_cast<ARegion *>(region_ptr));
    const bool v = value.value_or(false);
    channel_set(*C, index, prop_name, value ? &v : nullptr, value ? nullptr : name.c_str());
    CTX_wm_window_set(C, prev_win);
    CTX_wm_area_set(C, prev_area);
    CTX_wm_region_set(C, prev_region);
  });
}

/** The popover beside channel `index`'s row (never over it): the channel's name (Return renames
 * it) and its two toggles, each a full touch target. */
void channel_popover(const ARegion &region,
                     const std::shared_ptr<ChannelsShared> &shared,
                     const int index,
                     const std::string &name,
                     const bool muted,
                     const bool locked)
{
  const ARegion *region_ptr = &region;
  std::shared_ptr<ChannelsShared> keep = shared;
  /* A copy: the block runs after this returns, and a block keeps a C++ reference as a reference. */
  const std::string name_copy = name;
  dispatch_async(dispatch_get_main_queue(), ^{
    SHSeqChannelsView *column = keep->view;
    if (column == nil || column.window == nil) {
      return;
    }
    const CGRect row = [column rowFrame:index];
    if (CGRectIsNull(row)) {
      return;
    }
    const CGFloat width = 300.0, pad = 12.0, line = 44.0;
    UIView *content = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, pad * 2 + line * 3 + 16.0)];
    SKTextField *field = [[SKTextField alloc] initWithFrame:CGRectMake(pad, pad, width - 2 * pad, line)];
    field.text = [NSString stringWithUTF8String:name_copy.c_str()] ?: @"";
    field.placeholder = @"Name";
    field.maximumLength = sizeof(SeqTimelineChannel::name) - 1;
    field.accessibilityLabel = @"Name";
    [field addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
             SKTextField *f = (SKTextField *)action.sender;
             channel_set_later(region_ptr, index, "name", std::nullopt, f.text ? f.text.UTF8String : "");
           }]
        forControlEvents:UIControlEventValueChanged];
    [content addSubview:field];
    SKToggleButton *mute = [SKToggleButton buttonWithTitle:@"Mute" icon:@"CHECKBOX_HLT" style:SKButtonStyleField];
    mute.onIcon = @"CHECKBOX_DEHLT";
    mute.value = muted;
    mute.dragToggleEnabled = NO;
    mute.frame = CGRectMake(pad, pad + line + 8.0, width - 2 * pad, line);
    [mute addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            SKToggleButton *b = (SKToggleButton *)action.sender;
            channel_set_later(region_ptr, index, "mute", bool(b.value), "");
          }]
        forControlEvents:UIControlEventValueChanged];
    [content addSubview:mute];
    SKToggleButton *lock = [SKToggleButton buttonWithTitle:@"Lock" icon:@"UNLOCKED" style:SKButtonStyleField];
    lock.onIcon = @"LOCKED";
    lock.value = locked;
    lock.dragToggleEnabled = NO;
    lock.frame = CGRectMake(pad, pad + 2 * line + 16.0, width - 2 * pad, line);
    [lock addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
            SKToggleButton *b = (SKToggleButton *)action.sender;
            channel_set_later(region_ptr, index, "lock", bool(b.value), "");
          }]
        forControlEvents:UIControlEventValueChanged];
    [content addSubview:lock];
    /* Beside the row, to its right (over the timeline): the row itself stays in sight. */
    [SKPopover presentContent:content
                preferredSize:content.bounds.size
                     fromRect:row
                       inView:column
                      options:SKPopoverOptionPreferSide
                    onDismiss:nil];
    channel_popover_note(index);
  });
}

class ChannelsGestures : public GestureHandler {
 public:
  ScrArea *area = nullptr;
  std::shared_ptr<ChannelsShared> shared;

  bool tap(bContext &C, const Touch &t) override
  {
    return this->touch(C, t, false);
  }

  bool long_press(bContext &C, const Touch &t) override
  {
    return this->touch(C, t, true);
  }

  /** The channels are a list (F4 step 3, piece f): the input table's list rows, as the channel
   * lists of the Dope Sheet, Graph and NLA (piece a). */
  Under under(bContext & /*C*/, const Touch & /*t*/) override
  {
    return Under::List;
  }

 private:
  bool touch(bContext &C, const Touch &t, const bool popover)
  {
    ARegion *region = CTX_wm_region(&C);
    const ARegion *timeline = timeline_region_of(area);
    Scene *scene = CTX_data_sequencer_scene(&C);
    Editing *ed = scene ? seq::editing_get(scene) : nullptr;
    if (region == nullptr || timeline == nullptr || ed == nullptr) {
      return false;
    }
    const int index = channel_at(timeline->v2d, t.region_px.y);
    if (index < 1 || index > seq::MAX_CHANNELS) {
      return true;
    }
    SeqTimelineChannel *channel = seq::channel_get_by_index(seq::channels_displayed_get(ed), index);
    if (channel == nullptr) {
      return true;
    }
    const float point_px = (shared && shared->point_px > 0.0f) ? shared->point_px : 2.0f;
    const float row_pt = channel_height_px(timeline->v2d) / point_px;
    if (popover || row_pt < SH_SEQ_ROW_MIN_PT) {
      channel_popover(*region, shared, index, channel->name, channel->is_muted(), channel->is_locked());
      return true;
    }
    /* The toggles' touch widths: the width the row's views lay them out in. */
    const float t_px = float(sh_seq_channel_toggle_width(CGFloat(region->winx) / point_px)) * point_px;
    if (t.region_px.x >= float(region->winx) - t_px) {
      const bool v = !channel->is_locked();
      channel_set(C, index, "lock", &v, nullptr);
    }
    else if (t.region_px.x >= float(region->winx) - 2.0f * t_px) {
      const bool v = !channel->is_muted();
      channel_set(C, index, "mute", &v, nullptr);
    }
    ED_area_tag_redraw(area);
    return true;
  }
};

class ChannelsDrawer : public ContentDrawer {
 public:
  std::shared_ptr<ChannelsShared> shared;

  ~ChannelsDrawer() override
  {
    /* (The host takes its overlay views away with itself; this is for a view not yet added.) */
    UIView *view = shared ? shared->view : nil;
    if (view != nil) {
      dispatch_async(dispatch_get_main_queue(), ^{
        [view removeFromSuperview];
      });
    }
  }

  /** As `draw_channels` without its drawing: each channel in view (Blender's
   * `displayed_channel_range_get`) said to the native column at Blender's place for it. */
  void draw(const bContext &C, const ARegion &region_const, const DrawInfo &info) override
  {
    ui::theme::theme_set(SPACE_SEQ, RGN_TYPE_CHANNELS);
    float back[4];
    ui::theme::get_color_4fv(TH_BACK, back);
    GPU_framebuffer_clear_color(GPU_framebuffer_active_get(), double4(back[0], back[1], back[2], 1.0));
    ARegion *region = CTX_wm_region(&C);
    ScrArea *area = CTX_wm_area(&C);
    const ARegion *timeline = timeline_region_of(area);
    Scene *scene = CTX_data_sequencer_scene(&C);
    Editing *ed = scene ? seq::editing_get(scene) : nullptr;
    if (region == nullptr || region != &region_const || !shared) {
      return;
    }
    shared->point_px = info.point_px;
    std::vector<SeqChannelRow> rows;
    if (timeline != nullptr && ed != nullptr) {
      const View2D &tv = timeline->v2d;
      const float h = channel_height_px(tv);
      const float point_px = info.point_px > 0.0f ? info.point_px : 2.0f;
      ListBaseT<SeqTimelineChannel> *channels = seq::channels_displayed_get(ed);
      int range[2] = {std::max(1, int(std::floor(tv.cur.ymin))), int(std::ceil(tv.cur.ymax))};
      rctf box;
      BLI_rctf_init(&box, 0.0f, 0.0f, 1.0f, float(range[1]));
      seq::timeline_expand_boundbox(scene, seq::active_seqbase_get(ed), &box);
      range[0] = std::clamp(range[0], int(box.ymin), int(box.ymax));
      range[1] = std::clamp(range[1], int(box.ymin), seq::MAX_CHANNELS);
      for (int index = range[0]; h > 0.0f && index <= range[1]; index++) {
        SeqTimelineChannel *channel = seq::channel_get_by_index(channels, index);
        if (channel == nullptr) {
          continue;
        }
        const float bottom = (float(index) - tv.cur.ymin) * h;
        const float top = bottom + h;
        if (top < 0.0f || bottom > float(region->winy)) {
          continue;
        }
        SeqChannelRow row;
        row.index = index;
        row.name = channel->name;
        row.muted = channel->is_muted();
        row.locked = channel->is_locked();
        row.top_pt = (float(region->winy) - top) / point_px;
        row.height_pt = h / point_px;
        rows.push_back(row);
      }
    }
    std::shared_ptr<ChannelsShared> keep = shared;
    ARegion *key = region;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (keep->view == nil) {
        keep->view = [[SHSeqChannelsView alloc] initWithFrame:CGRectZero];
        canvas::overlay_view_add(*key, (__bridge void *)keep->view);
      }
      [keep->view setRows:rows];
      channels_state_note(std::string(keep->view.devState.UTF8String));
      /* Development: the device checks close the popover (Documents/sharit_seqpopover_close). */
      const std::string close = documents_dir() + "/sharit_seqpopover_close";
      if (SHARIT_DEV_SWITCH("sharit_seq_log_") && BLI_exists(close.c_str())) {
        BLI_delete(close.c_str(), false, false);
        [SKPopover dismissCurrentAnimated:NO];
      }
    });
  }
};

}  // namespace

std::unique_ptr<canvas::CanvasClient> make_channels_client(ScrArea &area, ARegion & /*region*/)
{
  auto client = std::make_unique<canvas::CanvasClient>();
  auto shared = std::make_shared<ChannelsShared>();
  auto adapter = std::make_unique<ChannelsAdapter>();
  adapter->area = &area;
  client->adapter = std::move(adapter);
  auto gestures = std::make_unique<ChannelsGestures>();
  gestures->area = &area;
  gestures->shared = shared;
  client->gestures = std::move(gestures);
  auto drawer = std::make_unique<ChannelsDrawer>();
  drawer->shared = shared;
  client->drawer = std::move(drawer);
  client->accessibility_name = "Channels";
  return client;
}

}  // namespace blender::ed::sharit
