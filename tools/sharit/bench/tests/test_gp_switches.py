# SPDX-FileCopyrightText: 2026 -=S=-
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The -=S=- speed paths' switches (`BLI_sharit_switch.hh`, the Grease Pencil rebuild, 12-10):
every speed path asks its switch and takes Blender's own path when it is off, so the tests compare
the two. From Python, `_sharit_frame.gp_switch(name)` reads a switch (None: its call site's
default), `gp_switch(name, True / False)` sets it and `gp_switch(name, None)` gives it back to its
default; each call returns the switch as it was before."""

SWITCH = "import _sharit_frame as _f\n"


def test_gp_switch_sets_reads_and_resets(b):
    result = b.py(SWITCH + r'''
_n = "gp_test_switch_a"
_seen = [_f.gp_switch(_n)]
_seen.append(_f.gp_switch(_n, True))
_seen.append(_f.gp_switch(_n))
_seen.append(_f.gp_switch(_n, False))
_seen.append(_f.gp_switch(_n))
_seen.append(_f.gp_switch(_n, 1))
_seen.append(_f.gp_switch(_n, 0))
_seen.append(_f.gp_switch(_n, None))
_seen.append(_f.gp_switch(_n))
result = _seen
''')
    # Unset, (set on) was unset, on, (set off) was on, off, (1) was off, (0) was on,
    # (reset) was off, unset again.
    assert result == [None, None, True, True, False, False, True, False, None], result


def test_gp_switches_are_separate_and_last_between_scripts(b):
    b.py(SWITCH + r'''
_f.gp_switch("gp_test_switch_b", True)
_f.gp_switch("gp_test_switch_c", False)
result = None
''')
    try:
        # A later script (another turn of the app's loop) sees what the first one set, each name
        # its own; a name never set is at its default.
        result = b.py(SWITCH + r'''
result = [_f.gp_switch("gp_test_switch_b"), _f.gp_switch("gp_test_switch_c"),
          _f.gp_switch("gp_test_switch_never_set")]
''')
        assert result == [True, False, None], result
        bad = b.py(SWITCH + r'''
_errors = []
for _args in ((), ("",), (3,), ("gp_test_switch_b", True, 1)):
    try:
        _f.gp_switch(*_args)
        _errors.append(None)
    except (TypeError, ValueError) as _e:
        _errors.append(type(_e).__name__)
result = [_errors, _f.gp_switch("gp_test_switch_b")]
''')
        assert bad == [["TypeError", "ValueError", "TypeError", "TypeError"], True], bad
    finally:
        after = b.py(SWITCH + r'''
_f.gp_switch("gp_test_switch_b", None)
_f.gp_switch("gp_test_switch_c", None)
result = [_f.gp_switch("gp_test_switch_b"), _f.gp_switch("gp_test_switch_c")]
''')
    assert after == [None, None], after


def test_gp_counters_count_note_and_reset(b):
    result = b.py(SWITCH + r'''
_f.gp_counters("gp_test_count.", reset=True)
_f.gp_counter_add("gp_test_count.left")
_f.gp_counter_add("gp_test_count.left", 2)
_f.gp_counter_add("gp_test_count.ran", 5)
_f.gp_counter_add("gp_test_count.why", 0, "a plain world")
_f.gp_counter_add("gp_test_other.left")
_seen = [_f.gp_counters("gp_test_count."), _f.gp_counters("gp_test_count.", True),
         _f.gp_counters("gp_test_count."), _f.gp_counters(prefix="gp_test_other.", reset=True),
         _f.gp_counters("gp_test_other.")]
result = _seen
''')
    assert result[0] == {"gp_test_count.left": 3, "gp_test_count.ran": 5,
                         "gp_test_count.why": "a plain world"}, result
    # Reset returns what it clears; then they are gone; other names are separate.
    assert result[1] == result[0], result
    assert result[2] == {}, result
    assert result[3] == {"gp_test_other.left": 1}, result
    assert result[4] == {}, result
