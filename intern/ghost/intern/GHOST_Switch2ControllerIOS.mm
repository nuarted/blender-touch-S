/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup GHOST
 *
 * Nintendo Switch 2 controllers over Bluetooth LE, read with CoreBluetooth.
 *
 * Written from the community's protocol notes (ndeadly/switch2_controller_research,
 * trevlars/switch2-controllers-linux, and the write-up in Peterksharma/switch2mac): the GATT
 * UUIDs, the "0x91" command framing, the input report layout and stick calibration.
 *
 * - Pairing: hold the controller's Sync button (on a Joy-Con, the small button on the rail) until
 *   the player LEDs sweep; a controller already paired with a console also connects when it
 *   advertises after a button press. No Bluetooth (SMP) pairing: the controller drops such links.
 * - One controller at a time, the first one found. Solo Joy-Cons are read held upright: their one
 *   stick is the left stick.
 * - CoreBluetooth hosts lose the link ~15 s after the host's last write, so a 1 Hz player-LED
 *   write keeps it open.
 *
 * Compiled with ARC. All CoreBluetooth work runs on one serial queue; the decoded state is
 * handed to the main thread under a mutex.
 */

#include "GHOST_Switch2ControllerIOS.hh"

#import <CoreBluetooth/CoreBluetooth.h>
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <deque>
#include <mutex>
#include <string>

namespace {

constexpr uint16_t kNintendoCompanyID = 0x0553;
constexpr uint16_t kNintendoVendorID = 0x057E;

enum class Model : uint16_t {
  JoyConR = 0x2066,
  JoyConL = 0x2067,
  Pro = 0x2069,
  GameCube = 0x2073,
};

bool model_from_pid(const uint16_t pid, Model &r_model)
{
  switch (pid) {
    case uint16_t(Model::JoyConR):
    case uint16_t(Model::JoyConL):
    case uint16_t(Model::Pro):
    case uint16_t(Model::GameCube):
      r_model = Model(pid);
      return true;
  }
  return false;
}

const char *model_name(const Model model)
{
  switch (model) {
    case Model::JoyConL:
      return "Joy-Con 2 (L)";
    case Model::JoyConR:
      return "Joy-Con 2 (R)";
    case Model::Pro:
      return "Pro Controller 2";
    case Model::GameCube:
      return "NSO GameCube Controller";
  }
  return "Switch 2 Controller";
}

/* GATT characteristics. */
NSString *const kInputReportUUID = @"AB7DE9BE-89FE-49AD-828F-118F09DF7FD2";
NSString *const kCommandWriteUUID = @"649D4AC9-8EB7-4E6C-AF44-1EA54FE5F005";
NSString *const kCommandResponseUUID = @"C765A961-D9D8-4D36-A20A-5315B111836A";

/* Commands (byte 0) and sub-commands (byte 3) of the 0x91 protocol. */
constexpr uint8_t kCmdMemory = 0x02, kSubMemoryRead = 0x04;
constexpr uint8_t kCmdLEDs = 0x09, kSubLEDsSetPlayer = 0x07;
constexpr uint8_t kCmdFeature = 0x0C, kSubFeatureInit = 0x02, kSubFeatureEnable = 0x04;

/**
 * Feature mask: buttons + sticks (0x03), motion (0x04), battery (0x20), magnetometer (0x80): the
 * mask known to stream on every model. Leaves out the Joy-Con optical mouse (0x10), whose sensor
 * would only drain the battery here; 0xFF gives Joy-Cons phantom ZL / ZR presses.
 */
constexpr uint8_t kFeatureFlags = 0xA7;

/* Memory addresses of the stick calibration blocks (user slots read 0xFFFFFF when unset). */
constexpr uint32_t kFactoryStick1 = 0x000130A8, kFactoryStick2 = 0x000130E8;
constexpr uint32_t kUserStick1 = 0x001FC042, kUserStick2 = 0x001FC062;

/* Input report button bits (32-bit little-endian at byte 4). */
enum : uint32_t {
  kBtnY = 0x00000001,
  kBtnX = 0x00000002,
  kBtnB = 0x00000004,
  kBtnA = 0x00000008,
  kBtnRightUnitSR = 0x00000010,
  kBtnRightUnitSL = 0x00000020,
  kBtnR = 0x00000040,
  kBtnZR = 0x00000080,
  kBtnMinus = 0x00000100,
  kBtnPlus = 0x00000200,
  kBtnRStick = 0x00000400,
  kBtnLStick = 0x00000800,
  kBtnHome = 0x00001000,
  kBtnCapture = 0x00002000,
  kBtnDown = 0x00010000,
  kBtnUp = 0x00020000,
  kBtnRight = 0x00040000,
  kBtnLeft = 0x00080000,
  /* The two rail buttons of the left unit (sources disagree on which one is SL). */
  kBtnLeftUnitRail1 = 0x00100000,
  kBtnLeftUnitRail2 = 0x00200000,
  kBtnL = 0x00400000,
  kBtnZL = 0x00800000,
};

uint16_t read_u16(const uint8_t *p)
{
  return uint16_t(p[0] | (p[1] << 8));
}

uint32_t read_u32(const uint8_t *p)
{
  return uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) |
         (uint32_t(p[3]) << 24);
}

/** Three bytes: two packed 12-bit values (0..4095), X in the low bits. */
void read_stick(const uint8_t *p, float &r_x, float &r_y)
{
  const uint32_t v = uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16);
  r_x = float(v & 0xFFF);
  r_y = float(v >> 12);
}

/** Stick calibration: center, then the reach above and below it, per axis. */
struct StickCalibration {
  float center[2] = {2048.0f, 2048.0f};
  float reach_max[2] = {1400.0f, 1400.0f};
  float reach_min[2] = {1400.0f, 1400.0f};

  static bool from_block(NSData *data, StickCalibration &r_cal)
  {
    if (data.length < 9) {
      return false;
    }
    const uint8_t *p = static_cast<const uint8_t *>(data.bytes);
    if (p[0] == 0xFF && p[1] == 0xFF && p[2] == 0xFF) {
      return false; /* Unset user slot. */
    }
    read_stick(p, r_cal.center[0], r_cal.center[1]);
    read_stick(p + 3, r_cal.reach_max[0], r_cal.reach_max[1]);
    read_stick(p + 6, r_cal.reach_min[0], r_cal.reach_min[1]);
    return true;
  }

  /** Raw 12-bit pair to -1..1, up and right positive. */
  void apply(const uint8_t *p, float &r_x, float &r_y) const
  {
    float raw[2];
    read_stick(p, raw[0], raw[1]);
    float out[2];
    for (int i = 0; i < 2; i++) {
      const float d = raw[i] - center[i];
      if (d >= 0.0f) {
        out[i] = reach_max[i] > 0.0f ? std::min(d / reach_max[i], 1.0f) : 0.0f;
      }
      else {
        out[i] = reach_min[i] > 0.0f ? -std::min(-d / reach_min[i], 1.0f) : 0.0f;
      }
    }
    r_x = out[0];
    r_y = out[1];
  }
};

/**
 * The controller's buttons as #GHOST_GamepadState, by position rather than by label (Nintendo's
 * A is on the right, Apple's on the bottom).
 */
void map_buttons(const Model model, const uint32_t b, GHOST_GamepadState &s)
{
  auto set = [&](const bool on, const GHOST_TGamepadButton flag) {
    if (on) {
      s.buttons |= uint32_t(flag);
    }
  };
  set(b & kBtnUp, GHOST_kGamepadButtonUp);
  set(b & kBtnDown, GHOST_kGamepadButtonDown);
  set(b & kBtnLeft, GHOST_kGamepadButtonLeft);
  set(b & kBtnRight, GHOST_kGamepadButtonRight);
  set(b & kBtnB, GHOST_kGamepadButtonA);
  set(b & kBtnA, GHOST_kGamepadButtonB);
  set(b & kBtnY, GHOST_kGamepadButtonX);
  set(b & kBtnX, GHOST_kGamepadButtonY);
  set(b & kBtnL, GHOST_kGamepadButtonLeftShoulder);
  set(b & kBtnR, GHOST_kGamepadButtonRightShoulder);
  set(b & kBtnLStick, GHOST_kGamepadButtonLeftStick);
  set(b & kBtnRStick, GHOST_kGamepadButtonRightStick);
  set(b & kBtnMinus, GHOST_kGamepadButtonSelect);
  set(b & kBtnPlus, GHOST_kGamepadButtonStart);
  set(b & kBtnHome, GHOST_kGamepadButtonHome);
  if (b & kBtnZL) {
    s.left_trigger = 1.0f;
  }
  if (b & kBtnZR) {
    s.right_trigger = 1.0f;
  }

  switch (model) {
    case Model::JoyConL:
      /* Held upright on its own it has no face buttons: the rail buttons confirm (A) and cancel
       * (B), and so does Capture (B), which sits under the thumb. */
      set(b & kBtnLeftUnitRail1, GHOST_kGamepadButtonA);
      set(b & kBtnLeftUnitRail2, GHOST_kGamepadButtonB);
      set(b & kBtnCapture, GHOST_kGamepadButtonB);
      break;
    case Model::JoyConR:
      /* On its own its stick is the left stick, so R / ZR / Plus stand in for the left side's
       * L / ZL / Minus that navigation uses. */
      set(b & kBtnR, GHOST_kGamepadButtonLeftShoulder);
      set(b & kBtnRStick, GHOST_kGamepadButtonLeftStick);
      set(b & kBtnPlus, GHOST_kGamepadButtonSelect);
      if (b & kBtnZR) {
        s.left_trigger = 1.0f;
      }
      set(b & kBtnRightUnitSL, GHOST_kGamepadButtonA);
      set(b & kBtnRightUnitSR, GHOST_kGamepadButtonB);
      break;
    case Model::Pro:
    case Model::GameCube:
      break;
  }
}

bool has_two_sticks(const Model model)
{
  return model == Model::Pro || model == Model::GameCube;
}

double now_seconds()
{
  return CFAbsoluteTimeGetCurrent();
}

/* SHARiT: the battery (`notes/interface-joycon-battery-rework-1204.md`).
 *
 * The Joy-Con's own battery level is in Nintendo's default input report (0x07 L, 0x08 R), its
 * "Power Info" byte at offset 1: bit 0 external power, bit 1 charging, bits 2-5 the level 0-9
 * (ndeadly/switch2_controller_research, `hid_reports.md`; seen on both Joy-Cons over USB and
 * BLE, 12-04). Report 0x05, which SHARiT reads its input from, has no level, and over BLE a
 * Joy-Con streams one input report at a time: turning the default report's notifications on stops
 * 0x05 (iPad, 12-04). So the level is sampled, only while Preferences > Navigation > Gamepad is
 * on screen (#GHOST_Switch2Controller_setBatteryWanted): the default report on, one report read,
 * 0x05 on again. Input pauses for that moment; everywhere else it is never touched. */

/* The default report's characteristic, per Joy-Con (the Pro and GameCube controllers: unknown,
 * no battery shown). */
NSString *const kStatusReportUUID_L = @"CC1BBBB5-7354-4D32-A716-A81CB241A32A";
NSString *const kStatusReportUUID_R = @"D5A9E01E-2FFC-4CCA-B20C-8B67142BF442";

/**
 * When the driver switches between report 0x05 (input) and the default report (the level), as
 * a state machine of its own: fed the reports and the time, it answers what to switch, so the
 * test bench drives it with recorded bytes and a clock of its own.
 */
struct BatterySampler {
  enum class Mode : uint8_t {
    /** Report 0x05 streams: input as always. */
    Input,
    /** The default report asked for; waiting for one (input paused). */
    Status,
    /** 0x05 asked for again; waiting for one (the watchdog). */
    Back,
    /** 0x05 did not come back after #kTries: "Reconnect the controller". */
    Lost,
  };
  /** What to switch, in this order. */
  enum Action : unsigned {
    kStatusOn = 1u << 0,
    kStatusOff = 1u << 1,
    kInputOff = 1u << 2,
    kInputOn = 1u << 3,
  };
  static constexpr unsigned kSwitchBack = kStatusOff | kInputOff | kInputOn;
  /** Seconds: the lease of a "wanted" (the panel renews it each second while it shows), the time
   * between samples, the wait for a default report, the wait for 0x05, the tries. */
  static constexpr double kLease = 3.0, kEvery = 60.0, kStatusWait = 2.0, kBackWait = 1.0;
  static constexpr int kTries = 3;

  Mode mode = Mode::Input;
  double wanted_until = 0.0;
  double next_sample = 0.0;
  double since = 0.0;
  int tries = 0;
  /** The last Power Info byte read; -1: none since the controller connected. */
  int power_info = -1;
  /** Why the last switch back was needed or failed, for the log (empty: nothing to say). */
  const char *note = "";

  bool wanted(const double now) const
  {
    return now < wanted_until;
  }

  /** The panel shows (`on`) or not. Showing after not showing samples at once. */
  unsigned want(const double now, const bool on, const bool can_sample)
  {
    if (on) {
      if (!wanted(now)) {
        next_sample = now;
      }
      wanted_until = now + kLease;
    }
    else {
      wanted_until = 0.0;
    }
    return tick(now, can_sample);
  }

  unsigned back(const double now)
  {
    mode = Mode::Back;
    since = now;
    tries = 1;
    return kSwitchBack;
  }

  /** Time passes (the driver's 250 ms timer). */
  unsigned tick(const double now, const bool can_sample)
  {
    note = "";
    switch (mode) {
      case Mode::Input:
        if (can_sample && wanted(now) && now >= next_sample) {
          mode = Mode::Status;
          since = now;
          return kStatusOn;
        }
        return 0;
      case Mode::Status:
        if (!wanted(now)) {
          return back(now);
        }
        if (now - since > kStatusWait) {
          note = "no default report came";
          next_sample = now + kEvery;
          return back(now);
        }
        return 0;
      case Mode::Back:
        if (now - since > kBackWait) {
          if (tries < kTries) {
            tries++;
            since = now;
            note = "report 0x05 did not come back; asked again";
            return kSwitchBack;
          }
          mode = Mode::Lost;
          note = "report 0x05 did not come back after the battery sample";
        }
        return 0;
      case Mode::Lost:
        return 0;
    }
    return 0;
  }

  /** A default report, its Power Info byte. */
  unsigned on_status(const uint8_t power, const double now)
  {
    power_info = power;
    next_sample = now + kEvery;
    return mode == Mode::Status ? back(now) : 0;
  }

  /** A report 0x05. */
  void on_input()
  {
    if (mode == Mode::Back || mode == Mode::Lost) {
      mode = Mode::Input;
      tries = 0;
    }
  }

  /** The app leaves (background, quit): 0x05 at once, whatever the panel. */
  unsigned leave(const double now)
  {
    wanted_until = 0.0;
    return mode == Mode::Status ? back(now) : 0;
  }
};
}  // namespace

/* -------------------------------------------------------------------- */
/** \name The Bluetooth Driver
 * \{ */

using GHOSTSwitch2Reply = void (^)(NSData *_Nullable payload);

struct GHOSTSwitch2Command {
  uint8_t command = 0;
  NSData *frame = nil;
  GHOSTSwitch2Reply reply = nil;
};

@interface GHOSTSwitch2Driver : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate>
+ (instancetype)shared;
- (bool)copyState:(GHOST_GamepadState &)r_state;
@end

@implementation GHOSTSwitch2Driver {
  dispatch_queue_t _queue;
  CBCentralManager *_central;

  /* Everything below is only touched on `_queue`. */
  CBPeripheral *_peripheral; /* Connecting or connected. */
  Model _model;
  bool _connected;
  bool _handshakeStarted;
  /** Bumped on every reset: stale timeouts and replies check it. */
  uint64_t _generation;
  CBCharacteristic *_commandWrite;
  CBCharacteristic *_commandResponse;
  CBCharacteristic *_inputReport;
  std::deque<GHOSTSwitch2Command> _commands;
  bool _awaitingReply;
  double _lastWrite;
  StickCalibration _cal[2];
  /** SHARiT: the default report's characteristic (the battery level), and when to read it. */
  CBCharacteristic *_statusReport;
  BatterySampler _sampler;
  bool _inBackground;
  /** The test bench's stand-in link: no peripheral; the switches are written to `_benchLog`
   * and time is `_benchClock`, which the bench moves. */
  bool _benchLink;
  double _benchClock;
  std::string _benchLog;
  dispatch_source_t _keepAlive;

  /* Shared with the main thread, under `_stateLock`. */
  std::mutex _stateLock;
  bool _streaming;
  double _lastReport;
  GHOST_GamepadState _state;
  /** The test bench's fed report stands until the bench lets it go (no link to go silent). */
  bool _benchHeld;
  /** Not streaming 0x05 on purpose (a battery sample, its way back, or lost after it): the
   * state stands, its input at rest, instead of going stale after a silent second. */
  bool _samplerHolds;
}

+ (instancetype)shared
{
  static GHOSTSwitch2Driver *driver = nil;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    driver = [[GHOSTSwitch2Driver alloc] init];
  });
  return driver;
}

- (instancetype)init
{
  self = [super init];
  if (self) {
    _queue = dispatch_queue_create("org.blender.ghost.switch2", DISPATCH_QUEUE_SERIAL);
    _central = [[CBCentralManager alloc]
        initWithDelegate:self
                   queue:_queue
                 options:@{CBCentralManagerOptionShowPowerAlertKey : @NO}];
    /* The battery sample never outlives the app's being in front: report 0x05 back at once when
     * it goes to the background or quits (the panel's timer stops with it). */
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    __weak GHOSTSwitch2Driver *weak_self = self;
    [center addObserverForName:UIApplicationDidEnterBackgroundNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *) {
                      [weak_self leave:YES sync:NO];
                    }];
    [center addObserverForName:UIApplicationWillEnterForegroundNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *) {
                      [weak_self leave:NO sync:NO];
                    }];
    [center addObserverForName:UIApplicationWillTerminateNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification *) {
                      [weak_self leave:YES sync:YES];
                    }];
  }
  return self;
}

- (bool)copyState:(GHOST_GamepadState &)r_state
{
  std::lock_guard<std::mutex> lock(_stateLock);
  /* Reports stream continuously (~30-60 Hz); a silent second means the link is gone. */
  if (!_streaming || (!_benchHeld && !_samplerHolds && now_seconds() - _lastReport > 1.0)) {
    return false;
  }
  r_state = _state;
  return true;
}

/* -------------------------------------------------------------------- */
/* Scanning and connection. */

- (void)scan
{
  if (_central.state != CBManagerStatePoweredOn || _peripheral != nil || _central.isScanning) {
    return;
  }
  [_central scanForPeripheralsWithServices:nil
                                   options:@{CBCentralManagerScanOptionAllowDuplicatesKey : @NO}];
}

/** Forget the controller (after a disconnect or a failure) and look for one again. */
- (void)resetAndScan
{
  _generation++;
  if (_keepAlive) {
    dispatch_source_cancel(_keepAlive);
    _keepAlive = nil;
  }
  _peripheral.delegate = nil;
  _peripheral = nil;
  _connected = false;
  _handshakeStarted = false;
  _commandWrite = _commandResponse = _inputReport = _statusReport = nil;
  _commands.clear();
  _awaitingReply = false;
  _cal[0] = _cal[1] = StickCalibration();
  _sampler = BatterySampler(); /* (A reconnect streams 0x05 from its handshake.) */
  {
    std::lock_guard<std::mutex> lock(_stateLock);
    _samplerHolds = false;
    _streaming = false;
    _state = GHOST_GamepadState();
  }
  [self scan];
}

- (void)fail:(NSString *)reason
{
  NSLog(@"SHARiT Switch 2: %@", reason);
  if (_peripheral) {
    /* The disconnect callback resets; reset now too in case it never comes. */
    [_central cancelPeripheralConnection:_peripheral];
  }
  [self resetAndScan];
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central
{
  if (central.state == CBManagerStatePoweredOn) {
    [self scan];
  }
  else if (_peripheral != nil) {
    [self resetAndScan];
  }
}

- (void)centralManager:(CBCentralManager *)central
    didDiscoverPeripheral:(CBPeripheral *)peripheral
        advertisementData:(NSDictionary<NSString *, id> *)advertisementData
                     RSSI:(NSNumber *)RSSI
{
  if (_peripheral != nil) {
    return;
  }
  NSData *manu = advertisementData[CBAdvertisementDataManufacturerDataKey];
  /* Company id (2 bytes), then: vendor id at 3, product id at 5, reconnect host at 10..16. */
  if (![manu isKindOfClass:[NSData class]] || manu.length < 2 + 16) {
    return;
  }
  const uint8_t *p = static_cast<const uint8_t *>(manu.bytes);
  if (read_u16(p) != kNintendoCompanyID || read_u16(p + 2 + 3) != kNintendoVendorID) {
    return;
  }
  Model model;
  if (!model_from_pid(read_u16(p + 2 + 5), model)) {
    return;
  }
  NSLog(@"SHARiT Switch 2: found %s (RSSI %@), connecting", model_name(model), RSSI);
  _peripheral = peripheral;
  _model = model;
  [central stopScan];
  [central connectPeripheral:peripheral options:nil];

  /* A connect attempt can hang: give up after 10 s and scan again. */
  const uint64_t generation = _generation;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), _queue, ^{
    if (_generation == generation && _peripheral == peripheral && !_connected) {
      [self fail:@"connect timed out"];
    }
  });
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral
{
  if (peripheral != _peripheral) {
    return;
  }
  _connected = true;
  peripheral.delegate = self;
  [peripheral discoverServices:nil];
}

- (void)centralManager:(CBCentralManager *)central
    didFailToConnectPeripheral:(CBPeripheral *)peripheral
                         error:(NSError *)error
{
  if (peripheral == _peripheral) {
    NSLog(@"SHARiT Switch 2: connect failed: %@", error.localizedDescription);
    [self resetAndScan];
  }
}

- (void)centralManager:(CBCentralManager *)central
    didDisconnectPeripheral:(CBPeripheral *)peripheral
                      error:(NSError *)error
{
  if (peripheral == _peripheral) {
    NSLog(@"SHARiT Switch 2: disconnected (%@)", error.localizedDescription ?: @"no error");
    [self resetAndScan];
  }
}

/* -------------------------------------------------------------------- */
/* GATT discovery. */

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error
{
  if (error) {
    [self fail:[NSString stringWithFormat:@"service discovery: %@", error.localizedDescription]];
    return;
  }
  for (CBService *service in peripheral.services) {
    [peripheral discoverCharacteristics:nil forService:service];
  }
}

- (void)peripheral:(CBPeripheral *)peripheral
    didDiscoverCharacteristicsForService:(CBService *)service
                                   error:(NSError *)error
{
  if (error) {
    [self fail:[NSString stringWithFormat:@"characteristic discovery: %@",
                                          error.localizedDescription]];
    return;
  }
  for (CBCharacteristic *ch in service.characteristics) {
    NSString *uuid = ch.UUID.UUIDString;
    if ([uuid caseInsensitiveCompare:kInputReportUUID] == NSOrderedSame) {
      _inputReport = ch;
    }
    else if ([uuid caseInsensitiveCompare:kCommandWriteUUID] == NSOrderedSame) {
      _commandWrite = ch;
    }
    else if ([uuid caseInsensitiveCompare:kCommandResponseUUID] == NSOrderedSame) {
      _commandResponse = ch;
    }
    else if ([uuid caseInsensitiveCompare:kStatusReportUUID_L] == NSOrderedSame ||
             [uuid caseInsensitiveCompare:kStatusReportUUID_R] == NSOrderedSame)
    {
      _statusReport = ch;
    }
  }
  /* Services report in any order: start once all three are known. Replies come back on the
   * command-response characteristic, so subscribing to it comes before any command. */
  if (_inputReport && _commandWrite && _commandResponse && !_handshakeStarted) {
    _handshakeStarted = true;
    [peripheral setNotifyValue:YES forCharacteristic:_commandResponse];
  }
}

- (void)peripheral:(CBPeripheral *)peripheral
    didUpdateNotificationStateForCharacteristic:(CBCharacteristic *)characteristic
                                          error:(NSError *)error
{
  if (characteristic != nil && characteristic == _statusReport) {
    if (error) {
      /* (The level can't be read: 0x05 again, the watchdog checks it comes.) */
      NSLog(@"SHARiT Switch 2: battery report: %@", error.localizedDescription);
      [self applyBattery:_sampler.back([self clock])];
    }
    return;
  }
  if (characteristic != _commandResponse && characteristic != _inputReport) {
    return;
  }
  if (error) {
    [self fail:[NSString stringWithFormat:@"subscribe: %@", error.localizedDescription]];
    return;
  }
  if (characteristic == _commandResponse) {
    [self runHandshake];
  }
  else if (characteristic.isNotifying) {
    {
      std::lock_guard<std::mutex> lock(_stateLock);
      _streaming = true;
      _lastReport = now_seconds();
    }
    [self startKeepAlive];
    NSLog(@"SHARiT Switch 2: %s ready", model_name(_model));
  }
}

- (void)peripheral:(CBPeripheral *)peripheral
    didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic
                              error:(NSError *)error
{
  if (error || characteristic.value == nil) {
    return;
  }
  if (characteristic == _inputReport) {
    [self handleInputReport:characteristic.value];
  }
  else if (characteristic == _statusReport) {
    [self handleStatusReport:characteristic.value];
  }
  else if (characteristic == _commandResponse) {
    [self handleReply:characteristic.value];
  }
}

/* -------------------------------------------------------------------- */
/* Commands: one in flight at a time, replies matched on the command id. */

- (void)send:(uint8_t)command
         sub:(uint8_t)sub
     payload:(NSData *)payload
       reply:(GHOSTSwitch2Reply)reply
{
  const uint8_t header[8] = {command, 0x91, 0x01, sub, 0x00, uint8_t(payload.length), 0x00, 0x00};
  NSMutableData *frame = [NSMutableData dataWithBytes:header length:sizeof(header)];
  [frame appendData:payload];
  _commands.push_back({command, frame, reply});
  [self pump];
}

- (void)pump
{
  if (_awaitingReply || _commands.empty() || _commandWrite == nil) {
    return;
  }
  _awaitingReply = true;
  [_peripheral writeValue:_commands.front().frame
        forCharacteristic:_commandWrite
                     type:CBCharacteristicWriteWithoutResponse];
  _lastWrite = now_seconds();

  /* No reply in 2 s: the command failed. */
  const uint64_t generation = _generation;
  NSData *frame = _commands.front().frame;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), _queue, ^{
    if (_generation == generation && _awaitingReply && !_commands.empty() &&
        _commands.front().frame == frame)
    {
      [self finishCommand:nil];
    }
  });
}

- (void)finishCommand:(NSData *)payload
{
  GHOSTSwitch2Reply reply = _commands.front().reply;
  _commands.pop_front();
  _awaitingReply = false;
  const uint64_t generation = _generation;
  if (reply) {
    reply(payload);
  }
  if (_generation == generation) {
    [self pump];
  }
}

- (void)handleReply:(NSData *)data
{
  if (!_awaitingReply || _commands.empty()) {
    return;
  }
  const uint8_t *p = static_cast<const uint8_t *>(data.bytes);
  /* Byte 0 echoes the command; byte 1 is 0x01 (success) or 0x02 (status reply). */
  const bool ok = data.length >= 8 && p[0] == _commands.front().command &&
                  (p[1] == 0x01 || p[1] == 0x02);
  [self finishCommand:ok ? [data subdataWithRange:NSMakeRange(8, data.length - 8)] : nil];
}

- (void)readMemory:(uint8_t)length address:(uint32_t)address reply:(GHOSTSwitch2Reply)reply
{
  const uint8_t payload[8] = {length,
                              0x7E,
                              0x00,
                              0x00,
                              uint8_t(address),
                              uint8_t(address >> 8),
                              uint8_t(address >> 16),
                              uint8_t(address >> 24)};
  [self send:kCmdMemory
         sub:kSubMemoryRead
     payload:[NSData dataWithBytes:payload length:sizeof(payload)]
       reply:^(NSData *resp) {
         /* The reply echoes the length at 0 and the address at 4..8; the data follows. */
         const uint8_t *r = static_cast<const uint8_t *>(resp.bytes);
         if (resp.length < 8 + size_t(length) || r[0] != length) {
           reply(nil);
           return;
         }
         reply([resp subdataWithRange:NSMakeRange(8, length)]);
       }];
}

/** The user calibration if set, else the factory one, else the defaults. */
- (void)readCalibration:(int)index
                   user:(uint32_t)user
                factory:(uint32_t)factory
                   then:(dispatch_block_t)then
{
  [self readMemory:0x0B
           address:user
             reply:^(NSData *data) {
               if (StickCalibration::from_block(data, _cal[index])) {
                 then();
                 return;
               }
               [self readMemory:0x0B
                        address:factory
                          reply:^(NSData *factory_data) {
                            StickCalibration::from_block(factory_data, _cal[index]);
                            then();
                          }];
             }];
}

- (void)sendPlayerLEDs:(GHOSTSwitch2Reply)reply
{
  const uint8_t payload[4] = {0x01 /* Player 1. */, 0x00, 0x00, 0x00};
  [self send:kCmdLEDs
         sub:kSubLEDsSetPlayer
     payload:[NSData dataWithBytes:payload length:sizeof(payload)]
       reply:reply];
}

/**
 * Calibration, player LEDs, the feature mask, then input reports. A Joy-Con keeps its one stick's
 * calibration in the stick-1 slots whichever hand it is for.
 */
- (void)runHandshake
{
  const bool two_sticks = has_two_sticks(_model);
  [self readCalibration:0
                   user:kUserStick1
                factory:kFactoryStick1
                   then:^{
                     auto after_calibration = ^{
                       [self sendPlayerLEDs:^(NSData *__unused leds_reply) {
                         [self enableFeaturesThenInput];
                       }];
                     };
                     if (two_sticks) {
                       [self readCalibration:1
                                        user:kUserStick2
                                     factory:kFactoryStick2
                                        then:after_calibration];
                     }
                     else {
                       after_calibration();
                     }
                   }];
}

- (void)enableFeaturesThenInput
{
  const uint8_t flags[4] = {kFeatureFlags, 0x00, 0x00, 0x00};
  NSData *payload = [NSData dataWithBytes:flags length:sizeof(flags)];
  [self send:kCmdFeature
         sub:kSubFeatureInit
     payload:payload
       reply:^(NSData *init_reply) {
         if (init_reply == nil) {
           [self fail:@"feature setup failed"];
           return;
         }
         [self send:kCmdFeature
                sub:kSubFeatureEnable
            payload:payload
              reply:^(NSData *enable_reply) {
                if (enable_reply == nil) {
                  [self fail:@"feature enable failed"];
                  return;
                }
                [_peripheral setNotifyValue:YES forCharacteristic:_inputReport];
              }];
       }];
}

/** Once a second with nothing else written, rewrite the player LEDs to keep the link open. */
- (void)startKeepAlive
{
  if (_keepAlive) {
    return;
  }
  _keepAlive = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
  dispatch_source_set_timer(_keepAlive,
                            dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC),
                            250 * NSEC_PER_MSEC,
                            50 * NSEC_PER_MSEC);
  __weak GHOSTSwitch2Driver *weak_self = self;
  dispatch_source_set_event_handler(_keepAlive, ^{
    GHOSTSwitch2Driver *strong_self = weak_self;
    if (strong_self) {
      [strong_self keepAliveTick];
    }
  });
  dispatch_resume(_keepAlive);
}

- (void)keepAliveTick
{
  if (!_benchLink) {
    [self applyBattery:_sampler.tick([self clock], [self canSample])];
  }
  if (_connected && !_awaitingReply && _commands.empty() && now_seconds() - _lastWrite >= 1.0) {
    [self sendPlayerLEDs:nil];
  }
}

/* -------------------------------------------------------------------- */
/* Input. */

- (void)handleInputReport:(NSData *)data
{
  if (data.length < 0x3C) {
    return;
  }
  const uint8_t *p = static_cast<const uint8_t *>(data.bytes);
  GHOST_GamepadState s;
  s.connected = true;
  strlcpy(s.name, model_name(_model), sizeof(s.name));

  /* Sticks: field 1 at 0x0A, field 2 at 0x0D. A solo Joy-Con reports its stick in the field of
   * its hand but calibrates it with slot 1; either way it becomes the left stick. */
  switch (_model) {
    case Model::JoyConL:
      _cal[0].apply(p + 0x0A, s.left_x, s.left_y);
      break;
    case Model::JoyConR:
      _cal[0].apply(p + 0x0D, s.left_x, s.left_y);
      break;
    case Model::Pro:
    case Model::GameCube:
      _cal[0].apply(p + 0x0A, s.left_x, s.left_y);
      _cal[1].apply(p + 0x0D, s.right_x, s.right_y);
      break;
  }

  map_buttons(_model, read_u32(p + 4), s);

  /* The GameCube pad's triggers are analog. */
  if (_model == Model::GameCube && data.length >= 0x3E) {
    s.left_trigger = std::max(s.left_trigger, p[0x3C] / 255.0f);
    s.right_trigger = std::max(s.right_trigger, p[0x3D] / 255.0f);
  }

  /* SHARiT: the battery, as last sampled. */
  _sampler.on_input();
  s.power_info = int16_t(_sampler.power_info);

  std::lock_guard<std::mutex> lock(_stateLock);
  if (_sampler.mode == BatterySampler::Mode::Status) {
    return; /* (A last 0x05 after the switch: input stays at rest until it is back.) */
  }
  _samplerHolds = false;
  _state = s;
  _lastReport = now_seconds();
}

/* -------------------------------------------------------------------- */
/* SHARiT: the battery sample. */

- (double)clock
{
  return _benchLink ? _benchClock : now_seconds();
}

/** A Joy-Con with its default report, streaming (the Pro and GameCube controllers: no level). */
- (bool)canSample
{
  if (_benchLink) {
    return _model == Model::JoyConL || _model == Model::JoyConR;
  }
  return _statusReport != nil && _inputReport != nil && _peripheral != nil && _streaming;
}

/** Nintendo's default report: byte 0 a counter, byte 1 Power Info. */
- (void)handleStatusReport:(NSData *)data
{
  if (data.length < 2) {
    return;
  }
  const uint8_t power = static_cast<const uint8_t *>(data.bytes)[1];
  [self applyBattery:_sampler.on_status(power, [self clock])];
  std::lock_guard<std::mutex> lock(_stateLock);
  _state.power_info = int16_t(power);
  _lastReport = now_seconds(); /* (The link is alive.) */
}

/** Does what the sampler answered, in its order, then hands the result to the main thread. */
- (void)applyBattery:(unsigned)actions
{
  if (_sampler.note[0] != '\0') {
    NSLog(@"SHARiT Switch 2: battery: %s", _sampler.note);
    if (_benchLink) {
      _benchLog += std::string("note:") + _sampler.note + " ";
    }
  }
  const std::pair<unsigned, const char *> steps[] = {
      {BatterySampler::kStatusOn, "status_on"},
      {BatterySampler::kStatusOff, "status_off"},
      {BatterySampler::kInputOff, "input_off"},
      {BatterySampler::kInputOn, "input_on"},
  };
  for (const auto &[bit, name] : steps) {
    if (!(actions & bit)) {
      continue;
    }
    if (_benchLink) {
      _benchLog += std::string(name) + " ";
    }
    else if (_peripheral != nil) {
      CBCharacteristic *ch = (bit == BatterySampler::kStatusOn ||
                              bit == BatterySampler::kStatusOff) ?
                                 _statusReport :
                                 _inputReport;
      if (ch != nil) {
        [_peripheral setNotifyValue:(bit == BatterySampler::kStatusOn ||
                                     bit == BatterySampler::kInputOn)
                  forCharacteristic:ch];
      }
    }
  }
  std::lock_guard<std::mutex> lock(_stateLock);
  _state.power_info = int16_t(_sampler.power_info);
  _state.battery_lost = _sampler.mode == BatterySampler::Mode::Lost;
  if (_sampler.mode != BatterySampler::Mode::Input) {
    /* Input at rest while 0x05 is not streaming: nothing held from before the switch. */
    _samplerHolds = true;
    GHOST_GamepadState rest;
    rest.connected = _state.connected;
    strlcpy(rest.name, _state.name, sizeof(rest.name));
    rest.power_info = _state.power_info;
    rest.battery_lost = _state.battery_lost;
    _state = rest;
  }
}

/** The Gamepad panel shows (renewed each second while it does) or no longer shows. */
- (void)setBatteryWanted:(bool)on
{
  dispatch_async(_queue, ^{
    [self applyBattery:_sampler.want([self clock], on && !_inBackground, [self canSample])];
  });
}

/** The app goes to the background or quits (`leaving`), or comes back. */
- (void)leave:(BOOL)leaving sync:(BOOL)sync
{
  void (^work)(void) = ^{
    if (_benchLink) {
      return; /* (The bench says when the app leaves: its "background" and "terminate".) */
    }
    _inBackground = leaving;
    if (leaving) {
      [self applyBattery:_sampler.leave([self clock])];
    }
  };
  if (sync) {
    dispatch_sync(_queue, work);
  }
  else {
    dispatch_async(_queue, work);
  }
}

/**
 * SHARiT test bench: a stand-in link (no peripheral), driven by the bench with recorded reports
 * and a clock of its own; the switches the sampler asks for are written down and returned.
 * `op`: "link" (`value` the product id), "unlink" (as a disconnect), "want" (`value` 0 or 1, as
 * the panel), "tick" (`value` seconds pass), "input" (`report` a 0x05), "status" (`report` a
 * default report), "background", "foreground", "terminate", "read". Returns
 * "<mode>|<switches since the last call>|<power info>|<lost>". On the driver's queue. Does
 * nothing while a real controller is connected.
 */
- (std::string)bench:(const std::string &)op value:(double)value report:(NSData *)report
{
  __block std::string out;
  dispatch_sync(_queue, ^{
    if (_peripheral != nil) {
      out = "real||-1|0";
      return;
    }
    if (op == "link") {
      Model model;
      if (!model_from_pid(uint16_t(value), model)) {
        return;
      }
      _model = model;
      _benchLink = true;
      _inBackground = false; /* (The bench's own; a bench copy may run out of sight.) */
      _benchClock = 1000.0;
      _benchLog.clear();
      _sampler = BatterySampler();
      std::lock_guard<std::mutex> lock(_stateLock);
      _benchHeld = _streaming = true;
      _samplerHolds = false;
      _state = GHOST_GamepadState();
      _state.connected = true;
      strlcpy(_state.name, model_name(_model), sizeof(_state.name));
    }
    else if (!_benchLink) {
      out = "none||-1|0";
      return;
    }
    else if (op == "unlink") {
      _benchLink = false;
      _sampler = BatterySampler();
      std::lock_guard<std::mutex> lock(_stateLock);
      _benchHeld = _streaming = _samplerHolds = false;
      _state = GHOST_GamepadState();
      out = "Input||-1|0";
      return;
    }
    else if (op == "want") {
      [self applyBattery:_sampler.want(_benchClock, value != 0.0 && !_inBackground,
                                       [self canSample])];
    }
    else if (op == "tick") {
      _benchClock += value;
      [self applyBattery:_sampler.tick(_benchClock, [self canSample])];
    }
    else if (op == "input" && report != nil) {
      [self handleInputReport:report];
    }
    else if (op == "status" && report != nil) {
      [self handleStatusReport:report];
    }
    else if (op == "background" || op == "terminate") {
      _inBackground = true;
      [self applyBattery:_sampler.leave(_benchClock)];
    }
    else if (op == "foreground") {
      _inBackground = false;
    }
    static const char *modes[] = {"Input", "Status", "Back", "Lost"};
    std::string log = _benchLog;
    _benchLog.clear();
    while (!log.empty() && log.back() == ' ') {
      log.pop_back();
    }
    out = std::string(modes[int(_sampler.mode)]) + "|" + log + "|" +
          std::to_string(_sampler.power_info) + "|" +
          (_sampler.mode == BatterySampler::Mode::Lost ? "1" : "0");
  });
  return out;
}

@end

/** \} */

bool GHOST_Switch2Controller_getState(GHOST_GamepadState &r_state)
{
  r_state = GHOST_GamepadState();
  return [[GHOSTSwitch2Driver shared] copyState:r_state];
}

void GHOST_Switch2Controller_setBatteryWanted(const bool on)
{
  [[GHOSTSwitch2Driver shared] setBatteryWanted:on];
}

std::string GHOST_Switch2Controller_bench(const char *op,
                                          const double value,
                                          const uint8_t *report,
                                          const size_t length)
{
  return [[GHOSTSwitch2Driver shared] bench:op
                                      value:value
                                     report:report ? [NSData dataWithBytes:report length:length] :
                                                     nil];
}
