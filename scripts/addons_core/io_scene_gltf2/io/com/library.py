# SPDX-FileCopyrightText: 2018-2021 The glTF-Blender-IO authors
#
# SPDX-License-Identifier: Apache-2.0

import os
import sys
from pathlib import Path


def framework_path(lib_name, app_dir) -> Path | None:
    """
    -=S=- (iPad): the library packaged as a framework in the app's `Frameworks` folder
    (`Frameworks/lib<name>.framework/lib<name>`), as the App Store build keeps every library;
    None when there is none (development builds keep it in `Assets/lib`).
    """
    name = 'lib{}'.format(lib_name)
    path = Path(app_dir, 'Frameworks', name + '.framework', name)
    return path if path.is_file() else None


def dll_path(lib_name, lib_display_name) -> Path | None:
    """
    Get the library path, either beside the add-on or in Blender's shared library directory.
    :return: library path, None when the location could not be determined.
    """
    import bpy

    # -=S=-: on the iPad an App Store build has the library as a framework.
    if sys.platform == 'darwin' and bpy.app.binary_path and (
            framework := framework_path(lib_name, os.path.dirname(bpy.app.binary_path))):
        return framework

    if sys.platform == 'win32':
        library_name = '{}.dll'.format(lib_name)
    elif sys.platform == 'darwin':
        library_name = 'lib{}.dylib'.format(lib_name)
    else:
        # Linux, BSD & other UNIX-like systems.
        library_name = 'lib{}.so'.format(lib_name)

    if (system_libs := bpy.utils.resource_path('SYSTEM_LIBS')):
        # System installs place the library beside the add-on, under the system-libs path.
        base = os.path.join(system_libs, 'scripts', 'addons_core', 'io_scene_gltf2')
    elif local := bpy.utils.resource_path('LOCAL'):
        # Bundled beside the shared libraries it depends on,
        # the directory names match `scripts/site/sitecustomize.py`.
        base = os.path.dirname(local)
        if sys.platform != 'win32':
            base = os.path.join(base, 'lib')
        elif os.path.isdir(base_shared := os.path.join(base, 'blender.shared')):
            # Absent when built as a Python module, which keeps its libraries in the root directory.
            base = base_shared
    else:
        return None

    return Path(os.path.join(base, library_name))


def dll_exists(lib_name, lib_display_name) -> bool:
    """
    Checks whether the DLL path exists.
    :return: True if the DLL exists.
    """
    path = dll_path(lib_name, lib_display_name)
    if path is None:
        print('ERROR', '{} is not available because its location could not be determined'.format(lib_display_name))
        return False
    exists = path.exists() and path.is_file()
    if exists:
        print('INFO', '{} is available, use library at %s'.format(lib_display_name) % path.absolute())
    else:
        print(
            'ERROR',
            '{} is not available because library could not be found at %s'.format(lib_display_name) %
            path.absolute())
    return exists
