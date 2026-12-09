/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.ComposeShader;
import android.graphics.LinearGradient;
import android.graphics.Paint;
import android.graphics.PorterDuff;
import android.graphics.RectF;
import android.graphics.Shader;
import android.graphics.drawable.GradientDrawable;
import android.text.Editable;
import android.text.InputType;
import android.text.TextWatcher;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.PopupWindow;
import android.widget.TextView;

import java.util.Locale;

/**
 * -=S=- Touch on Android: the color picker of a color row, as the iPad's `SKColorPicker`: a
 * saturation/value square, a hue strip, an alpha strip (for RGBA), the color before and now, and
 * its hex value. Values are in display space (the row converts a scene-linear color); every
 * change goes to Blender at once (`p color`), the undo step when the picker closes (`p end`).
 */
final class SharitColor {

  interface Listener {
    void changed(String rgba);

    void done();
  }

  private final Activity activity;
  private float hue, sat, val, alpha = 1f;
  private boolean hasAlpha;
  private Listener listener;
  private SquareView square;
  private StripView hueStrip, alphaStrip;
  private View swatchNow;
  private EditText hex;
  private boolean hexEditing = false;
  private long lastSent = 0;

  SharitColor(Activity activity) {
    this.activity = activity;
  }

  private int dp(float value) {
    return Math.round(TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP, value, activity.getResources().getDisplayMetrics()));
  }

  /** `#rrggbb` or `#rrggbbaa` as an ARGB int. */
  static int parse(String hex) {
    try {
      String h = hex.startsWith("#") ? hex.substring(1) : hex;
      int r = Integer.parseInt(h.substring(0, 2), 16);
      int g = Integer.parseInt(h.substring(2, 4), 16);
      int b = Integer.parseInt(h.substring(4, 6), 16);
      int a = h.length() >= 8 ? Integer.parseInt(h.substring(6, 8), 16) : 255;
      return Color.argb(a, r, g, b);
    }
    catch (RuntimeException e) {
      return 0xFF808080;
    }
  }

  private int rgb() {
    return Color.HSVToColor(new float[] {hue, sat, val});
  }

  /** Shows the picker under `anchor`; `extra` is the row's `r;g;b;a;<has alpha>;<linear>`. */
  void show(View anchor, String title, String extra, Listener l) {
    listener = l;
    String[] e = extra.split(";");
    float r = 0.5f, g = 0.5f, b = 0.5f;
    try {
      r = Float.parseFloat(e[0]);
      g = Float.parseFloat(e[1]);
      b = Float.parseFloat(e[2]);
      alpha = Float.parseFloat(e[3]);
      hasAlpha = e[4].equals("1");
    }
    catch (RuntimeException ignored) {
    }
    float[] hsv = new float[3];
    Color.RGBToHSV(Math.round(clamp(r) * 255), Math.round(clamp(g) * 255),
        Math.round(clamp(b) * 255), hsv);
    hue = hsv[0];
    sat = hsv[1];
    val = hsv[2];
    final int before = rgb();

    LinearLayout box = new LinearLayout(activity);
    box.setOrientation(LinearLayout.VERTICAL);
    box.setPadding(dp(12), dp(12), dp(12), dp(12));
    GradientDrawable back = new GradientDrawable();
    back.setColor(0xF5242428);
    back.setCornerRadius(dp(16));
    box.setBackground(back);

    TextView t = new TextView(activity);
    t.setText(title);
    t.setTextColor(0xFF9A9AA2);
    t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
    t.setPadding(dp(2), 0, 0, dp(8));
    box.addView(t);

    square = new SquareView(activity);
    box.addView(square, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(200)));
    hueStrip = new StripView(activity, true);
    LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT, dp(28));
    slp.setMargins(0, dp(10), 0, 0);
    box.addView(hueStrip, slp);
    if (hasAlpha) {
      alphaStrip = new StripView(activity, false);
      LinearLayout.LayoutParams alp = new LinearLayout.LayoutParams(
          ViewGroup.LayoutParams.MATCH_PARENT, dp(28));
      alp.setMargins(0, dp(10), 0, 0);
      box.addView(alphaStrip, alp);
    }

    LinearLayout bottom = new LinearLayout(activity);
    bottom.setOrientation(LinearLayout.HORIZONTAL);
    bottom.setGravity(Gravity.CENTER_VERTICAL);
    bottom.setPadding(0, dp(10), 0, 0);
    View was = new View(activity);
    was.setBackground(swatch(before, true));
    was.setOnClickListener(v -> {
      /* Back to the color the picker opened with. */
      float[] h = new float[3];
      Color.colorToHSV(before, h);
      hue = h[0];
      sat = h[1];
      val = h[2];
      changed(true);
    });
    bottom.addView(was, new LinearLayout.LayoutParams(dp(44), dp(32)));
    swatchNow = new View(activity);
    bottom.addView(swatchNow, new LinearLayout.LayoutParams(dp(44), dp(32)));
    hex = new EditText(activity);
    hex.setSingleLine(true);
    hex.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
    hex.setTextColor(0xFFF2F2F2);
    hex.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
    hex.setGravity(Gravity.CENTER);
    GradientDrawable hb = new GradientDrawable();
    hb.setColor(0xFF3A3A40);
    hb.setCornerRadius(dp(8));
    hex.setBackground(hb);
    LinearLayout.LayoutParams hlp = new LinearLayout.LayoutParams(0, dp(36), 1f);
    hlp.setMargins(dp(10), 0, 0, 0);
    bottom.addView(hex, hlp);
    hex.addTextChangedListener(new TextWatcher() {
      @Override
      public void beforeTextChanged(CharSequence s, int a, int b, int c) {
      }

      @Override
      public void onTextChanged(CharSequence s, int a, int b, int c) {
      }

      @Override
      public void afterTextChanged(Editable s) {
        if (hexEditing) {
          return;
        }
        String v = s.toString().trim();
        if (v.startsWith("#")) {
          v = v.substring(1);
        }
        if (v.length() == 6 || (hasAlpha && v.length() == 8)) {
          int c = parse(v);
          float[] h = new float[3];
          Color.colorToHSV(c, h);
          hue = h[0];
          sat = h[1];
          val = h[2];
          if (v.length() == 8) {
            alpha = Color.alpha(c) / 255f;
          }
          changed(false);
        }
      }
    });
    box.addView(bottom);
    changed(false);

    final View decor = activity.getWindow().getDecorView();
    int w = dp(300);
    box.measure(View.MeasureSpec.makeMeasureSpec(w, View.MeasureSpec.EXACTLY),
        View.MeasureSpec.UNSPECIFIED);
    int h = box.getMeasuredHeight();
    PopupWindow window = new PopupWindow(box, w, h, true);
    window.setOutsideTouchable(true);
    window.setElevation(dp(10));
    window.setOnDismissListener(() -> {
      send(true);
      listener.done();
    });
    int[] at = SharitMenus.inActivity(activity, anchor);
    int x = Math.max(dp(8), Math.min(at[0] + anchor.getWidth() - w, decor.getWidth() - w - dp(8)));
    int y = at[1] + anchor.getHeight() + dp(6);
    if (y + h > decor.getHeight() - dp(8)) {
      y = Math.max(dp(8), at[1] - h - dp(6));
    }
    window.showAtLocation(decor, Gravity.LEFT | Gravity.TOP, x, y);
  }

  private static float clamp(float v) {
    return Math.max(0f, Math.min(1f, v));
  }

  private GradientDrawable swatch(int color, boolean left) {
    GradientDrawable d = new GradientDrawable();
    d.setColor(color);
    float r = dp(8);
    d.setCornerRadii(left ? new float[] {r, r, 0, 0, 0, 0, r, r} :
                            new float[] {0, 0, r, r, r, r, 0, 0});
    return d;
  }

  /** The color changed in the picker: the views follow, Blender gets it (at most every 40 ms
   * while a finger drags; `force` sends now). */
  private void changed(boolean force) {
    int c = rgb();
    swatchNow.setBackground(swatch(Color.argb(Math.round(alpha * 255), Color.red(c),
        Color.green(c), Color.blue(c)), false));
    square.invalidate();
    hueStrip.invalidate();
    if (alphaStrip != null) {
      alphaStrip.invalidate();
    }
    if (!hex.hasFocus()) {
      hexEditing = true;
      hex.setText(hasAlpha ?
          String.format(Locale.ROOT, "#%02X%02X%02X%02X", Color.red(c), Color.green(c),
              Color.blue(c), Math.round(alpha * 255)) :
          String.format(Locale.ROOT, "#%02X%02X%02X", Color.red(c), Color.green(c), Color.blue(c)));
      hexEditing = false;
    }
    send(force);
  }

  private void send(boolean force) {
    long now = android.os.SystemClock.uptimeMillis();
    if (!force && now - lastSent < 40) {
      return;
    }
    lastSent = now;
    int c = rgb();
    String v = String.format(Locale.ROOT, "%.5f,%.5f,%.5f", Color.red(c) / 255f,
        Color.green(c) / 255f, Color.blue(c) / 255f);
    if (hasAlpha) {
      v += String.format(Locale.ROOT, ",%.5f", alpha);
    }
    listener.changed(v);
  }

  /** Saturation across, value up. */
  private final class SquareView extends View {
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint knob = new Paint(Paint.ANTI_ALIAS_FLAG);

    SquareView(Context c) {
      super(c);
      knob.setStyle(Paint.Style.STROKE);
      knob.setStrokeWidth(dp(3));
      knob.setColor(Color.WHITE);
    }

    @Override
    protected void onDraw(Canvas canvas) {
      float w = getWidth(), h = getHeight();
      Shader across = new LinearGradient(0, 0, w, 0, Color.WHITE,
          Color.HSVToColor(new float[] {hue, 1f, 1f}), Shader.TileMode.CLAMP);
      Shader up = new LinearGradient(0, 0, 0, h, Color.WHITE, Color.BLACK, Shader.TileMode.CLAMP);
      paint.setShader(new ComposeShader(up, across, PorterDuff.Mode.MULTIPLY));
      canvas.drawRoundRect(new RectF(0, 0, w, h), dp(10), dp(10), paint);
      canvas.drawCircle(sat * w, (1f - val) * h, dp(9), knob);
    }

    @Override
    public boolean onTouchEvent(MotionEvent e) {
      getParent().requestDisallowInterceptTouchEvent(true);
      sat = clamp(e.getX() / getWidth());
      val = clamp(1f - e.getY() / getHeight());
      changed(e.getActionMasked() == MotionEvent.ACTION_UP);
      return true;
    }
  }

  /** The hue strip, or the alpha strip. */
  private final class StripView extends View {
    private final boolean isHue;
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint knob = new Paint(Paint.ANTI_ALIAS_FLAG);

    StripView(Context c, boolean isHue) {
      super(c);
      this.isHue = isHue;
      knob.setStyle(Paint.Style.STROKE);
      knob.setStrokeWidth(dp(3));
      knob.setColor(Color.WHITE);
    }

    @Override
    protected void onDraw(Canvas canvas) {
      float w = getWidth(), h = getHeight();
      if (isHue) {
        int[] colors = new int[7];
        for (int i = 0; i < 7; i++) {
          colors[i] = Color.HSVToColor(new float[] {i * 60f, 1f, 1f});
        }
        paint.setShader(new LinearGradient(0, 0, w, 0, colors, null, Shader.TileMode.CLAMP));
      }
      else {
        int c = rgb();
        paint.setShader(new LinearGradient(0, 0, w, 0, Color.argb(0, Color.red(c), Color.green(c),
            Color.blue(c)), c | 0xFF000000, Shader.TileMode.CLAMP));
      }
      canvas.drawRoundRect(new RectF(0, 0, w, h), h / 2, h / 2, paint);
      float x = (isHue ? hue / 360f : alpha) * w;
      canvas.drawCircle(Math.max(h / 2, Math.min(w - h / 2, x)), h / 2, h / 2 - dp(2), knob);
    }

    @Override
    public boolean onTouchEvent(MotionEvent e) {
      getParent().requestDisallowInterceptTouchEvent(true);
      float f = clamp(e.getX() / getWidth());
      if (isHue) {
        hue = f * 360f;
        if (hue >= 360f) {
          hue = 359.9f;
        }
      }
      else {
        alpha = f;
      }
      changed(e.getActionMasked() == MotionEvent.ACTION_UP);
      return true;
    }
  }
}
