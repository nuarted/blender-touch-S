/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 *
 * SHARiT (iOS): see `mtl_ios_switch_names.hh`.
 */

#include "mtl_ios_switch_names.hh"

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <memory>
#include <mutex>
#include <unordered_map>

#include <sys/stat.h>
#include <unistd.h>

#include <Foundation/Foundation.h>
#include <QuartzCore/QuartzCore.h>

namespace blender::gpu::ios_switch_names {

/** What tells a changed folder from an unchanged one: any entry added, removed or renamed
 * changes its modification and change times (and on APFS its entry count). */
struct Stamp {
  timespec modified = {};
  timespec changed = {};
  uint64_t links = 0;
  int64_t size = 0;
  uint64_t inode = 0;

  bool operator==(const Stamp &other) const
  {
    return modified.tv_sec == other.modified.tv_sec && modified.tv_nsec == other.modified.tv_nsec &&
           changed.tv_sec == other.changed.tv_sec && changed.tv_nsec == other.changed.tv_nsec &&
           links == other.links && size == other.size && inode == other.inode;
  }
};

static bool folder_stamp(const std::string &folder, Stamp &r_stamp)
{
  struct stat st;
  if (stat(folder.c_str(), &st) != 0) {
    return false;
  }
  r_stamp.modified = st.st_mtimespec;
  r_stamp.changed = st.st_ctimespec;
  r_stamp.links = uint64_t(st.st_nlink);
  r_stamp.size = int64_t(st.st_size);
  r_stamp.inode = uint64_t(st.st_ino);
  return true;
}

/** What tells a switch file's text unchanged: rewriting it in place changes its modification and
 * change times (nanoseconds), replacing it its inode. */
struct FileStamp {
  timespec modified = {};
  timespec changed = {};
  int64_t size = 0;
  uint64_t inode = 0;

  bool operator==(const FileStamp &other) const
  {
    return modified.tv_sec == other.modified.tv_sec && modified.tv_nsec == other.modified.tv_nsec &&
           changed.tv_sec == other.changed.tv_sec && changed.tv_nsec == other.changed.tv_nsec &&
           size == other.size && inode == other.inode;
  }
};

/** A regular file's stamp (false: none, or not a regular file). */
static bool file_stamp(const char *path, FileStamp &r_stamp)
{
  struct stat st;
  if (stat(path, &st) != 0 || !S_ISREG(st.st_mode)) {
    return false;
  }
  r_stamp.modified = st.st_mtimespec;
  r_stamp.changed = st.st_ctimespec;
  r_stamp.size = int64_t(st.st_size);
  r_stamp.inode = uint64_t(st.st_ino);
  return true;
}

/** A switch file's answer, as the listing reads it, with the file's stamp at that moment. */
struct FileText {
  FileStamp stamp;
  bool on = false;
};

/** Whether the file at `path` says "on": the listing's own reading of a switch file. */
static bool read_on(NSString *path)
{
  NSString *text = [NSString stringWithContentsOfFile:path
                                             encoding:NSUTF8StringEncoding
                                                error:nil];
  return [[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
      isEqualToString:@"on"];
}

/** One listing of the folder. Never changed once made: lookups read it without a lock. */
struct Names {
  /** The Documents folder (file system path). */
  std::string folder;
  /** The folder's stamp read right before the listing below. */
  Stamp stamp;
  /** Its file names (UTF-8, as the listing gave them), in byte order: the all-ASCII ones (the
   * names with one ASCII prefix are then next to each other) and the others. */
  std::vector<std::string> ascii_names;
  std::vector<std::string> other_names;
  /** The kept answers of the newest file of each numbered name group (names ending in digits,
   * grouped by what comes before them: a switch's prefix), for the small ones. A lookup uses one
   * only while the file's stamp is what it was when read. */
  std::unordered_map<std::string, FileText> texts;
};

/** Development: the last #refresh's time and kept answers (for the verify log). */
static std::atomic<double> last_refresh_seconds = 0.0;
static std::atomic<int> last_refresh_texts = 0;

/** A switch file is a few bytes ("on" / "off"); larger ones are left to the lookup. */
static constexpr int64_t TEXT_MAX_SIZE = 64;

/**
 * The answers for the newest file of each numbered group of `names` (sorted), reusing `previous`
 * ones whose files are unchanged. The newest is the largest number after the group's name, as
 * the switches' rule says for suffixes that are only digits; a group whose largest number shows
 * up twice (leading zeros) is left out.
 */
static void keep_texts(const char *folder,
                       const std::vector<std::string> &names,
                       const Names *previous,
                       std::unordered_map<std::string, FileText> &r_texts)
{
  struct Newest {
    const std::string *name = nullptr;
    uint64_t number = 0;
    bool tie = false;
  };
  std::unordered_map<std::string, Newest> groups;
  for (const std::string &name : names) {
    size_t digits_start = name.size();
    while (digits_start > 0 && name[digits_start - 1] >= '0' && name[digits_start - 1] <= '9') {
      digits_start--;
    }
    if (digits_start == name.size() || digits_start == 0) {
      continue;
    }
    uint64_t number = 0;
    for (size_t i = digits_start; i < name.size(); i++) {
      const uint64_t digit = uint64_t(name[i] - '0');
      number = number > (UINT64_MAX - digit) / 10 ? UINT64_MAX : number * 10 + digit;
    }
    Newest &newest = groups[name.substr(0, digits_start)];
    if (newest.name == nullptr || number > newest.number) {
      newest = {&name, number, false};
    }
    else if (number == newest.number) {
      newest.tie = true;
    }
  }
  std::string path = folder;
  path += '/';
  const size_t folder_size = path.size();
  for (const auto &item : groups) {
    if (item.second.tie || item.second.number == UINT64_MAX) {
      continue;
    }
    const std::string &name = *item.second.name;
    path.resize(folder_size);
    path += name;
    FileText text;
    if (!file_stamp(path.c_str(), text.stamp) || text.stamp.size > TEXT_MAX_SIZE) {
      continue;
    }
    if (previous) {
      const auto found = previous->texts.find(name);
      if (found != previous->texts.end() && found->second.stamp == text.stamp) {
        r_texts.emplace(name, found->second);
        continue;
      }
    }
    @autoreleasepool {
      text.on = read_on(@(path.c_str()));
    }
    /* Changed while it was read: left to the lookup. */
    FileStamp after;
    if (file_stamp(path.c_str(), after) && after == text.stamp) {
      r_texts.emplace(name, text);
    }
  }
}

struct Kept {
  std::mutex mutex;
  /** The last listing (null: none, or it failed). */
  std::shared_ptr<const Names> names;
};

static Kept &kept()
{
  static Kept kept;
  return kept;
}

static std::shared_ptr<const Names> kept_names()
{
  Kept &k = kept();
  std::lock_guard lock(k.mutex);
  return k.names;
}

static bool all_ascii(const std::string &text)
{
  for (const char c : text) {
    if (static_cast<unsigned char>(c) >= 0x80) {
      return false;
    }
  }
  return true;
}

void refresh(const bool keep_file_texts)
{
  const double t0 = CACurrentMediaTime();
  const std::shared_ptr<const Names> previous = kept_names();
  std::shared_ptr<Names> listing = std::make_shared<Names>();
  bool ok = false;
  @autoreleasepool {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    const char *path = docs ? docs.fileSystemRepresentation : nullptr;
    NSArray<NSString *> *listed = nil;
    /* The stamp first: a change during the listing then shows as a stamp that isn't current. */
    if (path != nullptr && folder_stamp(path, listing->stamp)) {
      listing->folder = path;
      listed = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:docs error:nil];
    }
    ok = listed != nil;
    if (ok) {
      listing->ascii_names.reserve(listed.count);
      for (NSString *name in listed) {
        const char *utf8 = name.UTF8String;
        if (utf8 == nullptr) {
          ok = false;
          break;
        }
        std::string text = utf8;
        (all_ascii(text) ? listing->ascii_names : listing->other_names).push_back(std::move(text));
      }
      std::sort(listing->ascii_names.begin(), listing->ascii_names.end());
    }
  }
  if (ok && keep_file_texts) {
    keep_texts(listing->folder.c_str(), listing->ascii_names, previous.get(), listing->texts);
  }
  last_refresh_seconds.store(CACurrentMediaTime() - t0, std::memory_order_relaxed);
  last_refresh_texts.store(int(listing->texts.size()), std::memory_order_relaxed);
  Kept &k = kept();
  std::lock_guard lock(k.mutex);
  k.names = ok ? std::move(listing) : nullptr;
}

/** Development (`switch_names_verify_`): where this thread's last #read spent its time, in
 * seconds: taking the kept names, the folder's stamp before, the search with the newest files'
 * text, the stamp after. Written only while `parts_wanted` (set by #verify_log's first call). */
struct ReadParts {
  double take = 0.0, stamp_before = 0.0, search = 0.0, stamp_after = 0.0;
  /** The newest files' answers: kept (stamp unchanged) or read. */
  int texts_kept = 0, texts_read = 0;
};
static thread_local ReadParts read_parts;
static std::atomic<bool> parts_wanted = false;

/** Whether the folder is still as it was when `names` were listed. */
static bool is_current(const Names &names)
{
  Stamp now;
  return folder_stamp(names.folder, now) && now == names.stamp;
}

void refresh_if_changed(const bool keep_file_texts)
{
  const std::shared_ptr<const Names> names = kept_names();
  if (names && is_current(*names) && (!keep_file_texts || !names->texts.empty() ||
                                      names->ascii_names.empty()))
  {
    return;
  }
  refresh(keep_file_texts);
}

bool read(const std::vector<std::string> &prefixes,
          const SuffixNewerFn suffix_newer,
          const SuffixOkFn suffix_ok,
          const bool use_file_texts,
          std::map<std::string, bool> &r_values)
{
  const bool parts = parts_wanted.load(std::memory_order_relaxed);
  const double p0 = parts ? CACurrentMediaTime() : 0.0;
  const std::shared_ptr<const Names> kept = kept_names();
  const double p1 = parts ? CACurrentMediaTime() : 0.0;
  const bool current = kept && is_current(*kept);
  const double p2 = parts ? CACurrentMediaTime() : 0.0;
  if (parts) {
    read_parts = ReadParts();
    read_parts.take = p1 - p0;
    read_parts.stamp_before = p2 - p1;
  }
  if (!current) {
    return false;
  }
  std::vector<const std::string *> newest(prefixes.size(), nullptr);
  std::vector<std::string> newest_suffix(prefixes.size());
  std::vector<bool> prefix_ascii(prefixes.size());
  for (size_t i = 0; i < prefixes.size(); i++) {
    if (prefixes[i].empty()) {
      /* (`hasPrefix:` is never true for an empty prefix; left to the listing.) */
      return false;
    }
    prefix_ascii[i] = all_ascii(prefixes[i]);
  }
  std::map<std::string, bool> values;
  @autoreleasepool {
    for (size_t i = 0; i < prefixes.size(); i++) {
      const std::string &prefix = prefixes[i];
      const auto take = [&](const std::string &name) {
        std::string suffix = name.substr(prefix.size());
        if (!suffix_ok(suffix)) {
          /* (Another name that starts with this one, or not a switch file: as the listing.) */
          return;
        }
        if (newest[i] == nullptr || suffix_newer(suffix, newest_suffix[i])) {
          newest[i] = &name;
          newest_suffix[i] = std::move(suffix);
        }
      };
      /* All ASCII: the bytes say what `-[NSString hasPrefix:]` says, and the names with the
       * prefix follow each other. */
      size_t first_other = 0;
      if (prefix_ascii[i]) {
        for (auto name = std::lower_bound(
                 kept->ascii_names.begin(), kept->ascii_names.end(), prefix);
             name != kept->ascii_names.end() && name->compare(0, prefix.size(), prefix) == 0;
             ++name)
        {
          take(*name);
        }
        first_other = kept->ascii_names.size();
      }
      /* Otherwise the listing's own test (it knows composed characters). */
      NSString *ns_prefix = [NSString stringWithUTF8String:prefix.c_str()];
      if (ns_prefix == nil) {
        return false;
      }
      const size_t total = kept->ascii_names.size() + kept->other_names.size();
      for (size_t n = first_other; n < total; n++) {
        const std::string &name = n < kept->ascii_names.size() ?
                                      kept->ascii_names[n] :
                                      kept->other_names[n - kept->ascii_names.size()];
        NSString *ns_name = [NSString stringWithUTF8String:name.c_str()];
        if (ns_name == nil) {
          return false;
        }
        if (![ns_name hasPrefix:ns_prefix]) {
          continue;
        }
        if (name.size() < prefix.size()) {
          /* (A composed-character match shorter than the prefix's bytes: left to the listing.) */
          return false;
        }
        take(name);
      }
    }
    /* The newest files' text, as the listing reads it. */
    NSString *docs = [NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    if (docs == nil) {
      return false;
    }
    for (size_t i = 0; i < prefixes.size(); i++) {
      bool on = false;
      if (newest[i] != nullptr) {
        /* SHARiT: the answer kept by the background listing, while the file is unchanged. */
        bool known = false;
        if (use_file_texts) {
          const auto found = kept->texts.find(*newest[i]);
          FileStamp now;
          if (found != kept->texts.end() &&
              file_stamp((kept->folder + "/" + *newest[i]).c_str(), now) &&
              now == found->second.stamp)
          {
            on = found->second.on;
            known = true;
          }
        }
        if (!known) {
          NSString *ns_name = [NSString stringWithUTF8String:newest[i]->c_str()];
          if (ns_name == nil) {
            return false;
          }
          on = read_on([docs stringByAppendingPathComponent:ns_name]);
        }
        if (parts) {
          (known ? read_parts.texts_kept : read_parts.texts_read)++;
        }
      }
      values[prefixes[i]] = on;
    }
  }
  /* The folder may have changed while the names were read: then a listing decides. */
  const double p3 = parts ? CACurrentMediaTime() : 0.0;
  const bool still_current = is_current(*kept);
  if (parts) {
    read_parts.search = p3 - p2;
    read_parts.stamp_after = CACurrentMediaTime() - p3;
  }
  if (!still_current) {
    return false;
  }
  for (const auto &item : values) {
    r_values[item.first] = item.second;
  }
  return true;
}

void verify_log(const char *prefix,
                const bool from_names,
                const bool value,
                const bool listed,
                const double names_seconds,
                const double listed_seconds)
{
  /* (From the next lookup on, #read also times its parts.) */
  parts_wanted.store(true, std::memory_order_relaxed);
  const ReadParts parts = read_parts;
  static std::mutex log_mutex;
  std::lock_guard lock(log_mutex);
  @autoreleasepool {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    if (docs == nil) {
      return;
    }
    /* In `run`, not in Documents itself: a new file there would change the folder's stamp. */
    NSString *path = [docs stringByAppendingPathComponent:@"run/switch_names_verify.txt"];
    FILE *file = fopen(path.fileSystemRepresentation, "a");
    if (file == nullptr) {
      return;
    }
    /* A line per launch, so a test can tell this launch's lookups from earlier ones. */
    static bool launch_written = false;
    if (!launch_written) {
      launch_written = true;
      fprintf(file, "launch %d\n", int(getpid()));
    }
    if (from_names) {
      fprintf(file,
              "%s names %d listing %d %s names %.3f ms listing %.3f ms"
              " (take %.3f stamp %.3f search %.3f stamp %.3f; %s thread; file kept %d read %d;"
              " last refresh %.1f ms, %d kept)\n",
              prefix,
              int(value),
              int(listed),
              value == listed ? "equal" : "DIFFERENT",
              names_seconds * 1e3,
              listed_seconds * 1e3,
              parts.take * 1e3,
              parts.stamp_before * 1e3,
              parts.search * 1e3,
              parts.stamp_after * 1e3,
              NSThread.isMainThread ? "main" : "other",
              parts.texts_kept,
              parts.texts_read,
              last_refresh_seconds.load(std::memory_order_relaxed) * 1e3,
              last_refresh_texts.load(std::memory_order_relaxed));
    }
    else {
      fprintf(file,
              "%s listed %d (names not current) listing %.3f ms\n",
              prefix,
              int(value),
              listed_seconds * 1e3);
    }
    fclose(file);
  }
}

}  // namespace blender::gpu::ios_switch_names
