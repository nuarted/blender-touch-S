# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Touch's default startup as the user set theirs up (12-07): "One, I have the navigation turned off
for the gizmos, so I don't want to see navigation. And two, I have the puck minimized small and
spaced a little beside the undo and redo ... I want it to start minimized so it doesn't take up
screen space. And ... turn off ... under viewport overlays ... text ... for default startup."

- Blender's factory startup in Touch: every 3D view of every workspace with Viewport Gizmos >
  Navigate and Viewport Overlays > Text Info, 3D Cursor and Origins off (12-07: "turn off the 3D
  cursor ... and turn off origins as well ... keep them off when we start it up";
  `wm_ios_native_ui.cc`, `touch_gizmo_pending`);
  a file of the person's own keeps its own.
- Every launch: the puck as its dot at the bottom left, the standard gap right of the tool column
  (the Undo and Redo group's column) and above the window's bottom (-=S=- interface, 12-09:
  decision 44 amended, "the puck is there, but it's minimized"; `sharit_touch_layout.mm`,
  `sk_placePuckHome`), unless the person dragged it elsewhere; a tap opens it (the stick and
  L1/L2 above it).
"""

import time

import test_hidden_by_default as hb  # noqa: E402
import test_puck_stick as ps

VIEWS = ("result = {}\n"
         "for _sc in bpy.data.screens:\n"
         "    for _a in _sc.areas:\n"
         "        if _a.type == 'VIEW_3D':\n"
         "            _sp = _a.spaces.active\n"
         "            result.setdefault(_sc.name, []).append(\n"
         "                [_sp.show_gizmo_navigate, _sp.overlay.show_text,\n"
         "                 _sp.overlay.show_cursor, _sp.overlay.show_object_origins])\n")


def test_a_fresh_start_has_no_navigate_gizmo_text_info_cursor_nor_origins(b):
    """Blender's factory startup in Touch: Layout's and Sculpting's 3D views (every workspace's)
    show no navigation gizmo, no text info, no 3D cursor and no origins."""
    b.reset()
    b.wait_until(lambda: all(v == [False] * 4 for vs in b.py(VIEWS).values() for v in vs),
                 timeout=5.0,
                 what="Navigate, Text Info, 3D Cursor and Origins off everywhere (%r)" % b.py(VIEWS))
    views = b.py(VIEWS)
    for name in ("Layout", "Sculpting"):
        assert views.get(name), "no 3D view in %s: %r" % (name, views)


def _mid(r):
    return r[0] + r[2] / 2.0, r[1] + r[3] / 2.0


def test_a_launch_starts_the_puck_as_its_dot_beside_undo(b):
    """Quit and launched again: the puck is its dot, a small gap right of the column of Undo and
    Redo and above the window's bottom; a tap opens it, with the stick and L1/L2 above."""
    # (A place a person dragged the dot to is kept and wins at launch, by design: the puck tests
    # that drag it leave one on the copy, so it is forgotten first, as on a new iPad.)
    hb._forget_place(b)
    b.quit()
    b.launch()
    b.reset()

    def placed():
        c = ps._controls(b)
        dot, undo = c["group"], c["undo"]
        gap = dot[0] - (undo[0] + undo[2])
        below = window[1] + window[3] - (dot[1] + dot[3])
        return c["collapsed"] and 4.0 <= gap <= 20.0 and 4.0 <= below <= 40.0
    window = b.one(cls="SHTouchLayoutView")["f"]
    b.wait_until(placed, timeout=8.0, what="the dot at the bottom left, right of the column (%r)"
                 % ps._controls(b))
    c = ps._controls(b)
    assert c["group"][2] <= 32.0, "not the dot: %r" % c["group"]
    # Shown (the Mac bench's keyboard hides it), tapped: open, the stick and L1/L2 above.
    ps._request(b, "show")
    time.sleep(0.6)
    b.tap(_mid(ps._controls(b)["group"]), settle=0.8)
    b.wait_until(lambda: ps._controls(b)["shown"], timeout=5.0, what="the puck opened by a tap")
    assert b.find(text="L1", cls="UILabel") and b.find(text="L2", cls="UILabel")
    ps._request(b, "hide")
