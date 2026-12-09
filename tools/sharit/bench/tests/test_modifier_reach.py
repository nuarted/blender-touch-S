"""Modifiers that can only be made to do something through a button of Blender's panel: the
file or folder a cache or a bake uses, the tab the physics types keep their settings in, a new
texture. Each is added from the menu by touch and then made to work by touch alone (the scene's
other things, a vertex group or a file on disk, are the test's set-up).

The system's file picker runs out of the app (no script can tap in it): the tap that asks for it
is a real touch, the picker's answer comes through the app's own `touch_files_request`.
"""

import os
import struct
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_modifiers as tm  # noqa: E402


def files(b, step, timeout=10.0):
    """One step of the native file selector's development request (`sharit_files.mm`): "read",
    "pick:<path under Documents>", "cancel". Its answer."""
    report = os.path.join(b.run, "touch_files.txt")
    b._remove(report)
    b._write(os.path.join(b.docs, "touch_files_request"), "bench|" + step)
    b._wait_file(report, timeout, "the file selector's answer to %r" % step)
    time.sleep(0.1)
    with open(report) as f:
        line = f.read().strip().split("\n")[-1]
    # ("[files] <tag> <step>: <answer>")
    return line.split(" " + step + ": ", 1)[-1]


def wait_selector(b, kind, timeout=6.0):
    """Waits until the app shows its native file selector of the kind ("open file", ...)."""
    end = time.time() + timeout
    while True:
        answer = files(b, "read")
        if not answer.startswith("none") and kind in answer.split(" for ")[0].lower():
            return answer
        if time.time() > end:
            raise AssertionError("no %s selector came up: %s" % (kind, answer))
        time.sleep(0.3)


def write_mdd(path, frames):
    """A point cache in the MDD format: `frames` is a list of lists of (x, y, z)."""
    with open(path, "wb") as f:
        f.write(struct.pack(">2i", len(frames), len(frames[0])))
        f.write(struct.pack(">%df" % len(frames), *[i / 24.0 for i in range(len(frames))]))
        for points in frames:
            for p in points:
                f.write(struct.pack(">3f", *p))


def _added(b, submenu, modifier_type):
    """The modifier added from the menu by touch: its name, its key."""
    text = tm.MENU_TEXT.get(modifier_type, tm.type_names(b)[modifier_type])
    tm.open_modifiers_tab(b)
    tm.add_by_touch(b, submenu, text)
    b.wait_until(lambda: b.py(tm.MODIFIERS), timeout=3.0, what="a modifier in Blender")
    name = b.py(tm.MODIFIERS)[-1][0]
    card = tm.card_of(b, name)
    tm.open_folded_sections(b, card)
    return name, b.py(tm.MODIFIER_KEY % -1)


def test_mesh_cache_gets_its_file_by_touch(b):
    # The cube's own corners, pulled up by one in the cache's second frame.
    corners = b.py("result = [list(v.co) for v in bpy.context.object.data.vertices]")
    write_mdd(os.path.join(b.docs, "bench_cube.mdd"),
              [corners, [(x, y, z + 1.0 + i) for i, (x, y, z) in enumerate(corners)]])
    b.py("bpy.context.scene.frame_set(2)\n")
    name, key = _added(b, "Edit", "MESH_CACHE")
    before = tm.look(b)
    browse = tm.need(b, ident="op:buttons.file_browse", inside=tm.card_of(b, name))
    b.tap(browse, settle=0.5)
    wait_selector(b, "open file")
    assert files(b, "pick:bench_cube.mdd").startswith("picked"), "the picker's answer was refused"
    path = b.wait_until(lambda: b.py("result = bpy.context.object.modifiers[-1].filepath"),
                        timeout=4.0, what="the modifier's file path")
    assert path.endswith("bench_cube.mdd"), path
    fault = tm.not_followed(b, before)
    assert fault is None, fault
    assert tm.look(b)["shown"] != before["shown"], "the cache's file is set, the cube did not move"
    # The field shows the path.
    field = tm.need(b, ident="prop:" + key + ".filepath")
    shown = [v.text for v in b.find(inside=field, shown=False, refresh=False) if v.text]
    assert any("bench_cube.mdd" in text for text in shown), "the field shows %r" % shown


def test_ocean_gets_its_bake_folder_by_touch(b):
    os.makedirs(os.path.join(b.docs, "bench_ocean"), exist_ok=True)
    name, key = _added(b, "Physics", "OCEAN")
    browse = tm.need(b, ident="op:buttons.directory_browse", inside=tm.card_of(b, name))
    b.tap(browse, settle=0.5)
    wait_selector(b, "folder")
    assert files(b, "pick:bench_ocean").startswith("picked"), "the picker's answer was refused"
    path = b.wait_until(lambda: (lambda p: p if "bench_ocean" in p else None)(
        b.py("result = bpy.context.object.modifiers[-1].filepath")),
        timeout=4.0, what="the modifier's bake folder")
    assert "bench_ocean" in path


PHYSICS = {"CLOTH": "PHYSICS", "COLLISION": "PHYSICS", "DYNAMIC_PAINT": "PHYSICS",
           "FLUID": "PHYSICS", "SOFT_BODY": "PHYSICS", "PARTICLE_SYSTEM": "PARTICLES"}
TAB = ("result = [a.spaces.active.context for a in bpy.context.window.screen.areas "
       "if a.type == 'PROPERTIES'][0]")


def _leads_to_its_tab(b, modifier_type):
    name, key = _added(b, "Physics", modifier_type)
    assert b.py(TAB) == "MODIFIER"
    link = tm.need(b, ident="op:wm.properties_context_change", inside=tm.card_of(b, name))
    b.tap(link, settle=0.6)
    assert b.py(TAB) == PHYSICS[modifier_type], "the Properties are on %s" % b.py(TAB)
    # The tab shows settings: one of them is set by touch and arrives.
    kinds = {}
    tried = []
    for view in b.find(shown=False):
        prop = b.prop_key(view)
        if not prop or prop in tried:
            continue
        tried.append(prop)
        fault = tm.drive(b, prop, kinds)
        tm.close_popups(b)
        if kinds.get("switch") or kinds.get("number") or kinds.get("choice"):
            assert fault is None, "%s: %s" % (prop, fault)
            return
    raise AssertionError("the %s tab shows no setting a touch can set (%d controls)" % (
        PHYSICS[modifier_type].lower(), len(tried)))


def _make(modifier_type):
    def test(b):
        _leads_to_its_tab(b, modifier_type)
    test.__name__ = "test_%s_card_leads_to_its_settings" % modifier_type.lower()
    return test


for _type in PHYSICS:
    _t = _make(_type)
    globals()[_t.__name__] = _t


def test_displace_gets_a_new_texture_by_touch(b):
    """New on the texture field, the Texture tab, its type set to Clouds: the cube is displaced
    by the clouds. (Probed 11-29: New makes an Image texture and the Texture tab shows it.)"""
    name, key = _added(b, "Deform", "DISPLACE")
    before = tm.look(b)
    b.tap(tm.need(b, ident="op:texture.new", inside=tm.card_of(b, name)), settle=0.6)
    b.wait_until(lambda: b.py("result = bpy.context.object.modifiers[-1].texture is not None"),
                 timeout=3.0, what="the modifier's texture")
    fault = tm.not_followed(b, before)
    assert fault is None, fault
    texture = b.py("result = 'bpy.data.textures[\"%s\"]' % bpy.context.object.modifiers[-1].texture.name")
    b.tap(tm.need(b, text="Texture", cls="SKTabButton"), settle=0.8)
    assert b.py(TAB) == "TEXTURE", b.py(TAB)
    with_image = tm.look(b)
    kind = tm.need(b, ident="prop:" + texture + ".type")
    fault = tm.pick_choice(b, kind, "Clouds")
    assert fault is None, fault
    b.wait_until(lambda: b.py("result = bpy.context.object.modifiers[-1].texture.type") == "CLOUDS",
                 timeout=3.0, what="the texture's type in Blender")
    fault = tm.not_followed(b, with_image)
    assert fault is None, fault
    assert tm.look(b)["shown"] != with_image["shown"], "the texture is Clouds, the cube did not change"
