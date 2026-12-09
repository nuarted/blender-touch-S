/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup gpu
 *
 * iOS: shader compile timings (see mtl_ios_shader_stats.hh).
 */

#include "mtl_ios_shader_stats.hh"
#include "mtl_ios_switch_names.hh"

#include <cstdio>
#include <cstring>
#include <map>
#include <atomic>
#include <mutex>
#include <string>
#include <vector>

#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <unistd.h>

#include <QuartzCore/QuartzCore.h>

namespace blender::gpu::ios_shader_stats {

static std::mutex g_lock;
static double g_seconds[int(Step::Count)] = {};
static int g_count[int(Step::Count)] = {};
/** The slowest single compile since the last report. */
static double g_slowest = 0.0;

void record(const Step step, const double seconds)
{
  std::lock_guard<std::mutex> lock(g_lock);
  g_seconds[int(step)] += seconds;
  g_count[int(step)]++;
  g_slowest = seconds > g_slowest ? seconds : g_slowest;
}

static std::mutex g_gpu_lock;
static double g_gpu_busy = 0.0, g_cpu_wait = 0.0, g_gpu_first = 0.0, g_gpu_last = 0.0;
static int g_gpu_buffers = 0, g_waits = 0;

/* `_sharit_frame.finish()` (benchmarks): GPU busy time and buffers since its previous call, and
 * the main command buffers committed and completed (it waits for their completion handlers). */
static double g_bench_busy = 0.0, g_bench_last = 0.0;
static int g_bench_buffers = 0;
static std::atomic<int64_t> g_main_committed{0}, g_main_completed{0};

void record_main_commit()
{
  g_main_committed++;
}

void record_main_completed()
{
  g_main_completed++;
}

void record_gpu(id<MTLCommandBuffer> command_buffer)
{
  const double start = command_buffer.GPUStartTime, end = command_buffer.GPUEndTime;
  if (end <= start || start <= 0.0) {
    return;
  }
  std::lock_guard<std::mutex> lock(g_gpu_lock);
  {
    const double from = start > g_bench_last ? start : g_bench_last;
    if (end > from) {
      g_bench_busy += end - from;
    }
    g_bench_last = end > g_bench_last ? end : g_bench_last;
    g_bench_buffers++;
  }
  /* Busy time as the union of the buffers' spans (they can overlap on the GPU). */
  const double from = start > g_gpu_last ? start : g_gpu_last;
  if (end > from) {
    g_gpu_busy += end - from;
  }
  g_gpu_last = end > g_gpu_last ? end : g_gpu_last;
  g_gpu_buffers++;
}

void record_wait(const double seconds)
{
  std::lock_guard<std::mutex> lock(g_gpu_lock);
  g_cpu_wait += seconds;
  g_waits++;
}

id<MTLFunction> new_function(id<MTLLibrary> library,
                             NSString *name,
                             MTLFunctionConstantValues *values,
                             NSError **r_error)
{
  const double start = CACurrentMediaTime();
  id<MTLFunction> function = [library newFunctionWithName:name
                                           constantValues:values
                                                    error:r_error];
  record(Step::Function, CACurrentMediaTime() - start);
  return function;
}

/**
 * Development switches: the newest `Documents/<prefix><n>` file says "on". Newest: the largest
 * number after the prefix (#suffix_newer). A file counts for a switch only when everything after
 * the switch's name is digits (#switch_suffix_ok): a name is never read as another's prefix
 * (`sharit_seq_` read `sharit_seq_log_<ms>` until 2026-11-25).
 *
 * Lookups only read a cache, so they cost nothing inside brush dabs or frames (the Documents
 * folder holds hundreds of files on test devices; listing it takes milliseconds). The cache is
 * made again on a background queue whenever a file appears in or leaves the folder (a watch on
 * the folder), and every few seconds while switches are being looked up (in case the watch
 * misses something). A prefix asked for the first time is read right away, once.
 */
struct SwitchCache {
  std::mutex mutex;
  /** Prefix: whether its newest file says "on". */
  std::map<std::string, bool> values;
  bool watching = false;
  /** A lookup happened since the last timed refresh. */
  bool used = false;
};

static SwitchCache &switch_cache()
{
  static SwitchCache cache;
  return cache;
}

/**
 * Whether switch file suffix `a` is newer than `b`: suffixes starting with digits compare by that
 * number (`_100` is newer than `_99`, epoch seconds and counters alike), then by the rest of the
 * suffix; a numbered suffix is newer than one without digits; those compare as text.
 */
static bool suffix_newer(const std::string &a, const std::string &b)
{
  const auto split = [](const std::string &suffix, uint64_t &r_number, std::string &r_rest) {
    size_t digits = 0;
    r_number = 0;
    while (digits < suffix.size() && suffix[digits] >= '0' && suffix[digits] <= '9') {
      const uint64_t digit = uint64_t(suffix[digits] - '0');
      r_number = r_number > (UINT64_MAX - digit) / 10 ? UINT64_MAX : r_number * 10 + digit;
      digits++;
    }
    r_rest = suffix.substr(digits);
    return digits > 0;
  };
  uint64_t number_a, number_b;
  std::string rest_a, rest_b;
  const bool numbered_a = split(a, number_a, rest_a);
  const bool numbered_b = split(b, number_b, rest_b);
  if (numbered_a != numbered_b) {
    return numbered_a;
  }
  if (!numbered_a) {
    return a > b;
  }
  if (number_a != number_b) {
    return number_a > number_b;
  }
  return rest_a > rest_b;
}

/** Whether `suffix` (what follows a switch's name in a file name) makes the file one of that
 * switch's: digits, at least one, and nothing else. */
static bool switch_suffix_ok(const std::string &suffix)
{
  if (suffix.empty()) {
    return false;
  }
  for (const char c : suffix) {
    if (c < '0' || c > '9') {
      return false;
    }
  }
  return true;
}

/** For each prefix, whether its newest file says "on" (one listing of the folder). */
static std::map<std::string, bool> read_switches(const std::vector<std::string> &prefixes)
{
  std::map<std::string, bool> result;
  @autoreleasepool {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:docs
                                                                                      error:nil];
    std::vector<NSString *> newest(prefixes.size(), nil);
    std::vector<std::string> newest_suffix(prefixes.size());
    std::vector<NSString *> ns_prefixes;
    for (const std::string &prefix : prefixes) {
      ns_prefixes.push_back(@(prefix.c_str()));
    }
    for (NSString *name in names) {
      for (size_t i = 0; i < prefixes.size(); i++) {
        if (![name hasPrefix:ns_prefixes[i]]) {
          continue;
        }
        const std::string suffix = name.UTF8String + prefixes[i].size();
        if (!switch_suffix_ok(suffix)) {
          continue;
        }
        if (newest[i] == nil || suffix_newer(suffix, newest_suffix[i])) {
          newest[i] = name;
          newest_suffix[i] = suffix;
        }
      }
    }
    for (size_t i = 0; i < prefixes.size(); i++) {
      bool on = false;
      if (newest[i]) {
        NSString *text = [NSString
            stringWithContentsOfFile:[docs stringByAppendingPathComponent:newest[i]]
                            encoding:NSUTF8StringEncoding
                               error:nil];
        on = [[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
            isEqualToString:@"on"];
      }
      result[prefixes[i]] = on;
    }
  }
  return result;
}

static bool dev_switch(const char *prefix);

/** SHARiT: the kept folder names' own switches (always read by a listing, see #dev_switch). */
static const char *NAMES_OFF = "switch_names_off_";
static const char *NAMES_VERIFY = "switch_names_verify_";
static const char *TEXTS_OFF = "switch_texts_off_";

static bool names_off()
{
  return dev_switch(NAMES_OFF);
}

/** Whether the kept names also keep the newest switch files' answers (`mtl_ios_switch_names.hh`). */
static bool texts_on()
{
  return !dev_switch(TEXTS_OFF);
}

/** Reads every known prefix again (on the background queue). `timed`: only if one was used. */
static void refresh_switches(const bool timed)
{
  SwitchCache &cache = switch_cache();
  std::vector<std::string> prefixes;
  {
    std::lock_guard lock(cache.mutex);
    if (timed && !cache.used) {
      return;
    }
    cache.used = false;
    for (const auto &item : cache.values) {
      prefixes.push_back(item.first);
    }
  }
  if (prefixes.empty()) {
    return;
  }
  /* SHARiT: from the kept names when they are current (`mtl_ios_switch_names.hh`). */
  std::map<std::string, bool> values;
  if (names_off() ||
      !ios_switch_names::read(prefixes, suffix_newer, switch_suffix_ok, texts_on(), values))
  {
    values = read_switches(prefixes);
  }
  std::lock_guard lock(cache.mutex);
  for (const auto &item : values) {
    cache.values[item.first] = item.second;
  }
}

/** Called once, with the mutex held: the folder watch and the timed refresh. */
static void start_watching()
{
  dispatch_queue_t queue = dispatch_queue_create(
      "SHARiT dev switches",
      dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
  @autoreleasepool {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    const int fd = open(docs.fileSystemRepresentation, O_EVTONLY);
    if (fd >= 0) {
      dispatch_source_t watch = dispatch_source_create(
          DISPATCH_SOURCE_TYPE_VNODE, uintptr_t(fd), DISPATCH_VNODE_WRITE, queue);
      if (watch) {
        dispatch_source_set_event_handler(watch, ^{
          if (!names_off()) {
            ios_switch_names::refresh(texts_on());
          }
          refresh_switches(false);
        });
        dispatch_resume(watch);
      }
      else {
        close(fd);
      }
    }
  }
  dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
  if (timer) {
    dispatch_source_set_timer(timer,
                              dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                              2 * NSEC_PER_SEC,
                              NSEC_PER_SEC / 2);
    dispatch_source_set_event_handler(timer, ^{
      if (!names_off()) {
        ios_switch_names::refresh_if_changed(texts_on());
      }
      refresh_switches(true);
    });
    dispatch_resume(timer);
  }
  /* SHARiT: the folder's names, for the first lookups to come. (Later, on the queue: the caller
   * holds the cache's mutex.) */
  dispatch_async(queue, ^{
    if (!names_off()) {
      ios_switch_names::refresh(texts_on());
    }
  });
}

static bool dev_switch(const char *prefix)
{
  SwitchCache &cache = switch_cache();
  {
    std::lock_guard lock(cache.mutex);
    if (!cache.watching) {
      cache.watching = true;
      start_watching();
    }
    cache.used = true;
    const auto found = cache.values.find(prefix);
    if (found != cache.values.end()) {
      return found->second;
    }
  }
  /* First lookup of this prefix: read now (once); the background refreshes keep it current.
   * SHARiT: from the kept folder names when they are current, which saves listing the folder on
   * this thread (`mtl_ios_switch_names.hh`); its own two switches always by a listing. */
  bool on = false;
  bool from_names = false;
  const bool own = strcmp(prefix, NAMES_OFF) == 0 || strcmp(prefix, NAMES_VERIFY) == 0 ||
                   strcmp(prefix, TEXTS_OFF) == 0;
  const bool verify = !own && dev_switch(NAMES_VERIFY);
  const double t0 = verify ? CACurrentMediaTime() : 0.0;
  if (!own && !names_off()) {
    std::map<std::string, bool> values;
    if (ios_switch_names::read({prefix}, suffix_newer, switch_suffix_ok, texts_on(), values)) {
      on = values[prefix];
      from_names = true;
    }
  }
  const double t1 = verify ? CACurrentMediaTime() : 0.0;
  if (!from_names) {
    on = read_switches({prefix})[prefix];
    if (verify) {
      ios_switch_names::verify_log(prefix, false, on, on, 0.0, CACurrentMediaTime() - t1);
    }
  }
  else if (verify) {
    const bool listed = read_switches({prefix})[prefix];
    ios_switch_names::verify_log(prefix, true, on, listed, t1 - t0, CACurrentMediaTime() - t1);
  }
  std::lock_guard lock(cache.mutex);
  cache.values.emplace(prefix, on);
  return on;
}

bool labels_enabled()
{
  return dev_switch("gpu_labels_");
}

}  // namespace blender::gpu::ios_shader_stats

using namespace blender::gpu::ios_shader_stats;

extern "C" void GPU_ios_bench_wait_completed(const double timeout_seconds)
{
  const double until = CACurrentMediaTime() + timeout_seconds;
  while (g_main_completed.load() < g_main_committed.load() && CACurrentMediaTime() < until) {
    usleep(50);
  }
}

extern "C" void GPU_ios_bench_take(double *r_gpu_ms, int *r_buffers)
{
  std::lock_guard<std::mutex> lock(g_gpu_lock);
  *r_gpu_ms = g_bench_busy * 1000.0;
  *r_buffers = g_bench_buffers;
  g_bench_busy = 0.0;
  g_bench_buffers = 0;
}

/** One line of compile timings since the last call ("" when nothing compiled). */
extern "C" void GPU_ios_shader_stats(char *buffer, const int size)
{
  std::lock_guard<std::mutex> lock(g_lock);
  buffer[0] = '\0';
  int total = 0;
  for (int i = 0; i < int(Step::Count); i++) {
    total += g_count[i];
  }
  if (total == 0) {
    return;
  }
  snprintf(buffer,
           size_t(size),
           "shaders: library %d (%.0f ms), function %d (%.0f ms), render pso %d (%.0f ms), "
           "compute pso %d (%.0f ms), slowest %.0f ms",
           g_count[0],
           g_seconds[0] * 1000.0,
           g_count[1],
           g_seconds[1] * 1000.0,
           g_count[2],
           g_seconds[2] * 1000.0,
           g_count[3],
           g_seconds[3] * 1000.0,
           g_slowest * 1000.0);
  for (int i = 0; i < int(Step::Count); i++) {
    g_seconds[i] = 0.0;
    g_count[i] = 0;
  }
  g_slowest = 0.0;
}

/** GPU busy time, CPU waits for the GPU, and command buffers since the last call. */
extern "C" void GPU_ios_gpu_stats(double *r_gpu_busy, double *r_cpu_wait, int *r_buffers, int *r_waits)
{
  std::lock_guard<std::mutex> lock(blender::gpu::ios_shader_stats::g_gpu_lock);
  *r_gpu_busy = blender::gpu::ios_shader_stats::g_gpu_busy;
  *r_cpu_wait = blender::gpu::ios_shader_stats::g_cpu_wait;
  *r_buffers = blender::gpu::ios_shader_stats::g_gpu_buffers;
  *r_waits = blender::gpu::ios_shader_stats::g_waits;
  blender::gpu::ios_shader_stats::g_gpu_busy = 0.0;
  blender::gpu::ios_shader_stats::g_cpu_wait = 0.0;
  blender::gpu::ios_shader_stats::g_gpu_buffers = 0;
  blender::gpu::ios_shader_stats::g_waits = 0;
}

extern "C" bool GPU_ios_labels_enabled()
{
  return blender::gpu::ios_shader_stats::labels_enabled();
}

/** Development (iOS): a named switch file in Documents (see `dev_switch`). */
extern "C" bool GPU_ios_dev_switch(const char *prefix)
{
  return blender::gpu::ios_shader_stats::dev_switch(prefix);
}
