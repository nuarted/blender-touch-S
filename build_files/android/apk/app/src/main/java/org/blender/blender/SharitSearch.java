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
import android.widget.FrameLayout;
import android.widget.GridLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupWindow;
import android.widget.ScrollView;
import android.widget.TextView;

import java.util.HashMap;
import java.util.Map;

/**
 * -=S=- Touch on Android: one of Blender's searches as a native list, as the iPad's
 * `sharit_search_list.mm` (operator and menu search, an enum search, a data-block picker's search,
 * the node editor's searches). Blender keeps searching: its own text entry takes the keyboard,
 * its own update fills its search box; this shows what the box holds (Blender's half:
 * `sharit_android_popups.cc`).
 *
 * A popover near the top of the window (the keyboard takes the lower half): the text typed so
 * far in a search field's place, the rows (icon, name, the shortcut or menu path as the secondary
 * text, a disabled one dimmed, Blender's active one marked) and a last line when Blender holds
 * more than it lists. A preview grid (a picker with pictures) is a grid of cells. A tap on a row
 * picks it, a tap outside cancels, as Esc does.
 *
 * Blender -> Java: `search\t<id>\t<title>\t<grid columns>`, then
 * `searchrows\t<id>\t<query>\t<active>\t<more>` with `name\tdetail\ticon\tenabled` lines, and
 * `menu_close\t<id>`. Java -> Blender: `m\tspick\t<id>\t<index>`, `m\tcancel\t<id>`.
 */
final class SharitSearch {

  private static final int COLOR_BACK = 0xF5242428;
  private static final int COLOR_FIELD = 0xFF38383E;
  private static final int COLOR_TEXT = 0xFFF2F2F2;
  private static final int COLOR_DIM = 0xFF8E8E96;
  private static final int COLOR_DISABLED = 0xFF5E5E66;
  private static final int COLOR_ACTIVE = 0x554772B3;
  private static final int COLOR_PRESSED = 0x420A84FF;

  private final Activity activity;
  private final SharitTouchUi.Sender sender;
  private final Map<String, Bitmap> bitmaps = new HashMap<>();

  private PopupWindow window;
  private int shownId = 0;
  private int grid = 0;
  private boolean quiet = false;
  private TextView title, query, more;
  private LinearLayout rows;
  private GridLayout cells;

  SharitSearch(Activity activity, SharitTouchUi.Sender sender) {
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

  /** `menu_close\t<id>`: true when it was the search's (closed by Blender). */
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

  /** `search\t<id>\t<title>\t<grid>`: the popover, empty until the box's first rows. */
  void open(String message) {
    String[] f = message.split("\t", -1);
    if (f.length < 4) {
      return;
    }
    dismissQuiet();
    final int id = Integer.parseInt(f[1]);
    shownId = id;
    grid = Integer.parseInt(f[3].trim());

    LinearLayout box = new LinearLayout(activity);
    box.setOrientation(LinearLayout.VERTICAL);
    box.setPadding(dp(10), dp(10), dp(10), dp(10));
    box.setBackground(rounded(COLOR_BACK, 16));

    title = new TextView(activity);
    title.setText(f[2]);
    title.setTextColor(COLOR_DIM);
    title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
    title.setPadding(dp(6), 0, dp(6), dp(6));
    box.addView(title);

    /* The text typed so far (Blender's own entry has the keyboard), in a search field's look. */
    query = new TextView(activity);
    query.setSingleLine(true);
    query.setEllipsize(TextUtils.TruncateAt.START);
    query.setTextColor(COLOR_TEXT);
    query.setHintTextColor(COLOR_DIM);
    query.setHint("🔍  Search");
    query.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
    query.setGravity(Gravity.CENTER_VERTICAL);
    query.setPadding(dp(12), 0, dp(12), 0);
    query.setBackground(rounded(COLOR_FIELD, 10));
    LinearLayout.LayoutParams qlp = new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT, dp(40));
    qlp.setMargins(0, 0, 0, dp(8));
    box.addView(query, qlp);

    ScrollView scroll = new ScrollView(activity);
    if (grid > 0) {
      cells = new GridLayout(activity);
      rows = null;
      scroll.addView(cells);
    }
    else {
      rows = new LinearLayout(activity);
      rows.setOrientation(LinearLayout.VERTICAL);
      cells = null;
      scroll.addView(rows);
    }
    box.addView(scroll, new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));

    more = new TextView(activity);
    more.setText("More results: type to narrow the search");
    more.setTextColor(COLOR_DIM);
    more.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
    more.setPadding(dp(8), dp(6), dp(8), 0);
    more.setVisibility(View.GONE);
    box.addView(more);

    final View anchor = activity.getWindow().getDecorView();
    int w = anchor.getWidth(), h = anchor.getHeight();
    int width = Math.min(dp(grid > 0 ? 520 : 460), w - dp(32));
    /* Near the top of the main editor; the keyboard takes the lower half. */
    int height = Math.max(dp(220), h / 2 - dp(72));
    window = new PopupWindow(box, width, height, false);
    window.setOutsideTouchable(true);
    window.setElevation(dp(10));
    window.setOnDismissListener(() -> {
      if (!quiet && shownId == id) {
        shownId = 0;
        sender.send("m\tcancel\t" + id);
      }
    });
    window.showAtLocation(anchor, Gravity.LEFT | Gravity.TOP, (w - width) / 2, dp(56));
  }

  /** `searchrows\t<id>\t<query>\t<active>\t<more>` and its rows. */
  void rows(String message) {
    String[] lines = message.split("\n");
    String[] head = lines[0].split("\t", -1);
    if (head.length < 5 || window == null || Integer.parseInt(head[1]) != shownId) {
      return;
    }
    final int id = shownId;
    query.setText(head[2]);
    int active = Integer.parseInt(head[3]);
    more.setVisibility(head[4].equals("1") ? View.VISIBLE : View.GONE);
    if (cells != null) {
      cellsFill(lines, id, active);
      return;
    }
    rows.removeAllViews();
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", -1);
      if (f.length < 4) {
        continue;
      }
      final int index = i - 1;
      final boolean enabled = f[3].equals("1");
      LinearLayout r = new LinearLayout(activity);
      r.setOrientation(LinearLayout.HORIZONTAL);
      r.setGravity(Gravity.CENTER_VERTICAL);
      r.setPadding(dp(8), 0, dp(8), 0);
      ImageView img = new ImageView(activity);
      Bitmap b = bitmap(f[2]);
      if (b != null) {
        img.setImageBitmap(b);
        img.setColorFilter(enabled ? COLOR_TEXT : COLOR_DISABLED, PorterDuff.Mode.SRC_IN);
      }
      LinearLayout.LayoutParams ilp = new LinearLayout.LayoutParams(dp(18), dp(18));
      ilp.setMargins(0, 0, dp(10), 0);
      r.addView(img, ilp);
      TextView t = new TextView(activity);
      t.setText(f[0]);
      t.setSingleLine(true);
      t.setEllipsize(TextUtils.TruncateAt.END);
      t.setTextColor(enabled ? COLOR_TEXT : COLOR_DISABLED);
      t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
      r.addView(t, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
      if (!f[1].isEmpty()) {
        TextView d = new TextView(activity);
        d.setText(f[1]);
        d.setSingleLine(true);
        d.setEllipsize(TextUtils.TruncateAt.START);
        d.setTextColor(COLOR_DIM);
        d.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        d.setPadding(dp(10), 0, 0, 0);
        d.setMaxWidth(dp(220));
        r.addView(d);
      }
      if (index == active) {
        r.setBackground(rounded(COLOR_ACTIVE, 8));
      }
      if (enabled) {
        r.setOnClickListener(v -> pick(id, index));
      }
      rows.addView(r, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(40)));
    }
    if (lines.length <= 1) {
      TextView none = new TextView(activity);
      none.setText("No results");
      none.setTextColor(COLOR_DIM);
      none.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
      none.setPadding(dp(10), dp(10), dp(10), dp(10));
      rows.addView(none);
    }
  }

  /** The preview grid: Blender's column count, fewer while a cell would be under 76 dp. */
  private void cellsFill(String[] lines, final int id, int active) {
    cells.removeAllViews();
    int width = window.getWidth() - dp(20);
    int columns = Math.max(1, Math.min(grid, width / dp(76)));
    int cell = width / columns;
    cells.setColumnCount(columns);
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", -1);
      if (f.length < 4) {
        continue;
      }
      final int index = i - 1;
      LinearLayout c = new LinearLayout(activity);
      c.setOrientation(LinearLayout.VERTICAL);
      c.setGravity(Gravity.CENTER_HORIZONTAL);
      c.setPadding(dp(4), dp(4), dp(4), dp(4));
      ImageView img = new ImageView(activity);
      img.setScaleType(ImageView.ScaleType.FIT_CENTER);
      img.setBackground(rounded(COLOR_FIELD, 8));
      Bitmap b = bitmap(f[2]);
      if (b != null) {
        img.setImageBitmap(b);
      }
      c.addView(img, new LinearLayout.LayoutParams(cell - dp(8), cell - dp(8)));
      TextView t = new TextView(activity);
      t.setText(f[0]);
      t.setMaxLines(2);
      t.setEllipsize(TextUtils.TruncateAt.MIDDLE);
      t.setGravity(Gravity.CENTER_HORIZONTAL);
      t.setTextColor(COLOR_TEXT);
      t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
      c.addView(t);
      if (index == active) {
        c.setBackground(rounded(COLOR_ACTIVE, 10));
      }
      c.setOnClickListener(v -> pick(id, index));
      GridLayout.LayoutParams lp = new GridLayout.LayoutParams();
      lp.width = cell;
      cells.addView(c, lp);
    }
  }

  private void pick(int id, int index) {
    sender.send("m\tspick\t" + id + "\t" + index);
    dismissQuiet();
  }
}
