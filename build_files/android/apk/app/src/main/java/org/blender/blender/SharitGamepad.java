/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.ColorFilter;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.PixelFormat;
import android.graphics.RectF;
import android.graphics.drawable.Drawable;
import android.hardware.input.InputManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.view.InputDevice;

import java.util.ArrayList;
import java.util.List;

/**
 * -=S=- Touch on Android: the connected game controllers, as the iPad's
 * `sharit_gamepad_status.mm`: the window bar shows a small controller symbol while one is
 * connected; a tap lists them with their battery, one row per controller, in the Gamepad
 * preferences' words ("About N%", then Charging, Charged, Plugged In, Not Charging or Low).
 * Watched through Android's input device notices, and looked at once a minute for the battery.
 */
final class SharitGamepad implements InputManager.InputDeviceListener {

  interface Changed {
    void changed();
  }

  private final Activity activity;
  private final Changed changed;
  private final InputManager input;
  private final Handler handler = new Handler(Looper.getMainLooper());
  private boolean connected = false;

  SharitGamepad(Activity activity, Changed changed) {
    this.activity = activity;
    this.changed = changed;
    this.input = (InputManager) activity.getSystemService(Context.INPUT_SERVICE);
    if (input != null) {
      input.registerInputDeviceListener(this, handler);
    }
    connected = !controllers().isEmpty();
  }

  /** The game controllers connected now. */
  List<InputDevice> controllers() {
    List<InputDevice> r = new ArrayList<>();
    for (int id : InputDevice.getDeviceIds()) {
      InputDevice d = InputDevice.getDevice(id);
      if (d == null || d.isVirtual()) {
        continue;
      }
      int s = d.getSources();
      if ((s & InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD ||
          (s & InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK)
      {
        r.add(d);
      }
    }
    return r;
  }

  boolean connected() {
    return connected;
  }

  /** A controller's line: its name, then its battery as the Gamepad preferences say it. */
  String line(InputDevice d) {
    String battery = "";
    if (Build.VERSION.SDK_INT >= 31) {
      android.hardware.BatteryState b = d.getBatteryState();
      if (b != null && b.isPresent()) {
        float level = b.getCapacity();
        String status;
        switch (b.getStatus()) {
          case android.hardware.BatteryState.STATUS_CHARGING:
            status = "Charging";
            break;
          case android.hardware.BatteryState.STATUS_FULL:
            status = "Charged";
            break;
          case android.hardware.BatteryState.STATUS_NOT_CHARGING:
            status = "Not Charging";
            break;
          default:
            status = !Float.isNaN(level) && level < 0.2f ? "Low" : "";
            break;
        }
        if (!Float.isNaN(level)) {
          battery = "About " + Math.round(level * 10.0f) * 10 + "%";
        }
        if (!status.isEmpty()) {
          battery = battery.isEmpty() ? status : battery + ", " + status;
        }
      }
    }
    return battery.isEmpty() ? d.getName() : d.getName() + " — " + battery;
  }

  private void check() {
    boolean now = !controllers().isEmpty();
    if (now != connected) {
      connected = now;
      changed.changed();
    }
  }

  @Override
  public void onInputDeviceAdded(int id) {
    check();
  }

  @Override
  public void onInputDeviceRemoved(int id) {
    check();
  }

  @Override
  public void onInputDeviceChanged(int id) {
    check();
  }

  /** A small game controller symbol (the body, a cross, two buttons), in `color`. */
  static Drawable symbol(final int color) {
    return new Drawable() {
      private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);

      @Override
      public void draw(Canvas c) {
        float w = getBounds().width(), h = getBounds().height();
        float s = Math.min(w, h * 1.4f);
        float x0 = getBounds().left + (w - s) / 2f, y0 = getBounds().top + (h - s * 0.62f) / 2f;
        paint.setColor(color);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(s * 0.07f);
        RectF body = new RectF(x0, y0, x0 + s, y0 + s * 0.62f);
        c.drawRoundRect(body, s * 0.28f, s * 0.28f, paint);
        paint.setStyle(Paint.Style.FILL);
        float cx = x0 + s * 0.3f, cy = y0 + s * 0.31f, a = s * 0.13f, t = s * 0.045f;
        c.drawRect(cx - a, cy - t, cx + a, cy + t, paint);
        c.drawRect(cx - t, cy - a, cx + t, cy + a, paint);
        c.drawCircle(x0 + s * 0.68f, y0 + s * 0.25f, s * 0.055f, paint);
        c.drawCircle(x0 + s * 0.78f, y0 + s * 0.38f, s * 0.055f, paint);
      }

      @Override
      public void setAlpha(int alpha) {
        paint.setAlpha(alpha);
      }

      @Override
      public void setColorFilter(ColorFilter cf) {
        paint.setColorFilter(cf);
      }

      @Override
      public int getOpacity() {
        return PixelFormat.TRANSLUCENT;
      }
    };
  }
}
