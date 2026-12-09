"""A drag on the header's Radius and Strength that rests before it moves (Touch, Sculpt Mode).

The morning of 12-01 on the iPad: in Sculpt Mode the first drag on Radius "didn't move". The
iPad's trace of a later first drag that did work shows the touch resting 224 ms before it moved
(`radius_trace_ipad_1201_2239_first_drag_worked.txt`: touch down 06.241, drag began 06.465). The
bench's drags began moving at once. These tests rest first: 0.25 s, 0.6 s and 1.2 s, by finger
and by Pencil, after the morning's steps (a Multires modifier added in Layout by touch,
subdivided, Sculpt Mode, a stroke, and then the field as the first thing touched).

What must happen, from the field's own rules:

- `SKScrubGestureRecognizer` (`intern/sharit_kit/SKNumberField.m`) has no rule of time: it
  begins when the touch has moved 6 points mostly sideways (3 for a pointer) and fails only on
  8 points mostly up or down, on a second touch, or when the touch is cancelled. How long the
  touch rested first is not looked at.
- A hold that would take the touch instead: the kit gives a control the system's hold menu
  (`UIContextMenuInteraction`, `SKControl.m`) only when it has a `contextMenuProvider`. The
  header's fields have none (`sharit_header.mm` sets none; the dock's rows do, in
  `sharit_panels.mm`). The hold of 0.3 s that selects several fields (`_hold`) is on
  `SKFieldStack`, which only the dock's panels build; the header's fields are in no stack.

So no rest length here belongs to another gesture: after every rest the drag must scrub, the
value in Blender must follow, and the field must show Blender's value.

During the rest the touch sends samples at its place, as a resting finger or Pencil does (the
bench's `drag(hold_ms=...)` sends none).

A drag to the right makes the value larger (Blender's slider: `numedit_but_SLI`,
`interface_handlers.cc`; the header's fields are sliders)."""

import time

import test_modifier_buttons as mb
import test_modifiers as tm

UNIFIED = ("_ts = bpy.context.tool_settings\n"
           "_u = getattr(_ts.sculpt, 'unified_paint_settings', None) or _ts.unified_paint_settings\n"
           "_b = _ts.sculpt.brush\n")
VALUE = {
    "Radius": UNIFIED + "result = _u.size if _b.use_unified_size else _b.size",
    "Strength": UNIFIED + "result = _u.strength if _b.use_unified_strength else _b.strength",
}
TRAVEL = 40.0   # points to the right, in 300 ms, as a person's short drag
SUBDIVISIONS = 5


def _the_mornings_steps(b):
    """Layout: Multires added by touch and subdivided; Sculpt Mode by the Mode button; one
    Pencil stroke on the surface. The header's fields are not touched."""
    b.reset()
    tm.open_modifiers_tab(b)
    tm.add_by_touch(b, "Generate", "Multiresolution")
    time.sleep(0.8)
    for _ in range(SUBDIVISIONS):
        b.tap(mb._button(b, "Multires", "Subdivide", "object.multires_subdivide"), settle=0.8)
    assert b.py("result = bpy.context.object.modifiers[0].total_levels") == SUBDIVISIONS
    b.tap(b.one(text="Mode", cls="SKButton"))
    b.tap(b.wait_for(text="Sculpt Mode", cls="SKOverlayRowCell"))
    b.wait_until(lambda: b.py("result = bpy.context.mode") == "SCULPT", what="Sculpt Mode")
    b.wait_for(timeout=10.0, text="Radius", cls="SKNumberField")
    time.sleep(1.5)
    cx, cy = b.view3d_point(0.4, 0.55)
    b.pencil_path([(cx - 60 + 12 * k, cy + (10 if k % 2 else -10)) for k in range(11)], ms=700)
    time.sleep(0.5)


def _header_field(b, name):
    fields = [v for v in b.find(text=name, cls="SKNumberField") if v.frame[1] < 100]
    assert len(fields) == 1, "%d header fields called %s" % (len(fields), name)
    return fields[0]


def _rest_then_drag(b, where, rest_ms, pencil):
    """A touch that rests at `where` for `rest_ms` (samples at its place all the while), then
    moves `TRAVEL` points to the right in 300 ms, rests a moment and lifts."""
    x, y = where
    p = (0.6,) if pencil else ()
    samples = [(0, 1, "b", x, y) + p]
    for t in range(16, rest_ms, 16):
        samples.append((t, 1, "m", x, y) + p)
    steps = 18
    for i in range(1, steps + 1):
        samples.append((rest_ms + int(300 * i / steps), 1, "m", x + TRAVEL * i / steps, y) + p)
    for t in range(16, 120, 16):
        samples.append((rest_ms + 300 + t, 1, "m", x + TRAVEL, y) + p)
    samples.append((rest_ms + 300 + 120, 1, "e", x + TRAVEL, y) + ((0.0,) if pencil else ()))
    b.touch(samples)
    time.sleep(0.6)


def _first_drag_after_a_rest(b, name, rest_ms, pencil):
    _the_mornings_steps(b)
    field = _header_field(b, name)
    before = b.py(VALUE[name])
    _rest_then_drag(b, field.center, rest_ms, pencil)
    after = b.py(VALUE[name])
    how = "%s, a %s resting %d ms, then %d pt to the right" % (
        name, "Pencil" if pencil else "finger", rest_ms, TRAVEL)
    assert not b.find(cls="SKNumberPad"), "%s: the number pad opened (the drag was read as a tap)" % how
    assert after > before, "%s: the first drag did nothing: %r before, %r after" % (how, before, after)
    shown = _header_field(b, name).get("v")
    assert shown, "%s: the field shows no value" % how
    number = float("".join(c for c in shown.split()[0] if c in "0123456789.-"))
    assert abs(number - after) <= max(0.01, abs(after) * 0.01), (
        "%s: the field shows %r, Blender holds %r" % (how, shown, after))


def _case(name, rest_ms, pencil):
    def test(b):
        _first_drag_after_a_rest(b, name, rest_ms, pencil)
    test.__name__ = "test_%s_first_drag_after_a_%d_ms_rest_by_%s" % (
        name.lower(), rest_ms, "pencil" if pencil else "finger")
    test.__doc__ = "%s, the first thing touched after the morning's steps: a %s rests %d ms, then drags." % (
        name, "Pencil" if pencil else "finger", rest_ms)
    return test


for _name in ("Radius", "Strength"):
    for _rest in (250, 600, 1200):
        for _pencil in (False, True):
            _t = _case(_name, _rest, _pencil)
            globals()[_t.__name__] = _t
del _name, _rest, _pencil, _t
