/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.GradientDrawable;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.PopupWindow;
import android.widget.ScrollView;
import android.widget.TextView;

/**
 * -=S=- Touch on Android: a sheet of text and links over everything, for Blender's information
 * dialogs (About: the version, the legal notices, the links), as the iPad's
 * `sharit_info_sheet.mm`. What it says is read from Blender's own popup
 * (`sharit_android_popups.cc`); this only shows it and reports the tap. A tap outside, Back and
 * Close close it. The text can be selected (the build's hash is something people copy); a link
 * row says by its arrow that it leaves the app.
 */
final class SharitInfo {

  private static final int COLOR_SHEET = 0xFF202024;
  private static final int COLOR_ROW = 0xFF2A2A30;
  private static final int COLOR_ACCENT = 0xFF6E9BE0;
  private static final int COLOR_TEXT = 0xFFF2F2F2;
  private static final int COLOR_DIM = 0xFFB4B4BC;

  private final Activity activity;
  private final SharitTouchUi.Sender sender;
  private PopupWindow window;
  private int id = 0;

  SharitInfo(Activity activity, SharitTouchUi.Sender sender) {
    this.activity = activity;
    this.sender = sender;
  }

  /** Blender closed it (`menu_close`). */
  void closed(int closedId) {
    if (id == closedId && window != null) {
      id = 0;
      window.dismiss();
      window = null;
    }
  }

  private void answer(String what) {
    if (id == 0) {
      return;
    }
    final int was = id;
    id = 0;
    if (window != null) {
      window.dismiss();
    }
    window = null;
    sender.send("m\t" + what + "\t" + was);
  }

  void open(String message) {
    final View root = activity.getWindow().getDecorView();
    if (window != null) {
      id = 0;
      window.dismiss();
    }
    String[] lines = message.split("\n");
    String[] head = lines[0].split("\t", -1);
    id = Integer.parseInt(head[1]);
    String title = head.length > 2 ? head[2] : "";
    boolean marked = head.length > 3 && head[3].equals("1");

    FrameLayout backdrop = new FrameLayout(activity);
    backdrop.setBackgroundColor(0x66000000);
    backdrop.setOnClickListener(v -> answer("cancel"));

    LinearLayout card = new LinearLayout(activity);
    card.setOrientation(LinearLayout.VERTICAL);
    card.setBackground(rounded(COLOR_SHEET, 20));
    card.setPadding(dp(22), dp(16), dp(22), dp(18));
    card.setElevation(dp(16));
    card.setClickable(true);

    LinearLayout top = new LinearLayout(activity);
    top.setOrientation(LinearLayout.HORIZONTAL);
    top.setGravity(Gravity.CENTER_VERTICAL);
    TextView t = new TextView(activity);
    t.setText(marked && title.isEmpty() ? "-=S=-" : title);
    t.setTextColor(COLOR_TEXT);
    t.setTextSize(TypedValue.COMPLEX_UNIT_SP, marked && title.isEmpty() ? 26 : 20);
    t.setTypeface(Typeface.DEFAULT_BOLD);
    t.setTextIsSelectable(true);
    top.addView(t, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
    TextView close = new TextView(activity);
    close.setText("Close");
    close.setTextColor(COLOR_TEXT);
    close.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
    close.setGravity(Gravity.CENTER);
    close.setPadding(dp(16), 0, dp(16), 0);
    close.setBackground(rounded(0xFF3A3A40, 12));
    close.setOnClickListener(v -> answer("cancel"));
    top.addView(close, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36)));
    card.addView(top);

    LinearLayout body = new LinearLayout(activity);
    body.setOrientation(LinearLayout.VERTICAL);
    body.setPadding(0, dp(10), 0, 0);
    for (int i = 1; i < lines.length; i++) {
      final String[] f = lines[i].split("\t", -1);
      if (f[0].equals("P") && f.length > 1) {
        TextView p = new TextView(activity);
        p.setText(f[1].replace('\u001f', '\n'));
        p.setTextColor(COLOR_DIM);
        p.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        p.setLineSpacing(0, 1.15f);
        p.setTextIsSelectable(true);
        p.setPadding(0, dp(8), 0, dp(8));
        body.addView(p);
      }
      else if (f[0].equals("L") && f.length > 2) {
        LinearLayout row = new LinearLayout(activity);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setPadding(dp(14), 0, dp(14), 0);
        row.setBackground(rounded(COLOR_ROW, 10));
        TextView label = new TextView(activity);
        label.setText(f[2]);
        label.setTextColor(COLOR_ACCENT);
        label.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        row.addView(label, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
        TextView arrow = new TextView(activity);
        arrow.setText("↗");
        arrow.setTextColor(COLOR_ACCENT);
        arrow.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
        row.addView(arrow);
        row.setOnClickListener(v -> {
          final int was = id;
          id = 0;
          if (window != null) {
            window.dismiss();
          }
          window = null;
          sender.send("m\tpick\t" + was + "\t" + f[1]);
        });
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, dp(46));
        lp.setMargins(0, dp(4), 0, dp(4));
        body.addView(row, lp);
      }
    }
    ScrollView scroll = new ScrollView(activity);
    scroll.addView(body);
    card.addView(scroll, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                                                       ViewGroup.LayoutParams.WRAP_CONTENT));

    int sw = root.getWidth(), sh = root.getHeight();
    FrameLayout.LayoutParams clp = new FrameLayout.LayoutParams(Math.min(dp(560), sw - dp(32)),
                                                                ViewGroup.LayoutParams.WRAP_CONTENT);
    clp.gravity = Gravity.CENTER;
    card.setMinimumHeight(dp(160));
    backdrop.addView(card, clp);
    scroll.setLayoutParams(new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                                                         ViewGroup.LayoutParams.WRAP_CONTENT));
    card.post(() -> {
      if (card.getHeight() > sh - dp(120)) {
        ViewGroup.LayoutParams lp = card.getLayoutParams();
        lp.height = sh - dp(120);
        card.setLayoutParams(lp);
        LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f);
        scroll.setLayoutParams(slp);
      }
    });

    window = new PopupWindow(backdrop, ViewGroup.LayoutParams.MATCH_PARENT,
                             ViewGroup.LayoutParams.MATCH_PARENT, true);
    window.setBackgroundDrawable(new ColorDrawable(0x00000000));
    window.setOnDismissListener(() -> {
      if (id != 0) {
        final int was = id;
        id = 0;
        window = null;
        sender.send("m\tcancel\t" + was);
      }
    });
    window.showAtLocation(root, Gravity.LEFT | Gravity.TOP, 0, 0);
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
