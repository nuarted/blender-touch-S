/* SPDX-FileCopyrightText: 2026 -=S=-
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

#pragma once

/** \file
 * \ingroup bli
 *
 * -=S=-: the speed paths' switches (the Grease Pencil rebuild, 2026-12-10).
 *
 * Every -=S=- speed path asks `sharit::switch_on("<name>")` and takes Blender's own path when it
 * is false, so a test can compare the two. Tests and iPad scripts set a switch with
 * `_sharit_frame.gp_switch("<name>", True / False)` and give it back to its default with
 * `_sharit_frame.gp_switch("<name>", None)`; `_sharit_frame.gp_switch("<name>")` reads it.
 *
 * Header only and standard library only, so GHOST (`intern/ghost`, by relative include
 * "../../../source/blender/blenlib/BLI_sharit_switch.hh") and Blender's modules share one table.
 * Names: lower case with underscores, starting "gp_" for the Grease Pencil rebuild.
 */

#include <atomic>
#include <iterator>
#include <mutex>
#include <string>
#include <unordered_map>

namespace sharit {

struct SwitchTable {
  std::mutex mutex;
  /* 0 off, 1 on; a name not in the table has its call site's default. */
  std::unordered_map<std::string, int> values;
  /* How many names are set: while 0, a call returns its default without locking. */
  std::atomic<int> count{0};
};

inline SwitchTable &switch_table()
{
  static SwitchTable table;
  return table;
}

/** \a value: 1 on, 0 off, -1 back to the call site's default. */
inline void switch_set(const char *name, const int value)
{
  SwitchTable &table = switch_table();
  std::lock_guard lock(table.mutex);
  if (value < 0) {
    table.values.erase(name);
  }
  else {
    table.values[name] = value ? 1 : 0;
  }
  table.count.store(int(table.values.size()), std::memory_order_release);
}

/** 1 on, 0 off, -1 not set. */
inline int switch_get(const char *name)
{
  SwitchTable &table = switch_table();
  if (table.count.load(std::memory_order_acquire) == 0) {
    return -1;
  }
  std::lock_guard lock(table.mutex);
  const auto it = table.values.find(name);
  return it == table.values.end() ? -1 : it->second;
}

inline bool switch_on(const char *name, const bool default_on = true)
{
  const int value = switch_get(name);
  return value < 0 ? default_on : value == 1;
}

/* -------------------------------------------------------------------- */
/** \name Counters and notes: what a speed path decided, for tests and iPad scripts
 *
 * `counter_add("gp_eevee_left_out.left")` counts, `note_set("gp_eevee_left_out.why", text)`
 * keeps the newest text. Python: `_sharit_frame.gp_counters(prefix, reset=False)` returns
 * {name: int or str} for every name starting with prefix, and clears them with reset=True.
 * Each call takes a lock: call them once per frame or per decision, not per point.
 * \{ */

struct CounterTable {
  std::mutex mutex;
  std::unordered_map<std::string, long long> counts;
  std::unordered_map<std::string, std::string> notes;
};

inline CounterTable &counter_table()
{
  static CounterTable table;
  return table;
}

inline void counter_add(const char *name, const long long n = 1)
{
  CounterTable &table = counter_table();
  std::lock_guard lock(table.mutex);
  table.counts[name] += n;
}

inline void note_set(const char *name, const char *text)
{
  CounterTable &table = counter_table();
  std::lock_guard lock(table.mutex);
  table.notes[name] = text ? text : "";
}

/** Calls \a fn(name, count) and \a gn(name, text) for every name starting with \a prefix;
 * with \a reset, removes them afterwards. */
template<typename CountFn, typename NoteFn>
inline void counters_visit(const char *prefix, const bool reset, CountFn fn, NoteFn gn)
{
  CounterTable &table = counter_table();
  std::lock_guard lock(table.mutex);
  const std::string pre = prefix ? prefix : "";
  for (auto it = table.counts.begin(); it != table.counts.end();) {
    if (it->first.compare(0, pre.size(), pre) == 0) {
      fn(it->first.c_str(), it->second);
      it = reset ? table.counts.erase(it) : std::next(it);
    }
    else {
      ++it;
    }
  }
  for (auto it = table.notes.begin(); it != table.notes.end();) {
    if (it->first.compare(0, pre.size(), pre) == 0) {
      gn(it->first.c_str(), it->second.c_str());
      it = reset ? table.notes.erase(it) : std::next(it);
    }
    else {
      ++it;
    }
  }
}

/** \} */

}  // namespace sharit
