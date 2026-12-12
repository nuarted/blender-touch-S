/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup edsharit
 *
 * -=S=- 1.04 (editors, 12-09) One Import on Android: the top row's Import shows the file sheet at
 * once, for any file; the importer comes from the files' endings through Blender's own file
 * handlers, as Blender's drop finds it (`io_drop_import_file.cc`, #WM_OT_drop_import_file: one
 * importer runs at once, several are offered as a menu). The iPad's `SHARIT_OT_import_any`.
 */

#include "BLI_path_utils.hh"
#include "BLI_string.hh"

#include "BKE_context.hh"
#include "BKE_file_handler.hh"
#include "BKE_report.hh"

#include "DNA_space_enums.h"
#include "DNA_space_types.h"

#include "RNA_access.hh"
#include "RNA_define.hh"
#include "RNA_prototypes.hh"

#include "WM_api.hh"
#include "WM_types.hh"

#include "../../io/io_utils.hh"

namespace blender {

static wmOperatorStatus import_any_exec(bContext *C, wmOperator *op)
{
  const Vector<std::string> paths = ed::io::paths_from_operator_properties(op->ptr);
  if (paths.is_empty()) {
    return OPERATOR_CANCELLED;
  }
  auto handlers = bke::file_handlers_poll_file_drop(C, paths);
  handlers.remove_if([](const bke::FileHandlerType *h) {
    return WM_operatortype_find(h->import_operator, true) == nullptr;
  });
  if (handlers.is_empty()) {
    BKE_reportf(op->reports, RPT_ERROR, "No importer takes \"%s\"", paths[0].c_str());
    return OPERATOR_CANCELLED;
  }
  wmOperatorType *ot = WM_operatortype_find("WM_OT_drop_import_file", false);
  PointerRNA props = WM_operator_properties_create_ptr(ot);
  char dir[FILE_MAX];
  BLI_path_split_dir_part(paths[0].c_str(), dir, sizeof(dir));
  RNA_string_set(&props, "directory", dir);
  PropertyRNA *files = RNA_struct_find_property(&props, "files");
  for (const std::string &path : paths) {
    PointerRNA item;
    RNA_property_collection_add(&props, files, &item);
    RNA_string_set(&item, "name", BLI_path_basename(path.c_str()));
  }
  WM_operator_name_call_ptr(C, ot, wm::OpCallContext::InvokeDefault, &props, nullptr);
  WM_operator_properties_free(&props);
  return OPERATOR_FINISHED;
}

static wmOperatorStatus import_any_invoke(bContext *C, wmOperator *op, const wmEvent * /*event*/)
{
  WM_event_add_fileselect(C, op);
  return OPERATOR_RUNNING_MODAL;
}

void SHARIT_OT_import_any(wmOperatorType *ot)
{
  ot->name = "Import";
  ot->description = "Import any file: the importer is chosen from the file's ending";
  ot->idname = "SHARIT_OT_import_any";
  ot->invoke = import_any_invoke;
  ot->exec = import_any_exec;
  ot->flag = OPTYPE_REGISTER;
  WM_operator_properties_filesel(ot,
                                 0,
                                 FILE_SPECIAL,
                                 FILE_OPENFILE,
                                 WM_FILESEL_FILEPATH | WM_FILESEL_DIRECTORY | WM_FILESEL_FILES,
                                 FILE_DEFAULTDISPLAY,
                                 FILE_SORT_DEFAULT);
}

}  // namespace blender
