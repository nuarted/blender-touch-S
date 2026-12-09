/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup blenloader
 *
 * -=S=-: saving a `.blend` file that iPadOS lent the app on its own (opened in place from the
 * Files app, or one file picked in the document picker). Such a file's access covers the file
 * only, not its folder, so Blender's own save (write `<file>@` beside it, then rename it over)
 * can't run there. The new file is written in the app's temporary folder instead and put in
 * place with a coordinated replace (`NSFileCoordinator`, as the Files app's providers such as
 * iCloud Drive expect, and `NSFileManager`'s replace), so on any failure the original stays as
 * it was. A file whose folder the app may write to (the app's own folders, a picked folder) is
 * saved as Blender saves it.
 *
 * Written with ARC.
 */

#import <Foundation/Foundation.h>

#include <unistd.h>

#include "BLI_fileops.hh"
#include "BLI_path_utils.hh"
#include "BLI_string.hh"

#include "BKE_report.hh"

#include "writefile.hh"

namespace blender {

bool blo_lent_file_save_is(const char *filepath)
{
  if (!BLI_exists(filepath)) {
    return false;
  }
  char dir[FILE_MAX];
  BLI_path_split_dir_part(filepath, dir, sizeof(dir));
  return access(dir, W_OK) != 0;
}

void blo_lent_file_temp_path(const char *filepath, char *r_tempname, size_t tempname_maxncpy)
{
  @autoreleasepool {
    NSString *dir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[@"blend_save" stringByAppendingPathComponent:NSUUID.UUID
                                                                                         .UUIDString]];
    [NSFileManager.defaultManager createDirectoryAtPath:dir
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
    BLI_path_join(r_tempname,
                  tempname_maxncpy,
                  dir.fileSystemRepresentation,
                  BLI_path_basename(filepath));
  }
}

bool blo_lent_file_put_in_place(const char *tempname, const char *filepath, ReportList *reports)
{
  @autoreleasepool {
    NSURL *dst = [NSURL fileURLWithFileSystemRepresentation:filepath
                                                isDirectory:NO
                                              relativeToURL:nil];
    NSURL *src = [NSURL fileURLWithFileSystemRepresentation:tempname
                                                isDirectory:NO
                                              relativeToURL:nil];
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    __block BOOL replaced = NO;
    __block NSError *replace_error = nil;
    NSError *coordinate_error = nil;
    [coordinator coordinateWritingItemAtURL:dst
                                    options:NSFileCoordinatorWritingForReplacing
                                      error:&coordinate_error
                                 byAccessor:^(NSURL *url) {
                                   NSError *error = nil;
                                   replaced = [NSFileManager.defaultManager
                                        replaceItemAtURL:url
                                           withItemAtURL:src
                                          backupItemName:nil
                                                 options:0
                                        resultingItemURL:nil
                                                   error:&error];
                                   replace_error = error;
                                 }];
    /* The temporary folder goes, whatever happened (the replace moved the file out of it). */
    [NSFileManager.defaultManager removeItemAtURL:src.URLByDeletingLastPathComponent error:nil];
    if (!replaced) {
      NSError *error = replace_error ?: coordinate_error;
      BKE_reportf(reports,
                  RPT_ERROR,
                  "Cannot save over %s: %s",
                  BLI_path_basename(filepath),
                  error ? error.localizedDescription.UTF8String : "unknown error");
      return false;
    }
    return true;
  }
}

}  // namespace blender
