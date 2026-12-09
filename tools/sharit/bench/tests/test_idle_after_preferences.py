# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""After Preferences opens and closes, the app goes idle again: nothing drawn while nothing
happens (`Documents/perf.log`'s draws/s, `GHOST_SystemIOS.mm` perf_flush)."""

import os
import re
import time

import test_preferences as tp


DRAWS = re.compile(r" mode=\w+ .* draws/s=([\d.]+) ")


def test_after_preferences_closes_nothing_draws_at_idle(b):
    """Preferences opened and closed, then nothing: from 2 s after Done, Blender draws nothing
    (draws/s 0 in every whole perf.log window). Before (12-04) it drew every turn for good
    (about 120 draws/s, 28 % cpu): opening Preferences moved the pointer off an editor edge, so the
    edges' glass bar was "animating" (`ED_screen_ios_edges_request_redraw`, `screen_edit.cc`), and
    with SHARiT's frame the edges are never drawn, which is where that flag was cleared
    (`ED_screen_draw_edges`, `screen_draw.cc`)."""
    tp._open(b)
    time.sleep(1.0)
    tp._close(b)
    time.sleep(2.0)
    since = _perf_size(b)
    time.sleep(12.0)
    with open(os.path.join(b.docs, "perf.log"), errors="replace") as f:
        f.seek(since)
        draws = [float(m.group(1)) for m in map(DRAWS.search, f.read().splitlines()) if m]
    assert len(draws) >= 2, draws
    assert all(d == 0.0 for d in draws[1:]), "after Preferences closed Blender drew %r a second" % (
        draws,)


def _perf_size(b):
    try:
        return os.path.getsize(os.path.join(b.docs, "perf.log"))
    except OSError:
        return 0
