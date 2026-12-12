/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup pythonintern
 *
 * SHARiT (iOS): `_sharit_frame`, the frame-timing hook for benchmarks.
 *
 * - `bench(on)`: bench mode (F2: SHARiT's frame renders offscreen, without waiting for the
 *   display; on the Blender path it changes nothing).
 * - `finish()`: blocks until the GPU has finished everything committed so far, and returns
 *   `{"path", "fallback", "gpu_ms", "wait_ms", "buffers", "engine_frames", "msaa", "kept", "partial"}`: which path
 *   drew the last 3D Viewport frame, why it fell back (if it did), the GPU's busy time (the union
 *   of the command buffers' GPU spans) and their count since the previous call, the CPU time
 *   spent waiting here, how many frames the sculpt renderer drew since the previous call, and the
 *   most MSAA samples those frames used (1: none, or no sculpt renderer frame; moving frames draw
 *   without MSAA).
 */

#ifdef WITH_APPLE_CROSSPLATFORM

#  include <Python.h>

#  include <algorithm>
#  include <chrono>
#  include <cmath>
#  include <cstdlib>
#  include <cstring>
#  include <string>

#  include "GPU_context.hh"
#  include "GPU_state.hh"

#  include "../../draw/engines/sharit_sculpt/sharit_frame.hh"

#  include "../../editors/sharit/sharit_editor_canvas.hh"
#  include "BKE_context.hh"
#  include "BKE_image.hh"
#  include "BKE_screen.hh"
#  include "BLI_listbase_iterator.hh"
#  include "BLI_sharit_switch.hh" /* -=S=- */
#  include "BKE_sound.hh"
#  include "BKE_undo_system.hh"
#  include "bpy_capi_utils.hh"
#  include "DNA_screen_types.h"
#  include "DNA_space_types.h"
#  include "ED_screen.hh"
#  include "ED_sharit_frame.hh"
#  include "WM_types.hh"
#  include "WM_api.hh"
#  include "WM_ios_input_table.hh"

#  include "bpy_sharit_frame.hh"

extern "C" void GPU_ios_bench_take(double *r_gpu_ms, int *r_buffers);
extern "C" void GPU_ios_bench_wait_completed(double timeout_seconds);

extern "C" void GHOST_iosSharitFrameInputBegin();
/* SHARiT: the Joy-Con battery test (`GHOST_Switch2ControllerIOS.mm`). */
std::string GHOST_Switch2Controller_bench(const char *op,
                                          double value,
                                          const uint8_t *report,
                                          size_t length);
#  ifndef WITH_SHARIT_IPAD
/* -=S=-: the link recorder is the bench's (`sharit_dev_bench.mm`, bench builds only, F6); the
 * iPad app has neither it nor its two functions below. */
extern "C" void SHARIT_bench_open_url_record(bool on);
extern "C" void SHARIT_bench_open_url_recorded(void (*each)(const char *url, void *user),
                                               void *user);
#  endif

namespace blender {

bool BPY_sharit_frame_bench_get()
{
  return draw::sharit_frame::bench_get();
}

PyDoc_STRVAR(sharit_frame_bench_doc,
             ".. function:: bench(on)\n"
             "\n"
             "   Bench mode on or off (SHARiT's frame then renders offscreen, without waiting for "
             "the display).\n");
static PyObject *sharit_frame_bench(PyObject * /*self*/, PyObject *arg)
{
  const int on = PyObject_IsTrue(arg);
  if (on == -1) {
    return nullptr;
  }
  draw::sharit_frame::bench_set(on != 0);
  Py_RETURN_NONE;
}

extern "C" void GHOST_iosLatencyProbe(bool on, char *r_text, int size);

namespace draw {
void DRW_cache_grease_pencil_stroke_split_debug(const bool *enable, int r_builds[3]);
}

PyDoc_STRVAR(sharit_frame_gpencil_stroke_split_doc,
             R"(.. function:: gpencil_stroke_split(on=None)

   While the Grease Pencil draw tool's stroke grows, the buffers of everything else are kept and
   only the stroke's own are built for each sample. Given a bool, turns that on or off (off: the
   whole object's buffers for each sample, as Blender does).

   :return: How many times each was built since the app started: the whole object's buffers,
      the kept ones, the stroke's own.
   :rtype: tuple[int, int, int]
)");
static PyObject *sharit_frame_gpencil_stroke_split(PyObject * /*self*/, PyObject *args)
{
  PyObject *on = Py_None;
  if (!PyArg_ParseTuple(args, "|O:gpencil_stroke_split", &on)) {
    return nullptr;
  }
  int builds[3] = {0, 0, 0};
  if (on == Py_None) {
    draw::DRW_cache_grease_pencil_stroke_split_debug(nullptr, builds);
  }
  else {
    const bool enable = PyObject_IsTrue(on) == 1;
    draw::DRW_cache_grease_pencil_stroke_split_debug(&enable, builds);
  }
  return Py_BuildValue("(iii)", builds[0], builds[1], builds[2]);
}

/* -=S=- (gp rebuild, 12-10): the speed paths' switches (`BLI_sharit_switch.hh`). */
PyDoc_STRVAR(sharit_frame_gp_switch_doc,
             R"(.. function:: gp_switch(name, value=...)

   A -=S=- speed path's switch (``BLI_sharit_switch.hh``). ``gp_switch(name)`` reads it;
   ``gp_switch(name, True / False)`` sets it; ``gp_switch(name, None)`` gives it back to its
   call site's default.

   :return: The switch as it was before the call: True or False when set, None at its default.
   :rtype: bool or None
)");
static PyObject *sharit_frame_gp_switch(PyObject * /*self*/, PyObject *args)
{
  const char *name = nullptr;
  PyObject *value = nullptr;
  if (!PyArg_ParseTuple(args, "s|O:gp_switch", &name, &value)) {
    return nullptr;
  }
  if (name[0] == '\0') {
    PyErr_SetString(PyExc_ValueError, "gp_switch: empty name");
    return nullptr;
  }
  int set = -1;
  if (value != nullptr && value != Py_None) {
    set = PyObject_IsTrue(value);
    if (set == -1) {
      return nullptr;
    }
  }
  const int was = ::sharit::switch_get(name);
  if (value != nullptr) {
    ::sharit::switch_set(name, set);
  }
  if (was < 0) {
    Py_RETURN_NONE;
  }
  return PyBool_FromLong(was);
}

PyDoc_STRVAR(sharit_frame_gp_counters_doc,
             R"(.. function:: gp_counters(prefix="", reset=False)

   What the -=S=- speed paths counted and noted (``sharit::counter_add``, ``sharit::note_set``,
   ``BLI_sharit_switch.hh``), for every name starting with ``prefix``; ``reset`` clears them.

   :return: {name: count (int) or note (str)}
   :rtype: dict
)");
static PyObject *sharit_frame_gp_counters(PyObject * /*self*/, PyObject *args, PyObject *kwds)
{
  const char *prefix = "";
  int reset = 0;
  static const char *kwlist[] = {"prefix", "reset", nullptr};
  if (!PyArg_ParseTupleAndKeywords(
          args, kwds, "|sp:gp_counters", const_cast<char **>(kwlist), &prefix, &reset))
  {
    return nullptr;
  }
  PyObject *dict = PyDict_New();
  ::sharit::counters_visit(
      prefix,
      reset != 0,
      [&](const char *name, const long long count) {
        PyObject *value = PyLong_FromLongLong(count);
        PyDict_SetItemString(dict, name, value);
        Py_DECREF(value);
      },
      [&](const char *name, const char *text) {
        PyObject *value = PyUnicode_DecodeUTF8(text, Py_ssize_t(strlen(text)), "replace");
        PyDict_SetItemString(dict, name, value);
        Py_DECREF(value);
      });
  return dict;
}

PyDoc_STRVAR(sharit_frame_gp_counter_add_doc,
             R"(.. function:: gp_counter_add(name, n=1, note=None)

   For a test of ``gp_counters``: counts ``n`` under ``name`` as a speed path would
   (``sharit::counter_add``), or with ``note`` keeps that text under ``name``
   (``sharit::note_set``).
)");
static PyObject *sharit_frame_gp_counter_add(PyObject * /*self*/, PyObject *args)
{
  const char *name = nullptr, *note = nullptr;
  long long n = 1;
  if (!PyArg_ParseTuple(args, "s|Lz:gp_counter_add", &name, &n, &note)) {
    return nullptr;
  }
  if (note != nullptr) {
    ::sharit::note_set(name, note);
  }
  else {
    ::sharit::counter_add(name, n);
  }
  Py_RETURN_NONE;
}

PyDoc_STRVAR(sharit_frame_latency_doc,
             ".. function:: latency(on)\n"
             "\n"
             "   Measure the Apple Pencil's way to the screen, in any build. ``True`` starts;\n"
             "   ``False`` ends and returns what was measured since: from a Pencil sample to the\n"
             "   frame showing it (p50, p95, max, count), and its parts: the sample to UIKit's\n"
             "   delivery, delivery to the step that used it (a sculpt dab, a Grease Pencil\n"
             "   point), the step to its frame handed over (the redraw), handed over to the\n"
             "   screen (the present).\n"
             "\n"
             "   :rtype: str or None\n");
static PyObject *sharit_frame_latency(PyObject * /*self*/, PyObject *arg)
{
  const int on = PyObject_IsTrue(arg);
  if (on == -1) {
    return nullptr;
  }
  if (on) {
    GHOST_iosLatencyProbe(true, nullptr, 0);
    Py_RETURN_NONE;
  }
  char text[4096] = "";
  GHOST_iosLatencyProbe(false, text, sizeof(text));
  return PyUnicode_FromString(text);
}

PyDoc_STRVAR(sharit_frame_finish_doc,
             ".. function:: finish()\n"
             "\n"
             "   Wait until the GPU has finished everything committed so far.\n"
             "\n"
             "   :return: path, fallback, gpu_ms, wait_ms, buffers, engine_frames, msaa, kept\n"
             "      (frames shown from the kept image, their scene not drawn again) and partial\n"
             "      (frames that drew only a rectangle of the scene) since the previous call.\n"
             "   :rtype: dict\n");
static PyObject *sharit_frame_finish(PyObject * /*self*/, PyObject * /*args*/)
{
  if (GPU_context_active_get() == nullptr) {
    PyErr_SetString(PyExc_RuntimeError, "_sharit_frame.finish(): no active GPU context");
    return nullptr;
  }
  const auto start = std::chrono::steady_clock::now();
  GPU_flush();
  GPU_finish();
  /* The completion handlers that record the GPU times run just after the wait returns. */
  GPU_ios_bench_wait_completed(0.05);
  const double wait_ms =
      std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();

  double gpu_ms = 0.0;
  int buffers = 0;
  GPU_ios_bench_take(&gpu_ms, &buffers);

  const bool sharit = draw::sharit_frame::last_frame_sharit();
  return Py_BuildValue("{s:s,s:s,s:d,s:d,s:i,s:i,s:i,s:i,s:i}",
                       "path",
                       sharit ? "sharit" : "blender",
                       "fallback",
                       draw::sharit_frame::last_frame_reason(),
                       "gpu_ms",
                       gpu_ms,
                       "wait_ms",
                       wait_ms,
                       "buffers",
                       buffers,
                       "engine_frames",
                       draw::sharit_frame::engine_frames_take(),
                       "msaa",
                       draw::sharit_frame::engine_msaa_take(),
                       "kept",
                       draw::sharit_frame::kept_frames_take(),
                       "partial",
                       draw::sharit_frame::partial_frames_take());
}

PyDoc_STRVAR(sharit_frame_input_begin_doc,
             ".. function:: input_begin()\n"
             "\n"
             "   What a touch-down or the Pencil starting to hover tells SHARiT's frame (tests of "
             "the wake frame).\n");
static PyObject *sharit_frame_input_begin(PyObject * /*self*/, PyObject * /*args*/)
{
  GHOST_iosSharitFrameInputBegin();
  Py_RETURN_NONE;
}

PyDoc_STRVAR(sharit_frame_region_frame_doc,
             ".. function:: region_frame(region_pointer)\n"
             "\n"
             "   (epoch, last_sharit) for a region (``region.as_pointer()``): the numbers Blender's "
             "readers of the viewport's depth ask SHARiT's frame (tests).\n");
static PyObject *sharit_frame_region_frame(PyObject * /*self*/, PyObject *arg)
{
  const unsigned long long pointer = PyLong_AsUnsignedLongLong(arg);
  if (PyErr_Occurred()) {
    return nullptr;
  }
  const ARegion *region = reinterpret_cast<const ARegion *>(uintptr_t(pointer));
  return Py_BuildValue("(KO)",
                       (unsigned long long)draw::sharit_frame::region_frame_epoch(region),
                       draw::sharit_frame::region_last_frame_sharit(region) ? Py_True : Py_False);
}

PyDoc_STRVAR(sharit_frame_canvas_drag_doc,
             ".. function:: canvas_drag(region_pointer, x0, y0, x1, y1, steps=8, keep_held=False)\n"
             "\n"
             "   A one-finger drag on a native editor canvas (Touch), routed as a real one (tests; "
             "scripts can't make UIKit gestures). False without a native canvas on the region.\n");
static PyObject *sharit_frame_canvas_drag(PyObject * /*self*/, PyObject *args)
{
  unsigned long long pointer;
  float x0, y0, x1, y1;
  int steps = 8, keep_held = 0;
  if (!PyArg_ParseTuple(args, "Kffff|ip", &pointer, &x0, &y0, &x1, &y1, &steps, &keep_held)) {
    return nullptr;
  }
  ARegion *region = reinterpret_cast<ARegion *>(uintptr_t(pointer));
  return PyBool_FromLong(ed::sharit::canvas::dev_drag(
      *region, float2(x0, y0), float2(x1, y1), steps, keep_held != 0));
}

PyDoc_STRVAR(sharit_frame_canvas_text_doc,
             ".. function:: canvas_text(region_pointer)\n"
             "\n"
             "   The text of a native editor canvas's overlay labels (readouts), joined by "
             "newlines (tests).\n");
static PyObject *sharit_frame_canvas_text(PyObject * /*self*/, PyObject *arg)
{
  const unsigned long long pointer = PyLong_AsUnsignedLongLong(arg);
  if (PyErr_Occurred()) {
    return nullptr;
  }
  ARegion *region = reinterpret_cast<ARegion *>(uintptr_t(pointer));
  const std::string text = ed::sharit::canvas::dev_overlay_text(*region);
  return PyUnicode_FromString(text.c_str());
}

PyDoc_STRVAR(sharit_frame_canvas_layout_doc,
             ".. function:: canvas_layout(region_pointer)\n"
             "\n"
             "   A native editor canvas's own native views against the Touch layout's that show: "
             "how many overlap, the nearest pair, each view's frame, the frame strip's track "
             "(tests).\n");
static PyObject *sharit_frame_canvas_layout(PyObject * /*self*/, PyObject *arg)
{
  const unsigned long long pointer = PyLong_AsUnsignedLongLong(arg);
  if (PyErr_Occurred()) {
    return nullptr;
  }
  ARegion *region = reinterpret_cast<ARegion *>(uintptr_t(pointer));
  const std::string text = ed::sharit::canvas::dev_layout_text(*region);
  return PyUnicode_FromString(text.c_str());
}

PyDoc_STRVAR(sharit_frame_canvas_long_press_doc,
             ".. function:: canvas_long_press(region_pointer, x, y)\n"
             "\n"
             "   A one-finger long press on a native editor canvas, routed as a real one (tests): "
             "'client', 'menu <name>', 'none' or 'no canvas'.\n");
static PyObject *sharit_frame_canvas_long_press(PyObject * /*self*/, PyObject *args)
{
  unsigned long long pointer;
  float x, y;
  if (!PyArg_ParseTuple(args, "Kff", &pointer, &x, &y)) {
    return nullptr;
  }
  ARegion *region = reinterpret_cast<ARegion *>(uintptr_t(pointer));
  const std::string said = ed::sharit::canvas::dev_long_press(*region, float2(x, y));
  return PyUnicode_FromString(said.c_str());
}

PyDoc_STRVAR(sharit_frame_image_pass_set_doc,
             ".. function:: image_pass_set(area_pointer, layer, index)\n"
             "\n"
             "   Sets the layer and pass an Image Editor's image user shows (its layer and pass menus' "
             "indices: a render result's layer 0 is the composite, its view layers from 1) and redraws the "
             "area (tests: ImageUser.multilayer_pass is read-only). False when the area is no Image "
             "Editor.\n");
static PyObject *sharit_frame_image_pass_set(PyObject * /*self*/, PyObject *args)
{
  unsigned long long pointer;
  int layer, index;
  if (!PyArg_ParseTuple(args, "Kii", &pointer, &layer, &index)) {
    return nullptr;
  }
  ScrArea *area = reinterpret_cast<ScrArea *>(uintptr_t(pointer));
  if (area == nullptr || area->spacetype != SPACE_IMAGE || layer < 0 || index < 0) {
    Py_RETURN_FALSE;
  }
  SpaceImage *sima = reinterpret_cast<SpaceImage *>(area->spacedata.first());
  /* As Blender's layer and pass menus (`image_multi_cb`, image_buttons.cc): the render result from
   * the scene (a render's is not `image->rr`), the layer and pass, then the buffer's index from that
   * result. (A render's pass shows only on a view layer: on layer 0, the composite, Blender shows
   * the combined picture whatever the pass; `image_get_render_result`.) */
  bContext *C = BPY_context_get();
  Scene *scene = C ? CTX_data_scene(C) : nullptr;
  if (scene == nullptr || sima->image == nullptr) {
    Py_RETURN_FALSE;
  }
  sima->iuser.layer = short(layer);
  sima->iuser.pass = short(index);
  RenderResult *rr = BKE_image_acquire_renderresult(scene, sima->image);
  BKE_image_multilayer_index(rr, &sima->iuser);
  BKE_image_release_renderresult(scene, sima->image, rr);
  ED_area_tag_redraw(area);
  Py_RETURN_TRUE;
}

PyDoc_STRVAR(sharit_frame_canvas_accessibility_doc,
             ".. function:: canvas_accessibility(region_pointer)\n"
             "\n"
             "   VoiceOver's elements of a native editor canvas, one line each: "
             "'label | value | x y w h' (the view's points) (tests).\n");
static PyObject *sharit_frame_canvas_accessibility(PyObject * /*self*/, PyObject *arg)
{
  const unsigned long long pointer = PyLong_AsUnsignedLongLong(arg);
  if (PyErr_Occurred()) {
    return nullptr;
  }
  ARegion *region = reinterpret_cast<ARegion *>(uintptr_t(pointer));
  const std::string text = ed::sharit::canvas::dev_accessibility_text(*region);
  return PyUnicode_FromString(text.c_str());
}

PyDoc_STRVAR(sharit_frame_canvas_release_doc,
             ".. function:: canvas_release(region_pointer, cancel=False)\n"
             "\n"
             "   Ends a drag handed to Blender and held (canvas_drag with keep_held): its release, "
             "or a cancel, which releases all the same (tests). False when none was held.\n");
static PyObject *sharit_frame_canvas_release(PyObject * /*self*/, PyObject *args)
{
  unsigned long long pointer;
  int cancel = 0;
  if (!PyArg_ParseTuple(args, "K|p", &pointer, &cancel)) {
    return nullptr;
  }
  ARegion *region = reinterpret_cast<ARegion *>(uintptr_t(pointer));
  return PyBool_FromLong(ed::sharit::canvas::dev_forward_release(*region, cancel != 0));
}

PyDoc_STRVAR(sharit_frame_canvas_tap_doc,
             ".. function:: canvas_tap(region_pointer, x, y, modifiers=0)\n"
             "\n"
             "   A one-finger tap on a native editor canvas (tests). True when it was handed to "
             "Blender's own tools.\n");
static PyObject *sharit_frame_canvas_tap(PyObject * /*self*/, PyObject *args)
{
  unsigned long long pointer;
  float x, y;
  int modifiers = 0;
  if (!PyArg_ParseTuple(args, "Kff|i", &pointer, &x, &y, &modifiers)) {
    return nullptr;
  }
  ARegion *region = reinterpret_cast<ARegion *>(uintptr_t(pointer));
  return PyBool_FromLong(ed::sharit::canvas::dev_tap(*region, float2(x, y), modifiers));
}

PyDoc_STRVAR(sharit_frame_canvas_state_doc,
             ".. function:: canvas_state(region_pointer)\n"
             "\n"
             "   'none', 'shown', or 'aside' (the canvas steps aside for one of Blender's popups "
             "and Blender draws the region) (tests).\n");
static PyObject *sharit_frame_canvas_state(PyObject * /*self*/, PyObject *arg)
{
  const unsigned long long pointer = PyLong_AsUnsignedLongLong(arg);
  if (PyErr_Occurred()) {
    return nullptr;
  }
  ARegion *region = reinterpret_cast<ARegion *>(uintptr_t(pointer));
  return PyUnicode_FromString(ed::sharit::canvas::dev_canvas_state(*region).c_str());
}

PyDoc_STRVAR(sharit_frame_native_regions_doc,
             ".. function:: native_regions()\n"
             "\n"
             "   (regions registered as shown natively, how many of them no longer exist) "
             "(tests).\n");
static PyObject *sharit_frame_native_regions(PyObject * /*self*/, PyObject * /*args*/)
{
  int regions = 0, gone = 0;
  ed::sharit::frame_native_regions_count(&regions, &gone);
  return Py_BuildValue("(ii)", regions, gone);
}

PyDoc_STRVAR(sharit_frame_canvas_info_doc,
             ".. function:: canvas_info(region_pointer)\n"
             "\n"
             "   The canvas's drawable size, view and layer scale, frames wrapped and presented, "
             "its last drawable texture and the wrapper cache (made or found, the same texture), "
             "the last present's command buffer status; 'none' without a canvas (tests).\n");
static PyObject *sharit_frame_canvas_info(PyObject * /*self*/, PyObject *arg)
{
  const unsigned long long pointer = PyLong_AsUnsignedLongLong(arg);
  if (PyErr_Occurred()) {
    return nullptr;
  }
  ARegion *region = reinterpret_cast<ARegion *>(uintptr_t(pointer));
  return PyUnicode_FromString(ed::sharit::canvas::dev_canvas_info(*region).c_str());
}

PyDoc_STRVAR(sharit_frame_canvas_type_doc,
             ".. function:: canvas_type(region_pointer, identifier, text)\n"
             "\n"
             "   Types \\a text into the canvas's native text field with that accessibility identifier "
             "(its change events sent, as typing would); False without one (tests).\n");
static PyObject *sharit_frame_canvas_type(PyObject * /*self*/, PyObject *args)
{
  unsigned long long pointer;
  const char *ident, *text;
  if (!PyArg_ParseTuple(args, "Kss", &pointer, &ident, &text)) {
    return nullptr;
  }
  ARegion *region = reinterpret_cast<ARegion *>(uintptr_t(pointer));
  return PyBool_FromLong(ed::sharit::canvas::dev_type(*region, ident, text));
}

/* The CoreAudio device's audio session (Audaspace, iOS); absent in a build without it. */
extern "C" int AUD_coreaudio_ios_session_activations() __attribute__((weak_import));
extern "C" bool AUD_coreaudio_ios_session_is_active() __attribute__((weak_import));
#  ifndef WITH_SHARIT_IPAD
extern "C" void AUD_coreaudio_ios_bench_post(int what, int value) __attribute__((weak_import));
#  endif

PyDoc_STRVAR(sharit_frame_sound_doc,
             ".. function:: sound(scene_eval_pointer, seconds)\n"
             "\n"
             "   -=S=- (tests): the evaluated scene's sound, from Blender's own state: "
             "{'device_open', 'playback', 'scrub' ('none', 'playing', 'paused', 'stopped'), "
             "'position' (seconds), 'peak' (each channel's peak of the scene's own mix over "
             "`seconds` from the current frame), 'session_activations' (how often the iPad's audio "
             "session was activated)}. Nothing is listened to.\n");
static PyObject *sharit_frame_sound(PyObject * /*self*/, PyObject *args)
{
  PyObject *pointer = nullptr;
  double seconds = 0.0;
  if (!PyArg_ParseTuple(args, "Od:sound", &pointer, &seconds)) {
    return nullptr;
  }
  Scene *scene = static_cast<Scene *>(PyLong_AsVoidPtr(pointer));
  if (scene == nullptr) {
    PyErr_SetString(PyExc_ValueError, "sound: no scene");
    return nullptr;
  }
  SoundBenchState state;
  BKE_sound_bench_state(scene, seconds, &state);
  static const char *names[] = {"none", "playing", "paused", "stopped"};
  PyObject *peak = PyList_New(state.channels);
  for (int c = 0; c < state.channels; c++) {
    PyList_SET_ITEM(peak, c, PyFloat_FromDouble(state.peak[c]));
  }
  const int activations = AUD_coreaudio_ios_session_activations ?
                              AUD_coreaudio_ios_session_activations() :
                              -1;
  const bool session_active = AUD_coreaudio_ios_session_is_active ?
                                  AUD_coreaudio_ios_session_is_active() :
                                  false;
  return Py_BuildValue("{s:O,s:s,s:s,s:d,s:N,s:i,s:O}",
                       "device_open",
                       state.device_open ? Py_True : Py_False,
                       "playback",
                       names[state.playback],
                       "scrub",
                       names[state.scrub],
                       "position",
                       state.position,
                       "peak",
                       peak,
                       "session_activations",
                       activations,
                       "session_active",
                       session_active ? Py_True : Py_False);
}

PyDoc_STRVAR(sharit_frame_sound_waveform_doc,
             ".. function:: sound_waveform(sound_pointer)\n"
             "\n"
             "   A sound's waveform as the Sequencer draws it (computed in the background the first "
             "time a strip shows it): {'samples': how many (250 a second), 'peak': the largest "
             "amplitude in it}, or None while there is none (tests).\n");
static PyObject *sharit_frame_sound_waveform(PyObject * /*self*/, PyObject *args)
{
  PyObject *pointer = nullptr;
  if (!PyArg_ParseTuple(args, "O:sound_waveform", &pointer)) {
    return nullptr;
  }
  const bSound *sound = static_cast<const bSound *>(PyLong_AsVoidPtr(pointer));
  if (sound == nullptr) {
    PyErr_SetString(PyExc_ValueError, "sound_waveform: no sound");
    return nullptr;
  }
  const blender::Vector<float> *waveform = blender::BKE_sound_runtime_get_waveform(sound);
  if (waveform == nullptr) {
    Py_RETURN_NONE;
  }
  /* Three values a sample: its minimum, maximum and RMS (`sound_read`). */
  float peak = 0.0f;
  for (const float v : *waveform) {
    peak = std::max(peak, std::abs(v));
  }
  return Py_BuildValue("{s:i,s:d}", "samples", int(waveform->size() / 3), "peak", double(peak));
}

#  ifndef WITH_SHARIT_IPAD
PyDoc_STRVAR(sharit_frame_audio_post_doc,
             ".. function:: audio_post(what, value)\n"
             "\n"
             "   Posts what the system would about the audio session, so the app's own observers "
             "act on it: 1 an interruption began, 2 it ended (value: should resume), 3 a route "
             "change (value: AVAudioSessionRouteChangeReason), 4 the audio services were reset, 5 "
             "the app entered the background, 6 it will enter the foreground (bench tests).\n");
static PyObject *sharit_frame_audio_post(PyObject * /*self*/, PyObject *args)
{
  int what = 0, value = 0;
  if (!PyArg_ParseTuple(args, "ii:audio_post", &what, &value)) {
    return nullptr;
  }
  if (AUD_coreaudio_ios_bench_post == nullptr) {
    PyErr_SetString(PyExc_RuntimeError, "audio_post: no CoreAudio device in this build");
    return nullptr;
  }
  AUD_coreaudio_ios_bench_post(what, value);
  Py_RETURN_NONE;
}
#  endif

PyDoc_STRVAR(sharit_frame_undo_steps_doc,
             ".. function:: undo_steps()\n"
             "\n"
             "   Blender's undo stack: (names oldest first, the active step's index), so a check undoes "
             "only into steps it pushed itself (tests).\n");
static PyObject *sharit_frame_undo_steps(PyObject * /*self*/, PyObject * /*args*/)
{
  bContext *C = BPY_context_get();
  wmWindowManager *wm = C ? CTX_wm_manager(C) : nullptr;
  UndoStack *ustack = (wm && wm->runtime) ? wm->runtime->undo_stack : nullptr;
  PyObject *names = PyList_New(0);
  int active = -1, i = 0;
  if (ustack) {
    for (UndoStep *us = ustack->steps.first(); us; us = us->next, i++) {
      PyObject *name = PyUnicode_FromString(us->name);
      PyList_Append(names, name);
      Py_DECREF(name);
      if (us == ustack->step_active) {
        active = i;
      }
    }
  }
  return Py_BuildValue("(Ni)", names, active);
}

PyDoc_STRVAR(sharit_frame_gizmo_at_doc,
             ".. function:: gizmo_at(x, y)\n"
             "\n"
             "   The gizmo group whose handle a pointer at window pixels (x, y) in the largest 3D "
             "view would take hold of, by Blender's own pick (with a finger's reach while one finger "
             "works and the last pointer was not the Apple Pencil): its idname, or None "
             "(-=S=- editors, 12-09; tests).\n");
/** The largest 3D View of the context's window, and its main region (tests). */
static ScrArea *largest_view3d(bContext *C, ARegion **r_region)
{
  wmWindow *win = C ? CTX_wm_window(C) : nullptr;
  bScreen *screen = win ? WM_window_get_active_screen(win) : nullptr;
  ScrArea *best = nullptr;
  if (screen) {
    for (ScrArea &area : screen->areabase) {
      if (area.spacetype == SPACE_VIEW3D &&
          (best == nullptr || area.winx * area.winy > best->winx * best->winy))
      {
        best = &area;
      }
    }
  }
  *r_region = best ? BKE_area_find_region_type(best, RGN_TYPE_WINDOW) : nullptr;
  return *r_region ? best : nullptr;
}

/** Blender's gizmo pick at window pixels (x, y) in the largest 3D View: the group, and the part. */
static const char *gizmo_pick(int x, int y, int *r_part)
{
  bContext *C = BPY_context_get();
  ARegion *region;
  ScrArea *area = largest_view3d(C, &region);
  if (area == nullptr) {
    return nullptr;
  }
  ScrArea *area_was = CTX_wm_area(C);
  ARegion *region_was = CTX_wm_region(C);
  CTX_wm_area_set(C, area);
  CTX_wm_region_set(C, region);
  const int mval[2] = {x - region->winrct.xmin, y - region->winrct.ymin};
  const char *group = WM_ios_gizmo_group_at(C, mval, r_part);
  CTX_wm_region_set(C, region_was);
  CTX_wm_area_set(C, area_was);
  return group;
}

static PyObject *sharit_frame_gizmo_at(PyObject * /*self*/, PyObject *args)
{
  int x, y;
  if (!PyArg_ParseTuple(args, "ii", &x, &y)) {
    return nullptr;
  }
  int part;
  const char *group = gizmo_pick(x, y, &part);
  if (group == nullptr) {
    Py_RETURN_NONE;
  }
  return PyUnicode_FromString(group);
}

PyDoc_STRVAR(sharit_frame_gizmo_part_at_doc,
             ".. function:: gizmo_part_at(x, y)\n"
             "\n"
             "   As gizmo_at, with the part taken: (idname, part), or None (-=S=- editors, 12-09; "
             "tests).\n");
static PyObject *sharit_frame_gizmo_part_at(PyObject * /*self*/, PyObject *args)
{
  int x, y;
  if (!PyArg_ParseTuple(args, "ii", &x, &y)) {
    return nullptr;
  }
  int part;
  const char *group = gizmo_pick(x, y, &part);
  if (group == nullptr) {
    Py_RETURN_NONE;
  }
  return Py_BuildValue("(si)", group, part);
}

static void navigate_gizmo_append(void *user_data, const char *op, float x, float y, float r)
{
  PyObject *list = static_cast<PyObject *>(user_data);
  PyObject *item = Py_BuildValue("(sfff)", op, x, y, r);
  PyList_Append(list, item);
  Py_DECREF(item);
}

PyDoc_STRVAR(sharit_frame_navigate_gizmos_doc,
             ".. function:: navigate_gizmos()\n"
             "\n"
             "   The shown handles of the navigation gizmo of the largest 3D View: a list of (its "
             "operator's idname, x, y, radius) in window pixels (-=S=- editors, 12-09; tests).\n");
static PyObject *sharit_frame_navigate_gizmos(PyObject * /*self*/, PyObject * /*args*/)
{
  bContext *C = BPY_context_get();
  ARegion *region;
  PyObject *list = PyList_New(0);
  if (largest_view3d(C, &region) == nullptr) {
    return list;
  }
  PyObject *local = PyList_New(0);
  WM_ios_navigate_gizmos(region, navigate_gizmo_append, local);
  for (Py_ssize_t i = 0; i < PyList_GET_SIZE(local); i++) {
    const char *op;
    float x, y, r;
    if (PyArg_ParseTuple(PyList_GET_ITEM(local, i), "sfff", &op, &x, &y, &r)) {
      PyObject *item = Py_BuildValue(
          "(sfff)", op, x + float(region->winrct.xmin), y + float(region->winrct.ymin), r);
      PyList_Append(list, item);
      Py_DECREF(item);
    }
  }
  Py_DECREF(local);
  return list;
}

PyDoc_STRVAR(sharit_frame_gizmo_finger_reach_doc,
             ".. function:: gizmo_finger_reach()\n"
             "\n"
             "   A finger's reach for a 3D view's handle now, in window pixels (0: none, as for the "
             "Apple Pencil or in Pencil mode) (-=S=- editors, 12-09; tests).\n");
static PyObject *sharit_frame_gizmo_finger_reach(PyObject * /*self*/, PyObject * /*args*/)
{
  bContext *C = BPY_context_get();
  return PyLong_FromLong(C ? WM_ios_gizmo_finger_reach_px(CTX_wm_window(C)) : 0);
}

PyDoc_STRVAR(sharit_frame_drag_start_test_doc,
             ".. function:: drag_start_test(kind)\n"
             "\n"
             "   Starts a Blender drag as a Blender-drawn button does: 'id' (the active object) or 'paths' "
             "(two file paths) (tests).\n");
static PyObject *sharit_frame_drag_start_test(PyObject * /*self*/, PyObject *arg)
{
  const char *kind = PyUnicode_AsUTF8(arg);
  if (kind == nullptr) {
    return nullptr;
  }
  bContext *C = BPY_context_get();
  return PyBool_FromLong(C && ed::sharit::dev_drag_start(C, kind));
}
PyDoc_STRVAR(sharit_frame_drag_move_test_doc,
             ".. function:: drag_move_test(x, y)\n"
             "\n"
             "   Moves Blender's cursor to window pixels (x, y) without a press (tests).\n");
static PyObject *sharit_frame_drag_move_test(PyObject * /*self*/, PyObject *args)
{
  float x, y;
  if (!PyArg_ParseTuple(args, "ff", &x, &y)) {
    return nullptr;
  }
  return PyBool_FromLong(ed::sharit::dev_drag_move(x, y));
}
PyDoc_STRVAR(sharit_frame_drag_cancel_test_doc,
             ".. function:: drag_cancel_test()\n"
             "\n"
             "   Cancels Blender's drags, nothing dropped (tests).\n");
static PyObject *sharit_frame_drag_cancel_test(PyObject * /*self*/, PyObject * /*args*/)
{
  bContext *C = BPY_context_get();
  return PyBool_FromLong(C && ed::sharit::dev_drag_cancel(C));
}
PyDoc_STRVAR(sharit_frame_drag_feedback_state_doc,
             ".. function:: drag_feedback_state()\n"
             "\n"
             "   What the native drag feedback shows, or 'no drag feedback' (tests).\n");
static PyObject *sharit_frame_drag_feedback_state(PyObject * /*self*/, PyObject * /*args*/)
{
  return PyUnicode_FromString(ed::sharit::dev_drag_feedback_state().c_str());
}

#  ifndef WITH_SHARIT_IPAD
PyDoc_STRVAR(sharit_frame_open_url_record_doc,
             ".. function:: open_url_record(on)\n"
             "\n"
             "   For a test: while on, ``UIApplication``'s ``openURL:options:completionHandler:`` "
             "records the link instead of opening it (the app is never left). Turning it on "
             "clears what was recorded.\n");
static PyObject *sharit_frame_open_url_record(PyObject * /*self*/, PyObject *arg)
{
  const int on = PyObject_IsTrue(arg);
  if (on == -1) {
    return nullptr;
  }
  SHARIT_bench_open_url_record(on != 0);
  Py_RETURN_NONE;
}

PyDoc_STRVAR(sharit_frame_open_url_recorded_doc,
             ".. function:: open_url_recorded()\n"
             "\n"
             "   The links given to ``openURL`` since the recorder was turned on.\n"
             "   :rtype: list of str\n");
static PyObject *sharit_frame_open_url_recorded(PyObject * /*self*/, PyObject * /*args*/)
{
  PyObject *list = PyList_New(0);
  SHARIT_bench_open_url_recorded(
      [](const char *url, void *user) {
        PyObject *item = PyUnicode_FromString(url);
        PyList_Append(static_cast<PyObject *>(user), item);
        Py_DECREF(item);
      },
      list);
  return list;
}
#  endif

PyDoc_STRVAR(sharit_frame_switch2_bench_doc,
             ".. function:: switch2_bench(op, value=0.0, report=None)\n"
             "\n"
             "   For a test: drive the Switch 2 driver's battery sampler through a stand-in link "
             "(ops ``link`` with a product ID, ``unlink``, ``want``, ``tick`` with seconds, "
             "``input`` / ``status`` with a report's bytes, ``background``, ``foreground``, "
             "``terminate``, ``read``). Does nothing while a real controller is connected.\n"
             "\n"
             "   :return: ``{\"mode\", \"switches\" (asked for since the last call), "
             "\"power_info\", \"lost\"}``\n");
static PyObject *sharit_frame_switch2_bench(PyObject * /*self*/, PyObject *args)
{
  const char *op = nullptr;
  double value = 0.0;
  PyObject *report = Py_None;
  if (!PyArg_ParseTuple(args, "s|dO", &op, &value, &report)) {
    return nullptr;
  }
  if (report != Py_None && !PyBytes_Check(report)) {
    PyErr_SetString(PyExc_TypeError, "switch2_bench: report must be bytes or None");
    return nullptr;
  }
  const std::string out = GHOST_Switch2Controller_bench(
      op,
      value,
      report == Py_None ? nullptr : reinterpret_cast<const uint8_t *>(PyBytes_AS_STRING(report)),
      report == Py_None ? 0 : size_t(PyBytes_GET_SIZE(report)));
  /* "<mode>|<switches>|<power info>|<lost>" */
  std::string parts[4];
  size_t start = 0;
  for (int i = 0; i < 4; i++) {
    const size_t bar = i < 3 ? out.find('|', start) : std::string::npos;
    parts[i] = out.substr(start, bar == std::string::npos ? std::string::npos : bar - start);
    start = bar == std::string::npos ? out.size() : bar + 1;
  }
  return Py_BuildValue("{s:s,s:s,s:i,s:O}",
                       "mode",
                       parts[0].c_str(),
                       "switches",
                       parts[1].c_str(),
                       "power_info",
                       parts[2].empty() ? -1 : std::atoi(parts[2].c_str()),
                       "lost",
                       parts[3] == "1" ? Py_True : Py_False);
}

#  ifdef WITH_SHARIT_APPLE_PAY_BENCH
/* SHARiT: the Apple Pay tests' stand-ins (`sharit_apple_pay.mm`; bench builds only). */
extern "C" void SHARIT_apple_pay_bench_override(int can_pay,
                                                const char *merchant,
                                                const char *server,
                                                const char *payee);
extern "C" const char *SHARIT_apple_pay_bench_request(int cents);
extern "C" const char *SHARIT_apple_pay_bench_sheet();
extern "C" void SHARIT_apple_pay_bench_authorize(int cents);
extern "C" int SHARIT_apple_pay_bench_answer();

PyDoc_STRVAR(sharit_frame_apple_pay_stand_in_doc,
             ".. function:: apple_pay_stand_in(can_pay, merchant_id, server_url, payee=None)\n"
             "\n"
             "   For a test: ``can_pay`` -1 asks PassKit's ``canMakePayments``, 0 or 1 answers "
             "for it; ``merchant_id``/``server_url``/``payee`` stand in for the config's values "
             "(``merchant_id`` None: the config's own; ``payee`` None with it set: empty).\n");
static PyObject *sharit_frame_apple_pay_stand_in(PyObject * /*self*/, PyObject *args)
{
  int can_pay;
  const char *merchant = nullptr, *server = nullptr, *payee = nullptr;
  if (!PyArg_ParseTuple(args, "izz|z", &can_pay, &merchant, &server, &payee)) {
    return nullptr;
  }
  SHARIT_apple_pay_bench_override(can_pay, merchant, server, payee);
  Py_RETURN_NONE;
}

PyDoc_STRVAR(sharit_frame_apple_pay_request_doc,
             ".. function:: apple_pay_request(cents)\n"
             "\n"
             "   The PassKit payment request for a donation of ``cents``, as JSON.\n");
static PyObject *sharit_frame_apple_pay_request(PyObject * /*self*/, PyObject *arg)
{
  const long cents = PyLong_AsLong(arg);
  if (cents == -1 && PyErr_Occurred()) {
    return nullptr;
  }
  return PyUnicode_FromString(SHARIT_apple_pay_bench_request(int(cents)));
}

PyDoc_STRVAR(sharit_frame_apple_pay_sheet_doc,
             ".. function:: apple_pay_sheet()\n"
             "\n"
             "   The Apple Pay sheet as shown, as JSON.\n");
static PyObject *sharit_frame_apple_pay_sheet(PyObject * /*self*/, PyObject * /*args*/)
{
  return PyUnicode_FromString(SHARIT_apple_pay_bench_sheet());
}

PyDoc_STRVAR(sharit_frame_apple_pay_authorize_doc,
             ".. function:: apple_pay_authorize(cents)\n"
             "\n"
             "   The authorization step with a stand-in payment (posted to the server as a real "
             "one); ``apple_pay_answer()`` then gives the sheet's result.\n");
static PyObject *sharit_frame_apple_pay_authorize(PyObject * /*self*/, PyObject *arg)
{
  const long cents = PyLong_AsLong(arg);
  if (cents == -1 && PyErr_Occurred()) {
    return nullptr;
  }
  SHARIT_apple_pay_bench_authorize(int(cents));
  Py_RETURN_NONE;
}

PyDoc_STRVAR(sharit_frame_apple_pay_answer_doc,
             ".. function:: apple_pay_answer()\n"
             "\n"
             "   None while the server has not answered, else whether the sheet shows success.\n");
static PyObject *sharit_frame_apple_pay_answer(PyObject * /*self*/, PyObject * /*args*/)
{
  const int answer = SHARIT_apple_pay_bench_answer();
  if (answer < 0) {
    Py_RETURN_NONE;
  }
  return PyBool_FromLong(answer);
}
#  endif

}  // namespace blender
namespace blender::ed::sharit {
std::string popups_dev_key_probe(const std::string &op);
/* A weak stand-in: this binding and interface's sheet function (`sharit_preferences.mm`, which
 * replaces it when linked) may land in either order; until then the binding answers False and the
 * callers open Blender's window as before. */
__attribute__((weak)) bool preferences_sheet_show_current()
{
  return false;
}
}
namespace blender {

/* -=S=- (audio, 12-08, with interface): the operators that show Preferences at a section or an
 * add-on (`preferences.addon_show`, `extensions.package_asset_library_show`,
 * `extensions.userpref_show_package`, `extensions.userpref_show_online`) opened Blender's own
 * Preferences window over the native sheet, as `screen.userpref_show` does; through
 * `sharit_addons.preferences_show_native` they show the native sheet at Blender's current section
 * instead (`preferences_sheet_show_current`, `sharit_preferences.mm`). */
PyDoc_STRVAR(sharit_frame_preferences_show_doc,
             ".. function:: preferences_show()\n"
             "\n"
             "   The native Preferences sheet at Blender's current section "
             "(``Preferences.active_section``): shown, or switched to it when it is up. False "
             "when that section isn't native or the sheet can't show (the caller then opens "
             "Blender's own Preferences, as before). Run from Blender's main loop.\n");
static PyObject *sharit_frame_preferences_show(PyObject * /*self*/, PyObject * /*args*/)
{
  return PyBool_FromLong(ed::sharit::preferences_sheet_show_current());
}

PyDoc_STRVAR(sharit_frame_popups_key_probe_doc,
             ".. function:: popups_key_probe(op)\n"
             "\n"
             "   For a test: a native popup's key kept across its close (``remember``, "
             "``cancel``, ``pick_remembered:<label>``, ``state``).\n");
static PyObject *sharit_frame_popups_key_probe(PyObject * /*self*/, PyObject *arg)
{
  const char *op = PyUnicode_AsUTF8(arg);
  if (op == nullptr) {
    return nullptr;
  }
  return PyUnicode_FromString(ed::sharit::popups_dev_key_probe(op).c_str());
}

static PyMethodDef sharit_frame_methods[] = {
    {"popups_key_probe", sharit_frame_popups_key_probe, METH_O, sharit_frame_popups_key_probe_doc},
    {"preferences_show", sharit_frame_preferences_show, METH_NOARGS, sharit_frame_preferences_show_doc},
#  ifdef WITH_SHARIT_APPLE_PAY_BENCH
    {"apple_pay_stand_in", sharit_frame_apple_pay_stand_in, METH_VARARGS, sharit_frame_apple_pay_stand_in_doc},
    {"apple_pay_request", sharit_frame_apple_pay_request, METH_O, sharit_frame_apple_pay_request_doc},
    {"apple_pay_sheet", sharit_frame_apple_pay_sheet, METH_NOARGS, sharit_frame_apple_pay_sheet_doc},
    {"apple_pay_authorize", sharit_frame_apple_pay_authorize, METH_O, sharit_frame_apple_pay_authorize_doc},
    {"apple_pay_answer", sharit_frame_apple_pay_answer, METH_NOARGS, sharit_frame_apple_pay_answer_doc},
#  endif
    {"switch2_bench", sharit_frame_switch2_bench, METH_VARARGS, sharit_frame_switch2_bench_doc},
#  ifndef WITH_SHARIT_IPAD
    {"open_url_record", sharit_frame_open_url_record, METH_O, sharit_frame_open_url_record_doc},
    {"open_url_recorded", sharit_frame_open_url_recorded, METH_NOARGS, sharit_frame_open_url_recorded_doc},
#  endif
    {"gizmo_at", sharit_frame_gizmo_at, METH_VARARGS, sharit_frame_gizmo_at_doc},
    {"gizmo_part_at", sharit_frame_gizmo_part_at, METH_VARARGS, sharit_frame_gizmo_part_at_doc},
    {"navigate_gizmos",
     sharit_frame_navigate_gizmos,
     METH_NOARGS,
     sharit_frame_navigate_gizmos_doc},
    {"gizmo_finger_reach",
     sharit_frame_gizmo_finger_reach,
     METH_NOARGS,
     sharit_frame_gizmo_finger_reach_doc},
    {"drag_start_test", sharit_frame_drag_start_test, METH_O, sharit_frame_drag_start_test_doc},
    {"drag_move_test", sharit_frame_drag_move_test, METH_VARARGS, sharit_frame_drag_move_test_doc},
    {"drag_cancel_test", sharit_frame_drag_cancel_test, METH_NOARGS, sharit_frame_drag_cancel_test_doc},
    {"drag_feedback_state", sharit_frame_drag_feedback_state, METH_NOARGS, sharit_frame_drag_feedback_state_doc},
    {"undo_steps", sharit_frame_undo_steps, METH_NOARGS, sharit_frame_undo_steps_doc},
    {"sound", sharit_frame_sound, METH_VARARGS, sharit_frame_sound_doc},
    {"sound_waveform", sharit_frame_sound_waveform, METH_VARARGS, sharit_frame_sound_waveform_doc},
#  ifndef WITH_SHARIT_IPAD
    {"audio_post", sharit_frame_audio_post, METH_VARARGS, sharit_frame_audio_post_doc},
#  endif
    {"canvas_type", sharit_frame_canvas_type, METH_VARARGS, sharit_frame_canvas_type_doc},
    {"canvas_info", sharit_frame_canvas_info, METH_O, sharit_frame_canvas_info_doc},
    {"canvas_state", sharit_frame_canvas_state, METH_O, sharit_frame_canvas_state_doc},
    {"native_regions", sharit_frame_native_regions, METH_NOARGS, sharit_frame_native_regions_doc},
    {"region_frame", sharit_frame_region_frame, METH_O, sharit_frame_region_frame_doc},
    {"canvas_drag", sharit_frame_canvas_drag, METH_VARARGS, sharit_frame_canvas_drag_doc},
    {"canvas_release", sharit_frame_canvas_release, METH_VARARGS, sharit_frame_canvas_release_doc},
    {"canvas_tap", sharit_frame_canvas_tap, METH_VARARGS, sharit_frame_canvas_tap_doc},
    {"canvas_long_press", sharit_frame_canvas_long_press, METH_VARARGS, sharit_frame_canvas_long_press_doc},
    {"canvas_text", sharit_frame_canvas_text, METH_O, sharit_frame_canvas_text_doc},
    {"canvas_accessibility", sharit_frame_canvas_accessibility, METH_O, sharit_frame_canvas_accessibility_doc},
    {"image_pass_set", sharit_frame_image_pass_set, METH_VARARGS, sharit_frame_image_pass_set_doc},
    {"canvas_layout", sharit_frame_canvas_layout, METH_O, sharit_frame_canvas_layout_doc},
    {"bench", sharit_frame_bench, METH_O, sharit_frame_bench_doc},
    {"latency", sharit_frame_latency, METH_O, sharit_frame_latency_doc},
    {"gp_switch", sharit_frame_gp_switch, METH_VARARGS, sharit_frame_gp_switch_doc},
    {"gp_counters",
     (PyCFunction)(void (*)(void))sharit_frame_gp_counters,
     METH_VARARGS | METH_KEYWORDS,
     sharit_frame_gp_counters_doc},
    {"gp_counter_add", sharit_frame_gp_counter_add, METH_VARARGS, sharit_frame_gp_counter_add_doc},
    {"gpencil_stroke_split",
     sharit_frame_gpencil_stroke_split,
     METH_VARARGS,
     sharit_frame_gpencil_stroke_split_doc},
    {"input_begin", sharit_frame_input_begin, METH_NOARGS, sharit_frame_input_begin_doc},
    {"finish", sharit_frame_finish, METH_NOARGS, sharit_frame_finish_doc},
    {nullptr, nullptr, 0, nullptr},
};

static PyModuleDef sharit_frame_module_def = {
    /*m_base*/ PyModuleDef_HEAD_INIT,
    /*m_name*/ "_sharit_frame",
    /*m_doc*/ "SHARiT: frame timing for benchmarks.",
    /*m_size*/ 0,
    /*m_methods*/ sharit_frame_methods,
    /*m_slots*/ nullptr,
    /*m_traverse*/ nullptr,
    /*m_clear*/ nullptr,
    /*m_free*/ nullptr,
};

PyObject *BPyInit__sharit_frame()
{
  return PyModule_Create(&sharit_frame_module_def);
}

}  // namespace blender

#endif /* WITH_APPLE_CROSSPLATFORM */
