/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.os.Handler;
import android.os.Looper;
import android.util.TypedValue;
import android.view.MotionEvent;
import android.view.View;

/**
 * The puck as the iPad draws it (`intern/sharit_kit/SKPuck.m`): one round glass disc (170 pt)
 * with four quadrant keys around a center handle (33 of 85 of its radius) with the move grip;
 * Shift top, Ctrl right, Alt bottom, Quick Menu left, 2 pt white dividers between them. Folded,
 * only the handle shows, as a 30 pt dot. #progress goes from the dot (0) to the open disc (1):
 * the disc and the handle grow from the middle, the keys fade in (`setCollapsed:animated:`).
 */
final class SharitPuckView extends View {

  interface Listener {
    void centerTap();
    void centerDrag(float rawDx, float rawDy, int phase); /* 0 begin, 1 move, 2 end. */
    void centerHold(float rawX, float rawY);
    void modTap(int bit);
    void modLock(int bit);
    void modHold(int bit, boolean on);
    void quickTap();
    void quickHold();
  }

  static final int MOD_SHIFT = 1, MOD_CTRL = 2, MOD_ALT = 4;
  private static final int[] QUAD_BITS = {MOD_SHIFT, MOD_CTRL, MOD_ALT, 0}; /* top right bottom left */
  private static final String[] QUAD_NAMES = {"Shift", "Ctrl", "Alt", "Quick\nMenu"};
  private static final double[] QUAD_CENTERS = {-90.0, 0.0, 90.0, 180.0};

  static final float DIAMETER_DP = 170f, DOT_DP = 30f;
  private static final long HOLD_MS = 350, DOUBLE_TAP_MS = 300, QUICK_HOLD_MS = 450;

  private final Listener listener;
  private final Handler handler = new Handler(Looper.getMainLooper());
  private final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint stroke = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Paint text = new Paint(Paint.ANTI_ALIAS_FLAG);
  private final Path path = new Path();
  private final RectF oval = new RectF();

  /** 0 folded (the dot) to 1 open. */
  float progress = 0f;
  int latched = 0, locked = 0, held = 0;
  int colorOn = 0x420A84FF, colorLocked = 0xFFE08A2E, colorGlass = 0xE61C1C20;

  private int part = -1; /* 0..3 a quadrant, 4 the center. */
  private boolean moved, holding;
  private float downX, downY;
  private final long[] lastTap = new long[4];
  private Runnable hold;

  SharitPuckView(Context context, Listener listener) {
    super(context);
    this.listener = listener;
    text.setTextAlign(Paint.Align.CENTER);
    text.setTypeface(Typeface.create(Typeface.DEFAULT, Typeface.BOLD));
    setLayerType(LAYER_TYPE_SOFTWARE, null);
  }

  private float dp(float v) {
    return TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP, v, getResources().getDisplayMetrics());
  }

  private float rVisible() {
    return dp(DOT_DP / 2 + (DIAMETER_DP / 2 - DOT_DP / 2) * progress);
  }

  private float rCenter() {
    final float open = Math.round(DIAMETER_DP * 0.5f * 0.39f);
    return dp(DOT_DP / 2 + (open - DOT_DP / 2) * progress);
  }

  @Override
  protected void onDraw(Canvas c) {
    final float cx = getWidth() / 2f, cy = getHeight() / 2f;
    final float rv = rVisible(), rc = rCenter();
    /* The glass disc, with the shadow the iPad's glass casts. */
    fill.setStyle(Paint.Style.FILL);
    fill.setColor(colorGlass);
    fill.setShadowLayer(dp(8), 0, dp(2), 0x66000000);
    c.drawCircle(cx, cy, rv, fill);
    fill.clearShadowLayer();
    stroke.setStyle(Paint.Style.STROKE);
    stroke.setStrokeWidth(dp(1));
    stroke.setColor(0x33FFFFFF);
    c.drawCircle(cx, cy, rv, stroke);

    if (progress > 0.01f) {
      final int alpha = Math.round(255 * progress);
      final float rIn = rc + dp(3), rKey = rv - dp(3);
      for (int q = 0; q < 4; q++) {
        final int bit = QUAD_BITS[q];
        int color = 0;
        if (bit != 0 && (locked & bit) != 0) {
          color = colorLocked;
        }
        else if (bit != 0 && ((latched | held) & bit) != 0) {
          color = colorOn;
        }
        else if (q == part && !moved) {
          color = 0x33FFFFFF;
        }
        if (color != 0) {
          path.reset();
          final float a0 = (float) (QUAD_CENTERS[q] - 45.0 + 2.0);
          oval.set(cx - rKey, cy - rKey, cx + rKey, cy + rKey);
          path.arcTo(oval, a0, 86f, true);
          oval.set(cx - rIn, cy - rIn, cx + rIn, cy + rIn);
          path.arcTo(oval, a0 + 86f, -86f);
          path.close();
          fill.setColor(color);
          fill.setAlpha(Math.round(Color_alpha(color) * progress));
          c.drawPath(path, fill);
        }
        /* The label in the middle of its ring. */
        final double mid = Math.toRadians(QUAD_CENTERS[q]);
        final float rm = (rIn + rKey) / 2f;
        final float lx = cx + (float) (rm * Math.cos(mid)), ly = cy + (float) (rm * Math.sin(mid));
        text.setTextSize(dp(13));
        text.setColor(0xFFF2F2F2);
        text.setAlpha(alpha);
        String[] lines = QUAD_NAMES[q].split("\n");
        final float lh = dp(15);
        float y = ly - (lines.length - 1) * lh / 2f + dp(4.5f);
        for (String line : lines) {
          c.drawText(line, lx, y, text);
          y += lh;
        }
        if (bit != 0 && (locked & bit) != 0) {
          text.setTextSize(dp(9));
          c.drawText("🔒", lx, ly + (q == 0 ? -dp(12) : dp(16)), text);
        }
      }
      /* The dividers between the keys, on the diagonals. */
      stroke.setStrokeWidth(dp(2));
      stroke.setColor(0x38FFFFFF);
      stroke.setAlpha(Math.round(0x38 * progress));
      for (int k = 0; k < 4; k++) {
        final double a = Math.toRadians(45.0 + 90.0 * k);
        c.drawLine(cx + (float) (rIn * Math.cos(a)), cy + (float) (rIn * Math.sin(a)),
                   cx + (float) (rKey * Math.cos(a)), cy + (float) (rKey * Math.sin(a)), stroke);
      }
    }

    /* The handle: the dark middle with its border and the move grip. */
    final boolean any = ((latched | held | locked) & 7) != 0;
    fill.setColor(progress < 0.01f && any ? 0xFF0A84FF : 0xE61C1C20);
    c.drawCircle(cx, cy, rc, fill);
    stroke.setStrokeWidth(dp(1));
    stroke.setColor(0x40FFFFFF);
    c.drawCircle(cx, cy, rc, stroke);
    drawGrip(c, cx, cy, Math.min(rc * 0.62f, dp(13)));
  }

  private static int Color_alpha(int color) {
    return (color >>> 24) & 0xFF;
  }

  /** "arrow.up.and.down.and.arrow.left.and.right": four small arrows from the middle. */
  private void drawGrip(Canvas c, float cx, float cy, float r) {
    stroke.setColor(0x8CFFFFFF);
    stroke.setStrokeWidth(Math.max(dp(1.4f), r * 0.14f));
    stroke.setStrokeCap(Paint.Cap.ROUND);
    final float head = r * 0.35f;
    for (int k = 0; k < 4; k++) {
      final double a = Math.toRadians(90.0 * k);
      final float ex = cx + (float) (r * Math.cos(a)), ey = cy + (float) (r * Math.sin(a));
      c.drawLine(cx, cy, ex, ey, stroke);
      final double l = a + Math.toRadians(145), rr = a - Math.toRadians(145);
      c.drawLine(ex, ey, ex + (float) (head * Math.cos(l)), ey + (float) (head * Math.sin(l)), stroke);
      c.drawLine(ex, ey, ex + (float) (head * Math.cos(rr)), ey + (float) (head * Math.sin(rr)), stroke);
    }
    stroke.setStrokeCap(Paint.Cap.BUTT);
  }

  private int partAt(float x, float y) {
    final float cx = getWidth() / 2f, cy = getHeight() / 2f;
    final double d = Math.hypot(x - cx, y - cy);
    if (progress < 0.5f || d <= rCenter() + dp(2)) {
      return d <= Math.max(rCenter(), dp(22)) ? 4 : -1;
    }
    if (d > rVisible()) {
      return -1;
    }
    double a = Math.toDegrees(Math.atan2(y - cy, x - cx));
    if (a >= -135 && a < -45) {
      return 0;
    }
    if (a >= -45 && a < 45) {
      return 1;
    }
    if (a >= 45 && a < 135) {
      return 2;
    }
    return 3;
  }

  private void cancelHold() {
    if (hold != null) {
      handler.removeCallbacks(hold);
      hold = null;
    }
  }

  @Override
  public boolean onTouchEvent(MotionEvent e) {
    switch (e.getActionMasked()) {
      case MotionEvent.ACTION_DOWN: {
        part = partAt(e.getX(), e.getY());
        if (part < 0) {
          return false;
        }
        moved = false;
        holding = false;
        downX = e.getRawX();
        downY = e.getRawY();
        final float rx = downX, ry = downY;
        if (part == 4) {
          hold = () -> {
            holding = true;
            listener.centerHold(rx, ry);
          };
          handler.postDelayed(hold, QUICK_HOLD_MS);
        }
        else if (part == 3) {
          hold = () -> {
            holding = true;
            listener.quickHold();
          };
          handler.postDelayed(hold, QUICK_HOLD_MS);
        }
        else {
          final int bit = QUAD_BITS[part];
          hold = () -> {
            holding = true;
            listener.modHold(bit, true);
          };
          handler.postDelayed(hold, HOLD_MS);
        }
        invalidate();
        return true;
      }
      case MotionEvent.ACTION_MOVE: {
        if (part != 4) {
          return true;
        }
        final float dx = e.getRawX() - downX, dy = e.getRawY() - downY;
        if (!moved && Math.hypot(dx, dy) < dp(8)) {
          return true;
        }
        if (!moved) {
          moved = true;
          cancelHold();
          listener.centerDrag(0, 0, 0);
        }
        listener.centerDrag(dx, dy, 1);
        return true;
      }
      case MotionEvent.ACTION_UP:
      case MotionEvent.ACTION_CANCEL: {
        cancelHold();
        final boolean up = e.getActionMasked() == MotionEvent.ACTION_UP;
        final int p = part;
        part = -1;
        invalidate();
        if (p == 4) {
          if (moved) {
            listener.centerDrag(0, 0, 2);
          }
          else if (up && !holding) {
            listener.centerTap();
          }
        }
        else if (p == 3) {
          if (up && !holding) {
            listener.quickTap();
          }
        }
        else if (p >= 0) {
          final int bit = QUAD_BITS[p];
          if (holding) {
            listener.modHold(bit, false);
          }
          else if (up) {
            final long now = e.getEventTime();
            if (now - lastTap[p] < DOUBLE_TAP_MS) {
              listener.modLock(bit);
              lastTap[p] = 0;
            }
            else {
              listener.modTap(bit);
              lastTap[p] = now;
            }
          }
        }
        holding = false;
        return true;
      }
    }
    return true;
  }
}
