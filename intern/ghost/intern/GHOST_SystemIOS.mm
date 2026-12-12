/* SPDX-FileCopyrightText: 2025 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

#include "GHOST_SystemIOS.hh"

#include "MEM_guardedalloc.h"

#include "GHOST_ContextIOS.hh"
#include "GHOST_WindowIOS.hh"

#include "GHOST_Debug.hh"
#include "GHOST_EventButton.hh"
#include "GHOST_EventCursor.hh"
#include "GHOST_EventDragnDrop.hh"
#include "GHOST_EventString.hh"
#include "GHOST_Switch2ControllerIOS.hh"
#include "GHOST_WindowManager.hh"

#ifdef WITH_INPUT_NDOF
#  include "GHOST_NDOFManagerCocoa.hh"
#endif

#import <MetalKit/MTKView.h>
#import <AVFAudio/AVFAudio.h>
#import <GameController/GameController.h>
#import <UIKit/UIKit.h>

#include <sys/sysctl.h>
#include <sys/time.h>

#include <atomic>
#include <algorithm>
#include <cmath>
#include <vector>
#include <mutex>
#include <condition_variable>
#include <chrono>
#include <dlfcn.h>
#include <mach/mach.h>
#include <thread>

/**
 * Development: appends a scene event (an iPad window going away, the app going to the
 * background) with the calling stack to `Documents/scene_events.log`.
 */
/**
 * Classic touch decisions, one line each, to `Documents/touch.log` (kept under 256 KB), so a hand
 * test can be read back: what a hold or a drag picked (an edge, an editor, a menu).
 */
extern "C" void GHOST_iosTouchLog(const char *what)
{
  @autoreleasepool {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *path = [docs stringByAppendingPathComponent:@"touch.log"];
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    const char *mode = (attrs && attrs.fileSize > 256 * 1024) ? "w" : "a";
    if (FILE *f = fopen(path.fileSystemRepresentation, mode)) {
      fprintf(f, "%.3f %s\n", CACurrentMediaTime(), what);
      fclose(f);
    }
  }
}

extern "C" void GHOST_iosSceneLog(const char *what)
{
  @autoreleasepool {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *path = [docs stringByAppendingPathComponent:@"scene_events.log"];
    if (FILE *f = fopen(path.fileSystemRepresentation, "a")) {
      fprintf(f, "%.3f %s\n", CACurrentMediaTime(), what);
      NSArray<NSString *> *stack = [NSThread callStackSymbols];
      for (NSUInteger i = 1; i < MIN(stack.count, NSUInteger(24)); i++) {
        fprintf(f, "    %s\n", stack[i].UTF8String);
      }
      fclose(f);
    }
  }
}

/** When the view last ran a frame (#drawInMTKView), for the hang watchdog. */
static std::atomic<double> g_last_draw_time{0.0};

// #define IOS_SYSTEM_LOGGING
#if defined(IOS_SYSTEM_LOGGING)
#  define IOS_SYSTEM_LOG(...) NSLog(__VA_ARGS__)
#else
#  define IOS_SYSTEM_LOG(...)
#endif

int argc = 0;
const char **argv = nullptr;

namespace blender {
struct bContext;
static bContext *C = nullptr;

/* Implemented in wm.cc. */
void WM_main_loop_body(bContext *C);
/* Implemented in `wm_window.cc` (F7 step 4): why the loop can't stop now (0: it can), and the
 * seconds until the next timer is due (-1: none). */
int WM_ios_loop_busy(double *r_due_in);
/* Implemented in `wm_ios_native_ui.cc`. */
void WM_ios_app_entered_background(bContext *C);
void WM_ios_app_memory_warning(bContext *C);
/* The audio session's news for the timeline's playback: kind 1 an interruption began, 2 it ended
 * (value: the system says to resume), 3 the device it played through is gone, 4 the audio
 * services were reset. */
void WM_ios_audio_event(bContext *C, int kind, int value);
int64_t WM_ios_undo_memory(bContext *C);
}  // namespace blender

int main_ios_callback(int argc, const char **argv);

@interface IOSAppDelegate : UIResponder <UIApplicationDelegate>

@property(strong, nonatomic) UIWindow *window;

@end

/* The single window scene Blender runs in. Apps built against the iOS 27 SDK must adopt the
 * UIScene life-cycle, so every UIWindow has to be attached to a scene before it can be shown. */
static UIWindowScene *ghost_ios_window_scene = nil;
GHOST_WindowIOS *GHOST_iosTakeSceneWindow(NSSet<NSUserActivity *> *activities);

UIWindowScene *GHOST_iosGetWindowScene()
{
  return ghost_ios_window_scene;
}

/* -=S=- (usd U3): `GHOST_DropIOS.mm`. */
extern "C" void GHOST_iosDocumentAccessTake(void *nsurl);

@implementation IOSAppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions
{
  /* Blender is started from #IOSSceneDelegate once its window scene is connected. */
  return YES;
}

- (BOOL)application:(UIApplication *)application
            openURL:(NSURL *)url
            options:(NSDictionary<UIApplicationOpenURLOptionsKey, id> *)options
{
  GHOST_SystemIOS *system = static_cast<GHOST_SystemIOS *>(GHOST_ISystem::getSystem());

  system->handleOpenDocumentRequest(url.path);

  return YES;
}

@end

@interface IOSSceneDelegate : UIResponder <UIWindowSceneDelegate>

@property(strong, nonatomic) UIWindow *window;

@end

@implementation IOSSceneDelegate

- (void)scene:(UIScene *)scene
    willConnectToSession:(UISceneSession *)session
                 options:(UISceneConnectionOptions *)connectionOptions
{
  if (![scene isKindOfClass:[UIWindowScene class]]) {
    return;
  }
  /* A scene for a Blender window after the first (Preferences, a file browser, a new main
   * window), or an extra one iOS restored from an earlier run, which no Blender window wants.
   * The first scene to connect is the main one, whichever it was last time: at launch iOS may
   * bring back a Preferences window first. */
  if (ghost_ios_window_scene != nil) {
    GHOST_WindowIOS *window = GHOST_iosTakeSceneWindow(connectionOptions.userActivities);
    if (window == nullptr) {
      GHOST_iosSceneLog("unwanted scene connected: destroying its session");
      [[UIApplication sharedApplication] requestSceneSessionDestruction:session
                                                                options:nil
                                                           errorHandler:nil];
      return;
    }
    session.userInfo = @{@"sharit_window" : @YES};
    window->attachToWindowScene((UIWindowScene *)scene);
    return;
  }
  ghost_ios_window_scene = [(UIWindowScene *)scene retain];
  session.userInfo = nil;

  main_ios_callback(argc, argv);

  /* Documents opened while the app was not running arrive with the connection options. */
  [self ghostOpenURLContexts:connectionOptions.URLContexts];
}

- (void)sceneDidBecomeActive:(UIScene *)scene
{
  GHOST_iosSceneLog(scene == ghost_ios_window_scene ? "main scene became active" :
                                                      "other scene became active");
}

- (void)sceneWillEnterForeground:(UIScene *)scene
{
  GHOST_iosSceneLog(scene == ghost_ios_window_scene ? "main scene will enter foreground" :
                                                      "other scene will enter foreground");
}

- (void)sceneWillResignActive:(UIScene *)scene
{
  GHOST_iosSceneLog(scene == ghost_ios_window_scene ? "main scene will resign active" :
                                                      "other scene will resign active");
}

- (void)sceneDidEnterBackground:(UIScene *)scene
{
  GHOST_iosSceneLog(scene == ghost_ios_window_scene ? "main scene entered background" :
                                                      "other scene entered background");
}

- (void)sceneDidDisconnect:(UIScene *)scene
{
  GHOST_iosSceneLog(scene == ghost_ios_window_scene ? "main scene disconnected" :
                                                      "other scene disconnected");
  /* An iPad window closed from iPadOS: Blender closes its window too. */
  if (scene == ghost_ios_window_scene) {
    return;
  }
  GHOST_SystemIOS *system = static_cast<GHOST_SystemIOS *>(GHOST_ISystem::getSystem());
  if (system == nullptr) {
    return;
  }
  for (GHOST_IWindow *iwindow : system->getWindowManager()->getWindows()) {
    GHOST_WindowIOS *window = static_cast<GHOST_WindowIOS *>(iwindow);
    if (window->window_scene_ == scene) {
      [window->window_scene_ release];
      window->window_scene_ = nil;
      system->pushEvent(std::make_unique<GHOST_Event>(
          system->getMilliSeconds(), GHOST_kEventWindowClose, window));
    }
  }
}

- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts
{
  [self ghostOpenURLContexts:URLContexts];
}

- (void)ghostOpenURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts
{
  GHOST_SystemIOS *system = static_cast<GHOST_SystemIOS *>(GHOST_ISystem::getSystem());
  if (system == nullptr) {
    return;
  }
  for (UIOpenURLContext *context in URLContexts) {
    /* -=S=- hook (usd U3): a document opened in place from the Files app is reached through its
     * security scope (`GHOST_DropIOS.mm`). */
    if (context.options.openInPlace) {
      GHOST_iosDocumentAccessTake(context.URL);
    }
    system->handleOpenDocumentRequest(context.URL.path);
  }
}

@end


/* -------------------------------------------------------------------- */
/** \name Frame Pacing and Performance Log
 *
 * The screen's refresh (MTKView, up to 120 Hz) runs Blender's main loop once a frame. While
 * nothing happens the loop drops to 30 Hz, and any input brings it back at once. Every few
 * seconds the frame timings go to `Documents/perf.log`.
 *
 * A/B: the newest `Documents/perf_mode*` holding "legacy" brings back the desktop behavior (Blender's 5 ms
 * idle sleep, the full rate always, one Pencil sample per frame), read every two seconds, so
 * both can be measured on one build.
 * \{ */

#  include <algorithm>
#  include <mach/mach_time.h>
#  include <sys/resource.h>
#  include <vector>

struct GHOST_IOSPerf {
  bool legacy = false;
  double next_mode_check = 0.0;
  double last_start = 0.0;
  double window_start = 0.0;
  double last_activity = 0.0;
  double cpu_at_window = 0.0;
  std::vector<float> periods, bodies;
  int idle_frames = 0, draws = 0;
  bool launch_logged = false;
  bool throttled = false;
  MTKView *view = nil;
};
static GHOST_IOSPerf g_perf;
/** Pencil stroke samples Blender received (cursor moves while the Pencil drags). */
static int g_perf_pencil_moves = 0;

/**
 * The main loop's turns and wakes (F7 steps 1 and 2, `notes/editors-F7-driver-design-1204.md`).
 *
 * A turn is one #WM_main_loop_body, run by #ghost_ios_loop_turn only. A wake is anything that
 * asks for turns at the full rate at once: every event pushed to GHOST (#GHOST_iosLoopWakeEvent,
 * from `GHOST_System::pushEvent`) and #GHOST_iosPerfWake's callers. perf.log's "loop:" line says
 * how many turns each caller ran, the wakes by kind, and how long a pushed event waited for the
 * turn that took it.
 */
enum {
  LOOP_KIND_POINTER = 0, /* Touches, the Pencil, buttons, cursor, wheel, trackpad. */
  LOOP_KIND_KEY,         /* Keys and text. */
  LOOP_KIND_WINDOW,      /* Size, update, activation, close, quit, files. */
  LOOP_KIND_OTHER,       /* Any other pushed event. */
  LOOP_KIND_CALL,        /* #GHOST_iosPerfWake (touch handlers, native controls, the door). */
  LOOP_KIND_SYSTEM,      /* The system (F7 step 4): size, appearance, keyboard, foreground. */
  LOOP_KIND_COUNT,
};
enum {
  LOOP_TURN_MAIN = 0,    /* The main window's frame, its scene in front. */
  LOOP_TURN_MAIN_HIDDEN, /* The main window's frame, its scene not in front (the Mac bench's
                          * own frames when the window is out of sight). */
  LOOP_TURN_WINDOW,      /* A second iPad window's frame, the main window's frames stopped. */
  LOOP_TURN_COUNT,
};
struct GHOST_IOSLoop {
  int turns[LOOP_TURN_COUNT] = {};
  int wakes[LOOP_KIND_COUNT] = {};
  /* For each kind, when its first event since the last turn began was pushed (0: none). */
  double pending_since[LOOP_KIND_COUNT] = {};
  /* How long that event waited for the turn that took it, per kind. */
  double wait_sum[LOOP_KIND_COUNT] = {};
  double wait_max[LOOP_KIND_COUNT] = {};
  int waits[LOOP_KIND_COUNT] = {};
  /* F7 step 3: frames run at once after a wake (#loop_prompt_turn_schedule), and the display's
   * frames that ran no turn because a prompt one had just run. */
  int prompt_turns = 0;
  int prompt_skips = 0;
  /* F7 step 4, the idle stop: how often the loop stopped, how long it was stopped, the turns run
   * while stopped (a timer due, the heartbeat), the heartbeat turns that found work (each is a
   * wake that is missing), and the turns after a quiet second that could not stop, by reason
   * (#LOOP_BUSY_NAMES). */
  int sleeps = 0;
  double asleep_sum = 0.0;
  int timer_turns = 0;
  int heartbeat_turns = 0;
  int heartbeat_work = 0;
  int busy[11] = {};
};
static GHOST_IOSLoop g_loop;
/** #WM_ios_loop_busy's reasons (wm_window.cc keeps the same numbers), and GHOST's own: 10, a
 * finger or the Pencil is down (#GHOSTApplication). */
static const char *LOOP_BUSY_NAMES[11] = {"none",
                                          "events",
                                          "notifiers",
                                          "draw",
                                          "modal",
                                          "playback",
                                          "job",
                                          "shaders",
                                          "view_render",
                                          "gamepad",
                                          "touch"};

extern "C" bool GPU_ios_dev_switch(const char *prefix);

/**
 * F6, on or out: a development switch (a measure, a log, a test hook, or a part still being proven,
 * "out" of the iPad app): bench builds only. The iPad app (`WITH_SHARIT_IPAD`) has none, and the
 * compiler leaves out what it guards (as `BLI_sharit_dev_switch.hh`, which GHOST doesn't include).
 */
#ifdef WITH_SHARIT_IPAD
#  define GHOST_DEV_SWITCH(prefix) false
#else
#  define GHOST_DEV_SWITCH(prefix) GPU_ios_dev_switch(prefix)
#endif

/** Touches down now, in any of the app's windows (#GHOSTApplication's `sendEvent:`): a finger
 * resting on the screen keeps the loop running (a drag that pauses moves on at once). */
static int g_touches_down = 0;

/**
 * Development (`Documents/loop_frames_<n>` "on"): each turn of the main view, each stop and wake,
 * each touch down and lift, with the app's clock, one line each in `run/loop_frames.txt`, for the
 * stop's measures (frames between a touch and its lift).
 */
static void loop_frames_note(const char *what, const double t, const int a = 0, const int b = 0)
{
  static bool on = false;
  static double next_look = 0.0;
  if (t >= next_look) {
    next_look = t + 0.5;
    on = GHOST_DEV_SWITCH("loop_frames_");
  }
  if (!on) {
    return;
  }
  NSString *dir = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
                          .firstObject stringByAppendingPathComponent:@"run"];
  const std::string path = std::string(dir.UTF8String) + "/loop_frames.txt";
  if (FILE *f = fopen(path.c_str(), "a")) {
    fprintf(f, "%s %.4f %d %d\n", what, t, a, b);
    fclose(f);
  }
}

/**
 * F7 step 4, the idle stop. After a second with nothing happening (the 30 Hz rule before), when
 * Blender says no turn can find work (#WM_ios_loop_busy), the main view's frames stop
 * (`paused`). One timer then runs a single turn at the next timer due, or at the heartbeat (one a
 * second, a safety net while the wakes are proven: a heartbeat turn that finds work is counted
 * and logged). Any wake starts the frames again at once. `Documents/perf_mode*` "nostop" keeps
 * the 30 Hz idle (measures on one build).
 */
struct GHOST_IOSSleep {
  bool nostop = false;
  bool asleep = false;
  double asleep_since = 0.0;
  /* The turn being run while stopped: 0 none, 1 a timer due, 2 the heartbeat. */
  int sleep_turn = 0;
  NSTimer *timer = nil;
  bool system_wakes = false;
  /* The frames' pause is the stop's own: they ran when it stopped. A pause made by anyone else
   * (a window resigning key, the bench standing in for macOS's pause of a window out of sight) is
   * never cleared by a wake. */
  bool own_pause = false;
};
static GHOST_IOSSleep g_sleep;
static constexpr double LOOP_HEARTBEAT = 1.0;

/** When Blender's main loop last ran (from any window's display callback). */
static double g_main_loop_time = 0.0;

extern "C" bool GPU_ios_dev_switch(const char *prefix);



static NSString *perf_documents()
{
  return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
      .firstObject;
}

static double perf_cpu_seconds()
{
  rusage usage;
  getrusage(RUSAGE_SELF, &usage);
  return usage.ru_utime.tv_sec + usage.ru_utime.tv_usec * 1e-6 + usage.ru_stime.tv_sec +
         usage.ru_stime.tv_usec * 1e-6;
}

/** Seconds since the process started (the launch time). */
static double perf_since_process_start()
{
  kinfo_proc info;
  size_t size = sizeof(info);
  int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
  if (sysctl(mib, 4, &info, &size, nullptr, 0) != 0) {
    return -1.0;
  }
  timeval now;
  gettimeofday(&now, nullptr);
  const timeval start = info.kp_proc.p_starttime;
  return (now.tv_sec - start.tv_sec) + (now.tv_usec - start.tv_usec) * 1e-6;
}

static void perf_append(NSString *line)
{
  NSString *path = [perf_documents() stringByAppendingPathComponent:@"perf.log"];
  NSFileHandle *file = [NSFileHandle fileHandleForWritingAtPath:path];
  if (file == nil) {
    [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
    file = [NSFileHandle fileHandleForWritingAtPath:path];
  }
  [file seekToEndOfFile];
  [file writeData:[[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
  [file closeFile];
}

static void perf_refresh_mode(const double now)
{
  if (now < g_perf.next_mode_check) {
    return;
  }
  g_perf.next_mode_check = now + 2.0;
  /* The newest of `perf_mode*` by name (perf_mode_003_legacy): files copied to the device
   * can't overwrite one another. */
  NSArray<NSString *> *names = [[NSFileManager defaultManager]
      contentsOfDirectoryAtPath:perf_documents()
                          error:nil];
  NSString *newest = nil;
  for (NSString *name in names) {
    if ([name hasPrefix:@"perf_mode"] && (newest == nil || [name compare:newest] > 0)) {
      newest = name;
    }
  }
  NSString *mode = newest ?
                       [NSString stringWithContentsOfFile:[perf_documents()
                                                              stringByAppendingPathComponent:newest]
                                                 encoding:NSUTF8StringEncoding
                                                    error:nil] :
                       nil;
  const bool legacy = mode != nil && [mode rangeOfString:@"legacy"].location != NSNotFound;
  const bool nostop = mode != nil && [mode rangeOfString:@"nostop"].location != NSNotFound;
  if (nostop != g_sleep.nostop) {
    g_sleep.nostop = nostop;
    perf_append([NSString stringWithFormat:@"mode %s", nostop ? "nostop" : "stop"]);
  }
  if (legacy != g_perf.legacy) {
    g_perf.legacy = legacy;
    perf_append([NSString stringWithFormat:@"mode %s", legacy ? "legacy" : "native"]);
  }
}

static float perf_percentile(std::vector<float> &values, const float p)
{
  if (values.empty()) {
    return 0.0f;
  }
  std::sort(values.begin(), values.end());
  return values[std::min(values.size() - 1, size_t(p * values.size()))];
}

/* GPU (Metal, iOS): the shader compile timings (mtl_ios_shader_stats). */
extern "C" void GPU_ios_shader_stats(char *buffer, int size);
extern "C" void GPU_ios_gpu_stats(double *r_gpu_busy, double *r_cpu_wait, int *r_buffers, int *r_waits);
/** Main-loop time in the swap (Blender's present: drawable pacing and the final blit). */
static double g_perf_swap = 0.0;

static int perf_thermal_level(bool *r_pretend);

/* -------------------------------------------------------------------- */
/** \name Latency log (development, `Documents/latency_log_<n>` "on")
 *
 * Two latencies to the moment a frame showing them is presented on screen
 * (`MTLDrawable.presentedTime`): from a sculpt step (positions tagged for drawing, i.e. a dab
 * applied) and from the Pencil sample (`UITouch.timestamp`) behind it. Per presented frame, the
 * oldest pending one of each; p50/p95/max per 5 s into `perf.log`.
 * \{ */

extern "C" bool GPU_ios_dev_switch(const char *prefix);
extern "C" bool GHOST_iosSharitFrameBench();

static struct {
  std::mutex mutex;
  /* Main thread: oldest (and newest) Pencil sample not yet in a step, and when UIKit delivered
   * the first of them; oldest step and its Pencil samples not yet in a swapped frame. */
  double pencil_pending = 0.0;
  double pencil_pending_newest = 0.0;
  double pencil_delivered = 0.0;
  double step_pending = 0.0;
  double step_pencil = 0.0;
  double step_pencil_newest = 0.0;
  /* Main thread: sample -> delivery, delivery -> step; samples too old to belong to a step. */
  std::vector<float> delivery_ms, wait_ms;
  int stale = 0;
  /* Presented frames (any thread). */
  std::vector<float> step_ms, pencil_ms, pencil_newest_ms;
  /* -=S=- (12-08): a step's way to the screen in two parts: until its frame was handed over to
   * be presented (Blender's redraw), and from there to the screen. */
  std::vector<float> draw_ms, present_ms;
  /* Presented times of every frame, and whether the tick before also drew (a hitch is a long
   * gap between frames drawn back to back, not a pause in drawing). */
  std::vector<std::pair<double, bool>> presented;
  int dropped = 0;
} g_latency;

/** -=S=- (12-08): a script's own measurement (`_sharit_frame.latency()`), in every build: the
 * switch file is a development switch, which the iPad app doesn't read. While it runs the numbers
 * are kept for its report, not written to `perf.log`. */
static std::atomic<bool> g_latency_probe = false;

static bool latency_on()
{
  return g_latency_probe.load(std::memory_order_relaxed) || GHOST_DEV_SWITCH("latency_log_");
}

extern "C" bool GHOST_iosLatencyOn()
{
  return latency_on();
}

extern "C" void GHOST_iosLatencyPencilSamples(const double oldest, const double newest)
{
  if (!latency_on()) {
    return;
  }
  const double now = CACurrentMediaTime();
  g_latency.delivery_ms.push_back(float((now - newest) * 1000.0));
  if (g_latency.pencil_pending == 0.0) {
    g_latency.pencil_pending = oldest;
    g_latency.pencil_delivered = now;
  }
  g_latency.pencil_pending_newest = newest;
}

/** The Pencil lifted: samples not taken by a step are dropped. */
extern "C" void GHOST_iosLatencyPencilEnd()
{
  g_latency.pencil_pending = 0.0;
  g_latency.pencil_pending_newest = 0.0;
}

/** Whether the frame tick before the current one drew (#GHOST_iosLatencyPresented). */
static bool g_last_tick_drew = false;
extern "C" bool GHOST_iosLatencyPreviousTickDrew()
{
  return g_last_tick_drew;
}

extern "C" void GHOST_iosLatencyStep()
{
  if (!latency_on()) {
    return;
  }
  if (g_latency.step_pending == 0.0) {
    g_latency.step_pending = CACurrentMediaTime();
  }
  if (g_latency.pencil_pending != 0.0) {
    const double now = CACurrentMediaTime();
    /* A sample left waiting (a touch that made no step, hover) isn't this step's. */
    if (now - g_latency.pencil_pending > 0.25) {
      g_latency.stale++;
    }
    else {
      g_latency.wait_ms.push_back(float((now - g_latency.pencil_delivered) * 1000.0));
      if (g_latency.step_pencil == 0.0) {
        g_latency.step_pencil = g_latency.pencil_pending;
      }
      g_latency.step_pencil_newest = g_latency.pencil_pending_newest;
    }
    g_latency.pencil_pending = 0.0;
    g_latency.pencil_pending_newest = 0.0;
  }
}

extern "C" bool GHOST_iosLatencyTakeFrame(double *r_step, double *r_pencil)
{
  if (g_latency.step_pending == 0.0) {
    *r_step = 0.0;
    *r_pencil = 0.0;
    return false;
  }
  *r_step = g_latency.step_pending;
  *r_pencil = g_latency.step_pencil;
  g_latency.step_pending = 0.0;
  g_latency.step_pencil = 0.0;
  return true;
}

extern "C" double GHOST_iosLatencyTakeNewestPencil()
{
  const double newest = g_latency.step_pencil_newest;
  g_latency.step_pencil_newest = 0.0;
  return newest;
}

extern "C" void GHOST_iosLatencyPresented(const double presented,
                                          const double step,
                                          const double pencil,
                                          const double pencil_newest,
                                          const bool continuous,
                                          const double handed_over)
{
  std::lock_guard lock(g_latency.mutex);
  if (presented <= 0.0) {
    g_latency.dropped++;
    return;
  }
  g_latency.presented.emplace_back(presented, continuous);
  if (step <= 0.0) {
    return;
  }
  g_latency.step_ms.push_back(float((presented - step) * 1000.0));
  if (handed_over > 0.0) {
    g_latency.draw_ms.push_back(float((handed_over - step) * 1000.0));
    g_latency.present_ms.push_back(float((presented - handed_over) * 1000.0));
  }
  if (pencil > 0.0) {
    g_latency.pencil_ms.push_back(float((presented - pencil) * 1000.0));
  }
  if (pencil_newest > 0.0) {
    g_latency.pencil_newest_ms.push_back(float((presented - pencil_newest) * 1000.0));
  }
}

static NSString *latency_summary(std::vector<float> &values)
{
  if (values.empty()) {
    return @"n 0";
  }
  std::sort(values.begin(), values.end());
  const auto at = [&](const double q) { return values[std::min(values.size() - 1, size_t(q * values.size()))]; };
  return [NSString stringWithFormat:@"p50 %.1f p95 %.1f max %.1f ms n %zu",
                                    at(0.5),
                                    at(0.95),
                                    values.back(),
                                    values.size()];
}

static NSInteger perf_active_rate();

extern "C" void GPU_ios_memory_stats(int64_t *r_metal_allocated, int64_t *r_pool_spare);
extern "C" void GPU_ios_memory_stats_ex(int64_t *r_pool_total, int64_t *r_textures);
extern "C" void GPU_ios_memory_buffer_sizes(char *r_text, int size);

/**
 * Development memory report (`Documents/mem_report_<n>` "on"), every 5 s into `perf.log`; and
 * `Documents/mem_warning_<n>` "on" runs the memory warning handler once (as iOS would).
 */
static void memory_report()
{
  static bool warned = false;
  const bool warn = GHOST_DEV_SWITCH("mem_warning_");
  if (warn && !warned && blender::C) {
    perf_append(@"memory warning (simulated)");
    blender::WM_ios_app_memory_warning(blender::C);
  }
  warned = warn;
  if (!GHOST_DEV_SWITCH("mem_report_")) {
    return;
  }
  task_vm_info_data_t vm_info = {};
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  const bool have_vm = task_info(mach_task_self(), TASK_VM_INFO, task_info_t(&vm_info), &count) ==
                       KERN_SUCCESS;
  int64_t metal = 0, spare = 0;
  GPU_ios_memory_stats(&metal, &spare);
  const int64_t undo = blender::C ? blender::WM_ios_undo_memory(blender::C) : 0;
  int64_t pool_total = 0, textures = 0;
  GPU_ios_memory_stats_ex(&pool_total, &textures);
  constexpr double mb = 1.0 / (1024.0 * 1024.0);
  perf_append([NSString stringWithFormat:@"%.0f memory: footprint %.0f MB, blender heap %.0f MB, "
                                         @"metal %.0f MB (buffers %.0f MB of which spare %.0f, textures %.0f MB), undo %.0f MB",
                                         CACurrentMediaTime(),
                                         have_vm ? double(vm_info.phys_footprint) * mb : -1.0,
                                         double(MEM_get_memory_in_use()) * mb,
                                         double(metal) * mb,
                                         double(pool_total) * mb,
                                         double(spare) * mb,
                                         double(textures) * mb,
                                         double(undo) * mb]);
  char sizes[512];
  GPU_ios_memory_buffer_sizes(sizes, sizeof(sizes));
  perf_append([NSString stringWithFormat:@"%.0f memory: largest buffer groups %s",
                                         CACurrentMediaTime(),
                                         sizes]);
}

static void latency_clear_locked()
{
  g_latency.pencil_newest_ms.clear();
  g_latency.delivery_ms.clear();
  g_latency.wait_ms.clear();
  g_latency.stale = 0;
  g_latency.step_ms.clear();
  g_latency.pencil_ms.clear();
  g_latency.draw_ms.clear();
  g_latency.present_ms.clear();
  g_latency.presented.clear();
  g_latency.dropped = 0;
}

/**
 * -=S=- (12-08): a script's measurement. `on`: starts it (earlier numbers dropped). Off: ends it
 * and writes what was measured into `r_text`: from the Pencil's sample to the screen, and its
 * parts (the sample to UIKit's delivery, delivery to the step that used it, the step to its
 * frame handed over, handed over to the screen).
 */
extern "C" void GHOST_iosLatencyProbe(const bool on, char *r_text, const int size)
{
  std::lock_guard lock(g_latency.mutex);
  if (on) {
    latency_clear_locked();
    g_latency_probe.store(true, std::memory_order_relaxed);
    return;
  }
  g_latency_probe.store(false, std::memory_order_relaxed);
  if (r_text != nullptr && size > 0) {
    NSString *text = [NSString
        stringWithFormat:@"pencil->screen %@; newest sample->screen %@; sample->delivery %@; "
                         @"delivery->step %@; step->handed over %@; handed over->screen %@; "
                         @"step->screen %@; frames %zu; dropped %d; stale %d",
                         latency_summary(g_latency.pencil_ms),
                         latency_summary(g_latency.pencil_newest_ms),
                         latency_summary(g_latency.delivery_ms),
                         latency_summary(g_latency.wait_ms),
                         latency_summary(g_latency.draw_ms),
                         latency_summary(g_latency.present_ms),
                         latency_summary(g_latency.step_ms),
                         g_latency.presented.size(),
                         g_latency.dropped,
                         g_latency.stale];
    strlcpy(r_text, text.UTF8String, size_t(size));
  }
  latency_clear_locked();
}

static void latency_flush()
{
  std::lock_guard lock(g_latency.mutex);
  if (g_latency_probe.load(std::memory_order_relaxed)) {
    return; /* (Kept for the script's report.) */
  }
  if (g_latency.presented.empty() && g_latency.dropped == 0) {
    return;
  }
  /* Stutter: intervals between presented frames; a hitch is one over 1.5 refreshes. */
  std::sort(g_latency.presented.begin(), g_latency.presented.end());
  std::vector<float> intervals;
  int hitches = 0;
  const double refresh = 1.0 / double(perf_active_rate());
  for (size_t i = 1; i < g_latency.presented.size(); i++) {
    if (!g_latency.presented[i].second) {
      continue; /* After a pause in drawing. */
    }
    const double d = g_latency.presented[i].first - g_latency.presented[i - 1].first;
    intervals.push_back(float(d * 1000.0));
    hitches += d > 1.5 * refresh ? 1 : 0;
  }
  perf_append([NSString stringWithFormat:@"%.0f latency: step->present %@; pencil->present %@; "
                                         @"dropped %d; present interval %@; hitches %d",
                                         CACurrentMediaTime(),
                                         latency_summary(g_latency.step_ms),
                                         latency_summary(g_latency.pencil_ms),
                                         g_latency.dropped,
                                         latency_summary(intervals),
                                         hitches]);
  if (!g_latency.delivery_ms.empty() || g_latency.stale) {
    perf_append([NSString stringWithFormat:@"%.0f latency pencil: newest sample->present %@; "
                                           @"sample->UIKit delivery %@; delivery->step %@; "
                                           @"stale %d",
                                           CACurrentMediaTime(),
                                           latency_summary(g_latency.pencil_newest_ms),
                                           latency_summary(g_latency.delivery_ms),
                                           latency_summary(g_latency.wait_ms),
                                           g_latency.stale]);
  }
  latency_clear_locked();
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Frame phase (latency)
 *
 * While frames are drawn, all drawables are in use when a tick starts, and one comes free at the
 * display's flip. A tick that starts on time waits for it well under a millisecond (the fast
 * state). A tick that ended after a vsync makes the next UI update start late; its tick then
 * blocks in the drawable wait until the following flip and ends past that vsync too. That slow
 * state holds itself, and input is read a frame late in it: UIKit hands over touches once per
 * update, before the tick, so the late update gets older touches and the blocked main thread
 * can't take the newer ones.
 *
 * Re-phase: after two long
 * waits in a row, with light work in the last few ticks, a tick returns at once, without the wait,
 * the main loop or a frame. The next update then starts on time and does that work at the point
 * where the blocked tick would have, so no presented frame is lost. Where the work doesn't fit a
 * frame (heavy ticks in between) it stays out: a tick left out there is a frame less. Re-phases
 * that don't bring short waits back (the GPU is behind) back off.
 * \{ */

struct FramePhase {
  /** The last tick with a drawable wait: the wait and the rest of the tick, seconds. */
  double prev_wait = -1.0;
  double prev_work = 0.0;
  /** Long waits in a row, and ticks with light work in a row. */
  int long_streak = 0;
  int light_streak = 0;
  /** The previous tick was a re-phase: the next wait tells whether it helped. */
  bool after_rephase = false;
  double off_until = 0.0;
  double backoff = 0.5;
  double budget_start = 0.0;
  int budget_used = 0;
  /** This log window. */
  int waits_short = 0, waits_long = 0;
  double wait_sum = 0.0;
  int slow_run = 0, slow_runs = 0, slow_longest = 0;
  int rephases = 0, rephases_failed = 0;
};
static FramePhase g_phase;
/** A wait this long means the tick started late (on time: 0.5-0.8 ms). */
static const double FRAME_PHASE_LONG_WAIT = 0.002;
/** Work that fits a 120 Hz frame after an on-time start, with a margin. */
static const double FRAME_PHASE_LIGHT_WORK = 0.006;
static const int FRAME_PHASE_MAX_PER_SECOND = 4;
/** The slow state is on (not one late tick), and the work has fitted for a few ticks. */
static const int FRAME_PHASE_LONG_STREAK = 2;
static const int FRAME_PHASE_LIGHT_STREAK = 4;

/** Whether this tick (about to wait for a drawable) should return instead. */
static bool frame_phase_rephase(const double now)
{
  FramePhase &p = g_phase;
  if (p.after_rephase || p.long_streak < FRAME_PHASE_LONG_STREAK ||
      p.light_streak < FRAME_PHASE_LIGHT_STREAK || now < p.off_until)
  {
    return false;
  }
  if (now - p.budget_start >= 1.0) {
    p.budget_start = now;
    p.budget_used = 0;
  }
  if (p.budget_used >= FRAME_PHASE_MAX_PER_SECOND) {
    return false;
  }
  p.budget_used++;
  p.rephases++;
  p.after_rephase = true;
  p.long_streak = 0;
  return true;
}

/** A tick waited `wait` seconds for its drawable. */
static void frame_phase_waited(const double wait, const double now)
{
  FramePhase &p = g_phase;
  const bool is_long = wait >= FRAME_PHASE_LONG_WAIT;
  if (p.after_rephase) {
    p.after_rephase = false;
    if (is_long) {
      /* Not the phase: the drawables are held for another reason. */
      p.rephases_failed++;
      p.off_until = now + p.backoff;
      p.backoff = std::min(p.backoff * 2.0, 4.0);
    }
    else {
      p.backoff = 0.5;
    }
  }
  p.prev_wait = wait;
  p.wait_sum += wait;
  if (is_long) {
    p.waits_long++;
    p.slow_run++;
    p.long_streak++;
  }
  else {
    p.long_streak = 0;
    p.waits_short++;
    if (p.slow_run > 0) {
      p.slow_runs++;
      p.slow_longest = std::max(p.slow_longest, p.slow_run);
      p.slow_run = 0;
    }
  }
}

static void frame_phase_flush(const double now)
{
  FramePhase &p = g_phase;
  const int waits = p.waits_short + p.waits_long;
  if (waits > 0) {
    const double share = double(p.waits_long) / waits;
    /* A slow run still going counts as one (and goes on in the next window). */
    const int runs = p.slow_runs + (p.slow_run > 0 ? 1 : 0);
    perf_append([NSString
        stringWithFormat:@"%.0f latency state: %s, %d of %d drawable waits long (mean %.1f ms); "
                         @"slow runs %d, longest %d ticks; re-phases %d (failed %d)",
                         now,
                         share < 0.2 ? "fast" : (share > 0.8 ? "slow" : "mixed"),
                         p.waits_long,
                         waits,
                         1000.0 * p.wait_sum / waits,
                         runs,
                         std::max(p.slow_longest, p.slow_run),
                         p.rephases,
                         p.rephases_failed]);
  }
  p.waits_short = p.waits_long = 0;
  p.wait_sum = 0.0;
  p.slow_runs = p.slow_longest = 0;
  p.rephases = p.rephases_failed = 0;
}

/** \} */

static void perf_flush(const double now)
{
  const double span = now - g_perf.window_start;
  if (span < 5.0) {
    return;
  }
  latency_flush();
  memory_report();
  char shaders[512];
  GPU_ios_shader_stats(shaders, sizeof(shaders));
  if (shaders[0]) {
    perf_append([NSString stringWithFormat:@"%.0f %s", now, shaders]);
  }
  {
    double gpu_busy = 0.0, cpu_wait = 0.0;
    int buffers = 0, waits = 0;
    GPU_ios_gpu_stats(&gpu_busy, &cpu_wait, &buffers, &waits);
    if (g_perf.draws > 0 || buffers > 0) {
      perf_append([NSString
          stringWithFormat:@"%.0f gpu: busy %.0f ms/s (%.0f%%), %.1f ms per drawn frame, "
                           @"buffers %.0f/s; cpu waits for gpu %.0f ms/s (%d); swap %.0f ms/s",
                           now,
                           1000.0 * gpu_busy / span,
                           100.0 * gpu_busy / span,
                           g_perf.draws ? 1000.0 * gpu_busy / g_perf.draws : 0.0,
                           buffers / span,
                           1000.0 * cpu_wait / span,
                           waits,
                           1000.0 * g_perf_swap / span]);
    }
    g_perf_swap = 0.0;
  }
  frame_phase_flush(now);
  {
    /* The loop's turns per second by caller, wakes by kind, and the wait of a pushed event for its
     * turn (mean/max ms) by kind. */
    const char *kinds[LOOP_KIND_COUNT] = {"pointer", "key", "window", "other", "call", "system"};
    /* The time stopped in this span (a stop still on is counted up to now). */
    double asleep = g_loop.asleep_sum;
    if (g_sleep.asleep) {
      asleep += now - g_sleep.asleep_since;
      g_sleep.asleep_since = now;
    }
    NSMutableString *busy = [NSMutableString string];
    for (int r = 1; r < 11; r++) {
      if (g_loop.busy[r] > 0) {
        [busy appendFormat:@" %s=%d", LOOP_BUSY_NAMES[r], g_loop.busy[r]];
      }
    }
    NSMutableString *waits = [NSMutableString string];
    for (int k = 0; k < LOOP_KIND_COUNT; k++) {
      if (g_loop.waits[k] > 0) {
        [waits appendFormat:@" %s %.1f/%.1f (%d)",
                            kinds[k],
                            1000.0 * g_loop.wait_sum[k] / g_loop.waits[k],
                            1000.0 * g_loop.wait_max[k],
                            g_loop.waits[k]];
      }
    }
    perf_append([NSString
        stringWithFormat:@"%.0f loop: %s turns/s main=%.1f main_hidden=%.1f window=%.1f; "
                         @"wakes pointer=%d key=%d window=%d other=%d call=%d; wait_ms%@; "
                         @"prompt=%.1f prompt_skips=%.1f; system=%d; stop=%s asleep=%.0f%% "
                         @"sleeps=%d timer_turns=%d heartbeat=%d heartbeat_work=%d busy%@",
                         now,
                         "new",
                         g_loop.turns[LOOP_TURN_MAIN] / span,
                         g_loop.turns[LOOP_TURN_MAIN_HIDDEN] / span,
                         g_loop.turns[LOOP_TURN_WINDOW] / span,
                         g_loop.wakes[LOOP_KIND_POINTER],
                         g_loop.wakes[LOOP_KIND_KEY],
                         g_loop.wakes[LOOP_KIND_WINDOW],
                         g_loop.wakes[LOOP_KIND_OTHER],
                         g_loop.wakes[LOOP_KIND_CALL],
                         waits.length ? waits : @" none",
                         g_loop.prompt_turns / span,
                         g_loop.prompt_skips / span,
                         g_loop.wakes[LOOP_KIND_SYSTEM],
                         g_sleep.nostop || g_perf.legacy ? "off" : "on",
                         100.0 * std::min(1.0, asleep / span),
                         g_loop.sleeps,
                         g_loop.timer_turns,
                         g_loop.heartbeat_turns,
                         g_loop.heartbeat_work,
                         busy.length ? busy : @" none"]);
    GHOST_IOSLoop next;
    std::copy(std::begin(g_loop.pending_since),
              std::end(g_loop.pending_since),
              std::begin(next.pending_since));
    g_loop = next;
  }
  const double cpu = perf_cpu_seconds();
  float mean_period = 0.0f, mean_body = 0.0f;
  for (const float v : g_perf.periods) {
    mean_period += v;
  }
  for (const float v : g_perf.bodies) {
    mean_body += v;
  }
  const size_t n = std::max<size_t>(1, g_perf.periods.size());
  mean_period /= n;
  mean_body /= std::max<size_t>(1, g_perf.bodies.size());
  const char *thermal[] = {"nominal", "fair", "serious", "critical"};
  bool thermal_pretend = false;
  const int t = perf_thermal_level(&thermal_pretend);
  perf_append([NSString
      stringWithFormat:@"%.0f mode=%s frames=%zu fps=%.1f period_ms(mean=%.2f p95=%.2f "
                       @"max=%.2f) loop_ms(mean=%.2f p95=%.2f max=%.2f) idle=%.0f%% draws/s=%.1f "
                       @"cpu=%.0f%% rate=%ld thermal=%s%s pencil/s=%.0f",
                       now,
                       g_perf.legacy ? "legacy" : "native",
                       g_perf.periods.size(),
                       g_perf.periods.size() / span,
                       mean_period,
                       perf_percentile(g_perf.periods, 0.95f),
                       g_perf.periods.empty() ? 0.0f : g_perf.periods.back(),
                       mean_body,
                       perf_percentile(g_perf.bodies, 0.95f),
                       g_perf.bodies.empty() ? 0.0f : g_perf.bodies.back(),
                       100.0 * g_perf.idle_frames / double(n),
                       g_perf.draws / span,
                       100.0 * (cpu - g_perf.cpu_at_window) / span,
                       long(g_perf.view ? g_perf.view.preferredFramesPerSecond : 0),
                       thermal[t],
                       thermal_pretend ? "(test)" : "",
                       g_perf_pencil_moves / span]);
  g_perf_pencil_moves = 0;
  g_perf.periods.clear();
  g_perf.bodies.clear();
  g_perf.idle_frames = 0;
  g_perf.draws = 0;
  g_perf.window_start = now;
  g_perf.cpu_at_window = cpu;
}

/* Development switches (`mtl_ios_shader_stats.mm`). */
extern "C" bool GPU_ios_dev_switch(const char *prefix);

/**
 * The heat level iOS reports (#NSProcessInfoThermalState: 0 nominal, 1 fair, 2 serious,
 * 3 critical), looked at once a second. The development switches `Documents/thermal_serious_<n>`
 * and `thermal_critical_<n>` ("on") pretend to be that hot, to test the response.
 */
static int perf_thermal_level(bool *r_pretend)
{
  static double next_check = 0.0;
  static int level = 0;
  static bool pretend = false;
  const double now = CACurrentMediaTime();
  if (now >= next_check) {
    next_check = now + 1.0;
    level = int(std::clamp<NSInteger>([NSProcessInfo processInfo].thermalState, 0, 3));
    pretend = false;
    if (GHOST_DEV_SWITCH("thermal_critical_")) {
      level = 3;
      pretend = true;
    }
    else if (GHOST_DEV_SWITCH("thermal_serious_")) {
      level = std::max(level, 2);
      pretend = true;
    }
  }
  if (r_pretend) {
    *r_pretend = pretend;
  }
  return level;
}

/**
 * The rate while something happens: the display's full rate, lowered when iOS says the device is
 * hot (Apple's advice: do less work per second first). "Serious" halves it to 60 fps, "critical"
 * goes down to the idle rate, 30 fps.
 */
static NSInteger perf_active_rate()
{
  const NSInteger max_rate = [UIScreen mainScreen].maximumFramesPerSecond;
  switch (perf_thermal_level(nullptr)) {
    case 2:
      return std::min<NSInteger>(max_rate, 60);
    case 3:
      return std::min<NSInteger>(max_rate, 30);
    default:
      return max_rate;
  }
}

/** The full refresh rate, at once (input arrived), or the idle rate. */
static void ghost_display_link_set_rate(NSInteger rate);

static void perf_set_rate(const bool full)
{
  MTKView *view = g_perf.view;
  if (view == nil) {
    return;
  }
  g_perf.throttled = !full;
  const NSInteger rate = full ? perf_active_rate() : 30;
  if (view.preferredFramesPerSecond != rate) {
    view.preferredFramesPerSecond = rate;
  }
  ghost_display_link_set_rate(rate);
}

extern "C" void GHOST_iosPerfPencilMoves(const int count)
{
  g_perf_pencil_moves += count;
}

extern "C" bool GHOST_iosPerfLegacy()
{
  return g_perf.legacy;
}

/** A launch stage's time since the process started, in perf.log ("launch: <stage> <t> s"). */
extern "C" void GHOST_iosLaunchMark(const char *stage)
{
  @autoreleasepool {
    perf_append([NSString stringWithFormat:@"launch: %s %.3f s", stage, perf_since_process_start()]);
  }
}

/** Nothing has happened for a second (no input, nothing drawn): the loop is at its idle rate. */
extern "C" bool GHOST_iosIsIdle()
{
  return !g_perf.legacy && CACurrentMediaTime() - g_perf.last_activity >= 1.0;
}

/** The view and point (in view points) of the latest pointer input, for haptic feedback. */
static UIView *g_haptic_view = nil;
static CGPoint g_haptic_point = {0.0, 0.0};

extern "C" void GHOST_iosHapticSetPoint(void *view, const double x, const double y)
{
  g_haptic_view = (UIView *)view;
  g_haptic_point = CGPointMake(x, y);
}

/**
 * Haptic feedback (Classic interface): 0 a selection tick (switches, segmented choices),
 * 1 a light tap (grabbing an edge), 2 a medium tap (picking an editor up, a context menu),
 * 3 a success notification (an editor docked).
 *
 * An iPad has no haptic motor: this reaches the Apple Pencil Pro (for its own touches) and a
 * Magic Keyboard trackpad, through generators tied to the view, played at the input's location
 * (iPadOS 17.5). A finger on the glass feels nothing.
 */
extern "C" void GHOST_iosHaptic(const int kind)
{
  dispatch_block_t fire = ^{
    UIView *view = g_haptic_view;
    const CGPoint point = g_haptic_point;
    if (view == nil) {
      return;
    }
    if (@available(iOS 17.5, *)) {
      switch (kind) {
        case 0:
          [[UISelectionFeedbackGenerator feedbackGeneratorForView:view]
              selectionChangedAtLocation:point];
          break;
        case 3:
          [[UINotificationFeedbackGenerator feedbackGeneratorForView:view]
              notificationOccurred:UINotificationFeedbackTypeSuccess
                        atLocation:point];
          break;
        default:
          [[UIImpactFeedbackGenerator
              feedbackGeneratorWithStyle:(kind == 1 ? UIImpactFeedbackStyleLight :
                                                      UIImpactFeedbackStyleMedium)
                                 forView:view] impactOccurredAtLocation:point];
          break;
      }
    }
  };
  if ([NSThread isMainThread]) {
    fire();
  }
  else {
    dispatch_async(dispatch_get_main_queue(), fire);
  }
}

/** The full rate's frame: a turn within it is "this frame's" (#loop_prompt_turn_schedule). */
static constexpr double LOOP_PROMPT_FRAME = 1.0 / 120.0;
/** A prompt frame is waiting to run (one at most). */
static bool g_prompt_pending = false;
/** Inside a prompt frame's `[MTKView draw]`. */
static bool g_in_prompt_turn = false;
/** When the last prompt frame ran (0: none). */
static double g_prompt_turn_time = 0.0;
/** When the display last gave the main view a frame of its own (not a prompt one). */
static double g_display_frame_time = 0.0;

/**
 * F7 step 3: a wake gets its turn at once, not at the display's next frame (up to 33 ms at the
 * idle rate; a door act waited about 22 ms for it, the node canvas's taps, 12-04). One frame of the
 * main view (`[MTKView draw]`, as the Mac bench's background frames run one) is scheduled on the
 * main run loop, so it runs just after the callback that woke it returns, never inside it (the
 * re-entry F7 removes). One at most is waiting; none when the loop turned within the last full-rate
 * frame (the display's next frame is as near), or when the app or its scene is in the background. The
 * display's own frame then skips its turn when a prompt one ran within the last full-rate frame, so
 * the loop never turns twice in a frame (`drawInMTKView:`).
 */
static void loop_prompt_turn_schedule()
{
  if (g_prompt_pending || g_in_prompt_turn || g_perf.view == nil) {
    return;
  }
  if (CACurrentMediaTime() - g_main_loop_time < LOOP_PROMPT_FRAME) {
    return;
  }
  g_prompt_pending = true;
  CFRunLoopRef main = CFRunLoopGetMain();
  CFRunLoopPerformBlock(main, kCFRunLoopCommonModes, ^{
    g_prompt_pending = false;
    MTKView *view = g_perf.view;
    if (view == nil || CACurrentMediaTime() - g_main_loop_time < LOOP_PROMPT_FRAME) {
      /* A frame of the display took the wake meanwhile. */
      return;
    }
    /* Never in the background (no drawing there); a scene in front but not active (Control
     * Center pulled down, Slide Over) still draws and takes its turn. */
    const bool shown = [UIApplication sharedApplication].applicationState !=
                           UIApplicationStateBackground &&
                       (ghost_ios_window_scene == nil ||
                        ELEM(ghost_ios_window_scene.activationState,
                             UISceneActivationStateForegroundActive,
                             UISceneActivationStateForegroundInactive));
    /* And only while the display drives the view (a frame of its own within 0.1 s; three at the
     * idle rate): a view out of sight gets none, and a draw there could wait for a drawable. */
    if (!shown || CACurrentMediaTime() - g_display_frame_time > 0.1) {
      return;
    }
    g_in_prompt_turn = true;
    [view draw];
    g_in_prompt_turn = false;
    g_prompt_turn_time = CACurrentMediaTime();
    g_loop.prompt_turns++;
  });
  CFRunLoopWakeUp(main);
}

/* -------------------------------------------------------------------- */
/** \name The idle stop (F7 step 4)
 * \{ */

/** Stops or starts the main view's frames: its own, or the CAMetalDisplayLink experiment's that
 * drive it (defined below, after the link). */
static void loop_frames_pause(bool pause);
/** The main view's frames are paused (by anyone). */
static bool loop_frames_paused();

/** The main scene is in front (frames only run there). */
static bool loop_scene_shown()
{
  return [UIApplication sharedApplication].applicationState != UIApplicationStateBackground &&
         (ghost_ios_window_scene == nil ||
          ELEM(ghost_ios_window_scene.activationState,
               UISceneActivationStateForegroundActive,
               UISceneActivationStateForegroundInactive));
}

/** The stop's own pause given back, only with the main scene in front: in the background the
 * frames stay paused (no GPU work there), and coming back to the front wakes the loop again. */
static void loop_release_pause()
{
  if (!g_sleep.own_pause || !loop_scene_shown()) {
    return;
  }
  g_sleep.own_pause = false;
  loop_frames_pause(false);
}

/** The frames run again, at the full rate, with a second's grace before the next stop. */
static void loop_unpause(const double now)
{
  if (!g_sleep.asleep) {
    /* (A wake while the stop's pause waits for the front.) */
    loop_release_pause();
    return;
  }
  g_sleep.asleep = false;
  loop_frames_note("wake", now);
  g_loop.asleep_sum += now - g_sleep.asleep_since;
  [g_sleep.timer invalidate];
  g_sleep.timer = nil;
  g_perf.last_activity = now;
  loop_release_pause();
  /* The view was in front while stopped: a prompt frame may run at once
   * (#loop_prompt_turn_schedule asks for a display frame within 0.1 s). */
  g_display_frame_time = now;
}

static void loop_sleep_schedule(double due_in);

/** One turn run while stopped (a timer due, the heartbeat): the view's own frames are paused, so
 * the turn is a frame asked for here. */
static void loop_sleep_turn(const int kind)
{
  g_sleep.timer = nil;
  if (!g_sleep.asleep) {
    return;
  }
  MTKView *view = g_perf.view;
  if (view == nil || !loop_scene_shown()) {
    /* In the background no frame runs; coming back to the front wakes the loop. */
    return;
  }
  g_sleep.sleep_turn = kind;
  if (kind == 1) {
    g_loop.timer_turns++;
  }
  else {
    g_loop.heartbeat_turns++;
  }
  [view draw];
  if (g_sleep.sleep_turn != 0) {
    /* The frame ran no turn (it returned early): stay stopped, look again later. */
    g_sleep.sleep_turn = 0;
    if (g_sleep.asleep) {
      loop_sleep_schedule(-1.0);
    }
  }
}

/** The next turn while stopped: at the next timer due, else the heartbeat. */
static void loop_sleep_schedule(const double due_in)
{
  [g_sleep.timer invalidate];
  double after = LOOP_HEARTBEAT;
  int kind = 2;
  if (due_in >= 0.0 && due_in < LOOP_HEARTBEAT) {
    after = std::max(due_in, 0.001);
    kind = 1;
  }
  NSTimer *timer = [NSTimer timerWithTimeInterval:after
                                          repeats:NO
                                            block:^(NSTimer * /*timer*/) {
                                              loop_sleep_turn(kind);
                                            }];
  /* (Common modes: also while a touch is tracked.) */
  [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
  g_sleep.timer = timer;
}

/** The frames stop. */
static void loop_sleep_start(const double now, const double due_in)
{
  g_sleep.asleep = true;
  g_sleep.asleep_since = now;
  g_loop.sleeps++;
  loop_frames_note("sleep", now);
  /* Paused already (by someone else): the stop leaves that pause theirs. */
  if (!loop_frames_paused()) {
    loop_frames_pause(true);
    g_sleep.own_pause = true;
  }
  loop_sleep_schedule(due_in);
}

static void loop_system_wakes_install();

/**
 * After each turn of the main view: stop, or stay stopped, when nothing happened in the last
 * second and Blender has nothing to do. `worked`: the turn took events, drew or re-phased.
 */
static void loop_after_turn(const double now, const bool worked)
{
  loop_system_wakes_install();
  const bool stop_on = !g_sleep.nostop && !g_perf.legacy;
  const int sleep_turn = g_sleep.sleep_turn;
  g_sleep.sleep_turn = 0;
  loop_frames_note("turn", now, worked ? 1 : 0, sleep_turn);
  if (sleep_turn != 0) {
    /* A turn run while stopped. */
    double due_in = -1.0;
    const int busy = worked                ? -1 :
                     g_touches_down > 0    ? 10 :
                                             blender::WM_ios_loop_busy(&due_in);
    if (worked || busy != 0 || !stop_on) {
      if (sleep_turn == 2 && (worked || busy != 0)) {
        /* The heartbeat found work: something that needed a turn woke nothing. */
        g_loop.heartbeat_work++;
        perf_append([NSString stringWithFormat:@"%.0f loop: the heartbeat found work (%s): a "
                                               @"wake is missing",
                                               now,
                                               worked ? "events or a draw" :
                                                        LOOP_BUSY_NAMES[std::clamp(busy, 0, 10)]]);
      }
      loop_unpause(now);
      return;
    }
    loop_sleep_schedule(due_in);
    return;
  }
  if (g_sleep.asleep || !stop_on || worked || now - g_perf.last_activity < 1.0 ||
      !loop_scene_shown())
  {
    return;
  }
  double due_in = -1.0;
  const int busy = g_touches_down > 0 ? 10 : blender::WM_ios_loop_busy(&due_in);
  if (busy != 0) {
    g_loop.busy[std::clamp(busy, 1, 10)]++;
    return;
  }
  loop_sleep_start(now, due_in);
}

/** The loop is stopped on purpose (for the bench's own frames and requests). */
extern "C" bool GHOST_iosLoopAsleep()
{
  return g_sleep.asleep;
}

/** \} */

/** A wake: turns at the full rate at once (main thread). */
static void loop_wake(const int kind)
{
  loop_unpause(CACurrentMediaTime());
  g_loop.wakes[kind]++;
  g_perf.last_activity = CACurrentMediaTime();
  perf_set_rate(true);
  loop_prompt_turn_schedule();
}

extern "C" void GHOST_iosPerfWake()
{
  if (![NSThread isMainThread]) {
    dispatch_async(dispatch_get_main_queue(), ^{
      GHOST_iosPerfWake();
    });
    return;
  }
  loop_wake(LOOP_KIND_CALL);
}

/**
 * An event was pushed to GHOST (`GHOST_System::pushEvent`): it is taken in the next turn, so ask
 * for that turn now. Before, only touches woke the loop: a key, typed text, a canvas's forwarded
 * tap or a size change waited for the idle rate's next frame (up to 33 ms).
 */
extern "C" void GHOST_iosLoopWakeEvent(const int type)
{
  if (![NSThread isMainThread]) {
    dispatch_async(dispatch_get_main_queue(), ^{
      GHOST_iosLoopWakeEvent(type);
    });
    return;
  }
  int kind = LOOP_KIND_OTHER;
  switch (GHOST_TEventType(type)) {
    case GHOST_kEventCursorMove:
    case GHOST_kEventButtonDown:
    case GHOST_kEventButtonUp:
    case GHOST_kEventWheel:
    case GHOST_kEventTrackpad:
    case GHOST_kEventTouch:
    case GHOST_kEventTwoFingerTap:
    case GHOST_kEventThreeFingerTap:
    case GHOST_kEventFourFingerTap:
      kind = LOOP_KIND_POINTER;
      break;
    case GHOST_kEventKeyDown:
    case GHOST_kEventKeyUp:
    case GHOST_kEventImeCompositionStart:
      kind = LOOP_KIND_KEY;
      break;
    case GHOST_kEventQuitRequest:
    case GHOST_kEventWindowClose:
    case GHOST_kEventWindowActivate:
    case GHOST_kEventWindowDeactivate:
    case GHOST_kEventWindowUpdate:
    case GHOST_kEventWindowUpdateDecor:
    case GHOST_kEventWindowSize:
    case GHOST_kEventWindowMove:
    case GHOST_kEventWindowDPIHintChanged:
    case GHOST_kEventOpenMainFile:
    case GHOST_kEventNativeResolutionChange:
      kind = LOOP_KIND_WINDOW;
      break;
    default:
      break;
  }
  if (g_loop.pending_since[kind] == 0.0) {
    g_loop.pending_since[kind] = CACurrentMediaTime();
  }
  loop_wake(kind);
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name CAMetalDisplayLink experiment (development, `Documents/lat_displaylink_<n>` "on")
 *
 * The main view's frames driven by a `CAMetalDisplayLink` with `preferredFrameLatency` 1 (the
 * frame for the next refresh) instead of MTKView's own loop, which is paused meanwhile. The
 * link's callback runs the same per-frame code (#drawInMTKView) with the drawable it provides,
 * which the present then uses (#GHOST_iosLinkDrawable).
 * \{ */

API_AVAILABLE(ios(17.0))
@interface GHOSTDisplayLinkDriver : NSObject <CAMetalDisplayLinkDelegate>
@property(nonatomic, assign) MTKView *view;
@property(nonatomic, assign) id<MTKViewDelegate> renderer;
@end

static id g_display_link = nil; /* CAMetalDisplayLink (iOS 17). */
static id g_link_driver = nil;
extern "C" void GHOST_iosSharitFrameViewSet(void *view);
static id g_link_drawable = nil; /* id<CAMetalDrawable> for the frame in progress. */

/* -------------------------------------------------------------------- */
/** \name Helper-thread drawable (development, `Documents/lat_helper_drawable_<n>` "on")
 *
 * A helper thread waits for the layer's next drawable (`nextDrawable` blocks while the display
 * holds the others) and parks it; the main thread takes it at the start of a tick without
 * blocking, so it never waits before handling touches. If none is ready by the swap, the swap
 * waits for the helper. Off by default; exclusive with `lat_displaylink_`.
 * \{ */

static std::mutex g_pre_mutex;
static std::condition_variable g_pre_cv;
static id g_pre_ready = nil;      /* Parked by the helper (retained). */
static id g_frame_drawable = nil; /* Taken for the next present (retained, main thread). */
static bool g_pre_running = false;
static CAMetalLayer *g_pre_layer = nil;

static void pre_helper_main(CAMetalLayer *layer)
{
  for (;;) {
    {
      std::unique_lock lock(g_pre_mutex);
      g_pre_cv.wait(lock, [] { return !g_pre_running || g_pre_ready == nil; });
      if (!g_pre_running) {
        break;
      }
    }
    @autoreleasepool {
      id<CAMetalDrawable> drawable = [layer nextDrawable];
      std::lock_guard lock(g_pre_mutex);
      if (drawable && g_pre_running && g_pre_ready == nil) {
        g_pre_ready = [drawable retain];
        g_pre_cv.notify_all();
      }
    }
  }
  [layer release];
}

static id pre_take(const bool block)
{
  std::unique_lock lock(g_pre_mutex);
  if (block) {
    /* As long as `nextDrawable` itself can take (1 s), so MTKView's own drawable is never asked
     * for while the helper holds one. */
    g_pre_cv.wait_for(lock, std::chrono::milliseconds(1000), [] {
      return g_pre_ready != nil || !g_pre_running;
    });
  }
  id drawable = g_pre_ready;
  g_pre_ready = nil;
  g_pre_cv.notify_all();
  return drawable;
}

/** Starts or stops the helper as the switch says; true while it runs. */
static bool pre_helper_update(MTKView *view)
{
  const bool want = g_display_link == nil && GHOST_DEV_SWITCH("lat_helper_drawable_");
  if (want && !g_pre_running) {
    g_pre_running = true;
    g_pre_layer = [(CAMetalLayer *)view.layer retain];
    CAMetalLayer *layer = [(CAMetalLayer *)view.layer retain];
    std::thread([layer]() { pre_helper_main(layer); }).detach();
  }
  else if (!want && g_pre_running) {
    {
      std::lock_guard lock(g_pre_mutex);
      g_pre_running = false;
      [g_pre_ready release];
      g_pre_ready = nil;
      g_pre_cv.notify_all();
    }
    [g_frame_drawable release];
    g_frame_drawable = nil;
    [g_pre_layer release];
    g_pre_layer = nil;
  }
  return g_pre_running;
}

/** \} */

extern "C" void *GHOST_iosLinkDrawable()
{
  if (g_link_drawable) {
    return (void *)g_link_drawable;
  }
  if (!g_pre_running) {
    return nullptr;
  }
  /* The helper's drawable: the one taken at the tick's start, or wait for one now. A drawable
   * from before a size change is dropped. */
  for (int attempt = 0; attempt < 3; attempt++) {
    if (g_frame_drawable == nil) {
      g_frame_drawable = pre_take(true);
    }
    if (g_frame_drawable == nil) {
      return nullptr;
    }
    id<MTLTexture> texture = [(id<CAMetalDrawable>)g_frame_drawable texture];
    const CGSize size = g_pre_layer.drawableSize;
    if (texture.width == NSUInteger(size.width) && texture.height == NSUInteger(size.height)) {
      return (void *)g_frame_drawable;
    }
    [g_frame_drawable release];
    g_frame_drawable = nil;
  }
  return nullptr;
}

/** The present used the frame's drawable (#GHOST_iosLinkDrawable): the helper's is let go. */
extern "C" void GHOST_iosFrameDrawableUsed(void *drawable)
{
  if (drawable != nullptr && drawable == (void *)g_frame_drawable) {
    [g_frame_drawable release];
    g_frame_drawable = nil;
  }
}

@implementation GHOSTDisplayLinkDriver
- (void)metalDisplayLink:(CAMetalDisplayLink *)link needsUpdate:(CAMetalDisplayLinkUpdate *)update
{
  g_link_drawable = update.drawable;
  [self.renderer drawInMTKView:self.view];
  g_link_drawable = nil;
}
@end

static void loop_frames_pause(const bool pause)
{
  if (@available(iOS 17.0, *)) {
    if (g_display_link != nil) {
      ((CAMetalDisplayLink *)g_display_link).paused = pause;
      return;
    }
  }
  if (MTKView *view = g_perf.view) {
    view.paused = pause;
  }
}

static bool loop_frames_paused()
{
  if (@available(iOS 17.0, *)) {
    if (g_display_link != nil) {
      return ((CAMetalDisplayLink *)g_display_link).paused;
    }
  }
  MTKView *view = g_perf.view;
  return view != nil && view.paused;
}

/**
 * GHOST_WindowIOS set a view's pause itself: a window resigning key (paused) or made key (running),
 * as several windows will (Stage Manager, an external display). For the main view the pause is
 * theirs from now on: the stop's wake never gives it back. Made key, its frames run, so the stop
 * is over. (With the CAMetalDisplayLink experiment the stop's pause is the link's, not the view's:
 * nothing to do.)
 */
extern "C" void GHOST_iosLoopViewPauseSet(MTKView *view, const bool paused)
{
  if (view == nil || view != g_perf.view) {
    return;
  }
  if (@available(iOS 17.0, *)) {
    if (g_display_link != nil) {
      return;
    }
  }
  g_sleep.own_pause = false;
  if (!paused) {
    loop_unpause(CACurrentMediaTime());
  }
}

/** The system's own changes that need Blender to look again (F7 step 4): each wakes the loop,
 * so a stopped loop redraws and relays out at once. A window's size (rotation, Stage Manager,
 * Split View, the Mac's window) also comes as a new drawable size, an event; the scene's geometry
 * is watched as well. */
@interface GHOSTLoopGeometryObserver : NSObject
@end
@implementation GHOSTLoopGeometryObserver
- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary *)change
                       context:(void *)context
{
  loop_wake(LOOP_KIND_SYSTEM);
}
@end

static void loop_system_wakes_install()
{
  if (g_sleep.system_wakes || ghost_ios_window_scene == nil) {
    return;
  }
  g_sleep.system_wakes = true;
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  /* The keyboard's frame (it moves the safe area), the app or a scene coming to the front, a new
   * scene (an external display), the text size. */
  for (NSNotificationName name in @[
         UIKeyboardWillChangeFrameNotification,
         UIKeyboardDidChangeFrameNotification,
         UIApplicationWillEnterForegroundNotification,
         UIApplicationDidBecomeActiveNotification,
         UISceneWillEnterForegroundNotification,
         UISceneDidActivateNotification,
         UISceneWillConnectNotification,
         UISceneDidDisconnectNotification,
         UIContentSizeCategoryDidChangeNotification,
       ])
  {
    [center addObserverForName:name
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification * /*note*/) {
                      loop_wake(LOOP_KIND_SYSTEM);
                    }];
  }
  /* Light and dark, size classes, the display's scale. */
  if (@available(iOS 17.0, *)) {
    [ghost_ios_window_scene
        registerForTraitChanges:@[
          UITraitUserInterfaceStyle.class,
          UITraitHorizontalSizeClass.class,
          UITraitVerticalSizeClass.class,
          UITraitDisplayScale.class,
        ]
                    withHandler:^(id<UITraitEnvironment> /*env*/, UITraitCollection * /*prev*/) {
                      loop_wake(LOOP_KIND_SYSTEM);
                    }];
  }
  /* The scene's size and orientation (Stage Manager, Split View, rotation). Kept for the app's
   * life. */
  static GHOSTLoopGeometryObserver *geometry = [[GHOSTLoopGeometryObserver alloc] init];
  [ghost_ios_window_scene addObserver:geometry
                           forKeyPath:@"effectiveGeometry"
                              options:0
                              context:nullptr];
}

static void ghost_display_link_set_rate(const NSInteger rate)
{
  if (@available(iOS 17.0, *)) {
    if (g_display_link) {
      CAMetalDisplayLink *link = (CAMetalDisplayLink *)g_display_link;
      const float r = float(rate);
      if (link.preferredFrameRateRange.preferred != r) {
        link.preferredFrameRateRange = CAFrameRateRangeMake(r, r, r);
      }
    }
  }
}

/** Starts or stops the link as the switch says; true when this MTKView frame must be skipped. */
static bool ghost_display_link_update(MTKView *view, id<MTKViewDelegate> renderer)
{
  if (@available(iOS 17.0, *)) {
    const bool want = GHOST_DEV_SWITCH("lat_displaylink_");
    if (want && g_display_link == nil) {
      GHOSTDisplayLinkDriver *driver = [[GHOSTDisplayLinkDriver alloc] init];
      driver.view = view;
      driver.renderer = renderer;
      CAMetalDisplayLink *link = [[CAMetalDisplayLink alloc]
          initWithMetalLayer:(CAMetalLayer *)view.layer];
      link.preferredFrameLatency = 1.0f;
      const float r = float(view.preferredFramesPerSecond);
      link.preferredFrameRateRange = CAFrameRateRangeMake(r, r, r);
      link.delegate = driver;
      [link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
      g_display_link = link;
      g_link_driver = driver;
      view.paused = YES;
      return true;
    }
    if (!want && g_display_link != nil) {
      CAMetalDisplayLink *link = (CAMetalDisplayLink *)g_display_link;
      [link invalidate];
      [link release];
      [(GHOSTDisplayLinkDriver *)g_link_driver release];
      g_display_link = nil;
      g_link_driver = nil;
      view.paused = NO;
    }
  }
  return false;
}

/** \} */

@implementation GHOST_IOSMetalRenderer
{
  id<MTLDevice> _device;
  id<MTLCommandQueue> _commandQueue;
}

- (nonnull instancetype)initWithMetalKitView:(nonnull MTKView *)mtkView
{
  self = [super init];
  if (self) {
    _device = mtkView.device;

    /* Create the command queue. */
    _commandQueue = [_device newCommandQueue];
  }

  return self;
}


/** One turn of Blender's main loop: the only place that runs one (\a caller: `LOOP_TURN_*`). */
static void ghost_ios_loop_turn(const int caller)
{
  const double now = CACurrentMediaTime();
  for (int k = 0; k < LOOP_KIND_COUNT; k++) {
    if (g_loop.pending_since[k] > 0.0) {
      /* The events pushed since the last turn are taken in this one. */
      const double wait = now - g_loop.pending_since[k];
      g_loop.wait_sum[k] += wait;
      g_loop.wait_max[k] = std::max(g_loop.wait_max[k], wait);
      g_loop.waits[k]++;
      g_loop.pending_since[k] = 0.0;
    }
  }
  g_loop.turns[caller]++;
  g_main_loop_time = now;
  blender::WM_main_loop_body(blender::C);
}

/**
 * Whether a second iPad window runs a turn from its own frame: only while the main window's frames
 * have stopped (its scene in the background or out of sight), so the loop always has one clock.
 * "Stopped": no turn for one and a half of the main window's frames, and never less than 30 ms
 * (one long turn of the loop alone is not a stop). (Before F7 it was 30 ms flat, less than the
 * idle rate's 33 ms frame: with a second window open the loop turned twice as often and never
 * idled.)
 */
static bool ghost_ios_window_turn_due(const double now)
{
  /* Stopped on purpose (nothing to do, F7 step 4) with the main window's scene shown: its frames
   * are paused by the stop, not by iOS, and a wake (an event, a timer, a touch) starts them again.
   * A second window's frames take no turn meanwhile, or they would run the loop at their own rate
   * while nothing happens (Preferences open: ~20 turns/s). With the main scene in the background
   * (`loop_main_off_` stands for it on the bench) they are the clock, stopped or not. */
  if (g_sleep.asleep && loop_scene_shown() && !GHOST_DEV_SWITCH("loop_main_off_")) {
    return false;
  }
  const NSInteger rate = g_perf.view ? std::max<NSInteger>(g_perf.view.preferredFramesPerSecond, 1) :
                                       30;
  return now - g_main_loop_time > std::max(0.030, 1.5 / double(rate));
}

- (void)drawInMTKView:(nonnull MTKView *)MTKView
{
  g_last_draw_time = CACurrentMediaTime();
  if (!g_in_prompt_turn && MTKView == g_perf.view) {
    g_display_frame_time = g_last_draw_time;
  }
  /* SHARiT's own frame renders into this frame's drawable (`GHOST_SharitFrameIOS.mm`). */
  GHOST_iosSharitFrameViewSet((void *)MTKView);
  GHOST_SystemIOS *system = static_cast<GHOST_SystemIOS *>(GHOST_ISystem::getSystem());

  /* A window in an iPad window of its own: tell Blender about a new size, and present what
   * Blender drew for it. The first window's callback runs the main loop (below). */
  if (GHOST_WindowIOS *view_window = system->windowForMetalView((__bridge void *)MTKView)) {
    if (view_window->is_scene_window_) {
      /* A panel follows the main scene's size (rotation, Stage Manager, split view). */
      view_window->panelRelayoutIfNeeded();
      const CGSize size = MTKView.drawableSize;
      if (size.width > 0.0 && size.height > 0.0 &&
          (size.width != view_window->reported_drawable_width_ ||
           size.height != view_window->reported_drawable_height_))
      {
        view_window->reported_drawable_width_ = size.width;
        view_window->reported_drawable_height_ = size.height;
        system->pushEvent(std::make_unique<GHOST_Event>(
            system->getMilliSeconds(), GHOST_kEventWindowSize, view_window));
        /* A new drawable size means a new (cleared) drawing texture: draw the whole window. */
        system->pushEvent(std::make_unique<GHOST_Event>(
            system->getMilliSeconds(), GHOST_kEventWindowUpdate, view_window));
      }
      /* Full screen, a second iPad window puts the first in the background, whose callback then
       * stops: run Blender's main loop from here when the first window hasn't lately. */
      if (blender::C && ghost_ios_window_turn_due(CACurrentMediaTime())) {
        ghost_ios_loop_turn(LOOP_TURN_WINDOW);
        /* The main window's frames have stopped: its perf.log lines come from here meanwhile. */
        perf_flush(CACurrentMediaTime());
        /* That loop can close this window (Preferences closed by a touch) and free it: present
         * only for a window still there. */
        view_window = system->windowForMetalView((__bridge void *)MTKView);
        if (view_window == nullptr) {
          return;
        }
      }
      view_window->flushDeferredSwapBuffers();
      return;
    }
  }
  /* Development (`Documents/loop_main_off_<n>` "on", tests only): the main window's frames run no
   * turn, as when its scene is in the background and iOS stops them, so a test can check that a
   * second window's frames take over (#ghost_ios_window_turn_due). */
  if (GHOST_DEV_SWITCH("loop_main_off_")) {
    return;
  }
  /* CAMetalDisplayLink experiment: switch the driver of this view's frames. */
  if (g_link_drawable == nil && ghost_display_link_update(MTKView, self)) {
    return;
  }
  /* F7 step 3: a prompt frame ran within the last full-rate frame (#loop_prompt_turn_schedule):
   * this display frame is that one's, no second turn. */
  if (!g_in_prompt_turn && g_prompt_turn_time > 0.0 &&
      CACurrentMediaTime() - g_prompt_turn_time < LOOP_PROMPT_FRAME)
  {
    g_loop.prompt_skips++;
    return;
  }

  g_main_loop_time = CACurrentMediaTime();

  const double frame_start = CACurrentMediaTime();
  /* Development: the app's and the main scene's state at the first frame, and whenever either
   * changes (scene_events.log; why unattended launches sometimes end up behind the home screen). */
  {
    static long last_app_state = -1, last_scene_state = -1;
    const long app_state = long([UIApplication sharedApplication].applicationState);
    const long scene_state = ghost_ios_window_scene ? long(ghost_ios_window_scene.activationState) :
                                                      -2;
    if (app_state != last_app_state || scene_state != last_scene_state) {
      last_app_state = app_state;
      last_scene_state = scene_state;
      char text[160];
      snprintf(text,
               sizeof(text),
               "frame: app state %ld (0 active, 1 inactive, 2 background), main scene state %ld "
               "(0 foreground active, 1 foreground inactive, 2 background, -1 unattached)",
               app_state,
               scene_state);
      GHOST_iosSceneLog(text);
    }
  }
  if (g_perf.view == nil) {
    g_perf.view = MTKView;
    g_perf.window_start = frame_start;
    g_perf.cpu_at_window = perf_cpu_seconds();
    g_perf.last_activity = frame_start;
  }
  perf_refresh_mode(frame_start);
  if (g_perf.last_start > 0.0) {
    g_perf.periods.push_back(float((frame_start - g_perf.last_start) * 1000.0));
  }
  g_perf.last_start = frame_start;
  const bool had_events = system->getEventManager()->getNumEvents() > 0;

  /* A size change Blender hasn't seen (rotation, or one at launch before the window was active):
   * tell it, so it never draws for the old size. */
  {
    static CGSize reported_size = CGSizeZero;
    const CGSize size = MTKView.drawableSize;
    if (system->current_active_window_ && size.width > 0.0 && size.height > 0.0 &&
        !CGSizeEqualToSize(size, reported_size))
    {
      reported_size = size;
      system->pushEvent(std::make_unique<GHOST_Event>(
          system->getMilliSeconds(), GHOST_kEventWindowSize, system->current_active_window_));
    }
  }

  /* We should always have a window... */
  if (system->current_active_window_) {

    /* If the current window has some outstanding swaps we need to
     * service them before handing control back to Blender otherwise
     * they may go missing. */
    if (system->current_active_window_->deferred_swap_buffers_count) {
      IOS_SYSTEM_LOG(@"Issuing oustanding swaps");
      system->current_active_window_->flushDeferredSwapBuffers();
      /* Make sure we get another call to draw. */
      system->current_active_window_->needsDisplayUpdate();
      return;
    }

    system->current_active_window_->beginFrame();
  }

  /* Latency: while frames are being drawn, take this frame's drawable first. The wait for a free
   * one (the display holds the others) then comes before the input and the step are handled,
   * not between them and the present, so a step isn't queued behind a waiting frame: one frame
   * less from a sculpt step to the screen (~24 -> ~16 ms at 120 Hz), the same frames. */
  static bool last_tick_drew = false;
  bool rephase = false;
  double early_wait = -1.0;
  if (g_link_drawable == nil && pre_helper_update(MTKView)) {
    /* Helper-thread drawable: take one if it's ready, without waiting. If none is ready while
     * frames are being drawn, wait for it here, before the input and the step (as the
     * early-drawable path does), not at the swap after them (a frame more latency). */
    if (g_frame_drawable == nil) {
      g_frame_drawable = pre_take(false);
      if (g_frame_drawable == nil && last_tick_drew) {
        const double wait_start = CACurrentMediaTime();
        g_frame_drawable = pre_take(true);
        g_perf_swap += CACurrentMediaTime() - wait_start;
      }
    }
  }
  else if (last_tick_drew && g_link_drawable == nil &&
           !GHOST_iosSharitFrameBench())
  {
    /* (Never in a prompt frame, F7 step 3: it is off the display's phase on purpose.) */
    if (!g_in_prompt_turn &&
        frame_phase_rephase(frame_start))
    {
      /* This tick started late: leave, so the next update starts on time (see #FramePhase). */
      rephase = true;
    }
    else {
      const double wait_start = CACurrentMediaTime();
      (void)MTKView.currentDrawable;
      early_wait = CACurrentMediaTime() - wait_start;
      g_perf_swap += early_wait;
      frame_phase_waited(early_wait, wait_start);
    }
  }

  /* Run the main loop to handle all events. */
  if (blender::C && !rephase) {
    const bool in_front = [UIApplication sharedApplication].applicationState !=
                              UIApplicationStateBackground &&
                          (ghost_ios_window_scene == nil ||
                           ghost_ios_window_scene.activationState ==
                               UISceneActivationStateForegroundActive);
    ghost_ios_loop_turn(in_front ? LOOP_TURN_MAIN : LOOP_TURN_MAIN_HIDDEN);
  }

  const bool drew = system->current_active_window_ &&
                    system->current_active_window_->deferred_swap_buffers_count > 0;
  if (system->current_active_window_) {
    const double swap_start = CACurrentMediaTime();
    system->current_active_window_->flushDeferredSwapBuffers();
    system->current_active_window_->endFrame();
    g_perf_swap += CACurrentMediaTime() - swap_start;
  }
  if (!rephase) {
    /* A re-phase leaves these: the next tick takes its drawable first, as this one would have.
     * Set after the swap, which reads #g_last_tick_drew as the tick before this one (the latency
     * log's hitches are gaps between frames drawn back to back, not pauses in drawing). */
    last_tick_drew = drew;
    g_last_tick_drew = drew;
  }

  /* Timing, and the rate: full while anything happens, 30 Hz after a second of nothing. */
  const double frame_end = CACurrentMediaTime();
  g_perf.bodies.push_back(float((frame_end - frame_start) * 1000.0));
  g_perf.draws += drew ? 1 : 0;
  if (early_wait >= 0.0) {
    g_phase.prev_work = (frame_end - frame_start) - early_wait;
    g_phase.light_streak = g_phase.prev_work <= FRAME_PHASE_LIGHT_WORK ? g_phase.light_streak + 1 :
                                                                         0;
  }
  if (had_events || drew || rephase) {
    g_perf.last_activity = frame_end;
  }
  else {
    g_perf.idle_frames++;
  }
  if (drew && !g_perf.launch_logged) {
    g_perf.launch_logged = true;
    perf_append([NSString stringWithFormat:@"launch: first frame drawn %.2f s after the process "
                                           @"started",
                                           perf_since_process_start()]);
    /* -=S=- (sculpt, 12-09): said once, for work that is to begin only when the app is on the
     * screen (the GPU sculpting kernels' compile, `sculpt_gpu_warm.hh`). */
    [[NSNotificationCenter defaultCenter] postNotificationName:@"SharitFirstFrameDrawn"
                                                        object:nil];
  }
  perf_set_rate(g_perf.legacy || frame_end - g_perf.last_activity < 1.0);
  /* F7 step 4: stop when nothing happens and Blender has nothing to do. */
  loop_after_turn(frame_end, had_events || drew || rephase);

  perf_flush(frame_end);

  /* Was there a request to switch windows? */
  if (system->next_active_window_ != nullptr) {
    if (system->current_active_window_) {
      system->current_active_window_->resignKeyWindow();
    }
    system->next_active_window_->makeKeyWindow();
    system->next_active_window_ = nullptr;
  }
}

- (void)mtkView:(nonnull MTKView *)view drawableSizeWillChange:(CGSize)size
{
  GHOST_SystemIOS *system = static_cast<GHOST_SystemIOS *>(GHOST_ISystem::getSystem());
  if (!system->current_active_window_) {
    return;
  }

  system->pushEvent(std::make_unique<GHOST_Event>(
      system->getMilliSeconds(), GHOST_kEventWindowSize, system->current_active_window_));
}

@end

/** The app: counts the touches down in any of its windows, for the idle stop (F7 step 4: a
 * finger resting on the screen keeps the loop running). Every touch event of the app passes here
 * (the bench's made touches too). */
@interface GHOSTApplication : UIApplication
@end

@implementation GHOSTApplication
- (void)sendEvent:(UIEvent *)event
{
  if (event.type == UIEventTypeTouches) {
    int down = 0;
    for (UITouch *touch in event.allTouches) {
      if (touch.phase != UITouchPhaseEnded && touch.phase != UITouchPhaseCancelled) {
        down++;
      }
    }
    if (down != g_touches_down) {
      loop_frames_note(down > g_touches_down ? "touch_down" : "touch_up",
                       CACurrentMediaTime(),
                       down,
                       g_touches_down);
      g_touches_down = down;
    }
  }
  [super sendEvent:event];
}
@end

namespace blender {
int GHOST_iosmain(int _argc, const char **_argv)
{
  argc = _argc;
  argv = _argv;
  @autoreleasepool {
    return UIApplicationMain(_argc,
                             (char *_Nullable *)_argv,
                             NSStringFromClass([GHOSTApplication class]),
                             NSStringFromClass([IOSAppDelegate class]));
  }
}

#ifdef WITH_IOS_PGO_GENERATE
}  // namespace blender
/* Instrumented build (profile-guided optimization): the profile goes to Documents/pgo, written
 * whenever the app leaves the foreground (an iOS app rarely exits normally). */
extern "C" void __llvm_profile_set_filename(const char *name);
extern "C" int __llvm_profile_write_file(void);
static void pgo_setup()
{
  NSString *dir = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
                       .firstObject stringByAppendingPathComponent:@"pgo"];
  [[NSFileManager defaultManager] createDirectoryAtPath:dir
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
  /* One file per launch: %p is the process id. */
  static char path[1024];
  snprintf(path, sizeof(path), "%s/sharit-%%p.profraw", dir.fileSystemRepresentation);
  __llvm_profile_set_filename(path);
}
namespace blender {
#endif

void GHOST_iosfinalize(bContext *CTX)
{
  C = CTX;
#ifdef WITH_IOS_PGO_GENERATE
  pgo_setup();
  [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidEnterBackgroundNotification
                                                    object:nil
                                                     queue:[NSOperationQueue mainQueue]
                                                usingBlock:^(NSNotification *) {
                                                  __llvm_profile_write_file();
                                                  perf_append(@"pgo: profile written");
                                                }];
#endif

  /* iOS can end a backgrounded app at any time: leaving writes a recovery copy of unsaved work.
   * The write runs just after the notification returns (the handler has to return quickly), with
   * background time asked for so iOS waits for it. */
  NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
  /* The scene's notification and the app's both come (whichever first): one write per leave. */
  static double last_background = -1000.0;
  void (^entered_background)(NSNotification *) = ^(NSNotification *note) {
    const double now = CACurrentMediaTime();
    perf_append([NSString stringWithFormat:@"entered background (%@)", note.name]);
    if (now - last_background < 2.0) {
      return;
    }
    last_background = now;
                    UIApplication *app = [UIApplication sharedApplication];
                    __block UIBackgroundTaskIdentifier task = UIBackgroundTaskInvalid;
                    task = [app beginBackgroundTaskWithName:@"Save recovery copy"
                                          expirationHandler:^{
                                            [app endBackgroundTask:task];
                                            task = UIBackgroundTaskInvalid;
                                          }];
                    dispatch_async(dispatch_get_main_queue(), ^{
                      if (C) {
                        WM_ios_app_entered_background(C);
                      }
                      if (task != UIBackgroundTaskInvalid) {
                        [app endBackgroundTask:task];
                        task = UIBackgroundTaskInvalid;
                      }
                    });
  };
  [center addObserverForName:UIApplicationDidEnterBackgroundNotification
                      object:nil
                       queue:[NSOperationQueue mainQueue]
                  usingBlock:entered_background];
  [center addObserverForName:UISceneDidEnterBackgroundNotification
                      object:nil
                       queue:[NSOperationQueue mainQueue]
                  usingBlock:entered_background];
  /* Sound (plan decision 36, A4): what the audio session reports, passed on to the timeline's
   * playback outside the notification (as for leaving the app above). The interruption
   * notification serves every supported iPadOS (16 on); iPadOS 27 marks it deprecated for
   * `AVAudioSessionDidBecomeInactiveNotification`, and still sends it. */
  void (^audio_event)(int, int) = ^(const int kind, const int value) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (C) {
        WM_ios_audio_event(C, kind, value);
      }
    });
  };
  AVAudioSession *audio_session = [AVAudioSession sharedInstance];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  [center addObserverForName:AVAudioSessionInterruptionNotification
                      object:audio_session
                       queue:nil
                  usingBlock:^(NSNotification *note) {
                    const NSUInteger type = [note.userInfo[AVAudioSessionInterruptionTypeKey]
                        unsignedIntegerValue];
                    const NSUInteger options = [note.userInfo[AVAudioSessionInterruptionOptionKey]
                        unsignedIntegerValue];
                    perf_append([NSString stringWithFormat:@"audio interruption %s%s",
                                                           type == AVAudioSessionInterruptionTypeBegan ?
                                                               "began" :
                                                               "ended",
                                                           (options & AVAudioSessionInterruptionOptionShouldResume) ?
                                                               ", should resume" :
                                                               ""]);
                    if (type == AVAudioSessionInterruptionTypeBegan) {
                      audio_event(1, 0);
                    }
                    else {
                      audio_event(2, (options & AVAudioSessionInterruptionOptionShouldResume) ? 1 : 0);
                    }
                  }];
#pragma clang diagnostic pop
  [center addObserverForName:AVAudioSessionRouteChangeNotification
                      object:audio_session
                       queue:nil
                  usingBlock:^(NSNotification *note) {
                    const NSUInteger reason = [note.userInfo[AVAudioSessionRouteChangeReasonKey]
                        unsignedIntegerValue];
                    perf_append([NSString stringWithFormat:@"audio route change, reason %lu",
                                                           (unsigned long)reason]);
                    /* (Apple: "most media playback apps are expected to pause playback if the
                     * route change reason is ...OldDeviceUnavailable". A new device, AirPods
                     * connecting, plays on: the output unit follows the route.) */
                    if (reason == AVAudioSessionRouteChangeReasonOldDeviceUnavailable) {
                      audio_event(3, 0);
                    }
                  }];
  [center addObserverForName:AVAudioSessionMediaServicesWereResetNotification
                      object:audio_session
                       queue:nil
                  usingBlock:^(NSNotification *) {
                    perf_append(@"audio services were reset");
                    audio_event(4, 0);
                  }];
  /* Short of memory: free what can be made again, before iOS ends the app instead. */
  [center addObserverForName:UIApplicationDidReceiveMemoryWarningNotification
                      object:nil
                       queue:[NSOperationQueue mainQueue]
                  usingBlock:^(NSNotification *) {
                    perf_append(@"memory warning");
                    if (C) {
                      WM_ios_app_memory_warning(C);
                    }
                  }];
}
}  // namespace blender

#pragma mark KeyMap, mouse converters

static GHOST_TButton convertButton(int button)
{
  switch (button) {
    case 0:
      return GHOST_kButtonMaskLeft;
    case 1:
      return GHOST_kButtonMaskRight;
    case 2:
      return GHOST_kButtonMaskMiddle;
    case 3:
      return GHOST_kButtonMaskButton4;
    case 4:
      return GHOST_kButtonMaskButton5;
    case 5:
      return GHOST_kButtonMaskButton6;
    case 6:
      return GHOST_kButtonMaskButton7;
    default:
      return GHOST_kButtonMaskLeft;
  }
}

/**
 * Converts Mac raw-key codes (same for Cocoa & Carbon)
 * into GHOST key codes
 * \param rawCode: The raw physical key code
 * \param recvChar: the character ignoring modifiers (except for shift)
 * \return Ghost key code
 */
GHOST_TKey convertKey(int rawCode, unichar recvChar, uint16_t /*keyAction*/)
{
  switch (rawCode) {
      /* Numbers keys: mapped to handle some int'l keyboard (e.g. French). */
      /*
    case kVK_ISO_Section:
      return GHOST_kKeyUnknown;
    case kVK_ANSI_1:
      return GHOST_kKey1;
    case kVK_ANSI_2:
      return GHOST_kKey2;
    case kVK_ANSI_3:
      return GHOST_kKey3;
    case kVK_ANSI_4:
      return GHOST_kKey4;
    case kVK_ANSI_5:
      return GHOST_kKey5;
    case kVK_ANSI_6:
      return GHOST_kKey6;
    case kVK_ANSI_7:
      return GHOST_kKey7;
    case kVK_ANSI_8:
      return GHOST_kKey8;
    case kVK_ANSI_9:
      return GHOST_kKey9;
    case kVK_ANSI_0:
      return GHOST_kKey0;

    case kVK_ANSI_Keypad0:
      return GHOST_kKeyNumpad0;
    case kVK_ANSI_Keypad1:
      return GHOST_kKeyNumpad1;
    case kVK_ANSI_Keypad2:
      return GHOST_kKeyNumpad2;
    case kVK_ANSI_Keypad3:
      return GHOST_kKeyNumpad3;
    case kVK_ANSI_Keypad4:
      return GHOST_kKeyNumpad4;
    case kVK_ANSI_Keypad5:
      return GHOST_kKeyNumpad5;
    case kVK_ANSI_Keypad6:
      return GHOST_kKeyNumpad6;
    case kVK_ANSI_Keypad7:
      return GHOST_kKeyNumpad7;
    case kVK_ANSI_Keypad8:
      return GHOST_kKeyNumpad8;
    case kVK_ANSI_Keypad9:
      return GHOST_kKeyNumpad9;
    case kVK_ANSI_KeypadDecimal:
      return GHOST_kKeyNumpadPeriod;
    case kVK_ANSI_KeypadEnter:
      return GHOST_kKeyNumpadEnter;
    case kVK_ANSI_KeypadPlus:
      return GHOST_kKeyNumpadPlus;
    case kVK_ANSI_KeypadMinus:
      return GHOST_kKeyNumpadMinus;
    case kVK_ANSI_KeypadMultiply:
      return GHOST_kKeyNumpadAsterisk;
    case kVK_ANSI_KeypadDivide:
      return GHOST_kKeyNumpadSlash;
    case kVK_ANSI_KeypadClear:
      return GHOST_kKeyUnknown;

    case kVK_F1:
      return GHOST_kKeyF1;
    case kVK_F2:
      return GHOST_kKeyF2;

    case kVK_F3:
      return GHOST_kKeyF3;
    case kVK_F4:
      return GHOST_kKeyF4;
    case kVK_F5:
      return GHOST_kKeyF5;
    case kVK_F6:
      return GHOST_kKeyF6;
    case kVK_F7:
      return GHOST_kKeyF7;
    case kVK_F8:
      return GHOST_kKeyF8;
    case kVK_F9:
      return GHOST_kKeyF9;
    case kVK_F10:
      return GHOST_kKeyF10;
    case kVK_F11:
      return GHOST_kKeyF11;
    case kVK_F12:
      return GHOST_kKeyF12;
    case kVK_F13:
      return GHOST_kKeyF13;
    case kVK_F14:
      return GHOST_kKeyF14;
    case kVK_F15:
      return GHOST_kKeyF15;
    case kVK_F16:
      return GHOST_kKeyF16;
    case kVK_F17:
      return GHOST_kKeyF17;
    case kVK_F18:
      return GHOST_kKeyF18;
    case kVK_F19:
      return GHOST_kKeyF19;
    case kVK_F20:
      return GHOST_kKeyF20;

    case kVK_UpArrow:
      return GHOST_kKeyUpArrow;
    case kVK_DownArrow:
      return GHOST_kKeyDownArrow;
    case kVK_LeftArrow:
      return GHOST_kKeyLeftArrow;
    case kVK_RightArrow:
      return GHOST_kKeyRightArrow;

    case kVK_Return:
      return GHOST_kKeyEnter;
    case kVK_Delete:
      return GHOST_kKeyBackSpace;
    case kVK_ForwardDelete:
      return GHOST_kKeyDelete;
    case kVK_Escape:
      return GHOST_kKeyEsc;
    case kVK_Tab:
      return GHOST_kKeyTab;
    case kVK_Space:
      return GHOST_kKeySpace;

    case kVK_Home:
      return GHOST_kKeyHome;
    case kVK_End:
      return GHOST_kKeyEnd;
    case kVK_PageUp:
      return GHOST_kKeyUpPage;
    case kVK_PageDown:
      return GHOST_kKeyDownPage;

       */

    default: {
      /* Alphanumerical or punctuation key that is remappable in int'l keyboards. */
      if ((recvChar >= 'A') && (recvChar <= 'Z')) {
        return (GHOST_TKey)(recvChar - 'A' + GHOST_kKeyA);
      }
      else if ((recvChar >= 'a') && (recvChar <= 'z')) {
        return (GHOST_TKey)(recvChar - 'a' + GHOST_kKeyA);
      }
      else {

        switch (recvChar) {
          case '-':
            return GHOST_kKeyMinus;
          case '+':
            return GHOST_kKeyPlus;
          case '=':
            return GHOST_kKeyEqual;
          case ',':
            return GHOST_kKeyComma;
          case '.':
            return GHOST_kKeyPeriod;
          case '/':
            return GHOST_kKeySlash;
          case ';':
            return GHOST_kKeySemicolon;
          case '\'':
            return GHOST_kKeyQuote;
          case '\\':
            return GHOST_kKeyBackslash;
          case '[':
            return GHOST_kKeyLeftBracket;
          case ']':
            return GHOST_kKeyRightBracket;
          case '`':
            return GHOST_kKeyAccentGrave;
          default:
            return GHOST_kKeyUnknown;
        }
      }
    }
  }
  return GHOST_kKeyUnknown;
}

#pragma mark Utility functions

#define FIRSTFILEBUFLG 512
static bool g_hasFirstFile = false;
static char g_firstFileBuf[512];

extern "C" int GHOST_HACK_getFirstFile(char buf[FIRSTFILEBUFLG])
{
  if (g_hasFirstFile) {
    strncpy(buf, g_firstFileBuf, FIRSTFILEBUFLG - 1);
    buf[FIRSTFILEBUFLG - 1] = '\0';
    return 1;
  }
  else {
    return 0;
  }
}

#pragma mark initialization/finalization

GHOST_SystemIOS::GHOST_SystemIOS()
{
  int mib[2];
  struct timeval boottime;
  size_t len;
  char *rstring = NULL;

  modifier_mask_ = 0;
  outside_loop_event_processed_ = false;
  need_delayed_application_become_active_event_processing_ = false;

  /* TODO: sysctl likely should be replaced with another approach. */
  mib[0] = CTL_KERN;
  mib[1] = KERN_BOOTTIME;
  len = sizeof(struct timeval);

  sysctl(mib, 2, &boottime, &len, NULL, 0);
  m_start_time = ((boottime.tv_sec * 1000) + (boottime.tv_usec / 1000));

  /* Detect multi-touch track-pad. */
  mib[0] = CTL_HW;
  mib[1] = HW_MODEL;
  sysctl(mib, 2, NULL, &len, NULL, 0);
  rstring = (char *)malloc(len);
  sysctl(mib, 2, rstring, &len, NULL, 0);

  free(rstring);
  rstring = NULL;

  ignore_window_sized_message_ = false;
  ignore_momentum_scroll_ = false;
  multi_touch_scroll_ = false;
  last_warp_timestamp_ = 0;
}

GHOST_SystemIOS::~GHOST_SystemIOS() {}

/* -------------------------------------------------------------------- */
/** \name Hang watchdog (development)
 *
 * A background thread posts a block to the main queue every 2 s. If one hasn't run 10 s later,
 * the main thread is stuck: every thread's stack (frame pointer walk) goes to
 * `Documents/hang_backtrace.log` as "image offset" lines (symbolize with `atos`), once per run.
 * \{ */

static mach_port_t g_main_mach_thread = MACH_PORT_NULL;
static std::atomic<double> g_main_heartbeat{0.0};

static void hang_write_thread_stack(FILE *f, const thread_act_t thread, const bool is_main)
{
  arm_thread_state64_t state;
  mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
  if (thread_get_state(thread, ARM_THREAD_STATE64, thread_state_t(&state), &count) != KERN_SUCCESS) {
    return;
  }
  constexpr uint64_t addr_mask = 0x0000000FFFFFFFFFull;
  uint64_t pcs[64];
  int n = 0;
  pcs[n++] = arm_thread_state64_get_pc(state) & addr_mask;
  pcs[n++] = arm_thread_state64_get_lr(state) & addr_mask;
  uint64_t fp = arm_thread_state64_get_fp(state) & addr_mask;
  while (fp != 0 && (fp & 7) == 0 && n < 64) {
    vm_size_t got = 0;
    uint64_t frame[2];
    if (vm_read_overwrite(mach_task_self(), vm_address_t(fp), sizeof(frame), vm_address_t(frame),
                          &got) != KERN_SUCCESS ||
        got != sizeof(frame))
    {
      break;
    }
    const uint64_t next = frame[0] & addr_mask;
    if (frame[1] == 0) {
      break;
    }
    pcs[n++] = frame[1] & addr_mask;
    if (next <= fp) {
      break;
    }
    fp = next;
  }
  fprintf(f, "thread %u%s\n", unsigned(thread), is_main ? " (main)" : "");
  for (int i = 0; i < n; i++) {
    Dl_info info;
    if (dladdr(reinterpret_cast<void *>(pcs[i]), &info) && info.dli_fname) {
      const char *slash = strrchr(info.dli_fname, '/');
      fprintf(f,
              "  %s 0x%llx %s\n",
              slash ? slash + 1 : info.dli_fname,
              (unsigned long long)(pcs[i] - uint64_t(info.dli_fbase)),
              info.dli_sname ? info.dli_sname : "");
    }
    else {
      fprintf(f, "  ? 0x%llx\n", (unsigned long long)pcs[i]);
    }
  }
}

static void hang_dump_all_threads_to(const char *name)
{
  @autoreleasepool {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *path = [docs stringByAppendingPathComponent:@(name)];
    FILE *f = fopen(path.fileSystemRepresentation, "w");
    if (!f) {
      return;
    }
    fprintf(f, "main thread stuck for %.1f s\n", CACurrentMediaTime() - g_main_heartbeat.load());
    thread_act_array_t threads = nullptr;
    mach_msg_type_number_t threads_num = 0;
    if (task_threads(mach_task_self(), &threads, &threads_num) == KERN_SUCCESS) {
      const thread_act_t self = mach_thread_self();
      for (mach_msg_type_number_t i = 0; i < threads_num; i++) {
        if (threads[i] == self) {
          continue;
        }
        if (thread_suspend(threads[i]) == KERN_SUCCESS) {
          hang_write_thread_stack(f, threads[i], threads[i] == g_main_mach_thread);
          thread_resume(threads[i]);
        }
      }
      mach_port_deallocate(mach_task_self(), self);
      for (mach_msg_type_number_t i = 0; i < threads_num; i++) {
        mach_port_deallocate(mach_task_self(), threads[i]);
      }
      vm_deallocate(mach_task_self(), vm_address_t(threads), threads_num * sizeof(thread_act_t));
    }
    fclose(f);
  }
}

static void hang_dump_all_threads()
{
  hang_dump_all_threads_to("hang_backtrace.log");
}

static void hang_watchdog_start()
{
  g_main_mach_thread = mach_thread_self();
  g_main_heartbeat = CACurrentMediaTime();
  std::thread([]() {
    bool dumped = false;
    while (!dumped) {
      std::this_thread::sleep_for(std::chrono::seconds(2));
      dispatch_async(dispatch_get_main_queue(), ^{
        g_main_heartbeat = CACurrentMediaTime();
      });
      const double now = CACurrentMediaTime();
      if (now - g_main_heartbeat.load() > 10.0) {
        hang_dump_all_threads();
        dumped = true;
      }
      else if (now - g_main_heartbeat.load() < 4.0 && g_last_draw_time.load() > 0.0 &&
               now - g_last_draw_time.load() > 10.0)
      {
        /* The main thread answers but the view stopped running frames (Blender's loop runs in
         * them): log why it might have stopped. */
        dumped = true;
        dispatch_async(dispatch_get_main_queue(), ^{
          @autoreleasepool {
            MTKView *view = g_perf.view;
            UIApplicationState app_state = [UIApplication sharedApplication].applicationState;
            NSMutableString *text = [NSMutableString
                stringWithFormat:@"no frame for %.1f s, main thread answers\n"
                                 @"view %p paused %d enableSetNeedsDisplay %d hidden %d window %p "
                                 @"fps %ld drawable size %.0fx%.0f, app state %ld\n",
                                 CACurrentMediaTime() - g_last_draw_time.load(),
                                 view,
                                 int(view.paused),
                                 int(view.enableSetNeedsDisplay),
                                 int(view.hidden),
                                 view.window,
                                 long(view.preferredFramesPerSecond),
                                 view.drawableSize.width,
                                 view.drawableSize.height,
                                 long(app_state)];
            [text appendString:[[NSThread callStackSymbols] componentsJoinedByString:@"\n"]];
            NSString *docs = [NSSearchPathForDirectoriesInDomains(
                NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
            [text writeToFile:[docs stringByAppendingPathComponent:@"hang_backtrace.log"]
                   atomically:YES
                     encoding:NSUTF8StringEncoding
                        error:nil];
          }
        });
        /* The other threads too (Metal's, the drawable's). */
        std::this_thread::sleep_for(std::chrono::milliseconds(500));
        hang_dump_all_threads_to("hang_threads.log");
      }
    }
  }).detach();
}

/** \} */

static void touch_pad_click_listen();

GHOST_TSuccess GHOST_SystemIOS::init()
{
  GHOST_TSuccess success = GHOST_System::init();
  if (success) {
    hang_watchdog_start();
    /* (-=S=- sculpt, 12-09) The on-screen stick's tap, see #GHOST_iosTouchPadClick. */
    touch_pad_click_listen();

#ifdef WITH_INPUT_NDOF
    m_ndofManager = new GHOST_NDOFManagerCocoa(*this);
#endif
  }
  return success;
}

#pragma mark window management

uint64_t GHOST_SystemIOS::getMilliSeconds() const
{
  struct timeval currentTime;

  gettimeofday(&currentTime, NULL);
  return ((currentTime.tv_sec * 1000) + (currentTime.tv_usec / 1000) - m_start_time);
}

uint8_t GHOST_SystemIOS::getNumDisplays() const
{
  return 1;
}

void GHOST_SystemIOS::getMainDisplayDimensions(uint32_t &width, uint32_t &height) const
{
  CGRect screenRect = [[UIScreen mainScreen] bounds];
  CGFloat scaling_fac = [UIScreen mainScreen].scale;
  CGFloat screenWidth = screenRect.size.width * scaling_fac;
  CGFloat screenHeight = screenRect.size.height * scaling_fac;
  /* The window's drawable follows the interface orientation; the main screen's bounds may not. */
  if (current_active_window_) {
    const CGSize native = current_active_window_->getNativeWindowSize();
    if (native.width > 0.0 && native.height > 0.0) {
      screenWidth = native.width;
      screenHeight = native.height;
    }
  }

  if (screenWidth <= 0 || screenHeight <= 0) {
    GHOST_ASSERT(false, "Negative or null display dimmensions");
    screenWidth = 2532;
    screenHeight = 1170;
  }

  width = screenWidth;
  height = screenHeight;
}

void GHOST_SystemIOS::getAllDisplayDimensions(uint32_t &width, uint32_t &height) const
{
  /* TOOD: iOS passthrough. */
  getMainDisplayDimensions(width, height);
}

GHOST_IWindow *GHOST_SystemIOS::createWindow(const char *title,
                                             int32_t /*left*/,
                                             int32_t /*top*/,
                                             uint32_t /*width*/,
                                             uint32_t /*height*/,
                                             GHOST_TWindowState state,
                                             GHOST_GPUSettings gpu_settings,
                                             const bool /*exclusive*/,
                                             const bool is_dialog,
                                             const GHOST_IWindow *parent_window)
{
  const GHOST_ContextParams context_params = GHOST_CONTEXT_PARAMS_FROM_GPU_SETTINGS(gpu_settings);
  GHOST_IWindow *window = nullptr;
  @autoreleasepool {

    /* Create window at native size. */
    CGRect bounds = [[UIScreen mainScreen] bounds];

    window = (GHOST_IWindow *)new GHOST_WindowIOS(this,
                                                  title,
                                                  (int)bounds.origin.x,
                                                  (int)bounds.origin.y,
                                                  (unsigned int)bounds.size.width,
                                                  (unsigned int)bounds.size.height,
                                                  state,
                                                  gpu_settings.context_type,
                                                  context_params,
                                                  is_dialog,
                                                  (GHOST_WindowIOS *)parent_window);

    if (window->getValid()) {
      // Store the pointer to the window
      GHOST_ASSERT(window_manager_, "m_windowManager not initialized");
      window_manager_->addWindow(window);
      window_manager_->setActiveWindow(window);
      pushEvent(
          std::make_unique<GHOST_Event>(getMilliSeconds(), GHOST_kEventWindowActivate, window));
      pushEvent(std::make_unique<GHOST_Event>(getMilliSeconds(), GHOST_kEventWindowSize, window));
    }
    else {
      GHOST_PRINT("GHOST_SystemIOS::createWindow(): window invalid\n");
      delete window;
      window = nullptr;
    }
  }
  return window;
}

GHOST_TSuccess GHOST_SystemIOS::disposeWindow(GHOST_IWindow *window)
{
  const GHOST_TSuccess success = GHOST_System::disposeWindow(window);
  if (success != GHOST_kSuccess || window_manager_->getActiveWindow() != nullptr) {
    return success;
  }
  /* The window that had the focus is gone (#GHOST_WindowManager::removeWindow makes none active):
   * the focus goes to the main window (the first that isn't a dialog), and Blender is told
   * (#GHOST_kEventWindowActivate, which also matches Blender's held modifiers to GHOST's). Until
   * then, keys and the puck's latched keys went nowhere: Preferences closed, a latched Shift
   * didn't reach the next tap in the 3D view (12-04). */
  GHOST_IWindow *next = nullptr;
  for (GHOST_IWindow *candidate : window_manager_->getWindows()) {
    if (!candidate->isDialog()) {
      next = candidate;
      break;
    }
    if (next == nullptr) {
      next = candidate;
    }
  }
  if (next != nullptr) {
    focusWindow(static_cast<GHOST_WindowIOS *>(next));
  }
  return success;
}

/**
 * Create a new offscreen context.
 * Never explicitly delete the context, use #disposeContext() instead.
 * \return The new context (or 0 if creation failed).
 */
GHOST_IContext *GHOST_SystemIOS::createOffscreenContext(GHOST_GPUSettings gpu_settings)
{
  const GHOST_ContextParams context_params_offscreen =
      GHOST_CONTEXT_PARAMS_FROM_GPU_SETTINGS_OFFSCREEN(gpu_settings);

  GHOST_Context *context = new GHOST_ContextIOS(context_params_offscreen, nullptr, nullptr);
  if (context->initializeDrawingContext()) {
    return context;
  }

  delete context;
  return nullptr;
}

/**
 * Dispose of a context.
 * \param context: Pointer to the context to be disposed.
 * \return Indication of success.
 */
GHOST_TSuccess GHOST_SystemIOS::disposeContext(GHOST_IContext *context)
{
  delete context;

  return GHOST_kSuccess;
}

/**
 * \note : returns 0,0 on ios as no cursor is present.
 * TODO: If external mouse or trackpad is connected, we can query cursor position.
 */
GHOST_TSuccess GHOST_SystemIOS::getCursorPosition(int32_t & /*x*/, int32_t & /*y*/) const
{
  /* SHARiT: there is no cursor to ask on a touch screen. This answered "success" without setting
   * x and y, so the window manager copied whatever was in memory into the window's cursor
   * (`wm_window_update_eventstate`, at every window activation), and a tool that goes on from
   * the cursor's place got a point far outside the window. Failure keeps the place of the last
   * touch, which every caller takes as "not known". */
  return GHOST_kFailure;
}

/**
 * \note : expect Cocoa screen coordinates
 * TODO: If external mouse or trackpad is connected, we can set cursor position.
 */
GHOST_TSuccess GHOST_SystemIOS::setCursorPosition(int32_t x, int32_t y)
{
  GHOST_WindowIOS *window = (GHOST_WindowIOS *)window_manager_->getActiveWindow();
  if (!window)
    return GHOST_kFailure;

  pushEvent(std::make_unique<GHOST_EventCursor>(
      getMilliSeconds(), GHOST_kEventCursorMove, window, x, y, window->getTabletData()));
  outside_loop_event_processed_ = true;

  return GHOST_kSuccess;
}

GHOST_TSuccess GHOST_SystemIOS::setMouseCursorPosition(int32_t /*x*/, int32_t /*y*/)
{
  /* iOS Passthrough. */
  GHOST_WindowIOS *window = (GHOST_WindowIOS *)window_manager_->getActiveWindow();
  if (!window)
    return GHOST_kFailure;
  GHOST_ASSERT(FALSE, "GHOST_SystemIOS::setMouseCursorPosition unsupported on iOS");
  return GHOST_kSuccess;
}

/** Shift, Ctrl and Alt as GHOST holds them for the puck and the game controllers
 * (#GHOST_ISystem::setGamepadModifierKeys). */
static bool g_gamepad_modifiers_held[3] = {false, false, false};

/** The hardware keyboard's modifier keys held, by #GHOST_KEY_MODIFIER_TO_INDEX (editors, 12-08:
 * #GHOST_SystemIOS::handleKeyEvent). */
static bool g_keyboard_modifiers_held[GHOST_KEY_MODIFIER_NUM] = {false};

GHOST_TSuccess GHOST_SystemIOS::getModifierKeys(GHOST_ModifierKeys &keys) const
{
  /* The held keys GHOST pushed (the puck's, a controller's, a hardware keyboard's): Blender asks
   * for them when a window becomes active (`wm_window_update_eventstate_modifiers`) and would
   * otherwise let go of a latched Shift there. */
  auto held = [](const GHOST_TKey key) {
    return g_keyboard_modifiers_held[GHOST_KEY_MODIFIER_TO_INDEX(key)];
  };
  keys.set(GHOST_kModifierKeyLeftShift,
           g_gamepad_modifiers_held[0] || held(GHOST_kKeyLeftShift));
  keys.set(GHOST_kModifierKeyRightShift, held(GHOST_kKeyRightShift));
  keys.set(GHOST_kModifierKeyLeftControl,
           g_gamepad_modifiers_held[1] || held(GHOST_kKeyLeftControl));
  keys.set(GHOST_kModifierKeyRightControl, held(GHOST_kKeyRightControl));
  keys.set(GHOST_kModifierKeyLeftAlt, g_gamepad_modifiers_held[2] || held(GHOST_kKeyLeftAlt));
  keys.set(GHOST_kModifierKeyRightAlt, held(GHOST_kKeyRightAlt));
  keys.set(GHOST_kModifierKeyLeftOS, held(GHOST_kKeyLeftOS));
  keys.set(GHOST_kModifierKeyRightOS, held(GHOST_kKeyRightOS));
  return GHOST_kSuccess;
}

GHOST_TSuccess GHOST_SystemIOS::getButtons(GHOST_Buttons & /*buttons*/) const
{
  /* iOS Passthrough. */
  return GHOST_kSuccess;
}
GHOST_TCapabilityFlag GHOST_SystemIOS::getCapabilities() const
{
  return GHOST_TCapabilityFlag(GHOST_kCapabilityGPUReadFrontBuffer);
}

#pragma mark Event handlers

/**
 * The event queue polling function
 */
bool GHOST_SystemIOS::processEvents(bool /*waitForEvent*/)
{
  /*
   Touch screen events are being processed through the UIView interactions
   We may need some additional code here to handle key presses if an external keybaord
   is attached
   */
  return true;
}

GHOST_TSuccess GHOST_SystemIOS::handleApplicationBecomeActiveEvent()
{
  modifier_mask_ = 0;

  outside_loop_event_processed_ = true;
  return GHOST_kSuccess;
}

bool GHOST_SystemIOS::hasDialogWindow()
{
  for (GHOST_IWindow *iwindow : window_manager_->getWindows()) {
    GHOST_WindowIOS *window = (GHOST_WindowIOS *)iwindow;
    if (window->isDialog()) {
      return true;
    }
  }
  return false;
}

void GHOST_SystemIOS::notifyExternalEventProcessed()
{
  outside_loop_event_processed_ = true;
}

void GHOST_SystemIOS::focusWindow(GHOST_WindowIOS *window)
{
  if (window == nullptr || !validWindow(window)) {
    return;
  }
  GHOST_IWindow *active = window_manager_->getActiveWindow();
  if (active == window) {
    return;
  }
  if (active != nullptr && validWindow(active)) {
    handleWindowEvent(GHOST_kEventWindowDeactivate, static_cast<GHOST_WindowIOS *>(active));
  }
  handleWindowEvent(GHOST_kEventWindowActivate, window);
}

GHOST_WindowIOS *GHOST_SystemIOS::windowForMetalView(void *view)
{
  for (GHOST_IWindow *iwindow : window_manager_->getWindows()) {
    GHOST_WindowIOS *window = static_cast<GHOST_WindowIOS *>(iwindow);
    if ((__bridge void *)window->getMetalView() == view) {
      return window;
    }
  }
  return nullptr;
}

GHOST_TSuccess GHOST_SystemIOS::handleWindowEvent(GHOST_TEventType eventType,
                                                  GHOST_WindowIOS *window)
{
  if (!validWindow(window)) {
    return GHOST_kFailure;
  }
  switch (eventType) {
    case GHOST_kEventWindowClose:
      pushEvent(std::make_unique<GHOST_Event>(getMilliSeconds(), GHOST_kEventWindowClose, window));
      break;
    case GHOST_kEventWindowActivate:
      window_manager_->setActiveWindow(window);
      window->loadCursor(window->getCursorVisibility(), window->getCursorShape());
      pushEvent(
          std::make_unique<GHOST_Event>(getMilliSeconds(), GHOST_kEventWindowActivate, window));
      break;
    case GHOST_kEventWindowDeactivate:
      window_manager_->setWindowInactive(window);
      pushEvent(
          std::make_unique<GHOST_Event>(getMilliSeconds(), GHOST_kEventWindowDeactivate, window));
      break;
    case GHOST_kEventWindowUpdate:
      if (native_pixel_) {
        window->setNativePixelSize();
        pushEvent(std::make_unique<GHOST_Event>(
            getMilliSeconds(), GHOST_kEventNativeResolutionChange, window));
      }
      pushEvent(
          std::make_unique<GHOST_Event>(getMilliSeconds(), GHOST_kEventWindowUpdate, window));
      break;
    case GHOST_kEventWindowMove:
      pushEvent(std::make_unique<GHOST_Event>(getMilliSeconds(), GHOST_kEventWindowMove, window));
      break;
    case GHOST_kEventWindowSize:
      if (!ignore_window_sized_message_) {
        // Enforce only one resize message per event loop
        // (coalescing all the live resize messages)
        window->updateDrawingContext();
        pushEvent(
            std::make_unique<GHOST_Event>(getMilliSeconds(), GHOST_kEventWindowSize, window));
        // Mouse up event is trapped by the resizing event loop,
        // so send it anyway to the window manager.
        pushEvent(std::make_unique<GHOST_EventButton>(getMilliSeconds(),
                                                      GHOST_kEventButtonUp,
                                                      window,
                                                      GHOST_kButtonMaskLeft,
                                                      GHOST_TABLET_DATA_NONE));
      }
      break;
    case GHOST_kEventNativeResolutionChange:

      if (native_pixel_) {
        pushEvent(std::make_unique<GHOST_Event>(
            getMilliSeconds(), GHOST_kEventNativeResolutionChange, window));
      }

    default:
      return GHOST_kFailure;
      break;
  }

  outside_loop_event_processed_ = true;

  return GHOST_kSuccess;
}

GHOST_TSuccess GHOST_SystemIOS::popupOnScreenKeyboard(
    GHOST_IWindow *window, const GHOST_KeyboardProperties &keyboard_properties)
{
  if (!validWindow((GHOST_IWindow *)window)) {
    return GHOST_kFailure;
  }
  GHOST_WindowIOS *windowIOS = (GHOST_WindowIOS *)window;
  return windowIOS->popupOnscreenKeyboard(keyboard_properties);
}

GHOST_TSuccess GHOST_SystemIOS::hideOnScreenKeyboard(GHOST_IWindow *window)
{
  if (!validWindow((GHOST_IWindow *)window)) {
    return GHOST_kFailure;
  }

  GHOST_WindowIOS *windowIOS = (GHOST_WindowIOS *)window;

  return windowIOS->hideOnscreenKeyboard();
}

const char *GHOST_SystemIOS::getKeyboardInput(GHOST_IWindow *window)
{
  if (!validWindow((GHOST_IWindow *)window)) {
    return nullptr;
  }

  GHOST_WindowIOS *windowIOS = (GHOST_WindowIOS *)window;

  return windowIOS->getLastKeyboardString();
}

/* Files outside the app's own folders (SHARiT, S8). A file or folder the user picks in the
 * system's document picker is security-scoped: its access is taken once and kept for the
 * session (a file opened from outside must stay writable for Save), and a bookmark of it is
 * kept, by path, so the same path can be reached again after a relaunch (Recent Files) without
 * a picker. A path with no bookmark of its own is reached through the nearest folder that has
 * one (a file saved into a folder the user chose). A path under the app's own container gets
 * neither: it needs no scope, it changes with every install, and it would use up the bookmarks.
 *
 * Main thread only: the table and the user defaults are read and written without a lock (the
 * document picker's delegate and Blender's file read both run there). */
static NSString *const k_file_bookmarks = @"sharit.files.bookmarks";   /* path -> bookmark data */
static NSString *const k_file_bookmark_order = @"sharit.files.bookmark_order"; /* newest last */
static NSString *const k_file_known = @"sharit.files.known";           /* paths ever picked */
static const NSUInteger k_file_bookmarks_max = 60;
static const NSUInteger k_file_known_max = 300;
/** Path -> the URL whose access is held (taken once per path). */
static NSMutableDictionary<NSString *, NSURL *> *g_file_access_held = nil;
/** Development: paths under the container that count as outside it (a check can't put a file
 * outside the app). */
static NSMutableSet<NSString *> *g_file_dev_outside = nil;

/** Under the app's own container (no scope needed, no bookmark kept). */
static bool file_in_container(NSString *path)
{
  if ([g_file_dev_outside containsObject:path]) {
    return false;
  }
  NSString *home = NSHomeDirectory();
  return home.length > 1 && ([path hasPrefix:[home stringByAppendingString:@"/"]] ||
                             [path hasPrefix:[[@"/private" stringByAppendingString:home]
                                                 stringByAppendingString:@"/"]]);
}

/** The held URL that covers `path`: its own, or a folder's above it. */
static NSURL *file_access_held_for(NSString *path)
{
  for (NSString *p = path; p.length > 1; p = p.stringByDeletingLastPathComponent) {
    if (NSURL *url = g_file_access_held[p]) {
      return url;
    }
  }
  return nil;
}

static void file_access_hold(NSString *path, NSURL *url)
{
  if (g_file_access_held == nil) {
    g_file_access_held = [[NSMutableDictionary alloc] init];
  }
  g_file_access_held[path] = url;
}

static void file_bookmark_store(NSString *path, NSData *data)
{
  NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
  /* (This file is built with manual retain: the copies are let go by the pool.) */
  NSMutableDictionary *bookmarks = [[([defaults dictionaryForKey:k_file_bookmarks] ?: @{}) mutableCopy]
      autorelease];
  NSMutableArray *order = [[([defaults arrayForKey:k_file_bookmark_order] ?: @[]) mutableCopy] autorelease];
  NSMutableArray *known = [[([defaults arrayForKey:k_file_known] ?: @[]) mutableCopy] autorelease];
  bookmarks[path] = data;
  [order removeObject:path];
  [order addObject:path];
  while (order.count > k_file_bookmarks_max) {
    [bookmarks removeObjectForKey:order.firstObject];
    [order removeObjectAtIndex:0];
  }
  [known removeObject:path];
  [known addObject:path];
  while (known.count > k_file_known_max) {
    [known removeObjectAtIndex:0];
  }
  [defaults setObject:bookmarks forKey:k_file_bookmarks];
  [defaults setObject:order forKey:k_file_bookmark_order];
  [defaults setObject:known forKey:k_file_known];
}

/** The access to `path` taken through a kept bookmark (its own, else the nearest folder's), and
 * held; a bookmark the system calls stale is renewed. False without a bookmark that resolves. */
static bool file_access_take_bookmarked(NSString *path)
{
  NSDictionary *bookmarks = [NSUserDefaults.standardUserDefaults dictionaryForKey:k_file_bookmarks];
  for (NSString *p = path; p.length > 1; p = p.stringByDeletingLastPathComponent) {
    NSData *data = bookmarks[p];
    if (![data isKindOfClass:NSData.class]) {
      continue;
    }
    BOOL stale = NO;
    NSURL *url = [NSURL URLByResolvingBookmarkData:data
                                           options:0
                                     relativeToURL:nil
                               bookmarkDataIsStale:&stale
                                             error:nil];
    if (url == nil || ![url startAccessingSecurityScopedResource]) {
      continue;
    }
    file_access_hold(p, url);
    if (stale) {
      if (NSData *fresh = [url bookmarkDataWithOptions:0
                        includingResourceValuesForKeys:nil
                                         relativeToURL:nil
                                                 error:nil])
      {
        file_bookmark_store(p, fresh);
      }
    }
    return true;
  }
  return false;
}

/** A file or folder the user just picked (`nsurl`: an `NSURL *`, borrowed): its access taken,
 * unless that path's is held already, and kept; its bookmark kept. */
extern "C" void GHOST_iosFileAccessKeep(void *nsurl)
{
  @autoreleasepool {
    NSURL *url = (__bridge NSURL *)nsurl;
    NSString *path = url.path;
    if (path.length == 0 || file_in_container(path)) {
      return;
    }
    if (g_file_access_held[path] == nil && [url startAccessingSecurityScopedResource]) {
      file_access_hold(path, url);
    }
    if (NSData *data = [url bookmarkDataWithOptions:0
                     includingResourceValuesForKeys:nil
                                      relativeToURL:nil
                                              error:nil])
    {
      file_bookmark_store(path, data);
    }
  }
}

/** Development: `filepath`, under the container, counts as outside it from now on (this run). */
extern "C" void GHOST_iosFileAccessDevOutside(const char *filepath)
{
  @autoreleasepool {
    NSString *path = filepath ? [NSString stringWithUTF8String:filepath] : nil;
    if (path.length == 0) {
      return;
    }
    if (g_file_dev_outside == nil) {
      g_file_dev_outside = [[NSMutableSet alloc] init];
    }
    [g_file_dev_outside addObject:path];
  }
}

/** The user picked this path before (it has or had a bookmark). */
extern "C" bool GHOST_iosFileAccessKnown(const char *filepath)
{
  @autoreleasepool {
    /* (A path that isn't UTF-8 gives no string: not known.) */
    NSString *path = filepath ? [NSString stringWithUTF8String:filepath] : nil;
    if (path.length == 0) {
      return false;
    }
    return [[NSUserDefaults.standardUserDefaults arrayForKey:k_file_known] containsObject:path];
  }
}

/** Development: a path's bookmark and its place among the paths ever picked taken out again (a
 * check's own file). */
extern "C" void GHOST_iosFileAccessForget(const char *filepath)
{
  @autoreleasepool {
    NSString *path = filepath ? [NSString stringWithUTF8String:filepath] : nil;
    if (path.length == 0) {
      return;
    }
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *bookmarks = [[([defaults dictionaryForKey:k_file_bookmarks] ?: @{}) mutableCopy]
        autorelease];
    NSMutableArray *order = [[([defaults arrayForKey:k_file_bookmark_order] ?: @[]) mutableCopy] autorelease];
    NSMutableArray *known = [[([defaults arrayForKey:k_file_known] ?: @[]) mutableCopy] autorelease];
    [bookmarks removeObjectForKey:path];
    [order removeObject:path];
    [known removeObject:path];
    [defaults setObject:bookmarks forKey:k_file_bookmarks];
    [defaults setObject:order forKey:k_file_bookmark_order];
    [defaults setObject:known forKey:k_file_known];
    [g_file_dev_outside removeObject:path];
  }
}

/** Development: how many paths' access is held, and how many bookmarks are kept. */
extern "C" void GHOST_iosFileAccessCounts(int *r_held, int *r_bookmarks)
{
  @autoreleasepool {
    *r_held = int(g_file_access_held.count);
    *r_bookmarks = int([NSUserDefaults.standardUserDefaults dictionaryForKey:k_file_bookmarks].count);
  }
}

GHOST_TSuccess GHOST_SystemIOS::startSecurityScopedFileAccess(const char *filepath)
{
  /* (Blender's file read can run with no pool open; the table retains the URLs it holds.) */
  @autoreleasepool {
    /* A path that isn't UTF-8 gives no string, and a file URL can't be made from none. */
    NSString *path = filepath ? [NSString stringWithUTF8String:filepath] : nil;
    if (path.length == 0) {
      return GHOST_kFailure;
    }
    /* Held already (picked this session, or taken by an earlier read), or reached through a
     * kept bookmark: once per path, and kept. */
    if (!file_in_container(path) &&
        (file_access_held_for(path) != nil || file_access_take_bookmarked(path)))
    {
      return GHOST_kSuccess;
    }
    NSURL *url = [NSURL fileURLWithPath:path];
    BOOL success = [url startAccessingSecurityScopedResource];

    return success ? GHOST_kSuccess : GHOST_kFailure;
  }
}

GHOST_TSuccess GHOST_SystemIOS::stopSecurityScopedFileAccess(const char *filepath)
{
  @autoreleasepool {
    NSString *path = filepath ? [NSString stringWithUTF8String:filepath] : nil;
    if (path.length == 0) {
      return GHOST_kFailure;
    }
    /* (An access held for the session stays: the file is saved in place later.) */
    if (file_access_held_for(path) != nil) {
      return GHOST_kSuccess;
    }
    NSURL *url = [NSURL fileURLWithPath:path];
    [url stopAccessingSecurityScopedResource];

    return GHOST_kSuccess;
  }
}

// Note: called from NSWindow subclass
GHOST_TSuccess GHOST_SystemIOS::handleDraggingEvent(GHOST_TEventType eventType,
                                                    GHOST_TDragnDropTypes draggedObjectType,
                                                    GHOST_WindowIOS *window,
                                                    int mouseX,
                                                    int mouseY,
                                                    void *data)
{
  if (!validWindow((GHOST_IWindow *)window)) {
    return GHOST_kFailure;
  }
  switch (eventType) {
    case GHOST_kEventDraggingEntered:
    case GHOST_kEventDraggingUpdated:
    case GHOST_kEventDraggingExited:
      window->clientToScreenIntern(mouseX, mouseY, mouseX, mouseY);
      pushEvent(std::make_unique<GHOST_EventDragnDrop>(
          getMilliSeconds(), eventType, draggedObjectType, window, mouseX, mouseY, nullptr));
      break;

    case GHOST_kEventDraggingDropDone: {
      uint8_t *temp_buff;
      GHOST_TStringArray *strArray;
      NSArray *droppedArray;
      size_t pastedTextSize;
      NSString *droppedStr;
      GHOST_TDragnDropDataPtr eventData;
      int i;

      if (!data)
        return GHOST_kFailure;

      switch (draggedObjectType) {
        case GHOST_kDragnDropTypeFilenames:
          droppedArray = (NSArray *)data;

          strArray = (GHOST_TStringArray *)malloc(sizeof(GHOST_TStringArray));
          if (!strArray)
            return GHOST_kFailure;

          strArray->count = [droppedArray count];
          if (strArray->count == 0) {
            free(strArray);
            return GHOST_kFailure;
          }

          strArray->strings = (uint8_t **)malloc(strArray->count * sizeof(uint8_t *));

          for (i = 0; i < strArray->count; i++) {
            droppedStr = [droppedArray objectAtIndex:i];

            pastedTextSize = [droppedStr lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
            temp_buff = (uint8_t *)malloc(pastedTextSize + 1);

            if (!temp_buff) {
              strArray->count = i;
              break;
            }

            strncpy((char *)temp_buff,
                    [droppedStr cStringUsingEncoding:NSUTF8StringEncoding],
                    pastedTextSize);
            temp_buff[pastedTextSize] = '\0';

            strArray->strings[i] = temp_buff;
          }

          eventData = static_cast<GHOST_TDragnDropDataPtr>(strArray);
          break;

        case GHOST_kDragnDropTypeString:
          droppedStr = (NSString *)data;
          pastedTextSize = [droppedStr lengthOfBytesUsingEncoding:NSUTF8StringEncoding];

          temp_buff = (uint8_t *)malloc(pastedTextSize + 1);

          if (temp_buff == NULL) {
            return GHOST_kFailure;
          }

          strncpy((char *)temp_buff,
                  [droppedStr cStringUsingEncoding:NSUTF8StringEncoding],
                  pastedTextSize);

          temp_buff[pastedTextSize] = '\0';

          eventData = static_cast<GHOST_TDragnDropDataPtr>(temp_buff);
          break;

        case GHOST_kDragnDropTypeBitmap: {
          /* Unsupported iOS. */
          return GHOST_kFailure;
          break;
        }
        default:
          return GHOST_kFailure;
          break;
      }

      pushEvent(std::make_unique<GHOST_EventDragnDrop>(
          getMilliSeconds(), eventType, draggedObjectType, window, mouseX, mouseY, eventData));

      break;
    }
    default:
      return GHOST_kFailure;
  }
  outside_loop_event_processed_ = true;
  return GHOST_kSuccess;
}

void GHOST_SystemIOS::handleQuitRequest()
{
  GHOST_Window *window = (GHOST_Window *)window_manager_->getActiveWindow();

  // Discard quit event if we are in cursor grab sequence
  if (window && window->getCursorGrabModeIsWarp())
    return;

  // Push the event to Blender so it can open a dialog if needed
  pushEvent(std::make_unique<GHOST_Event>(getMilliSeconds(), GHOST_kEventQuitRequest, window));
  outside_loop_event_processed_ = true;
}

bool GHOST_SystemIOS::handleOpenDocumentRequest(void *filepathStr)
{
  NSString *filepath = (NSString *)filepathStr;

  @autoreleasepool {
    if (!current_active_window_) {
      return NO;
    }

    /* Discard event if we are in cursor grab sequence,
     * it'll lead to "stuck cursor" situation if the alert panel is raised. */
    if (current_active_window_->getCursorGrabModeIsWarp()) {
      return NO;
    }

    const size_t filenameTextSize = [filepath lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    char *temp_buff = (char *)malloc(filenameTextSize + 1);

    if (temp_buff == nullptr) {
      return GHOST_kFailure;
    }

    memcpy(temp_buff, [filepath cStringUsingEncoding:NSUTF8StringEncoding], filenameTextSize);
    temp_buff[filenameTextSize] = '\0';

    pushEvent(std::make_unique<GHOST_EventString>(getMilliSeconds(),
                                                  GHOST_kEventOpenMainFile,
                                                  current_active_window_,
                                                  static_cast<GHOST_TEventDataPtr>(temp_buff)));
  }
  return YES;
}

/* None of this currently required for iOS */
#if 0
GHOST_TSuccess GHOST_SystemIOS::handleTabletEvent(void * /*eventPtr*/, short /*eventType*/)
{
  GHOST_WindowIOS *window = (GHOST_WindowIOS *)window_manager_->getActiveWindow();
  if (!window)
    return GHOST_kFailure;
  
  return GHOST_kSuccess;
}

bool GHOST_SystemIOS::handleTabletEvent(void * /*eventPtr*/)
{
  /* TODO: Handle events. */
  GHOST_ASSERT(FALSE,"GHOST_SystemIOS::handleTabletEvent unsupported on iOS");
  return true;
}

GHOST_TSuccess GHOST_SystemIOS::handleMouseEvent(void * /*eventPtr*/)
{
  /* TODO: Handle events (here or elsewhere).
   * NOTE: "Touch" events already handled in other code paths above. */
  GHOST_ASSERT(FALSE,"GHOST_SystemIOS::handleMouseEvent unsupported on iOS");
  return GHOST_kSuccess;
}

#  include <Metal/Metal.h>
bool frame_capture = false;
extern id<MTLDevice> extern_device;
#endif

#pragma mark Clipboard get/set

char *GHOST_SystemIOS::getClipboard(bool /*selection*/) const
{
  @autoreleasepool {
    UIPasteboard *pasteBoard = [UIPasteboard generalPasteboard];
    NSString *textPasted = pasteBoard.string;

    if (textPasted == nil) {
      return nullptr;
    }

    const size_t pastedTextSize = [textPasted lengthOfBytesUsingEncoding:NSUTF8StringEncoding];

    char *temp_buff = (char *)malloc(pastedTextSize + 1);

    if (temp_buff == nullptr) {
      return nullptr;
    }

    memcpy(temp_buff, [textPasted cStringUsingEncoding:NSUTF8StringEncoding], pastedTextSize);
    temp_buff[pastedTextSize] = '\0';
    return temp_buff;
  }
  return nullptr;
}

void GHOST_SystemIOS::putClipboard(const char *buffer, bool selection) const
{
  if (selection) {
    return; /* For copying the selection, used on X11. */
  }

  @autoreleasepool {
    UIPasteboard *pasteBoard = UIPasteboard.generalPasteboard;
    NSString *textToCopy = [NSString stringWithCString:buffer encoding:NSUTF8StringEncoding];
    [pasteBoard setString:textToCopy];
  }
}

GHOST_IWindow *GHOST_SystemIOS::getWindowUnderCursor(int32_t /*x*/, int32_t /*y*/)
{
  GHOST_ASSERT(FALSE, "GHOST_SystemIOS::getWindowUnderCursor unsupported on iOS");
  return nullptr;
}

/* -------------------------------------------------------------------- */
/** \name Gamepad Navigation
 * \{ */

/* (-=S=- editors, 12-07) The on-screen controls above the puck (the user: "so anybody with the
 * touchscreen could have the same controls and functionality as someone with the Joy-Con"): a
 * left stick and L1 / L2, merged into the controller's state below, so every reader of the
 * controller (the view's orbit, the quick meters, the pies' pointing) meets them as it meets the
 * controller's own. Main thread. */
static bool g_touch_pad_on = false;
static float g_touch_pad_x = 0.0f, g_touch_pad_y = 0.0f;
static bool g_touch_pad_l1 = false, g_touch_pad_l2 = false;

/** `on`: a finger is on the stick or a shoulder button. `x`, `y`: the stick, -1..1, up and right
 * positive. */
extern "C" void GHOST_iosTouchPadSet(const int on, const float x, const float y, const int l1,
                                     const int l2)
{
  const bool was_on = g_touch_pad_on;
  g_touch_pad_on = on != 0;
  g_touch_pad_x = g_touch_pad_on ? x : 0.0f;
  g_touch_pad_y = g_touch_pad_on ? y : 0.0f;
  g_touch_pad_l1 = g_touch_pad_on && l1 != 0;
  g_touch_pad_l2 = g_touch_pad_on && l2 != 0;
  if (g_touch_pad_on || was_on) {
    /* The loop reads the controller each turn while one is in use: wake it now (the touch is on
     * a native view, not Blender's window, so no event of Blender's wakes it). */
    GHOST_iosPerfWake();
  }
}

/* (-=S=- sculpt, 12-09, the user: "if you tap the analog stick it should bring up the pie menus
 * like when use a gamepad") A tap on the on-screen stick is the controller's stick click: the
 * left thumbstick button is held in the state merged below for #k_touch_pad_click_seconds,
 * counted from the first read after the tap (several readers read this state, each at its own
 * pace; each finds its own press in it, as it does a controller's). So the tap does what the
 * click does where the click is handled (`pollGamepad`, `GHOST_NativeUIIOS.mm`: the mode's pie,
 * a pick in an open pie, the running tool committed) and nothing of its own. The kit tells of
 * the tap with a notification (`SKPuckControls.h`; named here by its text, GHOST does not
 * include the kit). Main thread. */
static bool g_touch_pad_click_asked = false;
static double g_touch_pad_click_until = 0.0;
static constexpr double k_touch_pad_click_seconds = 0.12;

extern "C" void GHOST_iosTouchPadClick()
{
  g_touch_pad_click_asked = true;
  GHOST_iosPerfWake();
}

static bool touch_pad_click_held()
{
  const double now = CACurrentMediaTime();
  if (g_touch_pad_click_asked) {
    g_touch_pad_click_asked = false;
    g_touch_pad_click_until = now + k_touch_pad_click_seconds;
    /* (The readers are awake until the click is let go, and see that too.) */
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 int64_t((k_touch_pad_click_seconds + 0.02) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                     GHOST_iosPerfWake();
                   });
  }
  return now < g_touch_pad_click_until;
}

static void touch_pad_click_listen()
{
  static bool listening = false;
  if (listening) {
    return;
  }
  listening = true;
  [NSNotificationCenter.defaultCenter
      addObserverForName:@"SKPuckControlsStickTappedNotification"
                  object:nil
                   queue:nil
              usingBlock:^(NSNotification *) {
                GHOST_iosTouchPadClick();
              }];
}

static bool read_gamepad_state(GHOST_GamepadState &r_state);

/**
 * -=S=- (the user, 12-07): "the right-hand side of the controller is a direct mirror with the
 * same mappings ... if someone's left-handed". Every controller iPadOS knows (`GCExtendedGamepad`:
 * Xbox, PlayStation, MFi, Switch Pro, and the many that present as one of those) and the Switch 2
 * driver arrive here with the same layout; the right side then does the left side's jobs, both at
 * once: the right stick as the left (the one pushed further wins), R1 as L1, R2 as L2 (the higher
 * one), R3 as L3, and the face diamond by position as the D-pad (top Up, right Right, bottom
 * Down, left Left: Shift, Ctrl, Alt, the Quick Menu). While a pie or meter is open the face
 * buttons keep only their own jobs (A picks, B closes), as before.
 */
static void mirror_right_side(GHOST_GamepadState &s)
{
  if (std::hypot(s.right_x, s.right_y) > std::hypot(s.left_x, s.left_y)) {
    s.left_x = s.right_x;
    s.left_y = s.right_y;
  }
  s.left_trigger = std::max(s.left_trigger, s.right_trigger);
  auto also = [&](const GHOST_TGamepadButton from, const GHOST_TGamepadButton to) {
    if (s.buttons & uint32_t(from)) {
      s.buttons |= uint32_t(to);
    }
  };
  also(GHOST_kGamepadButtonRightShoulder, GHOST_kGamepadButtonLeftShoulder);
  also(GHOST_kGamepadButtonRightStick, GHOST_kGamepadButtonLeftStick);
  extern bool GHOST_iosNativeModal();
  if (!GHOST_iosNativeModal()) {
    /* (`GCExtendedGamepad`'s A/B/X/Y are the bottom/right/left/top buttons, whatever their
     * labels; the Switch 2 driver maps by position too.) */
    also(GHOST_kGamepadButtonY, GHOST_kGamepadButtonUp);
    also(GHOST_kGamepadButtonB, GHOST_kGamepadButtonRight);
    also(GHOST_kGamepadButtonA, GHOST_kGamepadButtonDown);
    also(GHOST_kGamepadButtonX, GHOST_kGamepadButtonLeft);
  }
}

bool GHOST_ISystem::getGamepadState(GHOST_GamepadState &r_state)
{
  bool connected = read_gamepad_state(r_state);
  if (connected) {
    mirror_right_side(r_state);
  }
  const bool click = touch_pad_click_held();
  if (!g_touch_pad_on && !click) {
    return connected;
  }
  if (!connected) {
    r_state = GHOST_GamepadState();
    r_state.connected = true;
    strlcpy(r_state.name, "On-Screen Controls", sizeof(r_state.name));
  }
  /* The stick pushed further wins (a controller's and the screen's at once: neither is lost). */
  if (std::hypot(g_touch_pad_x, g_touch_pad_y) > std::hypot(r_state.left_x, r_state.left_y)) {
    r_state.left_x = g_touch_pad_x;
    r_state.left_y = g_touch_pad_y;
  }
  if (g_touch_pad_l1) {
    r_state.buttons |= uint32_t(GHOST_kGamepadButtonLeftShoulder);
  }
  if (g_touch_pad_l2) {
    r_state.left_trigger = 1.0f;
  }
  if (click) {
    r_state.buttons |= uint32_t(GHOST_kGamepadButtonLeftStick);
  }
  return true;
}

static bool read_gamepad_state(GHOST_GamepadState &r_state)
{
  r_state = GHOST_GamepadState();
  /* Development: the test bench's made-up controller, when one is set (`GHOST_NativeUIIOS.mm`). */
  extern bool GHOST_iosBenchGamepadState(GHOST_GamepadState &r_state);
  if (GHOST_iosBenchGamepadState(r_state)) {
    return true;
  }

  /* Let controllers that are paired with the device but asleep connect. */
  static bool discovery_started = false;
  if (!discovery_started) {
    discovery_started = true;
    [GCController startWirelessControllerDiscoveryWithCompletionHandler:nil];
  }

  GCController *controller = [GCController current];
  if (controller == nil) {
    controller = [GCController controllers].firstObject;
  }
  GCExtendedGamepad *pad = controller ? controller.extendedGamepad : nil;
  if (pad == nil) {
    /* No controller iPadOS knows: a Switch 2 controller over Bluetooth LE, if one is near. */
    return GHOST_Switch2Controller_getState(r_state);
  }

  /* Keep Home / Options / Menu from triggering system actions while they are used here. */
  auto keep_from_system = [](GCControllerButtonInput *button) {
    if (button && button.preferredSystemGestureState != GCSystemGestureStateDisabled) {
      button.preferredSystemGestureState = GCSystemGestureStateDisabled;
    }
  };
  keep_from_system(pad.buttonHome);
  keep_from_system(pad.buttonOptions);
  keep_from_system(pad.buttonMenu);

  r_state.connected = true;
  NSString *name = controller.vendorName ?: @"Controller";
  const char *name_utf8 = name.UTF8String;
  strlcpy(r_state.name, name_utf8 ? name_utf8 : "Controller", sizeof(r_state.name));

  /* -=S=- (12-07): its own battery, when it reports one (`battery` is nil otherwise). */
  if (GCDeviceBattery *battery = controller.battery) {
    const GCDeviceBatteryState bstate = battery.batteryState;
    if (bstate != GCDeviceBatteryStateUnknown || battery.batteryLevel > 0.0f) {
      r_state.battery_level = battery.batteryLevel;
      r_state.battery_state = bstate == GCDeviceBatteryStateCharging ? 1 :
                              bstate == GCDeviceBatteryStateFull     ? 2 :
                              bstate == GCDeviceBatteryStateDischarging ? 0 :
                                                                       -1;
    }
  }

  r_state.left_x = pad.leftThumbstick.xAxis.value;
  r_state.left_y = pad.leftThumbstick.yAxis.value;
  r_state.right_x = pad.rightThumbstick.xAxis.value;
  r_state.right_y = pad.rightThumbstick.yAxis.value;
  r_state.left_trigger = pad.leftTrigger.value;
  r_state.right_trigger = pad.rightTrigger.value;

  auto bit = [&](GCControllerButtonInput *button, GHOST_TGamepadButton flag) {
    if (button && button.isPressed) {
      r_state.buttons |= uint32_t(flag);
    }
  };
  bit(pad.dpad.up, GHOST_kGamepadButtonUp);
  bit(pad.dpad.down, GHOST_kGamepadButtonDown);
  bit(pad.dpad.left, GHOST_kGamepadButtonLeft);
  bit(pad.dpad.right, GHOST_kGamepadButtonRight);
  bit(pad.buttonA, GHOST_kGamepadButtonA);
  bit(pad.buttonB, GHOST_kGamepadButtonB);
  bit(pad.buttonX, GHOST_kGamepadButtonX);
  bit(pad.buttonY, GHOST_kGamepadButtonY);
  bit(pad.leftShoulder, GHOST_kGamepadButtonLeftShoulder);
  bit(pad.rightShoulder, GHOST_kGamepadButtonRightShoulder);
  bit(pad.leftThumbstickButton, GHOST_kGamepadButtonLeftStick);
  bit(pad.rightThumbstickButton, GHOST_kGamepadButtonRightStick);
  bit(pad.buttonOptions, GHOST_kGamepadButtonSelect);
  bit(pad.buttonMenu, GHOST_kGamepadButtonStart);
  bit(pad.buttonHome, GHOST_kGamepadButtonHome);
  return true;
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Gamepad Modifier Keys
 * \{ */

#include "GHOST_EventKey.hh"

void GHOST_ISystem::setGamepadModifierKeys(bool shift, bool ctrl, bool alt)
{
  bool *held = g_gamepad_modifiers_held;
  const bool want[3] = {shift, ctrl, alt};
  static const GHOST_TKey keys[3] = {
      GHOST_kKeyLeftShift, GHOST_kKeyLeftControl, GHOST_kKeyLeftAlt};

  GHOST_SystemIOS *system = static_cast<GHOST_SystemIOS *>(GHOST_ISystem::getSystem());
  if (system == nullptr) {
    return;
  }
  GHOST_IWindow *window = system->getWindowManager()->getActiveWindow();
  if (window == nullptr) {
    /* No window to tell: kept, and the window that becomes active gets them from
     * #getModifierKeys. */
    for (int i = 0; i < 3; i++) {
      held[i] = want[i];
    }
    return;
  }
  const char utf8[6] = {0};
  for (int i = 0; i < 3; i++) {
    if (held[i] == want[i]) {
      continue;
    }
    held[i] = want[i];
    system->pushEvent(std::make_unique<GHOST_EventKey>(
        system->getMilliSeconds(),
        want[i] ? GHOST_kEventKeyDown : GHOST_kEventKeyUp,
        window,
        keys[i],
        false,
        utf8));
  }
}

/** \} */

/* -------------------------------------------------------------------- */
/** \name Hardware Keyboard (SHARiT, editors, 12-08)
 *
 * A hardware keyboard's keys reach Blender's window from UIKit as presses (`pressesBegan` /
 * `Ended` / `Cancelled` with `UIPress.key`, see `GHOSTUIWindow` in GHOST_WindowIOS.mm), the
 * presses no responder of SHARiT's took first (a native text field, the number pad, a native
 * menu or pie). Here they become Blender's key events, as #GHOST_SystemCocoa::handleKeyEvent
 * makes them from an #NSEvent:
 * - The key: by its HID usage, except the letters and punctuation, which go by the character the
 *   keyboard's layout gives (as `convertKey` on macOS: Z on a German keyboard is Blender's Z), and
 *   by their place on a US keyboard when the layout gives none of Blender's (a Cyrillic layout).
 *   The number row goes by place, as on macOS (a French keyboard's digits).
 * - The text (#GHOST_TEventKeyData::utf8_buf): `UIKey.characters`, the layout and modifiers
 *   applied by the system, for the keys that type (not arrows, function keys, Esc...), and none
 *   with Command or Control held.
 * - The modifiers: each one a key of its own, left and right (UIKit gives their presses), matched
 *   with the key's modifier flags at each key so that none stays held.
 * - Repeat: UIKit gives no repeats; the last key pressed repeats while held, after a delay, as on
 *   a desktop. Its presses carry `is_repeat`.
 * \{ */

/** The delay before a held key repeats and the time between repeats, close to iPadOS's own
 * (Settings, Accessibility, Keyboards, Key Repeat: their values are not readable by an app). */
static constexpr double ghost_ios_key_repeat_delay = 0.5;
static constexpr double ghost_ios_key_repeat_interval = 0.08;

/** Implemented in GHOST_WindowIOS.mm: the keys go to Blender now (no native text entry, number pad
 * or other responder of SHARiT's holds the keyboard). */
extern "C" bool GHOST_iosKeysReachBlender(void);

namespace {
/** A non-modifier key held down, as Blender was told. */
struct GHOST_IOSHeldKey {
  long usage;
  GHOST_IWindow *window;
  GHOST_TKey key;
  char utf8[6];
};
}  // namespace

static std::vector<GHOST_IOSHeldKey> g_keys_held;
/** The window each held modifier was pressed in (its release goes there). */
static GHOST_IWindow *g_keyboard_modifiers_window[GHOST_KEY_MODIFIER_NUM] = {nullptr};
static NSTimer *g_key_repeat_timer = nil;
static long g_key_repeat_usage = -1;

/** The key a HID usage of the keyboard page is (\a c: the character the layout gives for it,
 * without modifiers; 0: none). */
static GHOST_TKey ghost_ios_key_convert(const long usage, const uint32_t c)
{
  /* Letters, by the layout's character; by place when it gives no Latin letter. */
  if (usage >= 0x04 && usage <= 0x1D) { /* `UIKeyboardHIDUsageKeyboardA` ... `Z`. */
    if (c >= 'a' && c <= 'z') {
      return GHOST_TKey(GHOST_kKeyA + (c - 'a'));
    }
    if (c >= 'A' && c <= 'Z') {
      return GHOST_TKey(GHOST_kKeyA + (c - 'A'));
    }
  }
  /* Punctuation, by the layout's character, wherever it is (as `convertKey` on macOS). */
  if ((usage >= 0x04 && usage <= 0x1D) || (usage >= 0x2D && usage <= 0x38) || usage == 0x64) {
    switch (c) {
      case '-':
        return GHOST_kKeyMinus;
      case '+':
        return GHOST_kKeyPlus;
      case '=':
        return GHOST_kKeyEqual;
      case ',':
        return GHOST_kKeyComma;
      case '.':
        return GHOST_kKeyPeriod;
      case '/':
        return GHOST_kKeySlash;
      case ';':
        return GHOST_kKeySemicolon;
      case '\'':
        return GHOST_kKeyQuote;
      case '\\':
        return GHOST_kKeyBackslash;
      case '[':
        return GHOST_kKeyLeftBracket;
      case ']':
        return GHOST_kKeyRightBracket;
      case '`':
      case '<': /* The place of '`' in the French layout (as on macOS). */
        return GHOST_kKeyAccentGrave;
      default:
        break;
    }
  }
  if (usage >= 0x04 && usage <= 0x1D) {
    return GHOST_TKey(GHOST_kKeyA + (usage - 0x04));
  }
  /* The number row by place: 1 ... 9, then 0. */
  if (usage >= 0x1E && usage <= 0x26) {
    return GHOST_TKey(GHOST_kKey1 + (usage - 0x1E));
  }
  if (usage >= 0x3A && usage <= 0x45) { /* F1 ... F12. */
    return GHOST_TKey(GHOST_kKeyF1 + (usage - 0x3A));
  }
  if (usage >= 0x68 && usage <= 0x72) { /* F13 ... F23 (iOS has no F24: its value is TextEdit). */
    return GHOST_TKey(GHOST_kKeyF13 + (usage - 0x68));
  }
  if (usage >= 0x59 && usage <= 0x61) { /* Keypad 1 ... 9. */
    return GHOST_TKey(GHOST_kKeyNumpad1 + (usage - 0x59));
  }
  switch (usage) {
    case 0x27:
      return GHOST_kKey0;
    /* A punctuation key whose character the layout makes none of Blender's: its US place. */
    case 0x2D:
      return GHOST_kKeyMinus;
    case 0x2E:
      return GHOST_kKeyEqual;
    case 0x2F:
      return GHOST_kKeyLeftBracket;
    case 0x30:
      return GHOST_kKeyRightBracket;
    case 0x31: /* Backslash. */
    case 0x32: /* Non-US # (ISO). */
      return GHOST_kKeyBackslash;
    case 0x33:
      return GHOST_kKeySemicolon;
    case 0x34:
      return GHOST_kKeyQuote;
    case 0x35:
    case 0x64: /* Non-US \ (ISO, beside the left Shift). */
      return GHOST_kKeyAccentGrave;
    case 0x36:
      return GHOST_kKeyComma;
    case 0x37:
      return GHOST_kKeyPeriod;
    case 0x38:
      return GHOST_kKeySlash;

    case 0x28: /* `UIKeyboardHIDUsageKeyboardReturnOrEnter`. */
      return GHOST_kKeyEnter;
    case 0x29:
      return GHOST_kKeyEsc;
    case 0x2A: /* `DeleteOrBackspace`. */
      return GHOST_kKeyBackSpace;
    case 0x2B:
      return GHOST_kKeyTab;
    case 0x2C:
      return GHOST_kKeySpace;
    case 0x39:
      return GHOST_kKeyCapsLock;
    case 0x46:
      return GHOST_kKeyPrintScreen;
    case 0x47:
      return GHOST_kKeyScrollLock;
    case 0x48:
      return GHOST_kKeyPause;
    case 0x49:
      return GHOST_kKeyInsert;
    case 0x4A:
      return GHOST_kKeyHome;
    case 0x4B:
      return GHOST_kKeyUpPage;
    case 0x4C: /* `DeleteForward`. */
      return GHOST_kKeyDelete;
    case 0x4D:
      return GHOST_kKeyEnd;
    case 0x4E:
      return GHOST_kKeyDownPage;
    case 0x4F:
      return GHOST_kKeyRightArrow;
    case 0x50:
      return GHOST_kKeyLeftArrow;
    case 0x51:
      return GHOST_kKeyDownArrow;
    case 0x52:
      return GHOST_kKeyUpArrow;
    case 0x53: /* Keypad Num Lock (Clear on Apple's keyboards). */
      return GHOST_kKeyNumLock;
    case 0x54:
      return GHOST_kKeyNumpadSlash;
    case 0x55:
      return GHOST_kKeyNumpadAsterisk;
    case 0x56:
      return GHOST_kKeyNumpadMinus;
    case 0x57:
      return GHOST_kKeyNumpadPlus;
    case 0x58:
      return GHOST_kKeyNumpadEnter;
    case 0x62:
      return GHOST_kKeyNumpad0;
    case 0x63:
      return GHOST_kKeyNumpadPeriod;
    case 0x65: /* Application (the menu key). */
      return GHOST_kKeyApp;

    case 0xE0:
      return GHOST_kKeyLeftControl;
    case 0xE1:
      return GHOST_kKeyLeftShift;
    case 0xE2:
      return GHOST_kKeyLeftAlt;
    case 0xE3:
      return GHOST_kKeyLeftOS;
    case 0xE4:
      return GHOST_kKeyRightControl;
    case 0xE5:
      return GHOST_kKeyRightShift;
    case 0xE6:
      return GHOST_kKeyRightAlt;
    case 0xE7:
      return GHOST_kKeyRightOS;
    default:
      return GHOST_kKeyUnknown;
  }
}

static bool ghost_ios_key_is_modifier(const GHOST_TKey key)
{
  return key >= _GHOST_KEY_MODIFIER_MIN && key <= _GHOST_KEY_MODIFIER_MAX;
}

/** Keys that type (their press carries the layout's text); the others never do. */
static bool ghost_ios_key_types(const GHOST_TKey key)
{
  switch (key) {
    case GHOST_kKeyBackSpace:
    case GHOST_kKeyTab:
    case GHOST_kKeyEnter:
    case GHOST_kKeyEsc:
    case GHOST_kKeyNumpadEnter:
    case GHOST_kKeyCapsLock:
    case GHOST_kKeyNumLock:
    case GHOST_kKeyScrollLock:
    case GHOST_kKeyPrintScreen:
    case GHOST_kKeyPause:
    case GHOST_kKeyInsert:
    case GHOST_kKeyDelete:
    case GHOST_kKeyHome:
    case GHOST_kKeyEnd:
    case GHOST_kKeyUpPage:
    case GHOST_kKeyDownPage:
    case GHOST_kKeyLeftArrow:
    case GHOST_kKeyRightArrow:
    case GHOST_kKeyUpArrow:
    case GHOST_kKeyDownArrow:
    case GHOST_kKeyApp:
      return false;
    default:
      break;
  }
  if (key >= GHOST_kKeyF1 && key <= GHOST_kKeyF24) {
    return false;
  }
  return !ghost_ios_key_is_modifier(key);
}

/** The first character of UTF-8 \a text (0: none). */
static uint32_t ghost_ios_first_char(const char *text)
{
  if (text == nullptr || text[0] == '\0') {
    return 0;
  }
  NSString *s = [NSString stringWithUTF8String:text];
  if (s.length == 0) {
    return 0;
  }
  uint32_t c = [s characterAtIndex:0];
  if (CFStringIsSurrogateHighCharacter(c) && s.length > 1) {
    c = CFStringGetLongCharacterForSurrogatePair(c, [s characterAtIndex:1]);
  }
  return c;
}

/** The first character of UTF-8 \a text into \a r_utf8 (6 bytes, null-terminated); none for a
 * control character. */
static void ghost_ios_key_text(const char *text, char r_utf8[6])
{
  memset(r_utf8, 0, 6);
  const uint32_t c = ghost_ios_first_char(text);
  if (c < 32 || c == 127 || (c >= 0xF700 && c <= 0xF8FF)) {
    /* (Control characters; 0xF700...: the function keys' private characters.) */
    return;
  }
  /* The bytes of the first character only (a dead key's leftover may come with a second). */
  int len = 1;
  const uint8_t lead = uint8_t(text[0]);
  if (lead >= 0xF0) {
    len = 4;
  }
  else if (lead >= 0xE0) {
    len = 3;
  }
  else if (lead >= 0xC0) {
    len = 2;
  }
  for (int i = 0; i < len && text[i]; i++) {
    r_utf8[i] = text[i];
  }
}

static void ghost_ios_key_repeat_stop()
{
  [g_key_repeat_timer invalidate];
  [g_key_repeat_timer release];
  g_key_repeat_timer = nil;
  g_key_repeat_usage = -1;
}

/** Sets Blender's modifier \a key held or not, telling \a window when it changes. Returns
 * whether it changed. */
static bool ghost_ios_modifier_set(GHOST_SystemIOS *system,
                                   GHOST_IWindow *window,
                                   const GHOST_TKey key,
                                   const bool held)
{
  const int index = GHOST_KEY_MODIFIER_TO_INDEX(key);
  if (g_keyboard_modifiers_held[index] == held) {
    return false;
  }
  g_keyboard_modifiers_held[index] = held;
  GHOST_IWindow *to = held ? window : g_keyboard_modifiers_window[index];
  g_keyboard_modifiers_window[index] = held ? window : nullptr;
  if (to == nullptr || !system->getWindowManager()->getWindowFound(to)) {
    return true;
  }
  system->pushEvent(std::make_unique<GHOST_EventKey>(
      system->getMilliSeconds(), held ? GHOST_kEventKeyDown : GHOST_kEventKeyUp, to, key, false));
  return true;
}

GHOST_TSuccess GHOST_SystemIOS::handleKeyEvent(void *eventPtr)
{
  const GHOST_IOSKeyPress &press = *static_cast<const GHOST_IOSKeyPress *>(eventPtr);
  GHOST_IWindow *window = press.window;
  if (window == nullptr || !window_manager_->getWindowFound(window)) {
    return GHOST_kFailure;
  }
  static bool observing = false;
  if (!observing) {
    /* The app leaving the foreground lets go of every key: their releases may never come. */
    observing = true;
    for (NSNotificationName name :
         {UIApplicationWillResignActiveNotification, UISceneWillDeactivateNotification})
    {
      [NSNotificationCenter.defaultCenter
          addObserverForName:name
                      object:nil
                       queue:nil
                  usingBlock:^(NSNotification * /*note*/) {
                    GHOST_SystemIOS *system = static_cast<GHOST_SystemIOS *>(
                        GHOST_ISystem::getSystem());
                    if (system) {
                      system->releaseKeys();
                    }
                  }];
    }
  }

  const GHOST_TKey key = ghost_ios_key_convert(press.usage,
                                               ghost_ios_first_char(press.characters_ignoring));

  if (ghost_ios_key_is_modifier(key)) {
    return ghost_ios_modifier_set(this, window, key, press.down) ? GHOST_kSuccess :
                                                                   GHOST_kFailure;
  }

  if (!press.down) {
    /* Only a key Blender was told was pressed is released (Failure: not Blender's key). */
    bool held = false;
    for (auto it = g_keys_held.begin(); it != g_keys_held.end(); ++it) {
      if (it->usage == press.usage) {
        if (window_manager_->getWindowFound(it->window)) {
          pushEvent(std::make_unique<GHOST_EventKey>(
              getMilliSeconds(), GHOST_kEventKeyUp, it->window, it->key, false));
        }
        g_keys_held.erase(it);
        held = true;
        break;
      }
    }
    if (press.usage == g_key_repeat_usage) {
      ghost_ios_key_repeat_stop();
    }
    return held ? GHOST_kSuccess : GHOST_kFailure;
  }

  /* The modifiers as the key has them (a modifier pressed before the app had the keyboard, or
   * released while a native field had it): Blender's held modifiers made to match. Only this
   * keyboard's: the puck's latched Shift stays. */
  const struct {
    long flag;
    GHOST_TKey left, right;
  } mods[4] = {
      {UIKeyModifierShift, GHOST_kKeyLeftShift, GHOST_kKeyRightShift},
      {UIKeyModifierControl, GHOST_kKeyLeftControl, GHOST_kKeyRightControl},
      {UIKeyModifierAlternate, GHOST_kKeyLeftAlt, GHOST_kKeyRightAlt},
      {UIKeyModifierCommand, GHOST_kKeyLeftOS, GHOST_kKeyRightOS},
  };
  for (const auto &m : mods) {
    const bool flag = (press.modifier_flags & m.flag) != 0;
    const bool left = g_keyboard_modifiers_held[GHOST_KEY_MODIFIER_TO_INDEX(m.left)];
    const bool right = g_keyboard_modifiers_held[GHOST_KEY_MODIFIER_TO_INDEX(m.right)];
    if (flag && !left && !right) {
      ghost_ios_modifier_set(this, window, m.left, true);
    }
    else if (!flag) {
      ghost_ios_modifier_set(this, window, m.left, false);
      ghost_ios_modifier_set(this, window, m.right, false);
    }
  }

  char utf8[6] = {0};
  if (ghost_ios_key_types(key) &&
      (press.modifier_flags & (UIKeyModifierCommand | UIKeyModifierControl)) == 0)
  {
    ghost_ios_key_text(press.characters, utf8);
  }
  if (key == GHOST_kKeyUnknown && utf8[0] == '\0') {
    return GHOST_kFailure; /* A key Blender has no name for, typing nothing. */
  }

  /* A second press of a held key (its release went elsewhere): the old one lets go first. */
  for (auto it = g_keys_held.begin(); it != g_keys_held.end(); ++it) {
    if (it->usage == press.usage) {
      if (window_manager_->getWindowFound(it->window)) {
        pushEvent(std::make_unique<GHOST_EventKey>(
            getMilliSeconds(), GHOST_kEventKeyUp, it->window, it->key, false));
      }
      g_keys_held.erase(it);
      break;
    }
  }
  GHOST_IOSHeldKey held = {press.usage, window, key, {0}};
  memcpy(held.utf8, utf8, sizeof(utf8));
  g_keys_held.push_back(held);
  pushEvent(std::make_unique<GHOST_EventKey>(
      getMilliSeconds(), GHOST_kEventKeyDown, window, key, false, utf8));

  /* This key repeats while it is held (the last key pressed, as on a desktop). */
  ghost_ios_key_repeat_stop();
  g_key_repeat_usage = press.usage;
  const long usage = press.usage;
  g_key_repeat_timer = [[NSTimer
      scheduledTimerWithTimeInterval:ghost_ios_key_repeat_interval
                             repeats:YES
                               block:^(NSTimer * /*timer*/) {
                                 GHOST_SystemIOS *system = static_cast<GHOST_SystemIOS *>(
                                     GHOST_ISystem::getSystem());
                                 auto it = std::find_if(
                                     g_keys_held.begin(),
                                     g_keys_held.end(),
                                     [&](const GHOST_IOSHeldKey &h) { return h.usage == usage; });
                                 if (system == nullptr || it == g_keys_held.end() ||
                                     !system->getWindowManager()->getWindowFound(it->window))
                                 {
                                   ghost_ios_key_repeat_stop();
                                   return;
                                 }
                                 if (!GHOST_iosKeysReachBlender()) {
                                   /* A native field or Blender's own text entry took the
                                    * keyboard (the key opened it): the key lets go here. */
                                   system->pushEvent(std::make_unique<GHOST_EventKey>(
                                       system->getMilliSeconds(),
                                       GHOST_kEventKeyUp,
                                       it->window,
                                       it->key,
                                       false));
                                   g_keys_held.erase(it);
                                   ghost_ios_key_repeat_stop();
                                   return;
                                 }
                                 system->pushEvent(
                                     std::make_unique<GHOST_EventKey>(system->getMilliSeconds(),
                                                                      GHOST_kEventKeyDown,
                                                                      it->window,
                                                                      it->key,
                                                                      true,
                                                                      it->utf8));
                               }] retain];
  /* The first repeat after the delay, the next ones at the interval. */
  g_key_repeat_timer.fireDate = [NSDate dateWithTimeIntervalSinceNow:ghost_ios_key_repeat_delay];
  return GHOST_kSuccess;
}

void GHOST_SystemIOS::releaseKeys()
{
  ghost_ios_key_repeat_stop();
  for (const GHOST_IOSHeldKey &held : g_keys_held) {
    if (window_manager_->getWindowFound(held.window)) {
      pushEvent(std::make_unique<GHOST_EventKey>(
          getMilliSeconds(), GHOST_kEventKeyUp, held.window, held.key, false));
    }
  }
  g_keys_held.clear();
  for (int i = 0; i < GHOST_KEY_MODIFIER_NUM; i++) {
    ghost_ios_modifier_set(this, nullptr, GHOST_KEY_MODIFIER_FROM_INDEX(i), false);
  }
}

/** \} */
