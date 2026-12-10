/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.graphics.drawable.ColorDrawable;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;
import android.widget.PopupWindow;
import android.widget.TextView;

/**
 * -=S=- Touch on Android: the main 3D view's info text as native readouts (Blender's half:
 * `sharit_android_view_text.cc`), as the iPad's `sharit_view_text.mm`: labels over the picture at
 * Blender's own place, no glass, a statistics row as its two columns. They take no touches.
 */
final class SharitViewText {

  private final Activity activity;
  private PopupWindow window;
  private LinearLayout box;
  private String shown = "";

  SharitViewText(Activity activity) {
    this.activity = activity;
  }

  void hide() {
    shown = "";
    if (window != null && window.isShowing()) {
      window.dismiss();
    }
    window = null;
  }

  private TextView label(String text, int color) {
    TextView t = new TextView(activity);
    t.setText(text);
    t.setTextColor(color);
    t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
    t.setShadowLayer(dp(2), 0, dp(1), 0xCC000000);
    t.setSingleLine(true);
    return t;
  }

  /** `vtext\t<x>\t<y>` and a line a readout: `<rgba hex>\t<text>[\t<value>]`. */
  void show(String message) {
    if (message.equals(shown)) {
      return;
    }
    final View root = activity.getWindow().getDecorView();
    if (root.getWindowToken() == null) {
      return;
    }
    shown = message;
    String[] lines = message.split("\n");
    String[] head = lines[0].split("\t", -1);
    int x = Integer.parseInt(head[1]);
    int y = Integer.parseInt(head[2]);
    if (window == null) {
      box = new LinearLayout(activity);
      box.setOrientation(LinearLayout.VERTICAL);
      window = new PopupWindow(box, ViewGroup.LayoutParams.WRAP_CONTENT,
                               ViewGroup.LayoutParams.WRAP_CONTENT, false);
      window.setTouchable(false);
      window.setBackgroundDrawable(new ColorDrawable(0x00000000));
      window.setClippingEnabled(false);
    }
    box.removeAllViews();
    int labelWidth = dp(64);
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", -1);
      if (f.length < 2) {
        continue;
      }
      long rgba = Long.parseLong(f[0], 16);
      /* Blender's RGBA as Android's ARGB. */
      int color = (int) (((rgba & 0xFF) << 24) | ((rgba >> 8) & 0xFFFFFF));
      if (f.length >= 3) {
        /* A statistics row: its label and its value in two columns. */
        LinearLayout row = new LinearLayout(activity);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.addView(label(f[1], color), new LinearLayout.LayoutParams(
            labelWidth, ViewGroup.LayoutParams.WRAP_CONTENT));
        StringBuilder rest = new StringBuilder();
        for (int k = 2; k < f.length; k++) {
          rest.append(k > 2 ? "  " : "").append(f[k]);
        }
        row.addView(label(rest.toString(), color));
        box.addView(row);
      }
      else {
        box.addView(label(f[1], color));
      }
    }
    box.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED);
    int w = box.getMeasuredWidth(), h = box.getMeasuredHeight();
    if (window.isShowing()) {
      window.update(x, y, w, h);
    }
    else {
      window.setWidth(w);
      window.setHeight(h);
      window.showAtLocation(root, Gravity.LEFT | Gravity.TOP, x, y);
    }
  }

  private int dp(float value) {
    return Math.round(TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP, value, activity.getResources().getDisplayMetrics()));
  }
}
