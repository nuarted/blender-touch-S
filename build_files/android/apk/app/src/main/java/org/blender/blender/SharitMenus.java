/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.PorterDuff;
import android.graphics.drawable.GradientDrawable;
import android.text.TextUtils;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupWindow;
import android.widget.ScrollView;
import android.widget.TextView;

import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * -=S=- Touch on Android: Blender's menus as native lists (Blender's half:
 * `source/blender/editors/sharit/android/sharit_android_popups.cc`). Blender's menu stays open,
 * unseen; a tap on a row runs its button, a tap outside cancels.
 */
final class SharitMenus {

  private static final int COLOR_BACK = 0xF5242428;
  private static final int COLOR_TEXT = 0xFFF2F2F2;
  private static final int COLOR_DIM = 0xFF8E8E96;
  private static final int COLOR_DISABLED = 0xFF5E5E66;
  private static final int COLOR_PRESSED = 0x420A84FF;

  private final Activity activity;
  private final SharitTouchUi.Sender sender;
  private final Map<String, Bitmap> bitmaps = new HashMap<>();

  /** The menu shown (one at a time: a submenu replaces its parent on screen). */
  private PopupWindow window;
  private int shownId = 0;
  /** Dismissed by a pick or by Blender: no cancel is sent. */
  private boolean quiet = false;

  SharitMenus(Activity activity, SharitTouchUi.Sender sender) {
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

  void handle(String message) {
    if (message.startsWith("menu_close\t")) {
      int id = Integer.parseInt(message.substring(11).trim());
      if (id == shownId) {
        dismissQuiet();
      }
      return;
    }
    show(message);
  }


  /** A view's top left in the activity's window (a view in a PopupWindow has its own window). */
  static int[] inActivity(Activity activity, View v) {
    int[] at = new int[2];
    v.getLocationOnScreen(at);
    int[] o = new int[2];
    activity.getWindow().getDecorView().getLocationOnScreen(o);
    at[0] -= o[0];
    at[1] -= o[1];
    return at;
  }

  private View anchorView;
  private long anchorTime;

  /** The next menu Blender opens hangs from `v` (a native button that asked for it). */
  void anchorNext(View v) {
    anchorView = v;
    anchorTime = android.os.SystemClock.uptimeMillis();
  }

  private void dismissQuiet() {
    if (window != null && window.isShowing()) {
      quiet = true;
      window.dismiss();
      quiet = false;
    }
    shownId = 0;
  }

  private void show(String message) {
    String[] lines = message.split("\n");
    String[] head = lines[0].split("\t", -1);
    if (head.length < 6) {
      return;
    }
    final int id = Integer.parseInt(head[1]);
    final String title = head[3];
    int x = Integer.parseInt(head[4]);
    int y = Integer.parseInt(head[5]);

    dismissQuiet();
    /* A menu a native button opened hangs from that button (the iPad's `popups_anchor_next`). */
    final boolean root = head[2].equals("0");
    boolean anchored = false;
    if (root && anchorView != null && android.os.SystemClock.uptimeMillis() - anchorTime < 3000) {
      int[] at = inActivity(activity, anchorView);
      x = at[0];
      y = at[1] + anchorView.getHeight() + dp(6);
      anchored = true;
    }
    anchorView = null;

    LinearLayout list = new LinearLayout(activity);
    list.setOrientation(LinearLayout.VERTICAL);
    list.setPadding(dp(6), dp(6), dp(6), dp(6));
    if (!title.isEmpty()) {
      list.addView(heading(title));
    }
    int width = dp(220);
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", -1);
      if (f.length < 6) {
        continue;
      }
      final String index = f[0];
      String kind = f[1];
      if (kind.equals("-")) {
        View line = new View(activity);
        line.setBackgroundColor(0xFF3A3A40);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, dp(1));
        lp.setMargins(dp(8), dp(4), dp(8), dp(4));
        list.addView(line, lp);
        continue;
      }
      if (kind.equals("h")) {
        list.addView(heading(f[4]));
        continue;
      }
      list.addView(item(id, index, kind, f[2], f[3], f[4], f[5]),
          new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(40)));
      width = Math.max(width, dp(90) + (int) (f[4].length() * dp(8.5f)) +
          (f[5].isEmpty() ? 0 : dp(60)));
    }
    width = Math.min(width, dp(380));

    ScrollView scroll = new ScrollView(activity);
    scroll.setBackground(rounded(COLOR_BACK, 14));
    scroll.addView(list);

    final View anchor = activity.getWindow().getDecorView();
    int screenW = anchor.getWidth(), screenH = anchor.getHeight();
    list.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
        View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED));
    int height = Math.min(list.getMeasuredHeight(), screenH - dp(24));
    x = Math.max(dp(8), Math.min(x, screenW - width - dp(8)));
    y = Math.max(dp(8), Math.min(y, screenH - height - dp(8)));

    /* Focusable: a tap outside only closes the menu (it does not reach Blender underneath). */
    window = new PopupWindow(scroll, width, height, true);
    window.setOutsideTouchable(true);
    window.setTouchable(true);
    window.setElevation(dp(8));
    window.setOnDismissListener(() -> {
      if (!quiet && shownId == id) {
        sender.send("m\tcancel\t" + id);
        shownId = 0;
      }
    });
    shownId = id;
    window.showAtLocation(anchor, Gravity.LEFT | Gravity.TOP, x, y);
  }

  private TextView heading(String text) {
    TextView t = new TextView(activity);
    t.setText(text);
    t.setTextColor(COLOR_DIM);
    t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
    t.setPadding(dp(10), dp(6), dp(10), dp(4));
    return t;
  }

  private View item(final int id, final String index, String kind, String flags, String icon,
      String label, String shortcut) {
    final boolean disabled = flags.indexOf('d') >= 0;
    final boolean checked = flags.indexOf('c') >= 0;
    LinearLayout r = new LinearLayout(activity);
    r.setOrientation(LinearLayout.HORIZONTAL);
    r.setGravity(Gravity.CENTER_VERTICAL);
    r.setPadding(dp(8), 0, dp(8), 0);

    ImageView img = new ImageView(activity);
    Bitmap b = bitmap(icon);
    if (b != null) {
      img.setImageBitmap(b);
      img.setColorFilter(disabled ? COLOR_DISABLED : COLOR_TEXT, PorterDuff.Mode.SRC_IN);
    }
    LinearLayout.LayoutParams ilp = new LinearLayout.LayoutParams(dp(18), dp(18));
    ilp.setMargins(0, 0, dp(10), 0);
    r.addView(img, ilp);

    TextView t = new TextView(activity);
    t.setText(label);
    t.setSingleLine(true);
    t.setEllipsize(TextUtils.TruncateAt.END);
    t.setTextColor(disabled ? COLOR_DISABLED : COLOR_TEXT);
    t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
    r.addView(t, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

    TextView end = new TextView(activity);
    end.setTextColor(COLOR_DIM);
    end.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
    if (kind.equals("s")) {
      end.setText("›");
      end.setTextSize(TypedValue.COMPLEX_UNIT_SP, 20);
    }
    else if (kind.equals("t")) {
      end.setText(checked ? "✓" : "");
      end.setTextColor(COLOR_PRESSED);
      end.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
    }
    else {
      end.setText(shortcut);
    }
    end.setPadding(dp(8), 0, 0, 0);
    r.addView(end);

    if (!disabled) {
      r.setBackground(pressable());
      r.setOnClickListener(v -> {
        sender.send("m\tpick\t" + id + "\t" + index);
        dismissQuiet();
      });
    }
    return r;
  }

  /* ------------------------------------------------------------------ */
  /* Java's own lists in the same look (the iPad's `SKMenuPopover`): the mode, the enums of the
   * header, the scene and workspace pickers, the ≡ buttons' menus. */

  interface Pick {
    void picked(int index);
  }

  /** One entry: {label, icon path or "", "c" when checked}; a label "-" is a separator. */
  void list(View source, String title, List<String[]> items, final Pick pick) {
    dismissQuiet();
    if (localWindow != null && localWindow.isShowing()) {
      localWindow.dismiss();
    }
    LinearLayout list = new LinearLayout(activity);
    list.setOrientation(LinearLayout.VERTICAL);
    list.setPadding(dp(6), dp(6), dp(6), dp(6));
    if (title != null && !title.isEmpty()) {
      list.addView(heading(title));
    }
    int width = dp(200);
    for (int i = 0; i < items.size(); i++) {
      final String[] e = items.get(i);
      if (e[0].equals("-") && e.length > 1 && !e[1].isEmpty()) {
        /* A named separator (the iPad's `separatorWithName:`): a line, then its name. */
        if (i > 0) {
          View line = new View(activity);
          line.setBackgroundColor(0xFF3A3A40);
          LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
              ViewGroup.LayoutParams.MATCH_PARENT, dp(1));
          lp.setMargins(dp(8), dp(4), dp(8), dp(2));
          list.addView(line, lp);
        }
        TextView h = new TextView(activity);
        h.setText(e[1]);
        h.setTextColor(0xFF8E8E93);
        h.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        h.setPadding(dp(10), dp(4), dp(8), dp(2));
        list.addView(h);
        continue;
      }
      if (e[0].equals("-")) {
        View line = new View(activity);
        line.setBackgroundColor(0xFF3A3A40);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, dp(1));
        lp.setMargins(dp(8), dp(4), dp(8), dp(4));
        list.addView(line, lp);
        continue;
      }
      final int index = i;
      LinearLayout r = new LinearLayout(activity);
      r.setOrientation(LinearLayout.HORIZONTAL);
      r.setGravity(Gravity.CENTER_VERTICAL);
      r.setPadding(dp(8), 0, dp(8), 0);
      ImageView img = new ImageView(activity);
      Bitmap b = bitmap(e.length > 1 ? e[1] : "");
      if (b != null) {
        img.setImageBitmap(b);
        img.setColorFilter(COLOR_TEXT, PorterDuff.Mode.SRC_IN);
      }
      LinearLayout.LayoutParams ilp = new LinearLayout.LayoutParams(dp(18), dp(18));
      ilp.setMargins(0, 0, dp(10), 0);
      r.addView(img, ilp);
      TextView t = new TextView(activity);
      t.setText(e[0]);
      t.setSingleLine(true);
      t.setEllipsize(TextUtils.TruncateAt.END);
      t.setTextColor(COLOR_TEXT);
      t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
      r.addView(t, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
      TextView end = new TextView(activity);
      end.setText(e.length > 2 && e[2].contains("c") ? "✓"
          : e.length > 2 && e[2].contains("s") ? "›" : "");
      end.setTextColor(COLOR_PRESSED);
      end.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
      end.setPadding(dp(8), 0, 0, 0);
      r.addView(end);
      r.setBackground(pressable());
      r.setOnClickListener(v -> {
        if (localWindow != null) {
          localWindow.dismiss();
        }
        pick.picked(index);
      });
      list.addView(r, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(40)));
      width = Math.max(width, dp(90) + (int) (e[0].length() * dp(8.5f)));
    }
    width = Math.min(width, dp(380));
    ScrollView scroll = new ScrollView(activity);
    scroll.setBackground(rounded(COLOR_BACK, 14));
    scroll.addView(list);
    final View anchor = activity.getWindow().getDecorView();
    int screenW = anchor.getWidth(), screenH = anchor.getHeight();
    list.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
        View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED));
    int height = Math.min(list.getMeasuredHeight(), screenH - dp(24));
    int[] at = inActivity(activity, source);
    int x = Math.max(dp(8), Math.min(at[0], screenW - width - dp(8)));
    int y = at[1] + source.getHeight() + dp(6);
    if (y + height > screenH - dp(8)) {
      y = Math.max(dp(8), at[1] - height - dp(6));
    }
    localWindow = new PopupWindow(scroll, width, height, true);
    localWindow.setOutsideTouchable(true);
    localWindow.setElevation(dp(8));
    localWindow.showAtLocation(anchor, Gravity.LEFT | Gravity.TOP, x, y);
  }

  private PopupWindow localWindow;

  private android.graphics.drawable.StateListDrawable pressable() {
    android.graphics.drawable.StateListDrawable s = new android.graphics.drawable.StateListDrawable();
    s.addState(new int[] {android.R.attr.state_pressed}, rounded(COLOR_PRESSED, 8));
    s.addState(new int[] {}, rounded(0x00000000, 8));
    return s;
  }
}
