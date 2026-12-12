/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup wm
 *
 * -=S=-: a document iPadOS hands the app (the Files app, "Open in", drag and drop) that Blender
 * imports rather than opens. A file one of Blender's file handlers imports (USD, and any other
 * format with a handler) is imported into the open file with the importer's default options,
 * as one undo step, and the Info bar names it. Apple's HIG: a document of another format is
 * imported into the user's work, never in place of it. A `.blend` file still opens as Blender
 * opens it.
 *
 * An add-on (`.zip`, `.py`: audio, 12-08, the master's decision) asks first, natively, and installs
 * as Install from Disk does (`extensions.package_install_document`, `bl_pkg`). Any other file
 * nothing reads is refused with its name only (Blender's own message named the whole path, the
 * app's container in it).
 */

#include <string>

#include "BLI_fileops.hh"
#include "BLI_path_utils.hh"
#include "BLI_string.hh"
#include "BLI_vector.hh"

#include "BKE_appdir.hh"
#include "BKE_blendfile.hh"
#include "BKE_context.hh"
#include "BKE_file_handler.hh"
#include "BKE_report.hh"

#include "RNA_access.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "wm_window.hh"

#ifdef WITH_APPLE_CROSSPLATFORM
extern "C" void GHOST_iosDocumentAccessReturn(const char *filepath);
#endif

namespace blender {

static bool open_document_import(bContext *C, wmWindow *win, const char *path);
#ifdef WITH_APPLE_CROSSPLATFORM
static void open_document_install(bContext *C, wmWindow *win, const char *path);
#endif

/** A `.blend` file (or a backup of one: `.blend1`...), which Blender itself opens. */
static bool open_document_is_blend(const char *path)
{
  if (BKE_blendfile_extension_check(path)) {
    return true;
  }
  const char *ext = BLI_path_extension(path);
  return ext && STRPREFIX(ext, ".blend");
}

bool wm_open_document_import(bContext *C, wmWindow *win, const char *path)
{
  if (open_document_is_blend(path)) {
    return false;
  }
#ifdef WITH_APPLE_CROSSPLATFORM
  /* The app only (a desktop Blender keeps its own ways). */
  if (BLI_path_extension_check_n(path, ".zip", ".py", nullptr)) {
    open_document_install(C, win, path);
  }
  else if (!open_document_import(C, win, path)) {
    WM_global_reportf(RPT_ERROR, "\u201c%s\u201d can't be opened: its format isn't supported",
                      BLI_path_basename(path));
  }
  /* A document lent in place is read by now: its access goes back (a `.blend` file's stays). */
  GHOST_iosDocumentAccessReturn(path);
  return true;
#else
  return open_document_import(C, win, path);
#endif
}

#ifdef WITH_APPLE_CROSSPLATFORM
/** An add-on: asked about first (`extensions.package_install_document`'s native question), then
 * installed. The question waits for the person, and a document lent in place is lent only until
 * this returns, so the file is copied into the session's temporary folder first. */
static void open_document_install(bContext *C, wmWindow *win, const char *path)
{
  const char *name = BLI_path_basename(path);
  wmOperatorType *ot = WM_operatortype_find("EXTENSIONS_OT_package_install_document", true);
  if (ot == nullptr) {
    WM_global_reportf(RPT_ERROR, "\u201c%s\u201d can't be installed: extensions are turned off",
                      name);
    return;
  }
  static int count = 0;
  char dir[FILE_MAX], copy[FILE_MAX];
  BLI_path_join(dir, sizeof(dir), BKE_tempdir_session(), "documents", std::to_string(++count).c_str());
  BLI_path_join(copy, sizeof(copy), dir, name);
  if (!BLI_dir_create_recursive(dir) || BLI_copy(path, copy) != 0) {
    WM_global_reportf(RPT_ERROR, "\u201c%s\u201d could not be read", name);
    return;
  }
  /* (A question asked with only a window is answered in that window: interface's
   * `dialogs-window-only` fix, `sharit_dialogs.mm`.) */
  CTX_wm_window_set(C, win);
  PointerRNA props_ptr = WM_operator_properties_create_ptr(ot);
  RNA_string_set(&props_ptr, "filepath", copy);
  RNA_string_set(&props_ptr, "name", name);
  WM_operator_name_call_ptr(C, ot, wm::OpCallContext::InvokeDefault, &props_ptr, nullptr);
  WM_operator_properties_free(&props_ptr);
  CTX_wm_window_set(C, nullptr);
}
#endif

static bool open_document_import(bContext *C, wmWindow *win, const char *path)
{
  const std::string path_str = path;
  for (const std::unique_ptr<bke::FileHandlerType> &fh : bke::file_handlers()) {
    if (fh->import_operator[0] == '\0' || fh->filter_supported_paths({path_str}).is_empty()) {
      continue;
    }
    wmOperatorType *ot = WM_operatortype_find(fh->import_operator, true);
    if (ot == nullptr) {
      continue;
    }
    /* The operator needs a valid window in context. */
    CTX_wm_window_set(C, win);
    PointerRNA props_ptr = WM_operator_properties_create_ptr(ot);
    RNA_string_set(&props_ptr, "filepath", path);
    const wmOperatorStatus status = WM_operator_name_call_ptr(
        C, ot, wm::OpCallContext::ExecDefault, &props_ptr, nullptr);
    WM_operator_properties_free(&props_ptr);
    CTX_wm_window_set(C, nullptr);

    if (status & OPERATOR_FINISHED) {
      WM_global_reportf(RPT_INFO, "Imported %s", BLI_path_basename(path));
    }
    else {
      WM_global_reportf(RPT_ERROR, "Could not import %s", BLI_path_basename(path));
    }
    return true;
  }
  return false;
}

}  // namespace blender
