# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The File Browser's and the Asset Browser's native headers in the drawer's bar (the master's
order, 12-07: every Blender header drawn in the drawer gets Touch's native header; piece 3).

From Blender's sources: `FILEBROWSER_HT_header` (`space_filebrowser.py`). The File Browser:
`FILEBROWSER_MT_editor_menus` (View, Select); its path, search and display buttons are the `UI`
region's Directory Path panel, not the header's. The Asset Browser
(`draw_asset_browser_buttons`): `ASSETBROWSER_MT_editor_menus` (View, Select, Library, Catalog,
Asset), Import Settings unless the library is the Current File or Essentials, the display
popover, `params.filter_search`, Filters, and the Asset Details region toggle
(`screen.region_toggle` for `TOOL_PROPS`)."""

import test_drawer_headers as headers
import test_drawer_headers_anim as anim
import test_drawer_headers_text as text_headers
import test_search
import workspace_steps as steps

SPACE = anim.SPACE


def _ids(b, label):
    return {g.get("id") for g in anim._native(b, label)}


def test_the_shading_workspaces_file_browser_has_its_header_in_the_bar(b):
    """Shading's drawer, the File Browser: its Menus (View, Select) in the bar, Blender's header
    gone."""
    steps.switch_workspace(b, "Shading")
    headers._pick_for_drawer(b, "File Browser")
    ids = _ids(b, "File Browser")
    assert "header:menus" in ids, sorted(ids)
    assert "header:asset_view" not in ids, sorted(ids)
    assert text_headers._menus(b) == ["View", "Select"]


def test_the_asset_browser_in_the_drawer_has_its_header(b):
    """Layout, the drawer made the Asset Browser: its Menus (View, Select, Library, Catalog,
    Asset); Import Settings only for a library that is not the Current File; the search field
    writes the editor's filter as it is typed; Asset Details shows the editor's region."""
    anim._layout_with(b, "Asset Browser", "ASSETS")
    ids = _ids(b, "Asset Browser")
    for want in ("header:asset_menus", "header:asset_view"):
        assert want in ids, "no %s group in the bar: %r" % (want, sorted(ids))
    assert "header:menus" not in ids, sorted(ids)
    assert text_headers._menus(b) == ["View", "Select", "Library", "Catalog", "Asset"]

    library = SPACE % "ASSETS" + "result = _s.params.asset_library_reference"
    b.py(SPACE % "ASSETS" + "_s.params.asset_library_reference = 'LOCAL'")
    b.wait_until(lambda: "header:asset_import" not in {g.get("id") for g in headers._groups(b)},
                 timeout=5.0, what="no Import Settings for the Current File")
    b.py(SPACE % "ASSETS" + "_s.params.asset_library_reference = 'ALL'")
    assert b.py(library) == "ALL"
    b.wait_until(lambda: "header:asset_import" in {g.get("id") for g in headers._groups(b)},
                 timeout=5.0, what="Import Settings for All libraries")

    search = SPACE % "ASSETS" + "result = _s.params.filter_search"
    b.tap(anim._in_bar(b, cls="SHHeaderSearchField"))  # (the header's field, 12-09)
    test_search.keys(b, "cube")
    b.wait_until(lambda: b.py(search) == "cube", timeout=5.0,
                 what="the Asset Browser's filter written as it is typed")

    details = SPACE % "ASSETS" + "result = _s.show_region_tool_props"
    was = b.py(details)
    b.tap(anim._in_bar(b, text="Asset Details", cls="SKToggleButton"))
    b.wait_until(lambda: b.py(details) != was, what="the Asset Browser's Asset Details switched")


SHEET = SPACE % "SPREADSHEET"


def test_the_geometry_nodes_workspaces_spreadsheet_has_its_header_and_its_filter_works(b):
    """Geometry Nodes' drawer, the Spreadsheet: View in the bar, Blender's header gone; Show Only
    Selected and the row filter's switch, which sets the editor's own."""
    steps.switch_workspace(b, "Geometry Nodes")
    headers._pick_for_drawer(b, "Spreadsheet")
    ids = _ids(b, "Spreadsheet")
    for want in ("header:menus", "header:filters"):
        assert want in ids, "no %s group in the bar: %r" % (want, sorted(ids))
    assert text_headers._menus(b) == ["View"]
    toggles = sorted(b.find(cls="SKToggleButton", inside=b.one(ident="header:filters")),
                     key=lambda v: v.frame[0])
    assert len(toggles) == 2, toggles
    use_filter = SHEET + "result = _s.use_filter"
    was = b.py(use_filter)
    b.tap(toggles[-1])
    b.wait_until(lambda: b.py(use_filter) != was, what="the Spreadsheet's row filter switched")
