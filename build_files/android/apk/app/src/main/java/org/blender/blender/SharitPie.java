/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.PorterDuff;
import android.graphics.drawable.GradientDrawable;
import android.text.TextUtils;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupWindow;
import android.widget.TextView;

/**
 * -=S=- Touch on Android: Blender's pie menus as a native ring, as the iPad's `SKPieMenu`
 * (Blender's half: `sharit_android_popups.cc`). Capsules in Blender's eight directions around a
 * ring at the place Blender opened its pie; a finger dragged from the ring points at the
 * direction it goes (the capsule lights up) and lifting picks it, a tap on a capsule picks it, a
 * tap with no direction cancels, as Esc does.
 *
 * Blender -> Java: `pie\t<id>\t<title>\t<x>\t<y>` and per item
 * `<slot>\t<index>\t<kind>\t<flags>\t<icon>\t<label>\t<shortcut>` (slot in Blender's `pie_dir`
 * order: W E S N NW NE SW SE). Java -> Blender: `m\tpick\t<id>\t<index>`, `m\tcancel\t<id>`.
 */
final class SharitPie {

  /** Angle of each direction in degrees (counter-clockwise from east), in `pie_dir` order. */
  private static final double[] DIR_ANGLE = {180.0, 0.0, 270.0, 90.0, 135.0, 45.0, 225.0, 315.0};
  /** A touch this far off a direction still points at it (four-item pies cover the circle). */
  private static final double POINT_TOLERANCE = 67.5;

  private static final int COLOR_CAPSULE = 0xF0303036;
  private static final int COLOR_TEXT = 0xFFF2F2F2;
  private static final int COLOR_ACCENT = 0xFF4772B3;

  private final Activity activity;
  private final SharitTouchUi.Sender sender;

  private PopupWindow window;
  private int shownId = 0;
  private boolean quiet = false;

  SharitPie(Activity activity, SharitTouchUi.Sender sender) {
    this.activity = activity;
    this.sender = sender;
  }

  private int dp(float value) {
    return Math.round(TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP, value, activity.getResources().getDisplayMetrics()));
  }

  private static double angleDistance(double a, double b) {
    double d = Math.abs(a - b) % 360.0;
    return d > 180.0 ? 360.0 - d : d;
  }

  boolean closed(int id) {
    if (id != shownId) {
      return false;
    }
    dismissQuiet();
    return true;
  }

  private void dismissQuiet() {
    if (window != null && window.isShowing()) {
      quiet = true;
      window.dismiss();
      quiet = false;
    }
    shownId = 0;
  }

  /** The ring's view: the ring, the pointer's arc and the capsules (children). */
  private final class Ring extends FrameLayout {
    final View[] capsules = new View[8];
    final int[] indices = new int[8];
    final boolean[] enabled = new boolean[8];
    float cx, cy;
    int pointed = -1;
    double pointerAngle = 0.0;
    float downX, downY;
    boolean dragged = false;
    final Paint ringFill = new Paint(Paint.ANTI_ALIAS_FLAG);
    final Paint ringStroke = new Paint(Paint.ANTI_ALIAS_FLAG);
    final Paint pointer = new Paint(Paint.ANTI_ALIAS_FLAG);
    final float ringRadius = dp(40), itemRadius = dp(126);

    Ring(Context c) {
      super(c);
      setWillNotDraw(false);
      ringFill.setColor(0x4D000000);
      ringStroke.setColor(0x59FFFFFF);
      ringStroke.setStyle(Paint.Style.STROKE);
      ringStroke.setStrokeWidth(dp(2));
      pointer.setColor(COLOR_ACCENT);
      pointer.setStyle(Paint.Style.STROKE);
      pointer.setStrokeWidth(dp(5));
      pointer.setStrokeCap(Paint.Cap.ROUND);
      java.util.Arrays.fill(indices, -1);
    }

    @Override
    protected void onDraw(Canvas canvas) {
      super.onDraw(canvas);
      canvas.drawCircle(cx, cy, ringRadius, ringFill);
      canvas.drawCircle(cx, cy, ringRadius, ringStroke);
      if (pointed >= 0) {
        float r = ringRadius;
        android.graphics.RectF oval = new android.graphics.RectF(cx - r, cy - r, cx + r, cy + r);
        canvas.drawArc(oval, (float) (-pointerAngle - 25.0), 50f, false, pointer);
      }
    }

    int directionFor(float x, float y) {
      float dx = x - cx, dy = y - cy;
      if (Math.hypot(dx, dy) < ringRadius * 0.7f) {
        return -1;
      }
      double angle = Math.toDegrees(Math.atan2(-dy, dx));
      if (angle < 0.0) {
        angle += 360.0;
      }
      pointerAngle = angle;
      int best = -1;
      double bestD = POINT_TOLERANCE;
      for (int s = 0; s < 8; s++) {
        if (capsules[s] == null || !enabled[s]) {
          continue;
        }
        double d = angleDistance(angle, DIR_ANGLE[s]);
        if (d <= bestD) {
          bestD = d;
          best = s;
        }
      }
      return best;
    }

    void point(int slot) {
      if (slot == pointed) {
        invalidate();
        return;
      }
      if (pointed >= 0 && capsules[pointed] != null) {
        capsules[pointed].setBackground(capsuleBack(false));
      }
      pointed = slot;
      if (slot >= 0) {
        capsules[slot].setBackground(capsuleBack(true));
        performHapticFeedback(android.view.HapticFeedbackConstants.CLOCK_TICK);
      }
      invalidate();
    }

    @Override
    public boolean onTouchEvent(MotionEvent e) {
      switch (e.getActionMasked()) {
        case MotionEvent.ACTION_DOWN:
          downX = e.getX();
          downY = e.getY();
          dragged = false;
          point(slotUnder(e.getX(), e.getY()));
          return true;
        case MotionEvent.ACTION_MOVE:
          if (Math.hypot(e.getX() - downX, e.getY() - downY) > dp(10)) {
            dragged = true;
          }
          if (dragged) {
            int under = slotUnder(e.getX(), e.getY());
            point(under >= 0 ? under : directionFor(e.getX(), e.getY()));
          }
          return true;
        case MotionEvent.ACTION_UP: {
          int under = slotUnder(e.getX(), e.getY());
          int slot = under >= 0 ? under : (dragged ? pointed : -1);
          if (slot >= 0 && enabled[slot]) {
            pick(indices[slot]);
          }
          else {
            dismiss();
          }
          return true;
        }
        case MotionEvent.ACTION_CANCEL:
          point(-1);
          return true;
      }
      return super.onTouchEvent(e);
    }

    int slotUnder(float x, float y) {
      for (int s = 0; s < 8; s++) {
        View c = capsules[s];
        if (c != null && enabled[s] && x >= c.getLeft() && x <= c.getRight() &&
            y >= c.getTop() - dp(6) && y <= c.getBottom() + dp(6))
        {
          return s;
        }
      }
      return -1;
    }
  }

  private GradientDrawable capsuleBack(boolean pointed) {
    GradientDrawable d = new GradientDrawable();
    d.setColor(pointed ? COLOR_ACCENT : COLOR_CAPSULE);
    d.setCornerRadius(dp(22));
    d.setStroke(dp(1), 0x33FFFFFF);
    return d;
  }


  private void pick(int index) {
    int id = shownId;
    sender.send("m\tpick\t" + id + "\t" + index);
    dismissQuiet();
  }

  private void dismiss() {
    if (window != null) {
      window.dismiss();
    }
  }

  void open(String message) {
    android.util.Log.d("sharit", "pie open: " + message.replace('\n', '|'));
    String[] lines = message.split("\n");
    String[] head = lines[0].split("\t", -1);
    if (head.length < 5) {
      return;
    }
    dismissQuiet();
    final int id = Integer.parseInt(head[1]);
    shownId = id;
    final Ring ring = new Ring(activity);
    final View anchor = activity.getWindow().getDecorView();
    int w = anchor.getWidth(), h = anchor.getHeight();
    int x = Integer.parseInt(head[3].trim()), y = Integer.parseInt(head[4].trim());
    if (x <= 0 || y <= 0 || x >= w || y >= h) {
      x = w / 2;
      y = h / 2;
    }
    /* Keep the ring and its capsules on screen. */
    int margin = dp(190);
    ring.cx = Math.max(margin, Math.min(x, w - margin));
    ring.cy = Math.max(dp(150), Math.min(y, h - dp(150)));

    if (!head[2].isEmpty()) {
      TextView title = new TextView(activity);
      title.setText(head[2]);
      title.setTextColor(0xFFB0B0B8);
      title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
      title.setGravity(Gravity.CENTER);
      title.setShadowLayer(dp(3), 0, 0, Color.BLACK);
      title.setMaxLines(2);
      int tw = dp(80);
      FrameLayout.LayoutParams lp = new FrameLayout.LayoutParams(tw, dp(40));
      lp.leftMargin = Math.round(ring.cx - tw / 2f);
      lp.topMargin = Math.round(ring.cy - dp(20));
      ring.addView(title, lp);
    }
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", -1);
      if (f.length < 7) {
        continue;
      }
      int slot = Integer.parseInt(f[0]);
      if (slot < 0 || slot > 7) {
        continue;
      }
      boolean disabled = f[3].contains("d");
      boolean checked = f[3].contains("c");
      LinearLayout c = new LinearLayout(activity);
      c.setOrientation(LinearLayout.HORIZONTAL);
      c.setGravity(Gravity.CENTER_VERTICAL);
      c.setPadding(dp(16), 0, dp(16), 0);
      c.setBackground(capsuleBack(false));
      c.setAlpha(disabled ? 0.4f : 1f);
      c.setElevation(dp(4));
      int color = checked ? COLOR_ACCENT : COLOR_TEXT;
      Bitmap b = f[4].isEmpty() ? null : BitmapFactory.decodeFile(f[4]);
      if (b != null) {
        ImageView img = new ImageView(activity);
        img.setImageBitmap(b);
        img.setColorFilter(color, PorterDuff.Mode.SRC_IN);
        LinearLayout.LayoutParams ilp = new LinearLayout.LayoutParams(dp(18), dp(18));
        ilp.setMargins(0, 0, dp(8), 0);
        c.addView(img, ilp);
      }
      TextView t = new TextView(activity);
      t.setText(f[5]);
      t.setSingleLine(true);
      t.setEllipsize(TextUtils.TruncateAt.END);
      t.setMaxWidth(dp(200));
      t.setTextColor(color);
      t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
      c.addView(t);
      c.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED);
      int cw = Math.max(dp(88), Math.min(c.getMeasuredWidth(), dp(240)));
      int ch = dp(44);
      /* The end nearest the centre sits on the item circle, as Blender aligns left items right
       * and right items left. */
      double a = Math.toRadians(DIR_ANGLE[slot]);
      float ax = (float) (ring.itemRadius * Math.cos(a));
      float ay = (float) (-ring.itemRadius * Math.sin(a));
      double cos = Math.cos(a);
      float ccx = ax;
      if (cos > 0.3) {
        ccx += cw * 0.5f - ch * 0.5f;
      }
      else if (cos < -0.3) {
        ccx -= cw * 0.5f - ch * 0.5f;
      }
      FrameLayout.LayoutParams lp = new FrameLayout.LayoutParams(cw, ch);
      lp.leftMargin = Math.round(ring.cx + ccx - cw / 2f);
      lp.topMargin = Math.round(ring.cy + ay - ch / 2f);
      ring.addView(c, lp);
      ring.capsules[slot] = c;
      ring.indices[slot] = Integer.parseInt(f[1]);
      ring.enabled[slot] = !disabled;
    }
    window = new PopupWindow(ring, w, h, true);
    window.setBackgroundDrawable(new android.graphics.drawable.ColorDrawable(0x00000000));
    window.setOnDismissListener(() -> {
      if (!quiet && shownId == id) {
        shownId = 0;
        sender.send("m\tcancel\t" + id);
      }
    });
    window.showAtLocation(anchor, Gravity.LEFT | Gravity.TOP, 0, 0);
  }
}
