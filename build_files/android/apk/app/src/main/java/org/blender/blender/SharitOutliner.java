/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.app.AlertDialog;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.PorterDuff;
import android.graphics.drawable.GradientDrawable;
import android.text.InputType;
import android.text.TextUtils;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.inputmethod.EditorInfo;
import android.widget.EditText;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupMenu;
import android.widget.PopupWindow;
import android.widget.ScrollView;
import android.widget.TextView;

import java.util.HashMap;
import java.util.Map;

/**
 * -=S=- Touch on Android: the native Outliner over the dock's Outliner (Blender's half:
 * `source/blender/editors/sharit/android/sharit_android_outliner.cc`, which reads Blender's own
 * tree). A row: the disclosure, the icon, the name and the eye. A tap selects (a tap on the
 * selected row adds or takes it from the selection while Shift is held), a hold offers Rename
 * and Delete.
 */
final class SharitOutliner {

  private static final int COLOR_BACK = 0xFF202024;
  private static final int COLOR_SELECTED = 0x420A84FF;
  private static final int COLOR_ACTIVE = 0xFF4772B3;
  private static final int COLOR_TEXT = 0xFFF2F2F2;
  private static final int COLOR_DIM = 0xFF9A9AA2;

  private final Activity activity;
  private final SharitTouchUi.Sender sender;
  private final Map<String, Bitmap> bitmaps = new HashMap<>();

  private PopupWindow window;
  private ScrollView scroll;
  private LinearLayout list;
  private int x, y, w, h;
  private String lastRows = "";
  /** Each touch on a row adds to the selection (the list's own toggle, top right). */
  private boolean extend = false;
  private TextView extendButton;

  SharitOutliner(Activity activity, SharitTouchUi.Sender sender) {
    this.activity = activity;
    this.sender = sender;
  }

  private int dp(float value) {
    return Math.round(TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP, value, activity.getResources().getDisplayMetrics()));
  }

  private GradientDrawable rounded(int color, float radius) {
    GradientDrawable d = new GradientDrawable();
    d.setColor(color);
    d.setCornerRadius(dp(radius));
    return d;
  }

  private Bitmap bitmap(String path) {
    if (path == null || path.isEmpty()) {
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

  /** The dock's Outliner part in window pixels (0 size: closed). */
  void place(int px, int py, int pw, int ph) {
    x = px;
    y = py;
    w = pw;
    h = ph;
    if (w <= 0 || h <= 0) {
      if (window != null) {
        window.dismiss();
      }
      return;
    }
    show();
  }

  private void create() {
    LinearLayout root = new LinearLayout(activity);
    root.setOrientation(LinearLayout.VERTICAL);
    root.setBackground(rounded(COLOR_BACK, 14));
    root.setPadding(dp(6), dp(6), dp(6), dp(6));

    LinearLayout bar = new LinearLayout(activity);
    bar.setOrientation(LinearLayout.HORIZONTAL);
    bar.setGravity(Gravity.CENTER_VERTICAL);
    TextView title = new TextView(activity);
    title.setText("Outliner");
    title.setTextColor(COLOR_DIM);
    title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
    title.setPadding(dp(8), 0, 0, 0);
    bar.addView(title, new LinearLayout.LayoutParams(0, dp(34), 1f));
    title.setGravity(Gravity.CENTER_VERTICAL);
    extendButton = new TextView(activity);
    extendButton.setText("Multi");
    extendButton.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
    extendButton.setGravity(Gravity.CENTER);
    extendButton.setPadding(dp(10), 0, dp(10), 0);
    extendButton.setOnClickListener(v -> {
      extend = !extend;
      extendStyle();
    });
    extendStyle();
    bar.addView(extendButton, new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.WRAP_CONTENT, dp(30)));
    root.addView(bar, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(36)));

    scroll = new ScrollView(activity);
    list = new LinearLayout(activity);
    list.setOrientation(LinearLayout.VERTICAL);
    scroll.addView(list);
    root.addView(scroll, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));

    window = new PopupWindow(root, w, h, false);
    window.setTouchable(true);
  }

  private void extendStyle() {
    extendButton.setTextColor(extend ? COLOR_TEXT : COLOR_DIM);
    extendButton.setBackground(rounded(extend ? COLOR_ACTIVE : 0xFF2C2C31, 8));
  }

  private void show() {
    final View anchor = activity.getWindow().getDecorView();
    if (anchor.getWindowToken() == null) {
      return;
    }
    if (window == null) {
      create();
    }
    if (window.isShowing()) {
      window.update(x, y, w, h);
    }
    else {
      window.setWidth(w);
      window.setHeight(h);
      window.showAtLocation(anchor, Gravity.LEFT | Gravity.TOP, x, y);
      /* Blender sends the rows when its Outliner draws: ask for them again. */
      sender.send("o\tresend");
    }
  }

  /** `ol\t<mode>` and a line per row from Blender. */
  void rows(String message) {
    if (message.equals(lastRows) && list != null && list.getChildCount() > 0) {
      return;
    }
    lastRows = message;
    if (window == null) {
      create();
    }
    list.removeAllViews();
    String[] lines = message.split("\n");
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", -1);
      if (f.length < 5) {
        continue;
      }
      list.addView(row(Integer.parseInt(f[0]), f[1], f[2], f[3], f[4]),
          new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(34)));
    }
  }

  private View row(int depth, String flags, String icon, String name, final String key) {
    final boolean selected = flags.indexOf('s') >= 0;
    final boolean active = flags.indexOf('a') >= 0;
    LinearLayout r = new LinearLayout(activity);
    r.setOrientation(LinearLayout.HORIZONTAL);
    r.setGravity(Gravity.CENTER_VERTICAL);
    r.setPadding(dp(4 + depth * 16), 0, dp(4), 0);
    if (selected || active) {
      r.setBackground(rounded(active && selected ? COLOR_ACTIVE : COLOR_SELECTED, 8));
    }

    TextView chevron = new TextView(activity);
    chevron.setTextColor(COLOR_DIM);
    chevron.setGravity(Gravity.CENTER);
    chevron.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
    if (flags.indexOf('c') >= 0) {
      chevron.setText(flags.indexOf('o') >= 0 ? "▾" : "▸");
      chevron.setOnClickListener(v -> sender.send("o\topen\t" + key));
    }
    r.addView(chevron, new LinearLayout.LayoutParams(dp(26), dp(34)));

    ImageView img = new ImageView(activity);
    Bitmap b = bitmap(icon);
    if (b != null) {
      img.setImageBitmap(b);
      img.setColorFilter(COLOR_TEXT, PorterDuff.Mode.SRC_IN);
    }
    LinearLayout.LayoutParams ilp = new LinearLayout.LayoutParams(dp(18), dp(18));
    ilp.setMargins(0, 0, dp(8), 0);
    r.addView(img, ilp);

    TextView label = new TextView(activity);
    label.setText(name);
    label.setSingleLine(true);
    label.setEllipsize(TextUtils.TruncateAt.END);
    label.setTextColor(flags.indexOf('h') >= 0 ? COLOR_DIM : COLOR_TEXT);
    label.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
    r.addView(label, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

    if (flags.indexOf('e') >= 0) {
      final boolean hidden = flags.indexOf('h') >= 0;
      TextView eye = new TextView(activity);
      eye.setText(hidden ? "◌" : "◉");
      eye.setTextColor(hidden ? COLOR_DIM : COLOR_TEXT);
      eye.setGravity(Gravity.CENTER);
      eye.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
      eye.setOnClickListener(v -> sender.send("o\teye\t" + key));
      r.addView(eye, new LinearLayout.LayoutParams(dp(36), dp(34)));
    }

    r.setOnClickListener(v -> sender.send("o\tselect\t" + key + "\t" + (extend ? "1" : "0")));
    r.setOnLongClickListener(v -> {
      menu(v, key, name);
      return true;
    });
    return r;
  }

  private void menu(View anchor, final String key, final String name) {
    PopupMenu m = new PopupMenu(activity, anchor);
    m.getMenu().add(0, 1, 0, "Rename");
    m.getMenu().add(0, 2, 1, "Delete");
    m.setOnMenuItemClickListener(item -> {
      if (item.getItemId() == 1) {
        rename(key, name);
      }
      else if (item.getItemId() == 2) {
        sender.send("o\tdelete\t" + key);
      }
      return true;
    });
    m.show();
  }

  private void rename(final String key, String name) {
    final EditText edit = new EditText(activity);
    edit.setText(name);
    edit.setSelectAllOnFocus(true);
    edit.setSingleLine(true);
    edit.setInputType(InputType.TYPE_CLASS_TEXT);
    edit.setImeOptions(EditorInfo.IME_ACTION_DONE);
    AlertDialog d = new AlertDialog.Builder(activity)
        .setTitle("Rename")
        .setView(edit)
        .setPositiveButton("OK", (dialog, which) -> {
          String text = edit.getText().toString().trim();
          if (!text.isEmpty()) {
            sender.send("o\trename\t" + key + "\t" + text);
          }
        })
        .setNegativeButton("Cancel", null)
        .create();
    d.show();
    edit.requestFocus();
  }
}
