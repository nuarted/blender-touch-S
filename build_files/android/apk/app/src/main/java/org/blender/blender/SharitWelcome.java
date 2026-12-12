/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.PorterDuff;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.GradientDrawable;
import android.text.TextUtils;
import android.text.format.DateUtils;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.Menu;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupMenu;
import android.widget.PopupWindow;
import android.widget.ScrollView;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.List;

/**
 * -=S=- Touch on Android: Blender's splash screen as a native welcome sheet, as the iPad's
 * `sharit_welcome.mm` (Blender's half: `sharit_android_welcome.cc`): the app's title, New File
 * (the General template), Choose a Template, the recent files with their thumbnails, Open and
 * Recover Last Session. A tap outside and Close take it away.
 */
final class SharitWelcome {

  private static final int COLOR_SHEET = 0xFF202024;
  private static final int COLOR_ROW = 0xFF2A2A30;
  private static final int COLOR_ACCENT = 0x420A84FF;
  private static final int COLOR_TEXT = 0xFFF2F2F2;
  private static final int COLOR_DIM = 0xFF9A9AA2;

  private final Activity activity;
  private final SharitTouchUi.Sender sender;
  private PopupWindow window;
  private boolean chosen = false;

  SharitWelcome(Activity activity, SharitTouchUi.Sender sender) {
    this.activity = activity;
    this.sender = sender;
  }

  /** `welcome_close`: a file load withdrew it. */
  void close() {
    chosen = true;
    if (window != null && window.isShowing()) {
      window.dismiss();
    }
    window = null;
  }

  private void choose(String what) {
    if (chosen) {
      return;
    }
    chosen = true;
    if (window != null) {
      window.dismiss();
    }
    window = null;
    sender.send("welcome\t" + what);
  }

  void open(final String message) {
    final View root = activity.getWindow().getDecorView();
    if (root.getWindowToken() == null || root.getWidth() == 0) {
      /* At launch: once Blender's window is up. */
      root.postDelayed(() -> open(message), 200);
      return;
    }
    close();
    chosen = false;
    String[] lines = message.split("\n");
    String[] head = lines[0].split("\t", -1);
    boolean lastSession = head.length > 1 && head[1].equals("1");
    final List<String[]> templates = new ArrayList<>();
    List<String[]> recents = new ArrayList<>();
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", -1);
      if (f[0].equals("T") && f.length >= 4) {
        templates.add(f);
      }
      else if (f[0].equals("R") && f.length >= 7) {
        recents.add(f);
      }
    }

    FrameLayout backdrop = new FrameLayout(activity);
    backdrop.setBackgroundColor(0x66000000);
    backdrop.setOnClickListener(v -> choose("close"));

    LinearLayout card = new LinearLayout(activity);
    card.setOrientation(LinearLayout.VERTICAL);
    card.setBackground(rounded(COLOR_SHEET, 20));
    card.setPadding(dp(22), dp(20), dp(22), dp(18));
    card.setElevation(dp(16));
    card.setClickable(true);

    LinearLayout top = new LinearLayout(activity);
    top.setOrientation(LinearLayout.HORIZONTAL);
    top.setGravity(Gravity.CENTER_VERTICAL);
    TextView title = new TextView(activity);
    title.setText("Blender");
    title.setTextColor(COLOR_TEXT);
    title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 28);
    title.setTypeface(Typeface.DEFAULT_BOLD);
    top.addView(title, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
    TextView closeButton = button("Close", false);
    closeButton.setOnClickListener(v -> choose("close"));
    top.addView(closeButton, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT,
                                                           dp(36)));
    card.addView(top);

    /* New File, Choose a Template. */
    LinearLayout actions = new LinearLayout(activity);
    actions.setOrientation(LinearLayout.HORIZONTAL);
    TextView newFile = button("New File", true);
    newFile.setOnClickListener(v -> choose("new\t"));
    LinearLayout.LayoutParams nlp = new LinearLayout.LayoutParams(0, dp(48), 1f);
    nlp.setMargins(0, 0, dp(8), 0);
    actions.addView(newFile, nlp);
    final TextView template = button("Choose a Template", false);
    template.setOnClickListener(v -> {
      PopupMenu menu = new PopupMenu(activity, template);
      for (int i = 0; i < templates.size(); i++) {
        menu.getMenu().add(Menu.NONE, i, i, templates.get(i)[2]);
      }
      menu.setOnMenuItemClickListener(item -> {
        choose("new\t" + templates.get(item.getItemId())[1]);
        return true;
      });
      menu.show();
    });
    actions.addView(template, new LinearLayout.LayoutParams(0, dp(48), 1f));
    LinearLayout.LayoutParams alp = new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
    alp.setMargins(0, dp(18), 0, dp(14));
    card.addView(actions, alp);

    /* The recent files. */
    TextView recentTitle = new TextView(activity);
    recentTitle.setText(recents.isEmpty() ? "No Recent Files" : "Recent Files");
    recentTitle.setTextColor(COLOR_DIM);
    recentTitle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
    card.addView(recentTitle);
    LinearLayout list = new LinearLayout(activity);
    list.setOrientation(LinearLayout.VERTICAL);
    for (final String[] f : recents) {
      list.addView(recentRow(f));
    }
    ScrollView scroll = new ScrollView(activity);
    scroll.addView(list);
    LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f);
    slp.setMargins(0, dp(6), 0, dp(10));
    card.addView(scroll, slp);

    /* Open, Recover Last Session. */
    LinearLayout more = new LinearLayout(activity);
    more.setOrientation(LinearLayout.HORIZONTAL);
    TextView openButton = button("Open…", false);
    openButton.setOnClickListener(v -> choose("open"));
    LinearLayout.LayoutParams olp = new LinearLayout.LayoutParams(0, dp(44), 1f);
    olp.setMargins(0, 0, dp(8), 0);
    more.addView(openButton, olp);
    TextView recover = button("Recover Last Session", false);
    recover.setEnabled(lastSession);
    recover.setAlpha(lastSession ? 1f : 0.4f);
    recover.setOnClickListener(v -> choose("recover"));
    more.addView(recover, new LinearLayout.LayoutParams(0, dp(44), 1f));
    card.addView(more);

    int sw = root.getWidth(), sh = root.getHeight();
    int w = Math.min(dp(560), sw - dp(32));
    int rowsH = Math.max(1, recents.size()) * dp(68);
    int h = Math.min(sh - dp(120), dp(250) + rowsH);
    FrameLayout.LayoutParams clp = new FrameLayout.LayoutParams(w, h);
    clp.gravity = Gravity.CENTER;
    backdrop.addView(card, clp);

    window = new PopupWindow(backdrop, ViewGroup.LayoutParams.MATCH_PARENT,
                             ViewGroup.LayoutParams.MATCH_PARENT, true);
    window.setBackgroundDrawable(new ColorDrawable(0x00000000));
    /* Back takes it away, as a tap outside. */
    window.setOnDismissListener(() -> {
      if (!chosen) {
        chosen = true;
        sender.send("welcome\tclose");
      }
    });
    window.showAtLocation(root, Gravity.LEFT | Gravity.TOP, 0, 0);
  }

  private View recentRow(final String[] f) {
    LinearLayout row = new LinearLayout(activity);
    row.setOrientation(LinearLayout.HORIZONTAL);
    row.setGravity(Gravity.CENTER_VERTICAL);
    row.setPadding(dp(8), dp(6), dp(10), dp(6));
    boolean exists = f[4].equals("1");
    row.setAlpha(exists ? 1f : 0.45f);

    ImageView thumb = new ImageView(activity);
    thumb.setScaleType(ImageView.ScaleType.CENTER_CROP);
    thumb.setBackground(rounded(COLOR_ROW, 6));
    Bitmap b = f[6].isEmpty() ? null : BitmapFactory.decodeFile(f[6]);
    if (b != null) {
      thumb.setImageBitmap(b);
    }
    LinearLayout.LayoutParams tlp = new LinearLayout.LayoutParams(dp(72), dp(54));
    tlp.setMargins(0, 0, dp(12), 0);
    row.addView(thumb, tlp);

    LinearLayout text = new LinearLayout(activity);
    text.setOrientation(LinearLayout.VERTICAL);
    TextView name = new TextView(activity);
    name.setText(f[2]);
    name.setTextColor(COLOR_TEXT);
    name.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
    name.setSingleLine(true);
    name.setEllipsize(TextUtils.TruncateAt.MIDDLE);
    text.addView(name);
    TextView detail = new TextView(activity);
    String when = "File not found";
    if (exists) {
      long seconds = Long.parseLong(f[5]);
      when = DateUtils.getRelativeTimeSpanString(seconds * 1000L, System.currentTimeMillis(),
                                                 DateUtils.MINUTE_IN_MILLIS).toString();
    }
    detail.setText(when + "  ·  " + f[3]);
    detail.setTextColor(COLOR_DIM);
    detail.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
    detail.setSingleLine(true);
    detail.setEllipsize(TextUtils.TruncateAt.START);
    text.addView(detail);
    row.addView(text, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

    if (exists) {
      row.setOnClickListener(v -> choose("recent\t" + f[1]));
      row.setBackground(rounded(0x00000000, 10));
    }
    row.setLayoutParams(new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                                                      dp(68)));
    return row;
  }

  private TextView button(String text, boolean accent) {
    TextView b = new TextView(activity);
    b.setText(text);
    b.setGravity(Gravity.CENTER);
    b.setTextColor(COLOR_TEXT);
    b.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
    b.setPadding(dp(16), 0, dp(16), 0);
    if (accent) {
      b.setTypeface(Typeface.DEFAULT_BOLD);
    }
    b.setBackground(rounded(accent ? COLOR_ACCENT : 0xFF3A3A40, 12));
    return b;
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
