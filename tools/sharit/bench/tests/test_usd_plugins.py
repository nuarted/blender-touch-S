# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""USD's own plug-ins are there for scripts, whatever the app's layout.

USD finds its `plugInfo.json` files beside its library. The App Store packaging moves the library
into `Frameworks/libusd_ms.framework/`, away from `Assets/lib/usd`, so a script's first USD call
(`Usd.Stage.CreateInMemory()`) ended the app: no asset resolver, no file formats. -=S=- now
registers `Assets/lib/usd` itself when Python starts (`USD_ensure_plugins_registered`).

The bench keeps the development layout, where USD also finds the folder by itself, so these tests
show the state a script must find and that the registered folder is the one -=S=- names; the
packaged layout is proven on the iPad (`python_frameworks_ipad.py`).
"""

import bench  # noqa: F401  (the bench's fixtures)


def test_usd_plugins_registered_for_python(b):
    """From Python, before any USD work: the resolver and the .usda/.usdc/.usdz formats have
    their plug-ins, and the resolver's comes from `Assets/lib/usd` beside the app's binary
    (its resource folder: the library path is empty, as everything is in libusd_ms)."""
    got = b.py(
        "import os, bpy\n"
        "from pxr import Plug, Tf, Sdf\n"
        "_reg = Plug.Registry()\n"
        "_dir = os.path.realpath(os.path.join(os.path.dirname(bpy.app.binary_path),\n"
        "                                     'Assets', 'lib', 'usd'))\n"
        "_res = _reg.GetPluginForType(Tf.Type.FindByName('ArDefaultResolver'))\n"
        "_fmts = [Sdf.FileFormat.FindByExtension(e) for e in ('usda', 'usdc', 'usdz')]\n"
        "result = [os.path.isfile(os.path.join(_dir, 'plugInfo.json')),\n"
        "          _res is not None and\n"
        "          os.path.realpath(_res.resourcePath).startswith(_dir + os.sep),\n"
        "          [f is not None for f in _fmts],\n"
        "          sorted(_reg.RegisterPlugins(_dir))]")
    # Registering the folder again adds nothing: it is registered already.
    assert got == [True, True, [True, True, True], []], got


def test_usd_stage_from_python(b):
    """The call that ended the app on the iPad: a stage in memory, a mesh on it, written to
    .usda text and read back."""
    got = b.py(
        "from pxr import Usd, UsdGeom, Sdf\n"
        "_st = Usd.Stage.CreateInMemory()\n"
        "UsdGeom.Mesh.Define(_st, '/World/Cube')\n"
        "_text = _st.GetRootLayer().ExportToString()\n"
        "_lay = Sdf.Layer.CreateAnonymous('probe.usda')\n"
        "_lay.ImportFromString(_text)\n"
        "_back = Usd.Stage.Open(_lay)\n"
        "result = [_back.GetPrimAtPath('/World/Cube').GetTypeName(), 'def Mesh \"Cube\"' in _text]")
    assert got == ["Mesh", True], got
