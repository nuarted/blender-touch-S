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
 */

#include <string>

#include "BLI_path_utils.hh"
#include "BLI_string.hh"
#include "BLI_vector.hh"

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

bool wm_open_document_import(bContext *C, wmWindow *win, const char *path)
{
  if (BLI_path_extension_check(path, ".blend")) {
    return false;
  }
  const bool imported = open_document_import(C, win, path);
#ifdef WITH_APPLE_CROSSPLATFORM
  /* A document lent in place is read by now: its access goes back (a `.blend` file's stays). */
  GHOST_iosDocumentAccessReturn(path);
#endif
  return imported;
}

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
