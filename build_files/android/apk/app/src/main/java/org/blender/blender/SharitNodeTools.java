/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.PorterDuff;
import android.graphics.drawable.GradientDrawable;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupWindow;
import android.widget.TextView;

import java.util.HashMap;
import java.util.Map;

/**
 * The node editors' tool control and the compositor backdrop's buttons (the iPad's
 * `node/sharit_node_tools.mm` and `node/sharit_node_backdrop_controls.mm`), from
 * `sharit_android_nodes.cc`: a glass segmented control at the canvas's top left, Select | Cut
 * Links | Mute Links | Add Reroute | Lasso | Circle | Annotate. In Select a touch is Blender's, as
 * always; in the others a layer over the canvas takes the finger's stroke and gives it to
 * Blender's own operator. Under the control, while the backdrop shows, Move, Sample and Border
 * (toggles: a drag moves the backdrop, a tap shows its pixel, a drag draws the Viewer Border) and
 * Zoom Out, Zoom In and Fit.
 *
 * `ntool\t<slot>\t<shown>\t<x>\t<y>\t<w>\t<h>\t<backdrop>\t<icons>`;
 * `nsample\t<slot>\t<x>\t<y>\t<lines joined by 0x1f>`.
 */
final class SharitNodeTools {

  private static final int COLOR_GLASS = 0xE0202024;
  private static final int COLOR_ON = 0x420A84FF;
  private static final int COLOR_TEXT = 0xFFF2F2F2;

  private static final String[] MODES = {"Select", "Cut Links", "Mute Links", "Add Reroute",
                                         "Lasso", "Circle", "Annotate"};
  private static final int M_SELECT = 0, M_CIRCLE = 5, M_ANNOTATE = 6;
  /** The backdrop's toggles (0 none). */
  private static final int B_NONE = 0, B_MOVE = 1, B_SAMPLE = 2, B_BORDER = 3;

  private final Activity activity;
  private final SharitTouchUi.Sender sender;
  private final Slot[] slots = new Slot[2];
  private final Map<String, Bitmap> bitmaps = new HashMap<>();
  /** One mode for every node editor, as the iPad's `tool_mode()`. */
  private int mode = M_SELECT;
  private int backdropMode = B_NONE;

  SharitNodeTools(Activity activity, SharitTouchUi.Sender sender) {
    this.activity = activity;
    this.sender = sender;
  }

  private int dp(float v) {
    return Math.round(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v,
                                                activity.getResources().getDisplayMetrics()));
  }

  private Bitmap bitmap(String path) {
    if (path == null || !path.startsWith("/")) {
      return null;
    }
    Bitmap b = bitmaps.get(path);
    if (b == null) {
      b = BitmapFactory.decodeFile(path);
      if (b != null) {
        bitmaps.put(path, b);
      }
    }
    return b;
  }

  private static GradientDrawable rounded(int color, float radiusPx) {
    GradientDrawable d = new GradientDrawable();
    d.setColor(color);
    d.setCornerRadius(radiusPx);
    return d;
  }

  void handle(String message) {
    String[] f = message.split("\t", -1);
    if (f.length < 3) {
      return;
    }
    int i = f[1].equals("m") ? 0 : 1;
    if (!f[2].equals("1") || f.length < 9) {
      if (slots[i] != null) {
        slots[i].hide();
      }
      return;
    }
    if (slots[i] == null) {
      slots[i] = new Slot(f[1]);
    }
    slots[i].set(f);
  }

  void sample(String message) {
    String[] f = message.split("\t", -1);
    if (f.length < 5) {
      return;
    }
    Slot s = slots[f[1].equals("m") ? 0 : 1];
    if (s != null) {
      s.showSample(Integer.parseInt(f[2]), Integer.parseInt(f[3]), f[4].replace('\u001f', '\n'));
    }
  }

  private void allSlots(Runnable r) {
    r.run();
  }

  private void refreshAll() {
    for (Slot s : slots) {
      if (s != null) {
        s.refresh();
      }
    }
  }

  private final class Slot {
    final String id;
    final PopupWindow bar, backdrop, capture;
    PopupWindow sampleWindow;
    final LinearLayout modes, buttons;
    final StrokeView stroke;
    final ImageView[] backButtons = new ImageView[6];
    int x, y, w, h;
    boolean backdropShown;

    Slot(String id) {
      this.id = id;
      modes = new LinearLayout(activity);
      modes.setOrientation(LinearLayout.HORIZONTAL);
      modes.setPadding(dp(3), dp(3), dp(3), dp(3));
      modes.setBackground(rounded(COLOR_GLASS, dp(19)));
      for (int m = 0; m < MODES.length; m++) {
        final int index = m;
        TextView t = new TextView(activity);
        t.setText(MODES[m]);
        t.setTextColor(COLOR_TEXT);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        t.setSingleLine(true);
        t.setGravity(Gravity.CENTER);
        t.setPadding(dp(12), 0, dp(12), 0);
        t.setOnClickListener(v -> {
          mode = index;
          refreshAll();
        });
        modes.addView(t, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT,
                                                       dp(32)));
      }
      HorizontalScrollView scroll = new HorizontalScrollView(activity);
      scroll.setHorizontalScrollBarEnabled(false);
      scroll.addView(modes);
      bar = new PopupWindow(scroll, 1, 1, false);
      bar.setTouchable(true);
      bar.setClippingEnabled(false);

      buttons = new LinearLayout(activity);
      buttons.setOrientation(LinearLayout.HORIZONTAL);
      buttons.setPadding(dp(3), dp(3), dp(3), dp(3));
      buttons.setBackground(rounded(COLOR_GLASS, dp(15)));
      String[] names = {"Move Backdrop", "Sample Backdrop", "Viewer Border", "Zoom Out Backdrop",
                        "Zoom In Backdrop", "Fit Backdrop"};
      for (int k = 0; k < 6; k++) {
        final int index = k;
        ImageView b = new ImageView(activity);
        b.setScaleType(ImageView.ScaleType.CENTER_INSIDE);
        b.setPadding(dp(9), dp(9), dp(9), dp(9));
        b.setContentDescription(names[k]);
        b.setOnClickListener(v -> backdropButton(index));
        buttons.addView(b, new LinearLayout.LayoutParams(dp(38), dp(38)));
        backButtons[k] = b;
      }
      backdrop = new PopupWindow(buttons, 1, 1, false);
      backdrop.setTouchable(true);
      backdrop.setClippingEnabled(false);

      stroke = new StrokeView(activity, this);
      capture = new PopupWindow(stroke, 1, 1, false);
      capture.setTouchable(true);
      capture.setClippingEnabled(false);
    }

    void backdropButton(int index) {
      if (index < 3) {
        int b = index + 1;
        backdropMode = backdropMode == b ? B_NONE : b;
        refreshAll();
        return;
      }
      if (index == 5) {
        send("bfit");
      }
      else {
        send("bzoom\t" + (index == 3 ? "0.8333" : "1.2"));
      }
    }

    void send(String rest) {
      sender.send("ntool\t" + id + "\t" + rest);
    }

    void set(String[] f) {
      x = Integer.parseInt(f[3]);
      y = Integer.parseInt(f[4]);
      w = Integer.parseInt(f[5]);
      h = Integer.parseInt(f[6]);
      backdropShown = f[7].equals("1");
      String[] icons = f[8].split(",", -1);
      for (int k = 0; k < 6 && k < icons.length; k++) {
        Bitmap bm = bitmap(icons[k]);
        if (bm != null) {
          backButtons[k].setImageBitmap(bm);
          backButtons[k].setColorFilter(COLOR_TEXT, PorterDuff.Mode.SRC_IN);
        }
      }
      refresh();
    }

    /** What the stroke layer takes: a stroke tool, or a backdrop toggle while it shows. */
    boolean capturing() {
      return mode != M_SELECT || (backdropShown && backdropMode != B_NONE);
    }

    void refresh() {
      View anchor = activity.getWindow().getDecorView();
      if (anchor.getWindowToken() == null) {
        return;
      }
      for (int m = 0; m < modes.getChildCount(); m++) {
        modes.getChildAt(m).setBackground(rounded(m == mode ? COLOR_ON : 0, dp(16)));
      }
      for (int k = 0; k < 3; k++) {
        backButtons[k].setBackground(rounded(backdropMode == k + 1 ? COLOR_ON : 0, dp(12)));
      }
      /* The stroke layer first, the controls over it. */
      boolean cap = capturing();
      if (cap) {
        place(capture, x, y, w, h, anchor);
      }
      else if (capture.isShowing()) {
        capture.dismiss();
      }
      /* (Under Blender's path of the tree, which it draws along the canvas's top.) */
      int bx = x + dp(16), by = y + dp(34);
      View content = bar.getContentView();
      content.measure(View.MeasureSpec.makeMeasureSpec(Math.max(w - dp(32), 1),
                                                       View.MeasureSpec.AT_MOST),
                      View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED));
      int bw = Math.min(content.getMeasuredWidth(), Math.max(w - dp(32), 1));
      int bh = content.getMeasuredHeight();
      if (cap && bar.isShowing()) {
        bar.dismiss(); /* (Again over the layer.) */
      }
      place(bar, bx, by, bw, bh, anchor);
      if (backdropShown) {
        buttons.measure(View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
                        View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED));
        if (cap && backdrop.isShowing()) {
          backdrop.dismiss();
        }
        place(backdrop, bx, by + bh + dp(8), buttons.getMeasuredWidth(),
              buttons.getMeasuredHeight(), anchor);
      }
      else if (backdrop.isShowing()) {
        backdrop.dismiss();
      }
    }

    void place(PopupWindow win, int px, int py, int pw, int ph, View anchor) {
      if (!win.isShowing()) {
        win.setWidth(pw);
        win.setHeight(ph);
        win.showAtLocation(anchor, Gravity.LEFT | Gravity.TOP, px, py);
      }
      else {
        win.update(px, py, pw, ph);
      }
    }

    void hide() {
      for (PopupWindow win : new PopupWindow[] {bar, backdrop, capture, sampleWindow}) {
        if (win != null && win.isShowing()) {
          win.dismiss();
        }
      }
    }

    void showSample(int rx, int ry, String text) {
      if (sampleWindow != null && sampleWindow.isShowing()) {
        sampleWindow.dismiss();
      }
      if (text.isEmpty()) {
        return;
      }
      LinearLayout box = new LinearLayout(activity);
      box.setOrientation(LinearLayout.VERTICAL);
      box.setPadding(dp(14), dp(10), dp(14), dp(10));
      box.setBackground(rounded(COLOR_GLASS, dp(14)));
      TextView title = new TextView(activity);
      title.setText("Backdrop");
      title.setTextColor(0xFFA8A8B0);
      title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
      box.addView(title);
      TextView t = new TextView(activity);
      t.setText(text);
      t.setTextColor(COLOR_TEXT);
      t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
      t.setTypeface(android.graphics.Typeface.MONOSPACE);
      box.addView(t);
      sampleWindow = new PopupWindow(box, LinearLayout.LayoutParams.WRAP_CONTENT,
                                     LinearLayout.LayoutParams.WRAP_CONTENT, true);
      sampleWindow.setOutsideTouchable(true);
      sampleWindow.setBackgroundDrawable(new android.graphics.drawable.ColorDrawable(0));
      sampleWindow.showAtLocation(activity.getWindow().getDecorView(), Gravity.LEFT | Gravity.TOP,
                                  x + rx + dp(12), y + ry + dp(12));
    }
  }

  /** The layer over the canvas that takes a stroke (drawn as it goes) for Blender's operator. */
  private final class StrokeView extends View {
    final Slot slot;
    final Path path = new Path();
    final StringBuilder points = new StringBuilder();
    final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    float lastX, lastY, startX, startY;
    boolean down;

    StrokeView(Context c, Slot slot) {
      super(c);
      this.slot = slot;
      paint.setStyle(Paint.Style.STROKE);
      paint.setStrokeWidth(dp(2));
      paint.setStrokeJoin(Paint.Join.ROUND);
      paint.setStrokeCap(Paint.Cap.ROUND);
    }

    @Override
    protected void onDraw(Canvas c) {
      if (!down) {
        return;
      }
      if (backdropToolOn() && backdropMode == B_BORDER) {
        paint.setColor(0xFFFFFFFF);
        paint.setPathEffect(new android.graphics.DashPathEffect(new float[] {dp(5), dp(4)}, 0));
        c.drawRect(Math.min(startX, lastX), Math.min(startY, lastY), Math.max(startX, lastX),
                   Math.max(startY, lastY), paint);
        paint.setPathEffect(null);
        return;
      }
      paint.setColor(mode == 1 ? 0xFFFF5050 : mode == 2 ? 0xFFFFC040 : 0xE6FFFFFF);
      if (mode == M_CIRCLE) {
        c.drawCircle(lastX, lastY, dp(22), paint);
        return;
      }
      c.drawPath(path, paint);
    }

    boolean backdropToolOn() {
      return slot.backdropShown && backdropMode != B_NONE;
    }

    @Override
    public boolean onTouchEvent(MotionEvent e) {
      float ex = e.getX(), ey = e.getY();
      switch (e.getActionMasked()) {
        case MotionEvent.ACTION_DOWN:
          down = true;
          startX = lastX = ex;
          startY = lastY = ey;
          path.reset();
          path.moveTo(ex, ey);
          points.setLength(0);
          addPoint(ex, ey, e.getPressure());
          if (!backdropToolOn() && mode == M_CIRCLE) {
            slot.send("circle\t" + Math.round(ex) + "\t" + Math.round(ey) + "\t" + dp(22));
          }
          invalidate();
          return true;
        case MotionEvent.ACTION_MOVE:
          if (backdropToolOn() && backdropMode == B_MOVE) {
            slot.send("bmove\t" + (ex - lastX) + "\t" + (ey - lastY));
          }
          else if (!backdropToolOn() && mode == M_CIRCLE) {
            slot.send("circle\t" + Math.round(ex) + "\t" + Math.round(ey) + "\t" + dp(22));
          }
          path.lineTo(ex, ey);
          addPoint(ex, ey, e.getPressure());
          lastX = ex;
          lastY = ey;
          invalidate();
          return true;
        case MotionEvent.ACTION_UP:
          down = false;
          if (backdropToolOn()) {
            if (backdropMode == B_SAMPLE) {
              slot.send("sample\t" + Math.round(ex) + "\t" + Math.round(ey));
            }
            else if (backdropMode == B_BORDER &&
                     Math.abs(ex - startX) > dp(4) && Math.abs(ey - startY) > dp(4)) {
              slot.send("border\t" + Math.round(startX) + "\t" + Math.round(startY) + "\t" +
                        Math.round(ex) + "\t" + Math.round(ey));
            }
          }
          else if (mode == M_ANNOTATE) {
            addPoint(ex, ey, e.getPressure());
            slot.send("annotate\t" + points);
          }
          else if (mode != M_CIRCLE && mode != M_SELECT) {
            addPoint(ex, ey, e.getPressure());
            slot.send("path\t" + mode + "\t" + points);
          }
          invalidate();
          return true;
        case MotionEvent.ACTION_CANCEL:
          down = false;
          invalidate();
          return true;
        default:
          return true;
      }
    }

    void addPoint(float px, float py, float pressure) {
      if (points.length() > 0) {
        points.append(';');
      }
      points.append(Math.round(px)).append(',').append(Math.round(py)).append(',')
          .append(String.format(java.util.Locale.ROOT, "%.3f",
                                pressure > 0 ? Math.min(pressure, 1f) : 1f));
    }
  }
}
