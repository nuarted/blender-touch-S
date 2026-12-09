/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 *
 * SHARiT (iOS): the Documents folder's file names, kept for the development switches
 * (`mtl_ios_shader_stats.mm`, #GPU_ios_dev_switch).
 *
 * The first lookup of a switch in a launch had to list the Documents folder on the caller's
 * thread. With thousands of files there that takes milliseconds, once per switch: the first
 * Sharpen, mask filter or undo after a launch paid for several of them (the 98k "fixed cost" of
 * the Sculpt Bench, whose smallest mesh comes first after a launch).
 *
 * The names are listed on the switches' background queue, at the start and whenever the folder
 * changes. A first lookup takes them only when the folder hasn't changed since they were listed
 * (its modification and change times, entry count and size, read right before that listing, are
 * what they are now), so the answer is what a listing at that moment gives. Otherwise the
 * caller lists the folder itself, as before.
 *
 * The newest file of each numbered name group (a switch's files: its prefix and a number) is read
 * there too, for the small ones, and its answer kept with the file's stamp (times, size, inode).
 * A first lookup uses a kept answer only while the file's stamp is unchanged; otherwise it reads
 * the file as before. (Reading a switch file on the caller's thread took 0.2-8 ms at times.)
 * Off switch for that part: `switch_texts_off_`.
 *
 * Off switch: `switch_names_off_`. Check: `switch_names_verify_` makes every first lookup also
 * list the folder and compare, appending to `Documents/run/switch_names_verify.txt`.
 */

#pragma once

#include <map>
#include <string>
#include <vector>

namespace blender::gpu::ios_switch_names {

/** Whether switch file suffix `a` is newer than `b` (the switches' own rule). */
using SuffixNewerFn = bool (*)(const std::string &a, const std::string &b);
/** Whether a file whose name starts with a switch's name, followed by `suffix`, is one of that
 * switch's files (digits only, the switches' own rule). */
using SuffixOkFn = bool (*)(const std::string &suffix);

/** Lists the Documents folder and keeps its file names (the switches' background queue), and with
 * `keep_file_texts` the newest switch files' answers. */
void refresh(bool keep_file_texts);

/** #refresh, unless the kept names are still current (and have their answers, when wanted). */
void refresh_if_changed(bool keep_file_texts);

/**
 * For each prefix, whether its newest file says "on", from the kept names. Returns false, with
 * `r_values` untouched, when the kept names aren't known to be what a listing gives right now.
 */
bool read(const std::vector<std::string> &prefixes,
          SuffixNewerFn suffix_newer,
          SuffixOkFn suffix_ok,
          bool use_file_texts,
          std::map<std::string, bool> &r_values);

/**
 * Development (`switch_names_verify_`): a line for one first lookup. `from_names`: whether the
 * kept names answered it (then `listed` is what a listing gave right after, and both times are
 * given); otherwise only the listing ran.
 */
void verify_log(const char *prefix,
                bool from_names,
                bool value,
                bool listed,
                double names_seconds,
                double listed_seconds);

}  // namespace blender::gpu::ios_switch_names
