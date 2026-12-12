"""The frame's row of reports and a test's known start.

The product's rule (`sharit_touch_layout.mm`, "In place of the status bar"): Touch has no status
bar; the last report shows in a capsule while Blender's own banner would show it, and an error
stays until its capsule is tapped, so it does not go unread. That rule holds for a person. A test
is not a person who read the last test's error: `b.reset()` (the app's bench-only start state)
takes a showing report capsule away and clears what it would show, so every test starts with an
empty row and "a report showed" or "no report" in a test is about that test alone.

The error here is made as Blender makes one for the window (`WM_global_report`, the header
request's `status:report:` step): which tool reports it is not what is tested."""

import os
import time


def _status(b, step, timeout=10.0):
    """One step of the header request's status part: its answer."""
    answer = os.path.join(b.run, "touch_header.txt")
    b._remove(answer)
    b._write(os.path.join(b.docs, "touch_header_request"), "bench|" + step)
    b._wait_file(answer, timeout, "the answer to %r" % step)
    time.sleep(0.1)
    with open(answer) as f:
        line = f.read().strip().split("\n")[-1]
    return line.split(" " + step + ": ", 1)[-1]


def _row(b):
    """What the frame's row of reports says now ('' when it does not show)."""
    rows = b.find(text="Reports and progress")
    if not rows:
        return ""
    return " | ".join(v.text for v in b.find(inside=rows[0]) if v.text)


def _capsules(b):
    """The report capsules that show."""
    return b.find(ident="report")


def _error(b, text):
    assert _status(b, "status:report:ERROR:" + text) == "reported"
    b.wait_until(lambda: text in _row(b), what="the error %r on the row" % text)


def _session_reports(b):
    """The texts of the reports the Reports list would show (Blender's own list)."""
    return _status(b, "status:read")


def test_an_error_waits_for_a_tap(b):
    """The product's rule, which the reset must not change. Blender's banner for an error ends
    after ten seconds (`update_reports_display_invoke`, `info_ops.cc`: `ERROR_TIMEOUT` 10.0); the
    row is read after that: the error is still there, and goes when its capsule is tapped and the
    list that opens is closed."""
    b.reset()
    _error(b, "Bench: an error that waits")
    time.sleep(12.0)
    assert "Bench: an error that waits" in _row(b), "the unread error left by itself: %r" % _row(b)
    assert "an error waits unread" in _session_reports(b)
    b.tap(b.one(ident="report"))
    time.sleep(0.8)
    b.tap(b.view3d_point(0.5, 0.25))
    b.wait_until(lambda: not _row(b), what="the row empty after the error was read")
    b.reset()


def test_an_error_is_not_on_the_row_after_a_reset(b):
    b.reset()
    _error(b, "Bench: an error of the test before")
    b.reset()
    time.sleep(1.0)   # (the row is fed five times a second)
    assert not _row(b), "the test before's error is on the row after a reset: %r" % _row(b)
    assert not _capsules(b), "a report capsule shows after a reset"
    assert "no error waits" in _session_reports(b), _session_reports(b)
    # And it does not come back by itself.
    time.sleep(2.0)
    assert not _row(b), "the error came back: %r" % _row(b)


def test_a_new_error_after_a_reset_shows_as_one_report(b):
    b.reset()
    _error(b, "Bench: the first error")
    b.reset()
    _error(b, "Bench: the second error")
    assert len(_capsules(b)) == 1, "%d report capsules" % len(_capsules(b))
    assert "the first error" not in _row(b), _row(b)
    b.reset()


def test_the_same_error_again_after_a_reset_shows(b):
    """The same text as before the reset (a test run twice): it is a new error, it shows."""
    b.reset()
    _error(b, "Bench: the same error")
    b.reset()
    _error(b, "Bench: the same error")
    assert len(_capsules(b)) == 1, "%d report capsules" % len(_capsules(b))
    assert "an error waits unread" in _session_reports(b)
    b.reset()


def test_the_reports_list_is_empty_after_a_reset(b):
    """What the capsule's tap would list is cleared too: a later report's list does not show the
    test before's."""
    b.reset()
    _error(b, "Bench: an old error")
    b.reset()
    _error(b, "Bench: a new error")
    b.tap(b.one(ident="report"))
    time.sleep(0.8)
    texts = [v.text for v in b.views() if v.text and v.text.startswith("Bench: ")]
    b.tap(b.view3d_point(0.5, 0.25))
    time.sleep(0.6)
    assert any("a new error" in t for t in texts), texts
    assert not any("an old error" in t for t in texts), "the list shows the test before's: %r" % texts
    b.reset()


LONG = ("Bench: a report longer than the capsule's widest line, which must wrap onto a second "
        "line and never be cut at the end")


def test_a_long_report_wraps_and_is_never_cut(b):
    """(editors, 12-09; run 21's layout check found an error cut, '"drawing.xyz" can't be opened:
    its forma...') A report too long for the capsule's widest line wraps: no label of the row is
    cut, the capsule grows taller than a row and stays on screen."""
    b.reset()
    _error(b, "Bench: a short one")
    one_row = _capsules(b)[0].frame[3]
    _error(b, LONG)
    time.sleep(0.6)
    capsule = _capsules(b)[0]
    rows = b.find(text="Reports and progress")
    cut = [v for v in b.find(inside=rows[0]) if v.get("cut")]
    assert not cut, "cut in the report row: %r" % cut
    assert capsule.frame[3] > one_row + 8.0, "the capsule did not grow (%r, a row %r)" % (
        capsule.frame, one_row)
    assert capsule.reachable, "the grown capsule is covered or off screen: %r" % capsule
