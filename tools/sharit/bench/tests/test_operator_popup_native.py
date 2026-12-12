# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""An operator's own popup (`invoke_popup`) is Touch's native popover of its rows (the master's
order, 12-08: the reader for popovers and invoke_popup).

`invoke_popup` shows the layout an operator's `draw()` makes, with no OK or Cancel: add-ons use it
for tool options and pickers of their own. It was Blender's drawn popup. Now, when everything in it
can be a row (the popover reader's rules, `popover_set_from_block` in `sharit_popups.mm`), it is
the kit's popover: a setting of a data-block is its control, an operator's button is a row that
runs the same operator with the button's own settings.

The test's own operator draws the scene's Simplify (`scene.render.use_simplify`) and a button of a
second operator with a setting of its own. Simplify's switch is tapped and the scene's changes;
the button's row is tapped and the second operator runs once, with its setting."""

import time

OPERATORS = '''
class SHARIT_OT_test_popup_run(bpy.types.Operator):
    bl_idname = "sharit_test.popup_run"
    bl_label = "Bench Run"
    amount: bpy.props.IntProperty(default=1)

    def execute(self, context):
        context.scene["sharit_popup_runs"] = context.scene.get("sharit_popup_runs", 0) + self.amount
        return {'FINISHED'}

class SHARIT_OT_test_popup(bpy.types.Operator):
    bl_idname = "sharit_test.popup"
    bl_label = "Bench Popup"

    def invoke(self, context, event):
        return context.window_manager.invoke_popup(self, width=300)

    def draw(self, context):
        col = self.layout.column()
        col.prop(context.scene.render, "use_simplify", text="Simplify")
        col.prop(context.scene.render, "use_border", text="Whole Frame", invert_checkbox=True)
        col.operator("sharit_test.popup_run", text="Add Three").amount = 3

    def execute(self, context):
        return {'FINISHED'}

class SHARIT_PT_test_popover(bpy.types.Panel):
    bl_label = "Bench Popover"
    bl_space_type = 'VIEW_3D'
    bl_region_type = 'HEADER'

    def draw(self, context):
        col = self.layout.column()
        col.prop(context.scene.render, "use_border", text="Whole Frame", invert_checkbox=True)
        col.template_ID(context.scene, "camera", text="Camera")

for _c in (SHARIT_OT_test_popup_run, SHARIT_OT_test_popup, SHARIT_PT_test_popover):
    if not hasattr(bpy.types, _c.__name__):
        bpy.utils.register_class(_c)
bpy.context.scene["sharit_popup_runs"] = 0
bpy.context.scene.render.use_simplify = False
bpy.context.scene.render.use_border = False
result = 1
'''

OPEN = '''
_a = max((a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'),
         key=lambda a: a.width * a.height)
_r = next(r for r in _a.regions if r.type == 'WINDOW')
with bpy.context.temp_override(window=bpy.context.window, area=_a, region=_r):
    bpy.ops.sharit_test.popup('INVOKE_DEFAULT')
result = 1
'''

POPOVER = OPEN.replace("bpy.ops.sharit_test.popup('INVOKE_DEFAULT')",
                       "bpy.ops.wm.call_panel(name='SHARIT_PT_test_popover', keep_open=True)")
BORDER = "result = bpy.context.scene.render.use_border"
RUNS = "result = bpy.context.scene.get('sharit_popup_runs', 0)"
SIMPLIFY = "result = bpy.context.scene.render.use_simplify"
CLEAN = '''
for _n in ("SHARIT_OT_test_popup", "SHARIT_OT_test_popup_run", "SHARIT_PT_test_popover"):
    if hasattr(bpy.types, _n):
        bpy.utils.unregister_class(getattr(bpy.types, _n))
bpy.context.scene.render.use_simplify = False
bpy.context.scene.render.use_border = False
if "sharit_popup_runs" in bpy.context.scene:
    del bpy.context.scene["sharit_popup_runs"]
result = 1
'''


def test_an_operators_own_popup_is_the_native_popover_of_its_rows(b):
    b.py(OPERATORS)
    try:
        b.py(OPEN)
        box = b.wait_for(cls="SKPopoverContainer")
        switch = b.wait_for(text="Simplify", cls="SKSwitch", inside=box)
        b.tap(switch)
        b.wait_until(lambda: b.py(SIMPLIFY) is True, timeout=5.0,
                     what="Simplify's switch setting the scene's")
        # `invert_checkbox=True` (the layout reader's): on while use_border is off.
        whole = b.wait_for(text="Whole Frame", cls="SKSwitch",
                           inside=b.first(cls="SKPopoverContainer"))
        assert whole.get("v") in ("1", "On", "on", True), "Whole Frame not on: %r" % whole.get("v")
        b.tap(whole, settle=0.6)
        b.wait_until(lambda: b.py(BORDER) is True, timeout=5.0,
                     what="the inverted switch setting use_border")
        row = b.wait_for(text="Add Three", inside=b.first(cls="SKPopoverContainer"))
        b.tap(row)
        b.wait_until(lambda: b.py(RUNS) == 3, timeout=5.0,
                     what="the button's row running its operator with amount 3 (runs %r)"
                     % b.py(RUNS))
        time.sleep(0.5)
        assert b.py(RUNS) == 3, b.py(RUNS)
    finally:
        b.py(CLEAN)


def test_an_add_ons_popover_panel_is_read_into_the_native_popover(b):
    """An add-on's panel shown as a popover (`layout.popover`, here `wm.call_panel`) with no
    description of its own: read by the layout reader, an inverted checkbox and a data-block
    picker (`template_ID`) among its rows."""
    b.py(OPERATORS)
    try:
        b.py(POPOVER)
        box = b.wait_for(cls="SKPopoverContainer")
        whole = b.wait_for(text="Whole Frame", cls="SKSwitch", inside=box)
        assert whole.get("v") in ("1", "On", "on", True), "Whole Frame not on: %r" % whole.get("v")
        camera = b.py("result = bpy.context.scene.camera.name if bpy.context.scene.camera else ''")
        if camera:
            b.wait_for(text=camera, inside=box)
        b.tap(whole, settle=0.6)
        b.wait_until(lambda: b.py(BORDER) is True, timeout=5.0,
                     what="the inverted switch setting use_border")
    finally:
        b.py(CLEAN)
