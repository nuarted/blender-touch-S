/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * Development check for Classic Touch's frame in every workspace:
 * `Documents/touch_workspaces_check_request` runs it, the report is
 * `Documents/run/touch_workspaces_check.txt`, with a picture of each workspace
 * (`run/touch_ws_<n>_<state>.png`).
 *
 * For each workspace of the file: the main editor fills the window (a 3D view the whole window,
 * another editor under the native top row), every other editor is off screen; the drawer shows
 * each of the workspace's other editors in turn (inside the window, drawn); each of them can be
 * put full screen and the 3D view comes back. At the end the workspace, the drawer, the dock
 * and the picks are as they were.
 */

#import <UIKit/UIKit.h>

#include <functional>
#include <memory>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

#include "BKE_context.hh"
#include "BKE_main.hh"
#include "BKE_screen.hh"
#include "BKE_workspace.hh"

#include "BLI_listbase.hh"
#include "BLI_rect.hh"

#include "DNA_screen_types.h"
#include "DNA_space_types.h"
#include "DNA_userdef_types.h"
#include "DNA_windowmanager_types.h"
#include "DNA_workspace_types.h"

#include "ED_sharit_frame.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "sharit_internal.hh"

#if !__has_feature(objc_arc)
#  error "This file must be compiled with ARC."
#endif

using namespace blender;
using namespace blender::ed::sharit;

namespace {

FILE *g_out = nullptr;
int g_fail = 0;
constexpr int k_areas_max = 24;

void ck(const bool ok, const std::string &what)
{
  if (g_out) {
    fprintf(g_out, "%s %s\n", ok ? "[ok]  " : "[FAIL]", what.c_str());
    fflush(g_out);
  }
  g_fail += ok ? 0 : 1;
}

void info(const std::string &what)
{
  if (g_out) {
    fprintf(g_out, "[info] %s\n", what.c_str());
    fflush(g_out);
  }
}

wmWindow *main_window(bContext *C)
{
  wmWindowManager *wm = CTX_wm_manager(C);
  return wm ? wm->windows.first() : nullptr;
}

bScreen *main_screen(bContext *C)
{
  wmWindow *win = main_window(C);
  return win ? WM_window_get_active_screen(win) : nullptr;
}

const char *space_name(const int spacetype)
{
  switch (spacetype) {
    case SPACE_VIEW3D:
      return "3D Viewport";
    case SPACE_GRAPH:
      return "Graph Editor";
    case SPACE_OUTLINER:
      return "Outliner";
    case SPACE_PROPERTIES:
      return "Properties";
    case SPACE_FILE:
      return "File Browser";
    case SPACE_IMAGE:
      return "Image Editor";
    case SPACE_INFO:
      return "Info";
    case SPACE_SEQ:
      return "Sequencer";
    case SPACE_TEXT:
      return "Text Editor";
    case SPACE_ACTION:
      return "Dope Sheet / Timeline";
    case SPACE_NLA:
      return "NLA";
    case SPACE_NODE:
      return "Node Editor";
    case SPACE_CONSOLE:
      return "Console";
    case SPACE_CLIP:
      return "Clip Editor";
    case SPACE_SPREADSHEET:
      return "Spreadsheet";
    default:
      return "Editor";
  }
}

/** The area's main region is on screen and drawn. */
bool area_shown(bContext *C, const ScrArea *area)
{
  wmWindow *win = main_window(C);
  if (win == nullptr || area == nullptr || frame_area_hidden(area)) {
    return false;
  }
  const int w = WM_window_native_pixel_x(win), h = WM_window_native_pixel_y(win);
  const rcti &r = area->totrct;
  if (r.xmin < 0 || r.ymin < 0 || r.xmax > w || r.ymax > h || BLI_rcti_size_x(&r) < 64 ||
      BLI_rcti_size_y(&r) < 64)
  {
    return false;
  }
  const ARegion *region = BKE_area_find_region_type(area, RGN_TYPE_WINDOW);
  return region && region->runtime->visible && BLI_rcti_size_x(&region->winrct) > 32;
}

std::string rect_text(const rcti &r)
{
  char buf[96];
  snprintf(buf, sizeof(buf), "%d,%d %dx%d", r.xmin, r.ymin, BLI_rcti_size_x(&r),
           BLI_rcti_size_y(&r));
  return buf;
}

void picture(const int index, const char *state)
{
  char name[96];
  snprintf(name, sizeof(name), "/run/touch_ws_%02d_%s.png", index, state);
  const std::string path = documents_dir() + name;
  write_screenshot_png(path.c_str());
}

/** A step; false: it had nothing to do (the next one runs without the wait). */
using Step = std::function<bool(bContext *)>;

/** Steps one after another, `seconds` apart (Blender's loop lays out and draws between). */
void run_steps(std::shared_ptr<std::vector<Step>> steps, const size_t i, const double seconds)
{
  if (i >= steps->size()) {
    if (g_out) {
      fprintf(g_out, "[workspaces] %s (%d failures)\n[workspaces] done\n",
              g_fail ? "FAIL" : "PASS", g_fail);
      fclose(g_out);
      g_out = nullptr;
    }
    return;
  }
  enqueue_edit(nullptr, [steps, i, seconds](bContext *C) {
    const bool did = (*steps)[i](C);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t((did ? seconds : 0.0) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(),
                   ^{
                     run_steps(steps, i + 1, seconds);
                   });
  });
}

void workspace_steps(std::vector<Step> &steps, const std::string &name, const int index)
{
  /* The workspace, with the dock and the drawer closed and no pick. */
  steps.push_back([name](bContext *C) {
    info(name + ": begin (dock closed)"); /* (A stall names the workspace and state reached.) */
    wmWindow *win = main_window(C);
    for (WorkSpace &ws : CTX_data_main(C)->workspaces) {
      if (name == ws.id.name + 2 && win) {
        workspace_switch(C, win, &ws);
      }
    }
    frame_dock_set(false);
    frame_drawer_set(false);
    frame_main_area_set(nullptr);
    frame_drawer_area_set(nullptr);
    return true;
  });
  auto others = std::make_shared<int>(0);
  auto drawers = std::make_shared<int>(0); /* The other editors that can go in the drawer. */
  steps.push_back([name, index, others, drawers](bContext *C) {
    wmWindow *win = main_window(C);
    bScreen *screen = main_screen(C);
    WorkSpace *ws = win ? WM_window_get_active_workspace(win) : nullptr;
    ck(ws && name == ws->id.name + 2, name + ": the workspace is active");
    if (screen == nullptr) {
      return true;
    }
    ScrArea *main = frame_main_area(screen);
    ScrArea *areas[k_areas_max];
    *others = frame_other_areas(screen, areas, k_areas_max);
    *drawers = frame_drawer_areas(screen, areas, k_areas_max);
    int hidden = 0, total = 0;
    for (const ScrArea &area : screen->areabase) {
      total++;
      hidden += frame_area_hidden(&area) ? 1 : 0;
    }
    info(name + ": main editor " + space_name(main ? main->spacetype : -1) + " at " +
         (main ? rect_text(main->totrct) : std::string("-")) + ", " + std::to_string(total) +
         " editors, " + std::to_string(*others) + " others, " + std::to_string(*drawers) +
         " of them for the drawer (never a 3D view)");
    ck(area_shown(C, main), name + ": the main editor is on screen and drawn");
    if (main && win) {
      const int w = WM_window_native_pixel_x(win);
      if (main->spacetype == SPACE_VIEW3D) {
        ck(main->totrct.xmin <= 0 && main->totrct.xmax >= w - 2,
           name + ": the 3D view fills the window's width");
      }
      else {
        std::string room;
        ck(main_editor_fills_room(C, &room),
           name + ", dock closed: the main editor fills the free room: " + room);
      }
    }
    ck(hidden == total - 1, name + ": every other editor is off screen (" +
                                std::to_string(hidden) + " of " + std::to_string(total - 1) + ")");
    {
      std::string names;
      ck(editors_list_names_unique(C, &names),
         name + ": the Editors list's Full Screen entries can be told apart: " + names);
    }
    picture(index, "main");
    std::string list;
    const int over = main_editor_overlaps(C, &list);
    ck(over == 0, name + ", dock closed: nothing of the main editor's own interface lies under a "
                         "native control (" + std::to_string(over) + ")" + list);
    frame_dock_set(true);
    return true;
  });
  /* The same with the dock open (what the check did not look at before: it measured overlaps for
   * the 3D view only, with the dock as it happened to be). */
  steps.push_back([name, index](bContext *C) {
    info(name + ": dock open");
    std::string list;
    const int over = main_editor_overlaps(C, &list);
    ck(over == 0, name + ", dock open: nothing of the main editor's own interface lies under a "
                         "native control or the dock (" + std::to_string(over) + ")" + list);
    bScreen *screen = main_screen(C);
    ScrArea *main = screen ? frame_main_area(screen) : nullptr;
    if (main && main->spacetype != SPACE_VIEW3D) {
      std::string room;
      ck(main_editor_fills_room(C, &room),
         name + ", dock open: the main editor fills the free room: " + room);
      const ARegion *sidebar = BKE_area_find_region_type(main, RGN_TYPE_UI);
      ck(sidebar == nullptr || !sidebar->runtime->visible,
         name + ": the main editor's sidebar is closed until asked for");
    }
    {
      char dock[200];
      const bool dock_ok = frame_dock_bottom_check(dock, int(sizeof(dock)));
      ck(dock_ok, name + ", dock open: " + std::string(dock));
    }
    picture(index, "dock");
    frame_dock_set(false);
    return true;
  });
  /* The drawer's height before the checked drag. */
  auto drag_from = std::make_shared<float>(0.0f);
  /* The drawer, with each of the other editors in turn. */
  for (int k = 0; k < 8; k++) {
    steps.push_back([drawers, k](bContext *C) {
      bScreen *screen = main_screen(C);
      ScrArea *areas[k_areas_max];
      const int n = screen ? frame_drawer_areas(screen, areas, k_areas_max) : 0;
      if (k < *drawers && k < n) {
        frame_drawer_area_set(areas[k]);
        frame_drawer_set(true);
        return true;
      }
      return false;
    });
    steps.push_back([name, index, drawers, k, drag_from](bContext *C) {
      if (k >= *drawers) {
        return false;
      }
      bScreen *screen = main_screen(C);
      rcti rect;
      ScrArea *drawer = screen ? frame_drawer_area(screen, &rect) : nullptr;
      const std::string what = name + ": drawer, " +
                               space_name(drawer ? drawer->spacetype : -1);
      ck(area_shown(C, drawer), what + " is on screen and drawn (" +
                                    (drawer ? rect_text(drawer->totrct) : std::string("-")) + ")");
      ck(frame_area_floats(drawer), what + " floats over the main editor");
      if (drawer) {
        wmWindow *win = main_window(C);
        const int w = win ? WM_window_native_pixel_x(win) : 0;
        ck(drawer->totrct.xmin <= 1 && drawer->totrct.xmax >= w - 2,
           what + " spans the window's width (" + rect_text(drawer->totrct) + ")");
        ScrArea *main_area = frame_main_area(screen);
        if (main_area && main_area->spacetype == SPACE_VIEW3D) {
          /* (The 3D view runs down to the status bar: the same bottom edge.) */
          ck(abs(drawer->totrct.ymin - main_area->totrct.ymin) <= 2,
             what + " sits flush on the status bar");
        }
        std::string list;
        const int over = drawer_overlaps(C, &list);
        ck(over == 0, what + ": no native view or dock editor lies over it (" +
                          std::to_string(over) + ")" + list);
        ck(drawer->spacetype != SPACE_VIEW3D,
           what + ": not a 3D view (no Blender-drawn header in a 3D view in Classic Touch)");
        /* No sharp corners: its top corners rounded as the dock's,
         * the bottom ones square on the status bar; another editor as the main one rounded. */
        float radii[4];
        frame_area_corner_radii(drawer, radii);
        ck(frame_area_rounded(drawer) && radii[0] > 0.0f && radii[1] > 0.0f && radii[2] == 0.0f &&
               radii[3] == 0.0f,
           what + ": its top corners rounded, the bottom ones square on the status bar");
        if (main_area && main_area->spacetype != SPACE_VIEW3D) {
          float main_radii[4];
          frame_area_corner_radii(main_area, main_radii);
          ck(frame_area_rounded(main_area) && main_radii[2] > 0.0f,
             what + ": the main editor's corners rounded");
        }
        if (main_area && main_area->spacetype != SPACE_VIEW3D) {
          std::string room;
          ck(main_editor_fills_room(C, &room),
             what + ": the main editor fills the free room above it: " + room);
        }
      }
      ck(area_shown(C, screen ? frame_main_area(screen) : nullptr),
         what + ": the main editor is still drawn");
      if (k == 0) {
        picture(index, "drawer");
        /* The drag on its top edge, as far as it can be checked without a finger (it
         * must be easy to find): a 60 pt upward drag through the resize's handler. */
        *drag_from = frame_drawer_height_pt();
        std::string probe;
        ck(drawer_drag_probe(&probe), what + ": the drag on its top edge: " + probe);
      }
      return true;
    });
    if (k == 0) {
      steps.push_back([](bContext *) { return true; }); /* (The queued drag lands.) */
      steps.push_back([name, drawers, drag_from](bContext *) {
        if (*drawers <= 0) {
          return false; /* (No editor for the drawer in this workspace: no drag.) */
        }
        const float now = frame_drawer_height_pt();
        ck(fabsf(now - (*drag_from + 60.0f)) <= 2.0f,
           name + ": a 60 pt upward drag makes the drawer 60 pt taller (" +
               std::to_string(int(*drag_from)) + " -> " + std::to_string(int(now)) + " pt)");
        frame_drawer_height_set(*drag_from);
        /* Hidden (a drag under its minimum, or the drawer button): its editor is off screen and
         * nothing keeps room for it. */
        frame_drawer_set(false);
        return true;
      });
      steps.push_back([name, index, drawers](bContext *C) {
        if (*drawers <= 0) {
          return false;
        }
        bScreen *screen = main_screen(C);
        rcti rect;
        ScrArea *drawer = screen ? frame_drawer_area(screen, &rect) : nullptr;
        ck(!frame_drawer_open() && frame_drawer_top_pt() == 0.0f &&
               (drawer == nullptr || BLI_rcti_size_y(&rect) <= 8),
           name + ": drawer hidden: its editor is off screen and no room is kept for it");
        picture(index, "hidden");
        return true;
      });
    }
  }
  steps.push_back([](bContext *) {
    frame_drawer_set(false);
    return true;
  });
  /* Each of the other editors full screen, then the first one again. */
  for (int k = 0; k < 8; k++) {
    steps.push_back([others, k](bContext *C) {
      bScreen *screen = main_screen(C);
      frame_main_area_set(nullptr);
      ScrArea *areas[k_areas_max];
      const int n = screen ? frame_other_areas(screen, areas, k_areas_max) : 0;
      if (k < *others && k < n) {
        frame_main_area_set(areas[k]);
        return true;
      }
      return false;
    });
    steps.push_back([name, index, others, k](bContext *C) {
      if (k >= *others) {
        return false;
      }
      bScreen *screen = main_screen(C);
      ScrArea *main = screen ? frame_main_area(screen) : nullptr;
      const std::string what = name + ": full screen, " +
                               space_name(main ? main->spacetype : -1);
      ck(screen && frame_main_area_picked(screen) && area_shown(C, main),
         what + " is on screen and drawn (" + (main ? rect_text(main->totrct) : std::string("-")) +
             ")");
      std::string names;
      ck(editors_list_names_unique(C, &names),
         what + ": the Editors list's Full Screen has every editor once: " + names);
      if (k == 0) {
        picture(index, "full");
      }
      return true;
    });
  }
  /* A person's sequence: Full Screen > Timeline, then Full Screen > 3D Viewport (the
   * way back): one 3D Viewport in the list each time, and the layout as it was at the end. */
  auto seq_areas = std::make_shared<int>(-1);
  steps.push_back([seq_areas](bContext *C) {
    frame_main_area_set(nullptr);
    bScreen *screen = main_screen(C);
    if (screen == nullptr || frame_default_main_area(screen) == nullptr ||
        frame_default_main_area(screen)->spacetype != SPACE_VIEW3D)
    {
      return false;
    }
    ScrArea *areas[k_areas_max];
    const int n = frame_other_areas(screen, areas, k_areas_max);
    for (int i = 0; i < n; i++) {
      if (ELEM(areas[i]->spacetype, SPACE_ACTION, SPACE_GRAPH, SPACE_NLA, SPACE_SEQ)) {
        *seq_areas = BLI_listbase_count(&screen->areabase);
        editors_list_pick(C, "m:" + std::to_string(i));
        return true;
      }
    }
    return false;
  });
  steps.push_back([name, seq_areas](bContext *C) {
    if (*seq_areas < 0) {
      return false;
    }
    bScreen *screen = main_screen(C);
    int views = 0;
    for (const ScrArea &a : screen->areabase) {
      views += a.spacetype == SPACE_VIEW3D ? 1 : 0;
    }
    const int listed = editors_list_count(C, "3D Viewport");
    ck(frame_main_area_picked(screen) && listed == views,
       name + ": Full Screen > Timeline: the list has each 3D view once (" +
           std::to_string(listed) + " of " + std::to_string(views) + ")");
    editors_list_pick(C, "m:home");
    return true;
  });
  steps.push_back([name, seq_areas](bContext *C) {
    if (*seq_areas < 0) {
      return false;
    }
    bScreen *screen = main_screen(C);
    int views = 0;
    for (const ScrArea &a : screen->areabase) {
      views += a.spacetype == SPACE_VIEW3D ? 1 : 0;
    }
    const int listed = editors_list_count(C, "3D Viewport");
    ck(!frame_main_area_picked(screen) &&
           frame_main_area(screen) == frame_default_main_area(screen) &&
           screen->state == SCREENNORMAL &&
           BLI_listbase_count(&screen->areabase) == *seq_areas && listed == views,
       name + ": then Full Screen > 3D Viewport: back to the layout as it was (" +
           std::to_string(BLI_listbase_count(&screen->areabase)) + " editors, no full-screen "
           "state) and the list has each 3D view once (" + std::to_string(listed) + ")");
    *seq_areas = -1;
    return true;
  });
  steps.push_back([](bContext *) {
    frame_main_area_set(nullptr);
    return true;
  });
  steps.push_back([name](bContext *C) {
    bScreen *screen = main_screen(C);
    ck(screen && !frame_main_area_picked(screen) && area_shown(C, frame_main_area(screen)),
       name + ": the first main editor is back");
    return true;
  });
}

}  // namespace

namespace blender::ed::sharit {

/**
 * Development: `Documents/touch_popup_switch_request` holding a workspace's name switches to it
 * the way the native workspace menu does (a queued edit, see `sk_workspaceMenu`), whatever is
 * open; the answer, `Documents/run/touch_popup_switch.txt`: "switched to <name>" and how many of
 * Blender's popups were open just before. (A switch with a popup open crashed, 11-22.)
 */
static void popup_switch_tick()
{
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 0.5) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_popup_switch_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  NSString *name = [[NSString stringWithContentsOfFile:[NSString stringWithUTF8String:request.c_str()]
                                              encoding:NSUTF8StringEncoding
                                                 error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  unlink(request.c_str());
  const std::string wanted = name ? name.UTF8String : "";
  enqueue_edit(nullptr, [wanted](bContext *C2) {
    rcti rects[2];
    bool other = false;
    const int popups = popups_blender_rects(rects, 2, &other);
    wmWindowManager *wm = CTX_wm_manager(C2);
    wmWindow *win = wm ? wm->windows.first() : nullptr;
    bool done = false;
    for (WorkSpace &ws : CTX_data_main(C2)->workspaces) {
      if (win && wanted == ws.id.name + 2) {
        workspace_switch(C2, win, &ws);
        done = true;
        break;
      }
    }
    FILE *out = fopen((documents_dir() + "/run/touch_popup_switch.txt").c_str(), "w");
    if (out) {
      fprintf(out, "%s %s (%d popups open before)\n", done ? "switched to" : "no workspace",
              wanted.c_str(), popups);
      fclose(out);
    }
  });
}

void workspaces_check_tick(bContext *C)
{
  popup_switch_tick();
  static double last = 0.0;
  const double now = CACurrentMediaTime();
  if (now - last < 1.0 || g_out) {
    return;
  }
  last = now;
  const std::string request = documents_dir() + "/touch_workspaces_check_request";
  struct stat st;
  if (stat(request.c_str(), &st) != 0) {
    return;
  }
  unlink(request.c_str());
  g_out = fopen((documents_dir() + "/run/touch_workspaces_check.txt").c_str(), "w");
  if (g_out == nullptr) {
    return;
  }
  g_fail = 0;
  fprintf(g_out, "[workspaces] Classic Touch's frame in every workspace (style %d, frame %s)\n",
          int(U.interface_style.style), frame_active() ? "on" : "off");
  if (!frame_active()) {
    fprintf(g_out, "[workspaces] FAIL (the frame is off)\n[workspaces] done\n");
    fclose(g_out);
    g_out = nullptr;
    return;
  }
  wmWindow *win = main_window(C);
  WorkSpace *start = win ? WM_window_get_active_workspace(win) : nullptr;
  const std::string start_name = start ? start->id.name + 2 : "";
  const bool dock_outliner = frame_dock_part_open(SPACE_OUTLINER);
  const bool dock_properties = frame_dock_part_open(SPACE_PROPERTIES);
  const bool drawer = frame_drawer_open();
  auto steps = std::make_shared<std::vector<Step>>();
  int index = 0;
  for (const WorkSpace &ws : CTX_data_main(C)->workspaces) {
    workspace_steps(*steps, ws.id.name + 2, index++);
  }
  /* As it was. */
  steps->push_back([start_name, dock_outliner, dock_properties, drawer](bContext *C2) {
    wmWindow *w = main_window(C2);
    for (WorkSpace &ws : CTX_data_main(C2)->workspaces) {
      if (start_name == ws.id.name + 2 && w) {
        workspace_switch(C2, w, &ws);
      }
    }
    frame_main_area_set(nullptr);
    frame_drawer_area_set(nullptr);
    frame_drawer_set(drawer);
    frame_dock_part_set(SPACE_OUTLINER, dock_outliner);
    frame_dock_part_set(SPACE_PROPERTIES, dock_properties);
    return true;
  });
  steps->push_back([start_name](bContext *C2) {
    wmWindow *w = main_window(C2);
    WorkSpace *ws = w ? WM_window_get_active_workspace(w) : nullptr;
    ck(ws && start_name == ws->id.name + 2, "the workspace is the one it started in (" +
                                                start_name + ")");
    return true;
  });
  run_steps(steps, 0, 0.6);
}

}  // namespace blender::ed::sharit
