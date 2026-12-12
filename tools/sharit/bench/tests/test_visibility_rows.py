# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""(editors, 12-09) The 3D view's Selectability & Visibility, the eye in its header: one row a
type, its icon and name, then its pointer and its eye, as Blender draws it
(`VIEW3D_PT_object_type_visibility.draw_ex`).

The user's iPad picture (12-09): every type twice, as two switch rows ("Text" then "Font",
"Light" twice), the icons gone. The layout reader now reads a label followed on its line by only
icon toggles as one row. The types, their order and names are read from the panel's own source,
never written here."""

import time

import test_header_hold as hold

NAME = "Selectability & Visibility"

TYPES = (
    "import inspect, re, bl_ui.space_view3d as _m\n"
    "_s = inspect.getsource(_m.VIEW3D_PT_object_type_visibility.draw_ex)\n"
    "result = [list(_t) for _t in re.findall("
    "r'\\(\\s*\"(\\w+)\",\\s*\"([^\"]+)\",\\s*\\'(\\w+)\\'\\s*\\)', _s)]\n")

STATE = ("def _v3d():\n    return " + hold.V3D + "\n_v = _v3d()\n"
         "result = {_p: bool(getattr(_v, _p)) for _p in dir(_v)\n"
         "          if _p.startswith(('show_object_viewport_', 'show_object_select_'))}\n")


def _types(b):
    types = b.py(TYPES)
    assert len(types) == 16, types
    return types


def _open(b):
    hold.open_options(b, NAME)
    b.wait_until(lambda: _rows(b), timeout=6.0, what="the visibility rows")
    time.sleep(0.6)


def _rows(b):
    """The rows, top to bottom: (type's name, row view)."""
    rows = [v for v in b.views() if str(v.get("id", "")).startswith("icon_toggles:")]
    rows.sort(key=lambda v: v.frame[1])
    return [(v["id"].split(":", 1)[1], v) for v in rows]


def _toggles(b, row):
    return b.find(cls="SKToggleButton", inside=row, shown=False, refresh=False)


def _row(b, name):
    for n, v in _rows(b):
        if n == name:
            return v
    raise AssertionError("no row for %r: %r" % (name, [n for n, _ in _rows(b)]))


def _state(b):
    return b.py(STATE)


def _changed(before, after):
    return sorted(p for p in after if after[p] != before.get(p))


def _on_screen(b, view):
    """Scrolls the popover's rows until `view` shows whole (the last types are below its fold)."""
    for _ in range(12):
        now = [v for v in b.views() if v["a"] == view["a"]]
        if now and now[0].shown_fully:
            return now[0]
        x, y, w, h = b.one(text=NAME, cls="SKLabel").frame
        b.drag((x + w / 2.0, y + 420.0), (x + w / 2.0, y + 180.0), ms=300, settle=0.5)
    raise AssertionError("%r never showed whole" % (view,))


def test_one_row_a_type_in_blenders_order_each_with_its_pointer_and_eye(b):
    types = _types(b)
    _open(b)
    rows = _rows(b)
    names = [n for n, _ in rows]
    assert names == [t[1] for t in types], names
    assert len(set(names)) == len(names), names
    for name, row in rows:
        toggles = _toggles(b, row)
        assert [t.text for t in toggles] == ["%s, selectable" % name, "%s, visible" % name], \
            (name, toggles)
        assert all(t.get("v") in ("0", "1") for t in toggles), (name, toggles)
    # (Nothing of the panel left as switch rows: a type's name on a switch was the fault.)
    switches = [s.text for s in b.find(cls="SKSwitch", shown=False)]
    assert not set(switches) & set(names), switches
    assert b.find(text=NAME, cls="SKLabel"), "the popover's heading"
    print("SHOT", b.shot("vis_rows"))


def test_the_eye_changes_its_types_visibility_and_nothing_else(b):
    _open(b)
    for name, attr in (("Text", "font"), ("Light", "light")):
        eye = _on_screen(b, _toggles(b, _row(b, name))[1])
        before = _state(b)
        assert before["show_object_viewport_" + attr], before
        b.tap(eye, settle=0.5)
        b.wait_until(lambda: _changed(before, _state(b)), what="%s's eye" % name)
        assert _changed(before, _state(b)) == ["show_object_viewport_" + attr]
        eye = [t for t in _toggles(b, _row(b, name))][1]
        assert eye.get("v") == "0", eye


def test_the_pointer_changes_its_types_selectability_and_nothing_else(b):
    _open(b)
    pointer = _toggles(b, _row(b, "Text"))[0]
    before = _state(b)
    b.tap(pointer, settle=0.5)
    b.wait_until(lambda: _changed(before, _state(b)), what="Text's pointer")
    assert _changed(before, _state(b)) == ["show_object_select_font"]
    assert _toggles(b, _row(b, "Text"))[0].get("v") == "0"


INACTIVE = 64  # (SKPropertyStateInactive: dimmed, still editable, Blender's `active = False`.)


def _dimmed(view):
    return bool(int(view.get("ps") or 0) & INACTIVE)


def test_the_pointer_is_dimmed_while_its_type_is_hidden_and_still_answers(b):
    """Blender's `rowsub.active = getattr(view, attr_v)` greys the pointer while the type is
    hidden; it does not disable it: a click still changes selectability."""
    _open(b)
    pointer, eye = _toggles(b, _row(b, "Mesh"))
    assert not _dimmed(pointer) and not _dimmed(eye), (pointer, eye)
    b.tap(eye, settle=0.6)
    b.wait_until(lambda: _dimmed(_toggles(b, _row(b, "Mesh"))[0]), what="Mesh's pointer dimmed")
    pointer, eye = _toggles(b, _row(b, "Mesh"))
    assert not _dimmed(eye), eye
    assert pointer.get("en") is None, "a dimmed pointer must still answer: %r" % (pointer,)
    print("SHOT", b.shot("vis_mesh_hidden"))
    before = _state(b)
    b.tap(pointer, settle=0.6)
    b.wait_until(lambda: _changed(before, _state(b)), what="the dimmed pointer's tap")
    assert _changed(before, _state(b)) == ["show_object_select_mesh"]
    b.tap(_toggles(b, _row(b, "Mesh"))[1], settle=0.6)
    b.wait_until(lambda: not _dimmed(_toggles(b, _row(b, "Mesh"))[0]), what="Mesh's pointer back")


def test_the_toggles_are_44_points_and_none_cross(b):
    _open(b)
    faults = []
    areas = []
    for name, row in _rows(b):
        for t in _toggles(b, row):
            w, h = t.get("hs") or t.frame[2:]
            if w < 44.0 - 0.6 or h < 44.0 - 0.6:
                faults.append("%s: %.0f x %.0f pt" % (t.text, w, h))
            cx = t.frame[0] + t.frame[2] / 2.0
            cy = t.frame[1] + t.frame[3] / 2.0
            areas.append((t.text, cx - w / 2.0, cy - h / 2.0, cx + w / 2.0, cy + h / 2.0))
    for i, a in enumerate(areas):
        for c in areas[i + 1:]:
            if a[1] < c[3] - 0.6 and c[1] < a[3] - 0.6 and a[2] < c[4] - 0.6 and c[2] < a[4] - 0.6:
                faults.append("%s crosses %s" % (a[0], c[0]))
    assert not faults, faults[:8]
