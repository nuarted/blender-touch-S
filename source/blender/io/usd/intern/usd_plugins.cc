/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup usd
 *
 * -=S=- (iPad): USD's own plug-ins (file formats, the asset resolver, schemas) are described by
 * `plugInfo.json` files that USD looks for beside the library holding it, once, when that library
 * loads (`Plug_InitConfig`: `<folder of libusd_ms>/usd` and `/../plugin/usd`). A development
 * build keeps `libusd_ms.dylib` in `Assets/lib` beside `Assets/lib/usd`, so that works; the App
 * Store build moves every library into `Frameworks/<lib>.framework/`, where nothing is beside it.
 * USD then has no plug-ins at all, and its first real call (any layer or stage: no asset
 * resolver, no `.usd*` file format) ends the app in a fatal error. So the folder is registered
 * by hand, whatever the layout; registering a folder USD already found changes nothing.
 */

#include "usd.hh"

#ifdef WITH_APPLE_CROSSPLATFORM
#  include <cstdio>
#  include <mutex>

#  include <pxr/base/plug/registry.h>

#  include "BKE_appdir.hh"

#  include "BLI_fileops.hh"
#  include "BLI_path_utils.hh"
#endif

namespace blender::io::usd {

void USD_ensure_plugins_registered()
{
#ifdef WITH_APPLE_CROSSPLATFORM
  static std::once_flag once;
  std::call_once(once, [] {
    char dir[FILE_MAX];
    BLI_path_join(dir, sizeof(dir), BKE_appdir_program_dir(), "Assets", "lib", "usd");
    if (BLI_is_dir(dir)) {
      pxr::PlugRegistry::GetInstance().RegisterPlugins(dir);
    }
    else {
      fprintf(stderr, "-=S=-: USD's plug-in folder is missing: %s\n", dir);
    }
  });
#endif
}

}  // namespace blender::io::usd
