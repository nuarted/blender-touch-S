/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * (editors, 12-08: add-ons, the user's "Blender-drawn today, native after") The add-ons' own
 * categories of the main editor's sidebar, for the dock's tab rail. Each one gets a button there
 * that opens Blender's own sidebar on that category, drawn by Blender. Before this, an add-on's
 * sidebar tabs (Fast64's Fast64, SM64, Z64, MK64) could only be reached from Editors > Blender's
 * Own > Blender's Sidebar. Native panels for them come later. This is an exception to decision 40
 * for add-ons' own panels only, and only after a tap. With no add-on enabled there are no
 * categories, and nothing changes.
 */

#pragma once

#include <string>
#include <vector>

namespace blender {
struct ScrArea;
struct bContext;
}  // namespace blender

namespace blender::ed::sharit {

/** The categories of `area`'s sidebar (its `RGN_TYPE_UI`) that only add-ons fill, in Blender's
 * order. A category qualifies when it has a top-level panel registered by an add-on (its
 * `owner_id`, set while the add-on was enabled) that the workspace's add-on filter allows and
 * whose poll passes in that sidebar's context, and no panel of Blender's own. Blender's own
 * categories ("Item", "Tool", "View"...) have native places in the dock already. Read at most
 * twice a second (the polls are Python), and at once when the editor or its panel types
 * change. */
std::vector<std::string> addon_sidebar_categories(bContext *C, ScrArea *area);

/** The category `area`'s sidebar shows while it is shown, or empty. */
std::string addon_sidebar_open(const ScrArea *area);

/** Makes `category` the one `area`'s sidebar shows (Blender's own tab, as a tap on it sets it). */
void addon_sidebar_category_set(ScrArea *area, const std::string &category);

}  // namespace blender::ed::sharit
