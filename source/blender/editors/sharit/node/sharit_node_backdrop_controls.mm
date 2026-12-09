/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup editors
 *
 * SHARiT's native node canvas, P4: the compositor's backdrop moved and zoomed by touch. On
 * Desktop the backdrop is moved with Alt and the middle mouse button (`NODE_OT_backimage_move`),
 * zoomed with V and Alt V (`NODE_OT_backimage_zoom`) and fitted with Alt Home
 * (`NODE_OT_backimage_fit`); a finger has none of these. While the backdrop shows, a small glass
 * group of kit buttons sits under the tool control: Move (a toggle: while it is on, a one-finger
 * drag anywhere on the canvas moves the backdrop instead of what lies under the finger), Zoom
 * Out, Zoom In and Fit, which run Blender's own operators. Hidden while no backdrop shows; the
 * host keeps it over the canvas and removes it with the host.
 * Compiled with ARC.
 */

#import <UIKit/UIKit.h>

#include "BLI_map.hh"

#include "BKE_context.hh"
#include "BKE_image.hh"
#include "BKE_main.hh"

#include "DNA_image_types.h"
#include "IMB_imbuf_types.hh"

#include "RNA_access.hh"

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_windowmanager_types.h"

#include "ED_node.hh"
#include "ED_screen.hh"

#include "WM_api.hh"

#include "../sharit_door.hh"
#include "../sharit_editor_canvas.hh"
#include "../sharit_internal.hh"
#include "sharit_node_intern.hh"

#import "SKButton.h"
#import "SKGlass.h"
#import "sharit_node_dev.hh"

using namespace blender;
using namespace blender::ed::sharit;

namespace blender::ed::sharit::node {

Vector<rctf> &backdrop_gizmo_boxes()
{
  static Vector<rctf> boxes;
  return boxes;
}

bool &backdrop_move_mode()
{
  static bool on = false;
  return on;
}

bool &backdrop_sample_mode()
{
  static bool on = false;
  return on;
}

bool &backdrop_border_mode()
{
  static bool on = false;
  return on;
}

namespace {

struct Controls {
  UIView *group = nil;
  SKToggleButton *move = nil;
  bool shown = false;
};

/** The buttons of each region (F2: by the region's place, not its address). */
Map<keys::Place, Controls> &controls()
{
  static Map<keys::Place, Controls> map;
  return map;
}

/** Runs a Blender operator of the node editor in its region's context, through the door (on the
 * next tick, outside any draw; dropped when the region is gone). */
void run_in_region(const keys::Place &place, const char *idname, const float factor)
{
  door::run(door::Where::at(place), [idname = std::string(idname), factor](bContext *C) {
    ScrArea *area = CTX_wm_area(C);
    ARegion *region = CTX_wm_region(C);
    if (area == nullptr || area->spacetype != SPACE_NODE || region == nullptr) {
      return;
    }
    wmOperatorType *ot = WM_operatortype_find(idname.c_str(), false);
    if (ot == nullptr) {
      return;
    }
    door::OpSettings settings;
    if (factor > 0.0f) {
      char value[32];
      snprintf(value, sizeof(value), "%.9g", factor);
      settings.emplace_back("factor", value);
    }
    door::operator_call(C, ot, false, settings);
    ED_region_tag_redraw(region);
  });
}

SKButton *make_button(NSString *symbol, NSString *label)
{
  SKButton *button = [SKButton buttonWithTitle:nil icon:nil style:SKButtonStyleBareIcon];
  button.symbol = symbol;
  button.accessibilityLabel = label;
  return button;
}

}  // namespace

void backdrop_controls_sync(const ARegion &region, const bool backdrop_shows)
{
  const keys::Place place = region_place(region);
  if (!place.is_set()) {
    return;
  }
  const bool exists = controls().contains(place);
  if (!exists && !backdrop_shows) {
    return;
  }
  if (exists && controls().lookup(place).shown == backdrop_shows) {
    return;
  }
  if (!backdrop_shows) {
    /* Moving and sampling the backdrop end with it. */
    backdrop_move_mode() = false;
    backdrop_sample_mode() = false;
    backdrop_border_mode() = false;
  }
  controls().lookup_or_add_default(place).shown = backdrop_shows;
  /* (The block keeps the place, found again when it runs.) */
  dispatch_async(dispatch_get_main_queue(), ^{
    ARegion *region_now = place_region(place);
    if (region_now == nullptr) {
      controls().remove(place);
      return;
    }
    /* Buttons of places gone (a file load, a closed editor) go now. */
    drop_gone_places(controls());
    Controls &c = controls().lookup_or_add_default(place);
    if (c.group == nil) {
      SKToggleButton *move = [SKToggleButton buttonWithTitle:nil
                                                        icon:nil
                                                       style:SKButtonStyleBareIcon];
      move.symbol = @"hand.draw";
      move.accessibilityLabel = @"Move Backdrop";
      move.accessibilityHint = @"While on, a drag moves the backdrop";
      [move addAction:[UIAction actionWithHandler:^(UIAction * /*action*/) {
              backdrop_move_mode() = move.value;
            }]
          forControlEvents:UIControlEventValueChanged];
      SKToggleButton *sample = [SKToggleButton buttonWithTitle:nil
                                                          icon:nil
                                                         style:SKButtonStyleBareIcon];
      sample.symbol = @"eyedropper";
      sample.accessibilityLabel = @"Sample Backdrop";
      sample.accessibilityHint = @"While on, a tap shows the pixel's values";
      __weak SKToggleButton *weak_move = move;
      __weak SKToggleButton *weak_sample = sample;
      SKToggleButton *border = [SKToggleButton buttonWithTitle:nil
                                                          icon:nil
                                                         style:SKButtonStyleBareIcon];
      border.symbol = @"rectangle.dashed";
      border.accessibilityLabel = @"Viewer Border";
      border.accessibilityHint = @"While on, a drag draws the part of the picture the compositor computes";
      __weak SKToggleButton *weak_border = border;
      [border addAction:[UIAction actionWithHandler:^(UIAction * /*action*/) {
                backdrop_border_mode() = weak_border.value;
                if (weak_border.value) {
                  weak_move.value = NO;
                  backdrop_move_mode() = false;
                  weak_sample.value = NO;
                  backdrop_sample_mode() = false;
                }
              }]
          forControlEvents:UIControlEventValueChanged];
      [sample addAction:[UIAction actionWithHandler:^(UIAction * /*action*/) {
                backdrop_sample_mode() = weak_sample.value;
                if (weak_sample.value) {
                  /* One of them at a time. */
                  weak_move.value = NO;
                  backdrop_move_mode() = false;
                  weak_border.value = NO;
                  backdrop_border_mode() = false;
                }
              }]
          forControlEvents:UIControlEventValueChanged];
      [move addAction:[UIAction actionWithHandler:^(UIAction * /*action*/) {
              if (weak_move.value) {
                weak_sample.value = NO;
                backdrop_sample_mode() = false;
                weak_border.value = NO;
                backdrop_border_mode() = false;
              }
            }]
          forControlEvents:UIControlEventValueChanged];
      SKButton *zoom_out = make_button(@"minus.magnifyingglass", @"Zoom Out Backdrop");
      [zoom_out addAction:[UIAction actionWithHandler:^(UIAction * /*action*/) {
                  run_in_region(place, "NODE_OT_backimage_zoom", 1.0f / 1.2f);
                }]
          forControlEvents:UIControlEventPrimaryActionTriggered];
      SKButton *zoom_in = make_button(@"plus.magnifyingglass", @"Zoom In Backdrop");
      [zoom_in addAction:[UIAction actionWithHandler:^(UIAction * /*action*/) {
                 run_in_region(place, "NODE_OT_backimage_zoom", 1.2f);
               }]
          forControlEvents:UIControlEventPrimaryActionTriggered];
      SKButton *fit = make_button(@"arrow.up.left.and.arrow.down.right", @"Fit Backdrop");
      [fit addAction:[UIAction actionWithHandler:^(UIAction * /*action*/) {
             run_in_region(place, "NODE_OT_backimage_fit", 0.0f);
           }]
          forControlEvents:UIControlEventPrimaryActionTriggered];
      /* 44 pt targets, in a glass capsule (the tool control's material). */
      const CGFloat side = 44.0, pad = 4.0;
      NSArray<SKButton *> *buttons = @[ move, sample, border, zoom_out, zoom_in, fit ];
      SKGlassView *group = [[SKGlassView alloc] initWithStyle:SKGlassStyleRegular
                                                        shape:SKGlassShapeCapsule];
      /* Under the tool control (16 pt from the canvas' top, 36 to 44 pt high), 10 pt below it. */
      group.frame = CGRectMake(16.0, 72.0, pad * 2 + side * buttons.count, side + pad * 2);
      group.accessibilityLabel = @"Backdrop";
      for (NSUInteger i = 0; i < buttons.count; i++) {
        buttons[i].frame = CGRectMake(pad + side * CGFloat(i), pad, side, side);
        [group.contentView addSubview:buttons[i]];
      }
      c.group = group;
      c.move = move;
      canvas::overlay_view_add(*region_now, (__bridge void *)group);
    }
    c.group.hidden = !c.shown;
    if (!c.shown) {
      c.move.value = NO;
    }
  });
}

std::string backdrop_sample_text(const bContext &C,
                                 const SpaceNode &snode,
                                 const ARegion &region,
                                 const float2 region_px)
{
  Main *bmain = CTX_data_main(&C);
  Image *image = bmain ? BKE_image_ensure_viewer(bmain, IMA_TYPE_COMPOSITE, "Viewer Node") : nullptr;
  if (image == nullptr) {
    return "";
  }
  void *lock = nullptr;
  ImBuf *ibuf = BKE_image_acquire_ibuf(image, nullptr, &lock);
  std::string out;
  if (ibuf != nullptr && ibuf->x > 0 && ibuf->y > 0) {
    /* As Blender places the backdrop (`draw_nodespace_back_pix`). */
    const float2 offset = flag_is_set(ibuf->flags, ImBufFlags::HasDisplayWindow) ?
                              float2(ibuf->display_offset) :
                              float2(0.0f);
    const float x0 = (float(region.winx) - snode.zoom * float(ibuf->x)) / 2.0f + snode.xof +
                     offset.x * snode.zoom;
    const float y0 = (float(region.winy) - snode.zoom * float(ibuf->y)) / 2.0f + snode.yof +
                     offset.y * snode.zoom;
    const int px = int(std::floor((region_px.x - x0) / snode.zoom));
    const int py = int(std::floor((region_px.y - y0) / snode.zoom));
    if (px >= 0 && py >= 0 && px < ibuf->x && py < ibuf->y) {
      char line[256];
      if (ibuf->float_buffer.data) {
        const float *f = ibuf->float_buffer.data + (size_t(py) * ibuf->x + px) * ibuf->channels;
        if (ibuf->channels >= 4) {
          snprintf(line, sizeof(line), "X: %d  Y: %d\nR: %.4f  G: %.4f\nB: %.4f  A: %.4f", px, py, f[0], f[1], f[2], f[3]);
        }
        else {
          snprintf(line, sizeof(line), "X: %d  Y: %d\nValue: %.4f", px, py, f[0]);
        }
      }
      else if (ibuf->byte_buffer.data) {
        const uchar *b = ibuf->byte_buffer.data + (size_t(py) * ibuf->x + px) * 4;
        snprintf(line, sizeof(line), "X: %d  Y: %d\nR: %d  G: %d\nB: %d  A: %d", px, py, b[0], b[1], b[2], b[3]);
      }
      else {
        line[0] = '\0';
      }
      out = line;
    }
  }
  BKE_image_release_ibuf(image, ibuf, lock);
  return out;
}

std::string backdrop_controls_dev_text(const ARegion &region)
{
  const Controls *c = controls().lookup_ptr(region_place(region));
  if (c == nullptr || c->group == nil) {
    return "backdrop controls: none";
  }
  NSMutableString *out = [NSMutableString
      stringWithFormat:@"backdrop controls: %s, move %s\n",
                       c->group.hidden ? "hidden" : "shown",
                       backdrop_move_mode() ? "on" : "off"];
  [out appendString:dev_view_lines(c->group, @"  ")];
  return std::string(out.UTF8String ?: "");
}

void backdrop_controls_dev_press(const ARegion &region, const char *which)
{
  const Controls *c = controls().lookup_ptr(region_place(region));
  if (c == nullptr || c->group == nil) {
    return;
  }
  NSString *label = @(which);
  NSMutableArray<NSString *> *texts = [NSMutableArray array];
  NSMutableArray<UIControl *> *found = [NSMutableArray array];
  dev_walk(c->group, texts, found);
  for (UIControl *control in found) {
    if ([control.accessibilityLabel isEqualToString:label]) {
      if ([control isKindOfClass:SKToggleButton.class]) {
        SKToggleButton *toggle = (SKToggleButton *)control;
        toggle.value = !toggle.value;
        [toggle sendActionsForControlEvents:UIControlEventValueChanged];
      }
      else {
        [control sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
      }
      return;
    }
  }
}

}  // namespace blender::ed::sharit::node
