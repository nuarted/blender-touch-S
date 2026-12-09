# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""The Timeline in Layout's drawer, by touch: the transport buttons, Play and stop, the frame and
range fields, a scrub on the frame strip, and the keyframe jumps."""

import re
import time

import workspace_steps as steps

FRAME = "result = bpy.context.scene.frame_current"
PLAYING = "result = bool(bpy.context.screen.is_animation_playing)"


def _timeline(b, keys=()):
    """Layout with its drawer (the Timeline) open; `keys`: frames with a location keyframe on
    the cube."""
    steps.switch_workspace(b, "Layout")
    if keys:
        b.py("_o = bpy.data.objects['Cube']\n"
             "for _f in %r:\n"
             "    _o.location.x = _f / 10.0\n"
             "    _o.keyframe_insert('location', frame=_f)\n"
             "bpy.context.scene.frame_set(1)\n"
             "bpy.ops.ed.undo_push(message='keys')" % (list(keys),))
    if not b.find(ident="drawer.bar"):
        b.tap(b.one(text="Drawer", cls="SKToggleButton"))
    b.wait_for(ident="drawer.bar")
    assert b.one(ident="drawer.bar.name").text == "Timeline"
    return b.wait_for(ident="header:transport")


def _press(b, label):
    b.tap(b.one(text=label, inside=b.one(ident="header:transport")))


def _frame_is(b, want, what):
    b.wait_until(lambda: b.py(FRAME) == want, what="%s: frame %d (it is %r)" % (what, want, b.py(FRAME)))


def test_jump_to_end_and_to_start(b):
    _timeline(b)
    _press(b, "Jump to End")
    _frame_is(b, 250, "Jump to End")
    _press(b, "Jump to Start")
    _frame_is(b, 1, "Jump to Start")


def test_the_time_jump_buttons_are_named_for_what_they_do(b):
    """Blender's screen.time_jump ("Jump Time by Delta") moves by the scene's Jump Delta, one
    second by default (24 frames here), not one frame: its two buttons are Jump Back and Jump
    Forward, never "Previous Frame" / "Next Frame"."""
    _timeline(b)
    transport = b.one(ident="header:transport")
    assert not b.find(text="Next Frame", inside=transport)
    assert not b.find(text="Previous Frame", inside=transport)
    step = b.py("_s = bpy.context.scene\n"
                "result = round(_s.time_jump_delta * (_s.render.fps / _s.render.fps_base)"
                " if _s.time_jump_unit == 'SECOND' else _s.time_jump_delta)")
    _press(b, "Jump Forward")
    _frame_is(b, 1 + step, "Jump Forward")
    _press(b, "Jump Back")
    _frame_is(b, 1, "Jump Back")


def test_play_runs_and_a_second_tap_stops_it(b):
    _timeline(b)
    _press(b, "Play")
    b.wait_until(lambda: b.py(PLAYING), what="playback running")
    b.wait_until(lambda: b.py(FRAME) > 5, timeout=10.0, what="frames going by")
    # The button under the finger now stops the playback (Blender's play button toggles).
    transport = b.one(ident="header:transport")
    pause = b.find(contains="Pause", inside=transport)
    b.tap(pause[0] if pause else b.one(text="Play", inside=transport))
    b.wait_until(lambda: not b.py(PLAYING), what="playback stopped")
    stopped = b.py(FRAME)
    time.sleep(0.6)
    assert b.py(FRAME) == stopped, "the frame moved on after the stop"


def test_play_reversed_runs_backwards(b):
    _timeline(b)
    b.py("bpy.context.scene.frame_set(200)")
    _press(b, "Play Reversed")
    b.wait_until(lambda: b.py(PLAYING), what="playback running")
    b.wait_until(lambda: b.py(FRAME) < 195, timeout=10.0, what="frames going backwards")
    b.py("bpy.ops.screen.animation_cancel(restore_frame=False)")


def test_the_frame_field_takes_a_number(b):
    _timeline(b)
    frames = b.one(ident="header:frame")
    field = b.first(cls="SKNumberField", inside=frames)
    b.type_number(field, "42")
    _frame_is(b, 42, "the frame field")


def test_the_end_field_takes_a_number(b):
    _timeline(b)
    b.type_number(b.one(text="End", cls="SKNumberField"), "120")
    b.wait_until(lambda: b.py("result = bpy.context.scene.frame_end") == 120, what="End 120")
    _press(b, "Jump to End")
    _frame_is(b, 120, "Jump to End after End 120")


def test_a_drag_on_the_frame_strip_scrubs(b):
    _timeline(b)
    strip = b.one(cls="SHFrameStripView")
    x, y, w, h = strip.visible
    cy = y + h / 2.0
    b.drag((x + 0.05 * w, cy), (x + 0.5 * w, cy), ms=600)
    mid = b.py(FRAME)
    assert 60 <= mid <= 190, "a drag to the strip's middle gave frame %r" % mid
    b.drag((x + 0.5 * w, cy), (x + 0.25 * w, cy), ms=600)
    back = b.py(FRAME)
    assert 1 <= back < mid, "a drag back to the left gave frame %r (was %r)" % (back, mid)
    assert not b.py(PLAYING)


def test_a_tap_on_the_frame_strip_sets_that_frame(b):
    """A tap three quarters along the strip sets a frame there (Blender's view spans about the
    scene's range), and a tap near the start a frame near the start."""
    _timeline(b)
    x, y, w, h = b.one(cls="SHFrameStripView").visible
    b.tap((x + 0.75 * w, y + h / 2.0))
    b.wait_until(lambda: 150 <= b.py(FRAME) <= 230, what="a frame three quarters along (%r)" % b.py(FRAME))
    b.tap((x + 0.1 * w, y + h / 2.0))
    b.wait_until(lambda: 1 <= b.py(FRAME) <= 45, what="a frame near the start (%r)" % b.py(FRAME))


def test_the_keyframe_jumps_go_to_the_keys(b):
    _timeline(b, keys=(10, 40))
    _press(b, "Next Keyframe")
    _frame_is(b, 10, "Next Keyframe")
    _press(b, "Next Keyframe")
    _frame_is(b, 40, "Next Keyframe again")
    _press(b, "Previous Keyframe")
    _frame_is(b, 10, "Previous Keyframe")


def test_auto_keying_switches_on_and_off(b):
    _timeline(b)
    key = "result = bpy.context.scene.tool_settings.use_keyframe_insert_auto"
    assert b.py(key) is False
    b.tap(b.one(text="Auto Keying", cls="SKToggleButton"))
    b.wait_until(lambda: b.py(key) is True, what="Auto Keying on")
    b.tap(b.one(text="Auto Keying", cls="SKToggleButton"))
    b.wait_until(lambda: b.py(key) is False, what="Auto Keying off")


_INTERNAL = re.compile(r"^[A-Z]+_[A-Z]{2}_|^[a-z_]+\.[a-z_.]+$")


def test_the_header_controls_say_what_they_are(b):
    """VoiceOver reads a control's label: none in the Timeline's header may be an internal name
    (a panel's id such as TIME_PT_keyframing, or a property path such as scene.frame_current)."""
    _timeline(b)
    bar = b.one(ident="drawer.bar")
    bad = [v.text for v in b.find(cls="SK*", inside=bar) if _INTERNAL.search(v.get("l") or "")]
    assert not bad, "internal names as labels: %s" % bad

