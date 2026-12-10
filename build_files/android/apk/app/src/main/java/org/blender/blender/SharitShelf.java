/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.GradientDrawable;
import android.text.Editable;
import android.text.InputType;
import android.text.TextUtils;
import android.text.TextWatcher;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.Menu;
import android.view.View;
import android.view.ViewGroup;
import android.view.inputmethod.EditorInfo;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupMenu;
import android.widget.PopupWindow;
import android.widget.TextView;

import java.util.HashMap;
import java.util.Map;

/**
 * -=S=- Touch on Android: the 3D view's asset shelf (Sculpt's and the paint modes' brushes, Pose
 * mode's poses) as a native view at the bottom of the window, as the iPad's
 * `sharit_asset_shelf.mm` (Blender's half: `sharit_android_shelf.cc`): a bar with the catalog
 * tabs as scrolling chips, the catalogs menu and a search field; the assets as a scrolling row
 * of tiles, the active one ringed. A tap on a tile activates it (the brush).
 */
final class SharitShelf {

  private static final int COLOR_GLASS = 0xE0202024;
  private static final int COLOR_CHIP = 0xFF34343A;
  private static final int COLOR_ACCENT = 0xFF4772B3;
  private static final int COLOR_TEXT = 0xFFF2F2F2;
  private static final int COLOR_DIM = 0xFF9A9AA2;

  private final Activity activity;
  private final SharitTouchUi.Sender sender;
  private PopupWindow window;
  private LinearLayout chips, tiles;
  private EditText search;
  private TextView status;
  private String sent = "";
  private String catalogs = "";
  private boolean typing = false;
  private final Map<String, Bitmap> bitmaps = new HashMap<>();
  /** The shelf may be hidden by the person (the drawer's toggle). */
  boolean wanted = true;

  SharitShelf(Activity activity, SharitTouchUi.Sender sender) {
    this.activity = activity;
    this.sender = sender;
  }

  void hide() {
    sent = "";
    if (window != null && window.isShowing()) {
      window.dismiss();
    }
  }

  void handle(String message) {
    if (message.equals(sent)) {
      return;
    }
    sent = message;
    if (!wanted) {
      return;
    }
    if (window == null) {
      create();
    }
    String[] lines = message.split("\n");
    String[] head = lines[0].split("\t", -1);
    String searchText = head.length > 2 ? head[2] : "";
    boolean loading = head.length > 3 && head[3].equals("1");
    if (!typing && !search.getText().toString().equals(searchText)) {
      search.setText(searchText);
    }
    chips.removeAllViews();
    tiles.removeAllViews();
    StringBuilder cat = new StringBuilder();
    int count = 0;
    for (int i = 1; i < lines.length; i++) {
      final String[] f = lines[i].split("\t", -1);
      if (f[0].equals("T") && f.length >= 4) {
        TextView chip = chip(f[2], f[3].equals("1"));
        chip.setOnClickListener(v -> sender.send("shelf\ttab\t" + f[1]));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, dp(32));
        lp.setMargins(0, 0, dp(6), 0);
        chips.addView(chip, lp);
      }
      else if (f[0].equals("A") && f.length >= 5) {
        tiles.addView(tile(f));
        count++;
      }
      else if (f[0].equals("C") && f.length >= 5) {
        cat.append(lines[i]).append('\n');
      }
    }
    catalogs = cat.toString();
    status.setVisibility(count == 0 ? View.VISIBLE : View.GONE);
    status.setText(loading ? "Loading…" : "No assets");
    show();
  }

  private void show() {
    final View root = activity.getWindow().getDecorView();
    if (root.getWindowToken() == null) {
      return;
    }
    int w = Math.min(root.getWidth() - dp(140), dp(900));
    int h = dp(166);
    int x = (root.getWidth() - w) / 2;
    int y = root.getHeight() - h - dp(12);
    if (window.isShowing()) {
      window.update(x, y, w, h);
    }
    else {
      window.setWidth(w);
      window.setHeight(h);
      window.showAtLocation(root, Gravity.LEFT | Gravity.TOP, x, y);
    }
  }

  private void create() {
    LinearLayout box = new LinearLayout(activity);
    box.setOrientation(LinearLayout.VERTICAL);
    box.setBackground(rounded(COLOR_GLASS, 14));
    box.setPadding(dp(10), dp(8), dp(10), dp(8));

    LinearLayout bar = new LinearLayout(activity);
    bar.setOrientation(LinearLayout.HORIZONTAL);
    bar.setGravity(Gravity.CENTER_VERTICAL);
    final TextView menu = chip("☰", false);
    menu.setOnClickListener(v -> catalogsMenu(menu));
    LinearLayout.LayoutParams mlp = new LinearLayout.LayoutParams(dp(40), dp(32));
    mlp.setMargins(0, 0, dp(8), 0);
    bar.addView(menu, mlp);
    HorizontalScrollView chipScroll = new HorizontalScrollView(activity);
    chipScroll.setHorizontalScrollBarEnabled(false);
    chips = new LinearLayout(activity);
    chips.setOrientation(LinearLayout.HORIZONTAL);
    chipScroll.addView(chips);
    bar.addView(chipScroll, new LinearLayout.LayoutParams(0, dp(32), 1f));
    search = new EditText(activity);
    search.setHint("Search");
    search.setHintTextColor(COLOR_DIM);
    search.setTextColor(COLOR_TEXT);
    search.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
    search.setSingleLine(true);
    search.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
    search.setImeOptions(EditorInfo.IME_ACTION_SEARCH | EditorInfo.IME_FLAG_NO_EXTRACT_UI);
    search.setPadding(dp(12), 0, dp(12), 0);
    search.setBackground(rounded(COLOR_CHIP, 16));
    search.addTextChangedListener(new TextWatcher() {
      @Override
      public void beforeTextChanged(CharSequence s, int a, int b, int c) {}

      @Override
      public void onTextChanged(CharSequence s, int a, int b, int c) {}

      @Override
      public void afterTextChanged(Editable s) {
        if (search.hasFocus()) {
          sender.send("shelf\tsearch\t" + s.toString().replace('\t', ' '));
        }
      }
    });
    search.setOnFocusChangeListener((v, focus) -> {
      typing = focus;
      if (!focus && window != null && window.isFocusable()) {
        /* Blender's keys again. */
        window.setFocusable(false);
        window.update();
      }
    });
    search.setOnEditorActionListener((v, action, e) -> {
      search.clearFocus();
      window.setFocusable(false);
      window.update();
      android.view.inputmethod.InputMethodManager imm =
          (android.view.inputmethod.InputMethodManager) activity.getSystemService(
              android.content.Context.INPUT_METHOD_SERVICE);
      imm.hideSoftInputFromWindow(search.getWindowToken(), 0);
      return true;
    });
    LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(dp(180), dp(32));
    slp.setMargins(dp(8), 0, 0, 0);
    bar.addView(search, slp);
    box.addView(bar);

    FrameLayout area = new FrameLayout(activity);
    HorizontalScrollView tileScroll = new HorizontalScrollView(activity);
    tileScroll.setHorizontalScrollBarEnabled(false);
    tiles = new LinearLayout(activity);
    tiles.setOrientation(LinearLayout.HORIZONTAL);
    tiles.setPadding(0, dp(8), 0, 0);
    tileScroll.addView(tiles);
    area.addView(tileScroll);
    status = new TextView(activity);
    status.setTextColor(COLOR_DIM);
    status.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
    status.setGravity(Gravity.CENTER);
    area.addView(status, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                                                      ViewGroup.LayoutParams.MATCH_PARENT));
    box.addView(area, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));

    /* Focusable only while the search is typed into (Blender keeps the keys otherwise). */
    window = new PopupWindow(box, dp(600), dp(166), false);
    window.setBackgroundDrawable(new ColorDrawable(0x00000000));
    window.setTouchable(true);
    window.setInputMethodMode(PopupWindow.INPUT_METHOD_NEEDED);
    /* (A touch, not a click: in a window that can't take focus the first tap of a field that
     * takes focus in touch mode is no click.) */
    search.setOnTouchListener((v, e) -> {
      if (e.getAction() == android.view.MotionEvent.ACTION_DOWN && !window.isFocusable()) {
        window.setFocusable(true);
        window.update();
        search.post(() -> {
          search.requestFocus();
          android.view.inputmethod.InputMethodManager imm =
              (android.view.inputmethod.InputMethodManager) activity.getSystemService(
                  android.content.Context.INPUT_METHOD_SERVICE);
          imm.showSoftInput(search, android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT);
        });
      }
      return false;
    });
    search.setFocusable(true);
    search.setFocusableInTouchMode(true);
  }

  private View tile(final String[] f) {
    LinearLayout t = new LinearLayout(activity);
    t.setOrientation(LinearLayout.VERTICAL);
    t.setGravity(Gravity.CENTER_HORIZONTAL);
    boolean active = f[3].equals("1");
    ImageView img = new ImageView(activity);
    img.setScaleType(ImageView.ScaleType.CENTER_CROP);
    GradientDrawable back = rounded(0xFF2A2A30, 10);
    if (active) {
      back.setStroke(dp(3), COLOR_ACCENT);
    }
    img.setBackground(back);
    img.setPadding(dp(3), dp(3), dp(3), dp(3));
    Bitmap b = bitmap(f[4]);
    if (b != null) {
      img.setImageBitmap(b);
    }
    t.addView(img, new LinearLayout.LayoutParams(dp(76), dp(76)));
    TextView name = new TextView(activity);
    name.setText(f[2]);
    name.setTextColor(active ? COLOR_TEXT : COLOR_DIM);
    name.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
    name.setSingleLine(true);
    name.setEllipsize(TextUtils.TruncateAt.END);
    name.setGravity(Gravity.CENTER);
    t.addView(name, new LinearLayout.LayoutParams(dp(80), ViewGroup.LayoutParams.WRAP_CONTENT));
    t.setOnClickListener(v -> sender.send("shelf\tpick\t" + f[1]));
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(80),
                                                                 ViewGroup.LayoutParams.WRAP_CONTENT);
    lp.setMargins(0, 0, dp(8), 0);
    t.setLayoutParams(lp);
    return t;
  }

  private void catalogsMenu(View anchor) {
    PopupMenu menu = new PopupMenu(activity, anchor);
    final java.util.List<String> paths = new java.util.ArrayList<>();
    for (String line : catalogs.split("\n")) {
      String[] f = line.split("\t", -1);
      if (f.length < 5) {
        continue;
      }
      int depth = Integer.parseInt(f[3]);
      StringBuilder indent = new StringBuilder();
      for (int d = 0; d < depth; d++) {
        indent.append("    ");
      }
      menu.getMenu().add(Menu.NONE, paths.size(), paths.size(), indent + f[2])
          .setCheckable(true).setChecked(f[4].equals("1"));
      paths.add(f[1]);
    }
    if (paths.isEmpty()) {
      menu.getMenu().add(Menu.NONE, -1, 0, "No catalogs").setEnabled(false);
    }
    menu.setOnMenuItemClickListener(item -> {
      if (item.getItemId() >= 0) {
        sender.send("shelf\tcatalog\t" + paths.get(item.getItemId()));
      }
      return true;
    });
    menu.show();
  }

  private TextView chip(String text, boolean on) {
    TextView c = new TextView(activity);
    c.setText(text);
    c.setTextColor(COLOR_TEXT);
    c.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
    c.setGravity(Gravity.CENTER);
    c.setPadding(dp(14), 0, dp(14), 0);
    c.setSingleLine(true);
    c.setBackground(rounded(on ? COLOR_ACCENT : COLOR_CHIP, 16));
    return c;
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
