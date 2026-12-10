/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.os.Handler;
import android.os.Looper;
import android.view.InputDevice;
import android.view.KeyEvent;
import android.view.MotionEvent;

/**
 * -=S=- Touch on Android: a game controller's sticks and buttons for gamepad navigation (the
 * iPad reads them through Apple's GameController; see `sharit_android_gamepad.cc`). Its events
 * are taken here, so Blender gets no stray keys from it, and its state goes to Blender as
 * `pad\t<buttons>\t<lx>\t<ly>\t<rx>\t<ry>\t<lt>\t<rt>`: at each change, and every frame while a
 * stick is off centre (Android sends nothing while a stick is held still), and now and then
 * while a button is held.
 */
final class SharitPadInput {

  /* #GHOST_TGamepadButton's bits. */
  static final int UP = 1 << 0, DOWN = 1 << 1, LEFT = 1 << 2, RIGHT = 1 << 3;
  static final int A = 1 << 4, B = 1 << 5, X = 1 << 6, Y = 1 << 7;
  static final int L1 = 1 << 8, R1 = 1 << 9, L3 = 1 << 10, R3 = 1 << 11;
  static final int SELECT = 1 << 12, START = 1 << 13, HOME = 1 << 14;

  private final SharitTouchUi.Sender sender;
  private final Handler handler = new Handler(Looper.getMainLooper());

  private int keyButtons = 0, hatButtons = 0;
  private float lx, ly, rx, ry, lt, rt;
  private boolean digitalL2, digitalR2;
  private String last = "";
  private boolean repeating = false;

  private final Runnable repeat = new Runnable() {
    @Override
    public void run() {
      repeating = false;
      if (active()) {
        send(true);
      }
    }
  };

  SharitPadInput(SharitTouchUi.Sender sender) {
    this.sender = sender;
  }

  private static boolean fromPad(InputDevice device, int source) {
    final int pad = InputDevice.SOURCE_GAMEPAD | InputDevice.SOURCE_JOYSTICK;
    if ((source & InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD
        || (source & InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK) {
      return true;
    }
    return device != null && (device.getSources() & pad) != 0 && !device.isVirtual();
  }

  private static int bitFor(int code) {
    switch (code) {
      case KeyEvent.KEYCODE_DPAD_UP: return UP;
      case KeyEvent.KEYCODE_DPAD_DOWN: return DOWN;
      case KeyEvent.KEYCODE_DPAD_LEFT: return LEFT;
      case KeyEvent.KEYCODE_DPAD_RIGHT: return RIGHT;
      case KeyEvent.KEYCODE_BUTTON_A: return A;
      case KeyEvent.KEYCODE_BUTTON_B: return B;
      case KeyEvent.KEYCODE_BUTTON_X: return X;
      case KeyEvent.KEYCODE_BUTTON_Y: return Y;
      case KeyEvent.KEYCODE_BUTTON_L1: return L1;
      case KeyEvent.KEYCODE_BUTTON_R1: return R1;
      case KeyEvent.KEYCODE_BUTTON_THUMBL: return L3;
      case KeyEvent.KEYCODE_BUTTON_THUMBR: return R3;
      case KeyEvent.KEYCODE_BUTTON_SELECT: return SELECT;
      case KeyEvent.KEYCODE_BUTTON_START: return START;
      case KeyEvent.KEYCODE_BUTTON_MODE: return HOME;
      default: return 0;
    }
  }

  /** A controller's key: taken (true) when it is one of the controller's buttons. */
  boolean key(KeyEvent e) {
    final int code = e.getKeyCode();
    final boolean l2 = code == KeyEvent.KEYCODE_BUTTON_L2, r2 = code == KeyEvent.KEYCODE_BUTTON_R2;
    final int bit = bitFor(code);
    if ((bit == 0 && !l2 && !r2) || !fromPad(e.getDevice(), e.getSource())) {
      return false;
    }
    final boolean down = e.getAction() == KeyEvent.ACTION_DOWN;
    if (e.getAction() != KeyEvent.ACTION_DOWN && e.getAction() != KeyEvent.ACTION_UP) {
      return true;
    }
    if (l2) {
      digitalL2 = down;
    }
    else if (r2) {
      digitalR2 = down;
    }
    else {
      keyButtons = down ? (keyButtons | bit) : (keyButtons & ~bit);
    }
    send(false);
    return true;
  }

  private static float axis(MotionEvent e, int axis) {
    final InputDevice device = e.getDevice();
    final InputDevice.MotionRange range = device != null ? device.getMotionRange(axis, e.getSource()) : null;
    if (range == null) {
      return 0.0f;
    }
    final float v = e.getAxisValue(axis);
    return Math.abs(v) > range.getFlat() ? v : 0.0f;
  }

  /** A controller's sticks, triggers and hat: taken (true) when they are a controller's. */
  boolean motion(MotionEvent e) {
    if (!fromPad(e.getDevice(), e.getSource()) || e.getAction() != MotionEvent.ACTION_MOVE
        || (e.getSource() & InputDevice.SOURCE_CLASS_JOYSTICK) == 0) {
      return false;
    }
    lx = axis(e, MotionEvent.AXIS_X);
    ly = -axis(e, MotionEvent.AXIS_Y); /* Up is positive, as the iPad's. */
    rx = axis(e, MotionEvent.AXIS_Z);
    ry = -axis(e, MotionEvent.AXIS_RZ);
    lt = Math.max(axis(e, MotionEvent.AXIS_LTRIGGER), axis(e, MotionEvent.AXIS_BRAKE));
    rt = Math.max(axis(e, MotionEvent.AXIS_RTRIGGER), axis(e, MotionEvent.AXIS_GAS));
    final float hx = e.getAxisValue(MotionEvent.AXIS_HAT_X);
    final float hy = e.getAxisValue(MotionEvent.AXIS_HAT_Y);
    hatButtons = (hx < -0.5f ? LEFT : 0) | (hx > 0.5f ? RIGHT : 0) | (hy < -0.5f ? UP : 0)
        | (hy > 0.5f ? DOWN : 0);
    send(false);
    return true;
  }

  private boolean moving() {
    return Math.abs(lx) > 0.02f || Math.abs(ly) > 0.02f || Math.abs(rx) > 0.02f
        || Math.abs(ry) > 0.02f;
  }

  /** Something held: sent again now and then, so Blender knows the controller is still there
   * (it lets go of a state not renewed within a second). */
  private boolean active() {
    return moving() || (keyButtons | hatButtons) != 0 || digitalL2 || digitalR2 || lt > 0.02f
        || rt > 0.02f;
  }

  private void send(boolean again) {
    final float l2 = Math.max(lt, digitalL2 ? 1.0f : 0.0f);
    final float r2 = Math.max(rt, digitalR2 ? 1.0f : 0.0f);
    final String msg = "pad\t" + (keyButtons | hatButtons) + "\t" + lx + "\t" + ly + "\t" + rx
        + "\t" + ry + "\t" + l2 + "\t" + r2;
    if (again || !msg.equals(last)) {
      last = msg;
      sender.send(msg);
    }
    if (active() && !repeating) {
      repeating = true;
      handler.postDelayed(repeat, moving() ? 16 : 300);
    }
  }
}
