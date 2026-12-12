# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""An add-on's question drawn with a setting of some data-block is Touch's native sheet (the
master's order, 12-08: which add-on popups are still Blender-drawn, and the reader for them).

Fast64 asks "Update Color Management" with `invoke_props_dialog`, its `draw()` a few lines of text
and `scene.fast64.settings.dont_ask_color_management` ("Don't ask again"): no setting of the
operator's own. Touch's settings sheet (`sharit_popups.mm`, `present_settings`) took only a dialog
made of the operator's own settings, so this one was Blender's dialog. Now another data-block's
setting is a row by its path from that data-block, in the dialog's order.

The test's own operator asks the same way: a line of text and the scene's Simplify
(`scene.render.use_simplify`), no setting of its own. The sheet comes up; Simplify's switch sets
the scene's; OK runs the operator once. The sheet is read and answered through the app's own
steps (`settings:read`, `settings:set:`, `settings:ok`), as the Import and Save sheets' tests do:
the sheet's window is outside the views the bench lists."""

import test_core as core

OPERATOR = '''
class SHARIT_OT_test_dialog(bpy.types.Operator):
    bl_idname = "sharit_test.dialog"
    bl_label = "Bench Question"

    def invoke(self, context, event):
        return context.window_manager.invoke_props_dialog(self, width=400)

    def draw(self, context):
        col = self.layout.column()
        col.label(text="A question from an add-on.", icon='INFO')
        col.prop(context.scene.render, "use_simplify", text="Simplify")

    def execute(self, context):
        context.scene["sharit_dialog_runs"] = context.scene.get("sharit_dialog_runs", 0) + 1
        return {'FINISHED'}

if not hasattr(bpy.types, "SHARIT_OT_test_dialog"):
    bpy.utils.register_class(SHARIT_OT_test_dialog)
bpy.context.scene["sharit_dialog_runs"] = 0
bpy.context.scene.render.use_simplify = False
result = 1
'''

ASK = '''
_a = max((a for a in bpy.context.window.screen.areas if a.type == 'VIEW_3D'),
         key=lambda a: a.width * a.height)
_r = next(r for r in _a.regions if r.type == 'WINDOW')
with bpy.context.temp_override(window=bpy.context.window, area=_a, region=_r):
    bpy.ops.sharit_test.dialog('INVOKE_DEFAULT')
result = 1
'''

RUNS = "result = bpy.context.scene.get('sharit_dialog_runs', 0)"
SIMPLIFY = "result = bpy.context.scene.render.use_simplify"
UNREGISTER = '''
if hasattr(bpy.types, "SHARIT_OT_test_dialog"):
    bpy.utils.unregister_class(bpy.types.SHARIT_OT_test_dialog)
bpy.context.scene.render.use_simplify = False
result = 1
'''


def _sheet(b):
    return core._header_step(b, "settings:read")


def test_an_add_ons_question_with_a_data_blocks_setting_is_the_native_sheet(b):
    b.py(OPERATOR)
    try:
        b.py(ASK)
        b.wait_until(lambda: "Bench Question" in _sheet(b), timeout=6.0,
                     what="the native sheet for the add-on's question")
        assert not b.blender_drawn() or not any(r.get("popup") for r in b.blender_drawn()), \
            "Blender's own dialog shows"
        # (The sheet's window is outside the views the bench lists: its Simplify row is set as a
        # finger sets it through the app's own step, as the Import and Save sheets' tests do.)
        answer = core._header_step(b, "settings:set:use_simplify:1")
        assert answer == "set", "the sheet's Simplify row: %r" % answer
        b.wait_until(lambda: b.py(SIMPLIFY) is True, timeout=5.0,
                     what="the sheet's Simplify setting the scene's")
        assert core._header_step(b, "settings:ok") == "pressed"
        b.wait_until(lambda: b.py(RUNS) == 1, timeout=5.0, what="OK running the operator")
    finally:
        if "Bench Question" in _sheet(b):
            core._header_step(b, "settings:cancel")
        b.py(UNREGISTER)
