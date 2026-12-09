"""Properties' tabs keep their place (Touch, the Layout workspace).

The user, 12-01: "I can click any of the icons ... and everything stays where the properties
editor, the icons stay where they're at until I hit scene. ... When I hit that one on the bar,
the whole UI jumps up and back down. And when I leave it, it jumps up and back down again. But
every single other one ... they all stay in place."

Wanted: a tap on a tab moves nothing that was on screen before it, in every frame of the change
and not only at its end. The icon bar (the tab rail) never moves. The strip of Scene's parts
(Render, Output, View Layer, Scene, World...) may appear and go; the editor's content may make
room for it once, and never moves and then returns.

Read by the app's frame recorder (`b.record_start`): each watched view's frame on screen in every
turn of the bench's 120 Hz timer, from just before the tap until the layout rests. Before and
after alone would not see the fault: the bar is in its place at both ends.

The tabs are the ones Blender offers for the factory file's cube (`buttons_context.cc`,
`ED_buttons_tabs_list`); Scene's parts are SHARiT's one rail button for Blender's Render, Output,
View Layer, Scene and World tabs (`sharit_touch_layout.mm`, `scene_tabs`)."""

import time

RAIL = "SKTabRail"
STRIP = "SHSceneStrip"
HOST = "SHPanelHost"


def _open_properties(b):
    if not b.find(cls="SKTabButton"):
        b.tap(b.one(text="Properties", cls="SKToggleButton"))
    b.wait_for(cls="SKTabButton")
    time.sleep(0.6)


def _tabs(b):
    """The rail's tab names, top to bottom."""
    tabs = sorted(b.find(cls="SKTabButton"), key=lambda v: v.frame[1])
    return [v.text for v in tabs if v.text]


def _strip_parts(b):
    strips = b.find(cls=STRIP)
    if not strips:
        return []
    parts = [v for v in b.find(inside=strips[0]) if v.text and v.frame[2] > 0]
    names, seen = [], set()
    for v in sorted(parts, key=lambda v: v.frame[0]):
        if v.text not in seen:
            seen.add(v.text)
            names.append(v.text)
    return names


def _tap_recorded(b, view, ms=1600):
    """A tap on `view` with every frame from just before it until `ms` later: the samples."""
    rail = b.one(cls=RAIL)
    b.record_start([RAIL, STRIP, HOST], ms=ms)
    b.tap(view, settle=0.1)
    samples = b.record_result()
    return rail, samples


def _of(views, cls, rail=None):
    out = [v for v in views if v["c"] == cls]
    if cls == HOST and rail is not None:
        # Properties' own content: the host just right of the rail.
        out = [v for v in out if v["f"][0] >= rail.frame[0] + rail.frame[2] - 1.0]
    return out


def _check(samples, rail, what):
    """The rail in one place in every sample; the content's top never moves and returns."""
    rail_frames = []
    host_tops = []
    for ms, views in samples:
        rails = _of(views, RAIL)
        assert len(rails) == 1, "%s: %d tab rails %d ms after the recording began" % (
            what, len(rails), ms)
        rail_frames.append((ms, rails[0]["f"]))
        hosts = _of(views, HOST, rail)
        if hosts:
            host_tops.append((ms, min(h["f"][1] for h in hosts)))
    first = rail_frames[0][1]
    moved = [(ms, f) for ms, f in rail_frames if any(abs(f[i] - first[i]) > 0.5 for i in range(4))]
    assert not moved, "%s: the icon bar moved: at %s before the tap, then %s" % (
        what, first, ", ".join("%s at %d ms" % (f, ms) for ms, f in moved[:6]))
    # The content's top: it may go one way (room for the strip, or the room given back), never
    # there and back.
    tops = []
    for ms, top in host_tops:
        if not tops or abs(top - tops[-1][1]) > 0.5:
            tops.append((ms, top))
    directions = set()
    for (_, a), (_, c) in zip(tops, tops[1:]):
        directions.add(1 if c > a else -1)
    assert len(directions) <= 1, "%s: the content moved and came back: its top was %s" % (
        what, ", ".join("%.1f at %d ms" % (top, ms) for ms, top in tops[:10]))
    return first


def test_the_recorder_sees_a_view_that_moves(b):
    """The recorder itself: the dock's opening is seen as frames (else a pass below means
    nothing)."""
    b.reset()
    if b.find(cls="SKTabButton"):
        b.tap(b.one(text="Properties", cls="SKToggleButton"))
        time.sleep(0.8)
    b.record_start([RAIL, HOST], ms=1500)
    b.tap(b.one(text="Properties", cls="SKToggleButton"), settle=0.1)
    samples = b.record_result()
    assert not _of(samples[0][1], RAIL), "the rail showed before the dock was opened"
    assert _of(samples[-1][1], RAIL), "no rail after the dock was opened"
    assert len(samples) >= 2


def test_every_tab_keeps_the_bar_in_place(b):
    """Each tab in turn, top to bottom and back to the first: into Scene and out of it are two
    of the steps."""
    b.reset()
    _open_properties(b)
    names = _tabs(b)
    assert "Scene" in names and len(names) >= 5, names
    place = None
    for name in names + [names[0]]:
        rail, samples = _tap_recorded(b, b.one(text=name, cls="SKTabButton"))
        now = _check(samples, rail, "a tap on %s" % name)
        assert place is None or all(abs(now[i] - place[i]) <= 0.5 for i in range(4)), (
            "the icon bar is at %s after %s, %s before" % (now, name, place))
        place = now


def test_into_scene_and_out_from_every_other_tab(b):
    b.reset()
    _open_properties(b)
    names = [n for n in _tabs(b) if n != "Scene"]
    for name in names:
        b.tap(b.one(text=name, cls="SKTabButton"))
        time.sleep(0.5)
        rail, samples = _tap_recorded(b, b.one(text="Scene", cls="SKTabButton"))
        _check(samples, rail, "Scene after %s" % name)
        assert b.find(cls=STRIP), "no strip of Scene's parts"
        rail, samples = _tap_recorded(b, b.one(text=name, cls="SKTabButton"))
        _check(samples, rail, "%s after Scene" % name)
        assert not b.find(cls=STRIP), "the strip of Scene's parts stays on %s" % name


def test_between_scenes_parts_nothing_moves(b):
    b.reset()
    _open_properties(b)
    b.tap(b.one(text="Scene", cls="SKTabButton"))
    b.wait_for(cls=STRIP)
    time.sleep(0.5)
    parts = _strip_parts(b)
    assert len(parts) >= 4, parts
    strip_place = None
    for part in parts + [parts[0]]:
        strip = b.one(cls=STRIP)
        target = [v for v in b.find(inside=strip, text=part) if v.frame[2] > 0][0]
        rail, samples = _tap_recorded(b, target)
        _check(samples, rail, "Scene's part %s" % part)
        for ms, views in samples:
            strips = _of(views, STRIP)
            assert len(strips) == 1, "%d strips %d ms after the tap on %s" % (len(strips), ms, part)
            f = strips[0]["f"]
            assert strip_place is None or all(abs(f[i] - strip_place[i]) <= 0.5 for i in range(4)), (
                "the strip moved on %s: %s, then %s at %d ms" % (part, strip_place, f, ms))
            strip_place = f
        # The content's top does not move at all between parts.
        tops = set(round(min(h["f"][1] for h in _of(views, HOST, rail)), 0)
                   for ms, views in samples if _of(views, HOST, rail))
        assert len(tops) <= 1, "the content's top moved between Scene's parts: %s" % sorted(tops)
