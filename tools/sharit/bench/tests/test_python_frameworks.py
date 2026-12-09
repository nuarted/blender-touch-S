# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Python extension modules packaged as frameworks import (GitHub issue 2, "Error importing numpy").

The TestFlight packaging (`release/ios/tools/package_testflight.py`) moves every Python extension
module into `Frameworks/<module>.framework` and leaves a `.fwork` file where the `.so` was, which
CPython 3.13 imports with `importlib.machinery.AppleFrameworkLoader` (PEP 730). CPython registers
that loader only when `sys.platform` is "ios"; ours says "darwin", so `bpy_interface.cc` registers
it when Python starts. The bench app keeps plain `.so` files, so these tests make a `.fwork` of
their own, as the packaging does: a text file in a folder on `sys.path`, holding the module's
binary path relative to `sys.executable`'s folder.
"""

import bench  # noqa: F401  (the bench's fixtures)

# A temporary folder with `_rational_tests.<suffix>.fwork` pointing at numpy's own test module
# (one numpy does not import itself, so this import is the first of that binary).
_MAKE = (
    "import sys, os, tempfile, importlib.util as _iu\n"
    "_so = _iu.find_spec('numpy._core._rational_tests').origin\n"
    "_d = tempfile.mkdtemp(prefix='sharit_fwork_')\n"
    "_fwork = os.path.join(_d, os.path.basename(_so)[:-3] + '.fwork')\n"
    "with open(_fwork, 'w') as _f:\n"
    "    _f.write(os.path.relpath(_so, os.path.dirname(sys.executable)) + '\\n')\n"
)


def test_python_platform_stays_darwin_with_the_framework_loader(b):
    """sys.platform is still "darwin" (scripts and add-ons test for it); the import system knows
    the `.fwork` suffixes, ahead of the `.so` ones, and the macOS suffix `.cpython-313-darwin.so`
    that OpenImageIO's and OpenTimelineIO's modules carry; the compiled modules the app bundles
    all import (numpy and pxr as `-arm64-iphoneos.so`, OpenEXR as `.so`)."""
    got = b.py(
        "import sys, _imp\n"
        "from importlib import _bootstrap_external as _be\n"
        "_l = _be._get_supported_file_loaders()\n"
        "import numpy, OpenEXR, OpenImageIO, opentimelineio\n"
        "from pxr import Usd\n"
        "_t = opentimelineio.schema.Timeline(name='t')\n"
        "result = [sys.platform, _l[0][0] is _be.AppleFrameworkLoader,\n"
        "          _l[1][0] is _be.ExtensionFileLoader,\n"
        "          _l[0][1] == [_s.replace('.so', '.fwork') for _s in _l[1][1]],\n"
        "          set(_imp.extension_suffixes()) < set(_l[1][1]), '.cpython-313-darwin.so' in _l[1][1],\n"
        "          int(numpy.arange(4).sum()), bool(OpenImageIO.VERSION_STRING), _t.name,\n"
        "          Usd.Stage.CreateInMemory() is not None]")
    assert got == ["darwin", True, True, True, True, True, 6, True, "t", True], got


def test_python_module_imports_through_a_fwork_file(b):
    """A module present only as a `.fwork` on sys.path imports through AppleFrameworkLoader, works,
    and its `__file__` is the `.fwork` (as on iOS); `spec_from_file_location` knows the suffix too."""
    got = b.py(
        _MAKE +
        "sys.path.insert(0, _d)\n"
        "try:\n"
        "    import _rational_tests as _rt\n"
        "    import numpy as _np\n"
        "    _x = _np.array([_rt.rational(1, 2), _rt.rational(1, 3)])\n"
        "    _spec = _iu.spec_from_file_location('_rational_tests', _fwork)\n"
        "    result = [type(_rt.__loader__).__name__, _rt.__file__ == _fwork, str(_x.sum()),\n"
        "              type(_spec.loader).__name__]\n"
        "finally:\n"
        "    sys.path.remove(_d)\n"
        "    sys.modules.pop('_rational_tests', None)\n")
    assert got == ["AppleFrameworkLoader", True, "5/6", "AppleFrameworkLoader"], got

