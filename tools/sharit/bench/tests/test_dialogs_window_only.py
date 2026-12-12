# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""A confirmation asked with a window and no editor is answered (the master's order, 12-08;
found by audio: Files > open an add-on asks `Install "<name>"?` from the open-document event,
which has a window and no area or region).

Blender's `invoke_confirm` (`WM_operator_confirm_ex`) is Touch's native question
(`sharit_dialogs.mm`). The answer runs where the operator asked. Asked with no area or region,
the answer was dropped: neither OK nor Cancel ran, and the operator stayed waiting. Here the
test's own operator asks with only a window in its context (`context.temp_override` with no area
or region, as the open-document event has): OK runs it once, Cancel runs nothing, and no question
is left either way. The question is answered through the app's own action (`dialog:ok`,
`dialog:cancel`), as `test_core.py` does: on the Mac, UIKit shows it outside the app's views."""

import test_core as core

OPERATOR = '''
class SHARIT_OT_test_window_confirm(bpy.types.Operator):
    bl_idname = "sharit_test.window_confirm"
    bl_label = "Install Bench Thing"
    bl_description = "Asks first"

    def invoke(self, context, event):
        bpy.context.scene["sharit_confirm_asked_without_area"] = context.area is None
        return context.window_manager.invoke_confirm(self, event, title="Install Bench Thing?")

    def execute(self, context):
        context.scene["sharit_confirm_runs"] = context.scene.get("sharit_confirm_runs", 0) + 1
        return {'FINISHED'}

if not hasattr(bpy.types, "SHARIT_OT_test_window_confirm"):
    bpy.utils.register_class(SHARIT_OT_test_window_confirm)
bpy.context.scene["sharit_confirm_runs"] = 0
result = 1
'''

ASK = '''
with bpy.context.temp_override(window=bpy.context.window, area=None, region=None):
    bpy.ops.sharit_test.window_confirm('INVOKE_DEFAULT')
result = bpy.context.scene.get("sharit_confirm_asked_without_area")
'''

RUNS = "result = bpy.context.scene.get('sharit_confirm_runs', 0)"
UNREGISTER = '''
if hasattr(bpy.types, "SHARIT_OT_test_window_confirm"):
    bpy.utils.unregister_class(bpy.types.SHARIT_OT_test_window_confirm)
result = 1
'''


def _asked(b):
    return "Install Bench Thing?" in core._header_step(b, "dialog:read")


def test_a_confirmation_asked_with_only_a_window_runs_on_ok_and_not_on_cancel(b):
    b.py(OPERATOR)
    try:
        assert b.py(ASK) is True, "the operator was not asked with no area"
        b.wait_until(lambda: _asked(b), timeout=5.0, what="the native question")
        assert core._header_step(b, "dialog:ok") == "pressed"
        b.wait_until(lambda: b.py(RUNS) == 1, timeout=5.0, what="OK running the operator")
        b.wait_until(lambda: not _asked(b), timeout=5.0, what="the question gone after OK")

        assert b.py(ASK) is True
        b.wait_until(lambda: _asked(b), timeout=5.0, what="the native question again")
        assert core._header_step(b, "dialog:cancel") == "pressed"
        b.wait_until(lambda: not _asked(b), timeout=5.0, what="the question gone after Cancel")
        assert b.py(RUNS) == 1, "Cancel ran the operator"
    finally:
        if _asked(b):
            core._header_step(b, "dialog:cancel")
        b.py(UNREGISTER)
