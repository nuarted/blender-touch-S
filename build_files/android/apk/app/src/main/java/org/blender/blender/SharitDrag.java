/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.GradientDrawable;
import android.text.TextUtils;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupWindow;
import android.widget.TextView;

/**
 * -=S=- Touch on Android: a drag's feedback lifted above the finger (Blender's half:
 * `sharit_android_drag.cc`), as the iPad's `sharit_drag_feedback.mm`: the drag's picture, the
 * item's name, and the drop tip in a capsule (red when a drop is refused). It takes no touches.
 */
final class SharitDrag {

  private static final int COLOR_CARD = 0xE6202024;
  private static final int COLOR_TEXT = 0xFFF2F2F2;
  private static final int COLOR_TIP = 0xFF3A3A40;
  private static final int COLOR_REFUSED = 0xFFC0392B;

  private final Activity activity;
  private PopupWindow window;
  private LinearLayout box;
  private ImageView picture;
  private TextView count;
  private TextView name;
  private TextView tip;
  private String pictureShown = "";

  SharitDrag(Activity activity) {
    this.activity = activity;
  }

  void hide() {
    if (window != null && window.isShowing()) {
      window.dismiss();
    }
    window = null;
    pictureShown = "";
  }

  private void create() {
    box = new LinearLayout(activity);
    box.setOrientation(LinearLayout.VERTICAL);
    box.setGravity(Gravity.CENTER_HORIZONTAL);
    box.setPadding(dp(8), dp(8), dp(8), dp(8));
    box.setBackground(rounded(COLOR_CARD, 14));
    box.setElevation(dp(10));
    FrameLayout pic = new FrameLayout(activity);
    picture = new ImageView(activity);
    picture.setScaleType(ImageView.ScaleType.FIT_CENTER);
    pic.addView(picture, new FrameLayout.LayoutParams(dp(64), dp(64)));
    count = new TextView(activity);
    count.setTextColor(COLOR_TEXT);
    count.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
    count.setTypeface(Typeface.DEFAULT_BOLD);
    count.setPadding(dp(6), dp(1), dp(6), dp(1));
    count.setBackground(rounded(0xFF4772B3, 9));
    pic.addView(count, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT,
                                                    ViewGroup.LayoutParams.WRAP_CONTENT,
                                                    Gravity.END | Gravity.TOP));
    box.addView(pic, new LinearLayout.LayoutParams(dp(64), dp(64)));
    name = new TextView(activity);
    name.setTextColor(COLOR_TEXT);
    name.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
    name.setSingleLine(true);
    name.setEllipsize(TextUtils.TruncateAt.MIDDLE);
    name.setMaxWidth(dp(220));
    name.setPadding(0, dp(4), 0, 0);
    box.addView(name);
    tip = new TextView(activity);
    tip.setTextColor(COLOR_TEXT);
    tip.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
    tip.setMaxWidth(dp(260));
    tip.setPadding(dp(10), dp(3), dp(10), dp(3));
    LinearLayout.LayoutParams tlp = new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
    tlp.setMargins(0, dp(6), 0, 0);
    box.addView(tip, tlp);
    window = new PopupWindow(box, ViewGroup.LayoutParams.WRAP_CONTENT,
                             ViewGroup.LayoutParams.WRAP_CONTENT, false);
    window.setTouchable(false);
    window.setBackgroundDrawable(new ColorDrawable(0x00000000));
    window.setClippingEnabled(false);
  }

  /** `drag\t<x>\t<y>\t<picture>\t<count>\t<name>\t<tip>\t<refused>\t<name only>`. */
  void show(String message) {
    String[] f = message.split("\t", -1);
    if (f.length < 9) {
      return;
    }
    final View root = activity.getWindow().getDecorView();
    if (root.getWindowToken() == null) {
      return;
    }
    if (window == null) {
      create();
    }
    int x = Integer.parseInt(f[1]);
    int y = Integer.parseInt(f[2]);
    boolean nameOnly = f[8].equals("1");
    int n = Integer.parseInt(f[4]);
    if (!f[3].equals(pictureShown)) {
      pictureShown = f[3];
      Bitmap b = f[3].isEmpty() ? null : BitmapFactory.decodeFile(f[3]);
      picture.setImageBitmap(b);
    }
    picture.setVisibility(nameOnly || f[3].isEmpty() ? View.GONE : View.VISIBLE);
    ((View) picture.getParent()).setVisibility(picture.getVisibility());
    count.setText(Integer.toString(n));
    count.setVisibility(n > 1 ? View.VISIBLE : View.GONE);
    name.setText(f[5]);
    name.setVisibility(n > 1 || f[5].isEmpty() ? View.GONE : View.VISIBLE);
    boolean refused = f[7].equals("1");
    tip.setText(f[6]);
    tip.setVisibility(nameOnly || f[6].isEmpty() ? View.GONE : View.VISIBLE);
    tip.setBackground(rounded(refused ? COLOR_REFUSED : COLOR_TIP, 10));
    box.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED);
    int w = box.getMeasuredWidth(), h = box.getMeasuredHeight();
    /* Lifted above the finger, centred on it. */
    int px = Math.max(0, x - w / 2);
    int py = Math.max(0, y - h - dp(56));
    if (window.isShowing()) {
      window.update(px, py, w, h);
    }
    else {
      window.setWidth(w);
      window.setHeight(h);
      window.showAtLocation(root, Gravity.LEFT | Gravity.TOP, px, py);
    }
  }

  private GradientDrawable rounded(int color, float radius) {
    GradientDrawable d = new GradientDrawable();
    d.setColor(color);
    d.setCornerRadius(dp(radius));
    return d;
  }

  private int dp(float value) {
    return Math.round(TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP, value, activity.getResources().getDisplayMetrics()));
  }
}
