/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup wm
 *
 * SHARiT (editors, 12-06): whether the development script runner (`run_dropped_scripts`,
 * `wm_ios_native_ui.cc`: a `.py` file in `Documents/run/` runs inside the app) may run in this
 * install. `Documents` is open to the Files app, so a runner in a distributed app would run any
 * file anyone drops there. It is on only in our own development installs:
 *
 * - the app carries an embedded provisioning profile (an App Store install has none),
 * - that profile grants `get-task-allow` (a development profile; TestFlight and Ad Hoc ones don't),
 * - and the app is signed by our team (the signed entitlements' team, read from the running app,
 *   not from Info.plist). A side-loaded beta (decision 23: AltStore or SideStore) is re-signed with
 *   each user's own free development certificate and team, so it has the first two but not this.
 *
 * The decision alone, with no system calls, so a host check can try it with any facts
 * (`tools/sharit/checks/check_script_runner_gate.py`).
 */

#pragma once

#include <string>

namespace blender::wm::ios_script_runner {

/** Our Apple developer team: the bench copies and the user's own development installs. */
inline constexpr const char *k_our_team = "Y5N465VUQG";

/** What the running app says about itself. */
struct Facts {
  /** It carries `embedded.mobileprovision`. */
  bool has_profile = false;
  /** The profile's entitlements grant `get-task-allow`. */
  bool get_task_allow = false;
  /** The team in the app's own signed entitlements ("" when none was found). */
  std::string team;
};

struct Decision {
  bool on = false;
  /** Why, in a few words, for the launch log. */
  std::string why;
};

inline Decision decide(const Facts &facts, const char *our_team = k_our_team)
{
  if (!facts.has_profile) {
    return {false, "no embedded profile (a distributed build)"};
  }
  if (!facts.get_task_allow) {
    return {false, "the profile has no get-task-allow (not a development profile)"};
  }
  if (facts.team.empty()) {
    return {false, "no team in the app's signed entitlements"};
  }
  if (facts.team != our_team) {
    return {false, "signed by team " + facts.team + ", not ours (a re-signed install)"};
  }
  return {true, "development profile with get-task-allow, signed by our team " + facts.team};
}

}  // namespace blender::wm::ios_script_runner
