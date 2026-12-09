# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Each pie opens where it was last used (the user, 12-07: "the pie menus ... always start at the
same one ... I want the pie menu to start at whatever the last one you were using was ... that's
for sculpting too ... when I reopen the pie menu, it starts me exactly where I last was").

The pies (`GHOST_NativeUIIOS.mm`, `GHOSTPieStore`): each keeps its palettes and the one showing
in its own file (`ios_sculpt_pie.json`, `ios_model_pie.json`); a tap on the centre steps to the
next palette (`test_bench_pie_reset.py`). The modeling pie still follows a select mode changed
outside it (`test_pie.in_edit_mode_the_pie_opens_on_the_select_modes_palette`)."""

import time

import sculpt_steps as s
import test_pie as pie


def _title(b):
    return pie._centre(b).text


def _step_to(b, where, wanted):
    """Opens the pie and taps its centre until `wanted(title)`; returns the title."""
    pie._open_by_squeeze(b, where)
    for _ in range(8):
        title = _title(b)
        if wanted(title):
            return title
        b.tap(pie._centre(b), settle=0.4)
    raise AssertionError("no palette wanted among the pie's (last %r)" % _title(b))


def _reopened_title(b, where):
    pie._open_by_squeeze(b, where)
    title = _title(b)
    b.pencil_squeeze(where, phases=(0, 2))
    b.wait_gone(cls=pie.PIE)
    return title


def test_each_pie_opens_where_it_was_last_used_and_after_a_relaunch(b):
    # Sculpt: its second palette, an entry picked there, then reopened.
    where = pie._scene(b, s.TOUCH)
    pie._open_by_squeeze(b, where)
    first = _title(b)
    b.pencil_squeeze(where, phases=(0, 2))
    b.wait_gone(cls=pie.PIE)
    second = _step_to(b, where, lambda t: t != first)
    b.tap(pie._elements(b)[0][1], settle=0.6)
    b.wait_gone(cls=pie.PIE)
    assert _reopened_title(b, where) == second, "Sculpt's pie did not open on %r" % second

    # Edit Mesh: a palette that is no select mode's (Mesh, Transform...), closed there.
    b.py("bpy.ops.object.mode_set(mode='OBJECT')\n")
    edit_where = pie._edit_mode(b, "VERT")
    other = _step_to(b, edit_where, lambda t: t not in ("Vertex", "Edge", "Face"))
    b.pencil_squeeze(edit_where, phases=(0, 2))
    b.wait_gone(cls=pie.PIE)
    assert _reopened_title(b, edit_where) == other, "Edit Mesh's pie did not open on %r" % other

    # Each its own: back in Sculpt Mode, Sculpt's pie is still on its second palette.
    b.py("bpy.ops.object.mode_set(mode='SCULPT')\n")
    time.sleep(0.4)
    assert _reopened_title(b, where) == second, "Sculpt's pie took Edit Mesh's place"

    # After a relaunch (the pies kept: `reset(pie=False)`).
    b.quit()
    b.launch()
    b.reset(pie=False)
    where = pie._scene(b, s.TOUCH)
    assert _reopened_title(b, where) == second, "Sculpt's pie forgot after a relaunch"
    b.py("bpy.ops.object.mode_set(mode='OBJECT')\n")
    edit_where = pie._edit_mode(b, "VERT")
    assert _reopened_title(b, edit_where) == other, "Edit Mesh's pie forgot after a relaunch"
    b.reset()  # (The pies as they come, for the next tests.)
