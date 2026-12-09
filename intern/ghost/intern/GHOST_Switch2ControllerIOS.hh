/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup GHOST
 *
 * Nintendo Switch 2 controllers (Joy-Con 2 L / R, Pro Controller 2, NSO GameCube) over
 * Bluetooth LE. iPadOS does not recognize them as game controllers (they speak a private GATT
 * protocol rather than HID), so SHARiT talks to them directly with CoreBluetooth and reports them
 * through the same #GHOST_GamepadState as Apple's GameController framework.
 */

#pragma once

#include <string>

#include "GHOST_Types.hh"

/**
 * Snapshot of the connected Switch 2 controller. The first call starts the Bluetooth scan (and,
 * the first time ever, iPadOS asks for Bluetooth permission).
 *
 * \return false while no Switch 2 controller is connected and streaming.
 */
bool GHOST_Switch2Controller_getState(GHOST_GamepadState &r_state);

/**
 * SHARiT: whether Preferences > Navigation > Gamepad is on screen (renewed about each second
 * while it is; a "wanted" lapses after 3 s). While it is, the Joy-Con's battery level is sampled:
 * once, then every 60 s (`GHOST_Switch2ControllerIOS.mm`, #BatterySampler). Any thread.
 */
void GHOST_Switch2Controller_setBatteryWanted(bool on);

/**
 * SHARiT test bench: drive the battery sampler through a stand-in link with recorded reports and
 * a clock of the bench's own (the ops: `GHOSTSwitch2Driver -bench:value:report:`). Returns
 * "<mode>|<switches asked for since the last call>|<power info>|<lost>".
 */
std::string GHOST_Switch2Controller_bench(const char *op,
                                          double value,
                                          const uint8_t *report,
                                          size_t length);
