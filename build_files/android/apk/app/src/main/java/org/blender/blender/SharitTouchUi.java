/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.os.Handler;
import android.os.Looper;
import android.view.MotionEvent;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.HorizontalScrollView;
import android.widget.LinearLayout;
import android.widget.PopupWindow;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/**
 * -=S=- Touch on Android: the Java half of the native controls (Blender's half is
 * `source/blender/editors/sharit/android/sharit_android.cc`).
 *
 * The running tool's bar, after the iPad's (`sharit_tool_bar.mm`): while a modal tool runs (Move,
 * Bevel, Loop Cut...) a bar at the bottom shows its keys, with Cancel at the leading end and
 * Confirm at the trailing end, both always there. A tap presses the key in Blender, so what it
 * does is the tool's own.
 *
 * NativeActivity hands its window's surface to native code, so views added to the activity are
 * never drawn: the controls live in a PopupWindow, a window of their own above Blender's.
 */
final class SharitTouchUi {

  /** Blender's half: runs on Blender's thread at its next turn. */
  interface Sender {
    void send(String command);
  }

  private static final int KIND_KEY = 0;
  private static final int KIND_HOLD = 1;
  private static final int KIND_STEPPER = 2;

  private static final int COLOR_BAR = 0xEE242428;
  private static final int COLOR_BUTTON = 0xFF3A3A40;
  private static final int COLOR_ON = 0x420A84FF;
  private static final int COLOR_CONFIRM = 0xFF4772B3;
  private static final int COLOR_TEXT = 0xFFF2F2F2;

  private final Activity activity;
  private final Sender sender;

  private PopupWindow barWindow;
  private LinearLayout bar;
  private LinearLayout keys;
  /** The modifier keys the bar holds down now (their wmEvent types). */
  private final Set<Integer> held = new HashSet<>();
  private String shown = "";

  /** The Properties tabs as native rows (`SharitPanels.java`). */
  private final SharitPanels panels;
  /** Classic Touch's header groups and tool column (`SharitLayout.java`). */
  private final SharitLayout layout;
  private final SharitOutliner outliner;
  private final SharitMenus menus;
  private final SharitSearch search;
  private final SharitPie pie;
  final SharitBrushPie brushPie;
  private final SharitPanels popover;
  /** A game controller's sticks and buttons (gamepad navigation). */
  final SharitPadInput padInput;

  SharitTouchUi(Activity activity, Sender sender) {
    this.activity = activity;
    this.sender = sender;
    this.panels = new SharitPanels(activity, sender);
    this.menus = new SharitMenus(activity, sender);
    this.search = new SharitSearch(activity, sender);
    this.pie = new SharitPie(activity, sender);
    this.brushPie = new SharitBrushPie(activity, sender);
    this.layout = new SharitLayout(activity, sender, panels, menus);
    this.panels.menus = menus;
    this.outliner = new SharitOutliner(activity, sender);
    this.layout.undoPlaced = (x, y, w, h) -> {
      /* The puck's home (the iPad's `sk_placePuckHome`): its dot the standard gap right of Undo
       * and Redo, level with their middle, until it is dragged somewhere else. */
      if (!puckHomeFollows || puckOpen) {
        return;
      }
      if (puckLifted) {
        /* Kept above the open drawer: the home moves, the puck goes there once it closes. */
        puckHomeCX = x + w + dp(8) + dp(22);
        puckHomeCY = y + h / 2;
        return;
      }
      puckX = x + w + dp(8);
      puckY = y + h / 2 - dp(22);
      if (puckWindow != null && puckWindow.isShowing()) {
        puckWindow.update(puckX, puckY, -1, -1);
        puckDrawerRoom();
      }
    };
    this.popover = new SharitPanels(activity, sender, true);
    this.popover.menus = menus;
    this.prefs = new SharitPanels(activity, sender, false, true);
    this.prefs.menus = menus;
    this.welcome = new SharitWelcome(activity, sender);
    this.files = new SharitFiles(activity, sender);
    this.info = new SharitInfo(activity, sender);
    this.drag = new SharitDrag(activity);
    this.strip = new SharitStrip(activity, sender);
    this.channels = new SharitChannels(activity, sender);
    this.nodeTools = new SharitNodeTools(activity, sender);
    this.padInput = new SharitPadInput(sender);
    this.viewText = new SharitViewText(activity);
    this.shelf = new SharitShelf(activity, sender);
  }

  /** The asset shelf (brushes) at the bottom. */
  private final SharitShelf shelf;

  /** The file sheet standing in for Blender's File Browser as a selector. */
  private final SharitFiles files;

  /** Blender's information dialogs (About) as a sheet. */
  private final SharitInfo info;

  /** A drag's picture, name and drop tip above the finger. */
  private final SharitDrag drag;
  /** The canvases' frame strips and time rulers (`strip`). */
  private final SharitStrip strip;
  /** The animation editors' channels as a native list (`chan`). */
  private final SharitChannels channels;
  /** The node editors' tool control and backdrop buttons (`ntool`). */
  private final SharitNodeTools nodeTools;

  /** The 3D view's info text as readouts. */
  private final SharitViewText viewText;

  /** The welcome sheet standing in for Blender's splash. */
  private final SharitWelcome welcome;

  /** Touch's Preferences sheet (`prefs_open`, `prefs_state`, `prf` rows). */
  private final SharitPanels prefs;

  /** From Blender's thread (BlenderActivity.sharitUi). */
  void post(final String message) {
    activity.runOnUiThread(() -> handle(message));
  }

  private void handle(String message) {
    if (message.startsWith("hdr\t")) {
      layout.header(message);
    }
    else if (message.startsWith("dhd\t")) {
      layout.drawerHeader(message);
    }
    else if (message.startsWith("panebar\t")) {
      layout.paneBar(message);
    }
    else if (message.startsWith("mainbar\t")) {
      layout.mainBar(message);
    }
    else if (message.startsWith("tools\t")) {
      layout.tools(message);
    }
    else if (message.startsWith("drawertop\t")) {
      try {
        drawerTopDp = Integer.parseInt(message.substring(10).trim());
      }
      catch (NumberFormatException e) {
        drawerTopDp = 0;
      }
      puckDrawerRoom();
    }
    else if (message.startsWith("dock\t")) {
      panels.dock(message);
      String[] f = message.split("\t");
      if (f.length >= 9) {
        outliner.place(Integer.parseInt(f[5]), Integer.parseInt(f[6]), Integer.parseInt(f[7]),
            Integer.parseInt(f[8]));
      }
    }
    else if (message.startsWith("menu\t")) {
      menus.handle(message);
    }
    else if (message.startsWith("searchrows\t")) {
      search.rows(message);
    }
    else if (message.startsWith("vtext\t")) {
      viewText.show(message);
    }
    else if (message.equals("vtext_hide")) {
      viewText.hide();
    }
    else if (message.startsWith("chan\t")) {
      channels.handle(message);
    }
    else if (message.startsWith("strip\t")) {
      strip.handle(message);
    }
    else if (message.startsWith("ntool\t")) {
      nodeTools.handle(message);
    }
    else if (message.startsWith("nsample\t")) {
      nodeTools.sample(message);
    }
    else if (message.startsWith("cstat\t")) {
      strip.status(message);
    }
    else if (message.startsWith("drag\t")) {
      drag.show(message);
    }
    else if (message.equals("drag_hide")) {
      drag.hide();
    }
    else if (message.startsWith("info\t")) {
      info.open(message);
    }
    else if (message.startsWith("alert\t")) {
      alertShow(message);
    }
    else if (message.startsWith("numpad\t")) {
      SharitNumberPad.showForBlender(activity, message, sender);
    }
    else if (message.equals("numpad_close")) {
      SharitNumberPad.closeQuietly();
    }
    else if (message.startsWith("brushpie\t") || message.equals("brushpie")) {
      brushPie.state(message);
    }
    else if (message.startsWith("pie\t")) {
      pie.open(message);
    }
    else if (message.startsWith("search\t")) {
      search.open(message);
    }
    else if (message.startsWith("menu_close\t")) {
      search.closed(Integer.parseInt(message.substring(11).trim()));
      pie.closed(Integer.parseInt(message.substring(11).trim()));
      alertClosed(Integer.parseInt(message.substring(11).trim()));
      info.closed(Integer.parseInt(message.substring(11).trim()));
      menus.handle(message);
      popover.popoverClosed(Integer.parseInt(message.substring(11).trim()));
    }
    else if (message.startsWith("popopen\t")) {
      popover.popoverOpen(message);
    }
    else if (message.startsWith("pop\t")) {
      popover.handle(message);
    }
    else if (message.startsWith("shelf\t")) {
      shelf.handle(message);
    }
    else if (message.equals("shelf_hide")) {
      shelf.hide();
    }
    else if (message.startsWith("files\t")) {
      files.open(message);
    }
    else if (message.startsWith("files_lib\t")) {
      files.library(message);
    }
    else if (message.equals("files_close")) {
      files.close();
    }
    else if (message.startsWith("fil\t")) {
      files.options(message);
    }
    else if (message.startsWith("welcome\t")) {
      welcome.open(message);
    }
    else if (message.equals("welcome_close")) {
      welcome.close();
    }
    else if (message.startsWith("prefs_open\t")) {
      prefs.prefsOpen(message);
    }
    else if (message.startsWith("prefs_state\t")) {
      prefs.prefsState(message);
    }
    else if (message.startsWith("prf\t")) {
      prefs.handle(message);
    }
    else if (message.startsWith("status\t")) {
      statusShow(message);
    }
    else if (message.startsWith("editors")) {
      layout.editors(message);
    }
    else if (message.startsWith("drawerstate\t")) {
      layout.drawerState(message);
    }
    else if (message.startsWith("reports")) {
      reportsShow(message);
    }
    else if (message.startsWith("redo\t")) {
      redoShow(message.substring(5));
    }
    else if (message.startsWith("ol\t")) {
      outliner.rows(message);
    }
    else if (message.startsWith("icon\t")) {
      layout.icons(message);
      panels.icons(message);
    }
    else if (message.startsWith("file\t")) {
      layout.file(message);
    }
    else if (message.startsWith("pick\t") && files.pick(message)) {
    }
    else if (message.startsWith("pick\t") && layout.pick(message)) {
      /* The header's picker (the workspace, the scene). */
    }
    else if (message.startsWith("pick\t") && prefs.popoverShown()) {
      prefs.handle(message);
    }
    else if (message.startsWith("pan") || message.startsWith("pick\t")) {
      panels.handle(message);
    }
    else if (message.startsWith("workwith\t")) {
      layout.workWith(message);
      String[] f = message.split("\t");
      boolean hide = f.length > 2 && f[2].equals("1");
      if (hide != puckHidden) {
        puckHidden = hide;
        if (hide) {
          if (puckWindow != null && puckWindow.isShowing()) {
            puckWindow.dismiss();
          }
        }
        else {
          puckShow();
        }
      }
    }
    else if (message.startsWith("axis\t")) {
      axisShow(message);
    }
    else if (message.startsWith("mods ")) {
      puckState(message);
      panels.showHandle();
      layout.start();
    }
    else if (message.startsWith("bar_hide")) {
      barHide();
    }
    else if (message.startsWith("bar\t")) {
      barShow(message);
    }
  }

  /* ------------------------------------------------------------------ */
  /* Drawing helpers. */

  private int dp(float value) {
    return Math.round(TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP, value, activity.getResources().getDisplayMetrics()));
  }

  private GradientDrawable rounded(int color, float radius_dp) {
    GradientDrawable d = new GradientDrawable();
    d.setColor(color);
    d.setCornerRadius(dp(radius_dp));
    return d;
  }

  private TextView button(String text, int color) {
    TextView b = new TextView(activity);
    b.setText(text);
    b.setTextColor(COLOR_TEXT);
    b.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
    b.setGravity(Gravity.CENTER);
    b.setSingleLine(true);
    b.setPadding(dp(14), 0, dp(14), 0);
    b.setMinWidth(dp(44));
    b.setBackground(rounded(color, 12));
    b.setClickable(true);
    LinearLayout.LayoutParams lp =
        new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(44));
    lp.setMargins(dp(3), 0, dp(3), 0);
    b.setLayoutParams(lp);
    return b;
  }

  private void key(int type, int modifier, boolean press, boolean release) {
    sender.send("key " + type + " " + (press ? 1 : 0) + " " + (release ? 1 : 0) + " " + modifier);
  }

  /* ------------------------------------------------------------------ */
  /* The running tool's bar. */

  private void barCreate() {
    bar = new LinearLayout(activity);
    bar.setOrientation(LinearLayout.HORIZONTAL);
    bar.setGravity(Gravity.CENTER_VERTICAL);
    bar.setPadding(dp(6), dp(6), dp(6), dp(6));
    bar.setBackground(rounded(COLOR_BAR, 26));
    bar.setElevation(dp(8));

    TextView cancel = button("Cancel", COLOR_BUTTON);
    cancel.setOnClickListener(v -> sender.send("cancel"));
    bar.addView(cancel);

    HorizontalScrollView scroll = new HorizontalScrollView(activity);
    scroll.setHorizontalScrollBarEnabled(false);
    LinearLayout.LayoutParams slp =
        new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1.0f);
    scroll.setLayoutParams(slp);
    keys = new LinearLayout(activity);
    keys.setOrientation(LinearLayout.HORIZONTAL);
    keys.setGravity(Gravity.CENTER_VERTICAL);
    scroll.addView(keys);
    bar.addView(scroll);

    TextView confirm = button("Confirm", COLOR_CONFIRM);
    confirm.setTypeface(confirm.getTypeface(), android.graphics.Typeface.BOLD);
    confirm.setOnClickListener(v -> sender.send("confirm"));
    bar.addView(confirm);

    barWindow = new PopupWindow(bar, ViewGroup.LayoutParams.WRAP_CONTENT,
                                ViewGroup.LayoutParams.WRAP_CONTENT, false);
    barWindow.setTouchable(true);
    barWindow.setOutsideTouchable(false);
    barWindow.setClippingEnabled(true);
  }

  private View entryView(final int kind, final boolean on, final int type, final int typeDown,
                         final int modifier, final String label)
  {
    if (kind == KIND_STEPPER) {
      LinearLayout row = new LinearLayout(activity);
      row.setOrientation(LinearLayout.HORIZONTAL);
      row.setGravity(Gravity.CENTER_VERTICAL);
      TextView name = new TextView(activity);
      name.setText(label);
      name.setTextColor(COLOR_TEXT);
      name.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
      name.setPadding(dp(10), 0, dp(4), 0);
      row.addView(name);
      TextView less = button("−", COLOR_BUTTON);
      less.setOnClickListener(v -> key(typeDown, modifier, true, true));
      row.addView(less);
      TextView more = button("+", COLOR_BUTTON);
      more.setOnClickListener(v -> key(type, modifier, true, true));
      row.addView(more);
      return row;
    }
    if (kind == KIND_HOLD) {
      final TextView toggle = button(label, held.contains(type) ? COLOR_ON : COLOR_BUTTON);
      toggle.setOnClickListener(v -> {
        if (held.contains(type)) {
          held.remove(type);
          toggle.setBackground(rounded(COLOR_BUTTON, 12));
          key(type, 0, false, true);
        }
        else {
          held.add(type);
          toggle.setBackground(rounded(COLOR_ON, 12));
          key(type, 0, true, false);
        }
      });
      return toggle;
    }
    TextView b = button(label, on ? COLOR_ON : COLOR_BUTTON);
    /* Blender says what is on: the look follows its list at the next message. */
    b.setOnClickListener(v -> key(type, modifier, true, true));
    return b;
  }

  private void barShow(String message) {
    if (message.equals(shown) && barWindow != null && barWindow.isShowing()) {
      return;
    }
    final boolean same_tool = !shown.isEmpty() &&
        shown.substring(0, shown.indexOf('\n') + 1).equals(
            message.substring(0, message.indexOf('\n') + 1));
    shown = message;
    if (!same_tool) {
      releaseHeld();
    }
    if (bar == null) {
      barCreate();
    }
    keys.removeAllViews();
    String[] lines = message.split("\n");
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", 6);
      if (f.length < 6) {
        continue;
      }
      try {
        keys.addView(entryView(Integer.parseInt(f[0]), f[1].equals("1"),
                               Integer.parseInt(f[2]), Integer.parseInt(f[3]),
                               Integer.parseInt(f[4]), f[5]));
      }
      catch (NumberFormatException e) {
        /* A row Java cannot read is left out rather than drawn wrong. */
      }
    }
    final View anchor = activity.getWindow().getDecorView();
    final int width = anchor.getWidth();
    final int max = Math.max(dp(240), width - 2 * dp(76));
    bar.measure(View.MeasureSpec.makeMeasureSpec(max, View.MeasureSpec.AT_MOST),
                View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED));
    final int w = Math.min(bar.getMeasuredWidth(), max);
    if (barWindow.isShowing()) {
      barWindow.update(0, dp(16), w, ViewGroup.LayoutParams.WRAP_CONTENT);
    }
    else if (anchor.getWindowToken() != null) {
      barWindow.setWidth(w);
      barWindow.showAtLocation(anchor, Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL, 0, dp(16));
    }
  }

  private void releaseHeld() {
    for (int type : new ArrayList<>(held)) {
      key(type, 0, false, true);
    }
    held.clear();
  }

  private void barHide() {
    shown = "";
    releaseHeld();
    if (barWindow != null && barWindow.isShowing()) {
      barWindow.dismiss();
    }
  }
  /* ------------------------------------------------------------------ */
  /* The bottom row (the iPad's `_redo_button` and `_status_row`): Adjust Last Operation's capsule
   * at the left, in line with the tool column; the report capsule and the running job in the
   * middle, right of it. A report shows as long as Blender's banner would; an error stays until
   * its capsule is tapped, which lists the recent reports. */

  private static final int COLOR_RED = 0xFFFF453A, COLOR_YELLOW = 0xFFFFD60A;
  private static final int COLOR_GLASS = 0xE0202024;

  private PopupWindow redoWindow, statusWindow;
  private LinearLayout redoView, statusRow, reportView, jobView;
  private String redoName = "";

  private ImageView iconView(String name, int tint) {
    ImageView img = new ImageView(activity);
    String path = layout.iconOf(name);
    if (path != null) {
      img.setImageBitmap(android.graphics.BitmapFactory.decodeFile(path));
      img.setColorFilter(tint, android.graphics.PorterDuff.Mode.SRC_IN);
    }
    return img;
  }

  private TextView text(String t) {
    TextView v = new TextView(activity);
    v.setText(t);
    v.setTextColor(0xFFF2F2F2);
    v.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
    v.setSingleLine(true);
    v.setEllipsize(android.text.TextUtils.TruncateAt.END);
    return v;
  }

  private LinearLayout capsule() {
    LinearLayout c = new LinearLayout(activity);
    c.setOrientation(LinearLayout.HORIZONTAL);
    c.setGravity(Gravity.CENTER_VERTICAL);
    c.setPadding(dp(16), 0, dp(18), 0);
    c.setBackground(rounded(COLOR_GLASS, 22));
    return c;
  }

  private void redoShow(String name) {
    redoName = name;
    final View anchor = activity.getWindow().getDecorView();
    if (name.isEmpty() || anchor.getWindowToken() == null) {
      if (redoWindow != null) {
        redoWindow.dismiss();
      }
      bottomPlace();
      return;
    }
    if (redoWindow == null) {
      redoView = capsule();
      redoView.setOnClickListener(v -> {
        if (popover.popoverShown()) {
          return;
        }
        int[] at = SharitMenus.inActivity(activity, v);
        popover.popoverOpenAt("sharit_last_operator", at[0], at[1] - dp(8));
      });
      redoWindow = new PopupWindow(redoView, ViewGroup.LayoutParams.WRAP_CONTENT, dp(44), false);
      redoWindow.setTouchable(true);
    }
    redoView.removeAllViews();
    LinearLayout.LayoutParams ilp = new LinearLayout.LayoutParams(dp(16), dp(16));
    ilp.setMargins(0, 0, dp(8), 0);
    redoView.addView(iconView("DOWNARROW_HLT", 0xFFF2F2F2), ilp);
    TextView t = text(name);
    t.setMaxWidth(dp(270));
    redoView.addView(t);
    if (!redoWindow.isShowing()) {
      redoWindow.showAtLocation(anchor, Gravity.LEFT | Gravity.BOTTOM, dp(16), dp(10));
    }
    bottomPlace();
  }

  private void statusShow(String message) {
    String[] f = message.split("\t", -1);
    if (f.length < 8) {
      return;
    }
    final View anchor = activity.getWindow().getDecorView();
    if (anchor.getWindowToken() == null) {
      return;
    }
    final int kind = Integer.parseInt(f[1]);
    final String report = f[2];
    final boolean job = f[3].equals("1");
    final int progress = Integer.parseInt(f[4]);
    final boolean canCancel = f[6].equals("1");
    final String jobName = f[7];
    if (statusWindow == null) {
      statusRow = new LinearLayout(activity);
      statusRow.setOrientation(LinearLayout.HORIZONTAL);
      statusWindow = new PopupWindow(statusRow, ViewGroup.LayoutParams.WRAP_CONTENT,
                                     ViewGroup.LayoutParams.WRAP_CONTENT, false);
      statusWindow.setTouchable(true);
    }
    statusRow.removeAllViews();
    if (!report.isEmpty()) {
      reportView = capsule();
      int tint = kind >= 2 ? COLOR_RED : kind == 1 ? COLOR_YELLOW : 0xFFF2F2F2;
      LinearLayout.LayoutParams ilp = new LinearLayout.LayoutParams(dp(18), dp(18));
      ilp.setMargins(0, 0, dp(8), 0);
      reportView.addView(iconView(kind >= 2 ? "CANCEL" : kind == 1 ? "ERROR" : "INFO", tint), ilp);
      TextView t = text(report);
      t.setMaxWidth(dp(400));
      /* -=S=- 1.04 (12-09): a long report wraps, never cut; the capsule grows. */
      t.setSingleLine(false);
      t.setMaxLines(6);
      t.setEllipsize(null);
      reportView.setPadding(dp(16), dp(10), dp(18), dp(10));
      reportView.setMinimumHeight(dp(44));
      reportView.addView(t);
      reportView.setOnClickListener(v -> sender.send("p\treports\t0\t-1\t"));
      statusRow.addView(reportView, new LinearLayout.LayoutParams(
          ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
    }
    if (job) {
      jobView = capsule();
      jobView.setPadding(dp(18), 0, dp(4), 0);
      jobView.addView(text(jobName));
      android.widget.ProgressBar bar = new android.widget.ProgressBar(
          activity, null, android.R.attr.progressBarStyleHorizontal);
      bar.setMax(1000);
      bar.setProgress(progress);
      LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(dp(120), dp(6));
      blp.setMargins(dp(10), 0, dp(10), 0);
      jobView.addView(bar, blp);
      jobView.addView(text((progress / 10) + "%"));
      if (canCancel) {
        ImageView x = iconView("PANEL_CLOSE", 0xFFF2F2F2);
        x.setPadding(dp(13), dp(13), dp(13), dp(13));
        x.setOnClickListener(v -> sender.send("p\tjobcancel\t0\t-1\t"));
        jobView.addView(x, new LinearLayout.LayoutParams(dp(44), dp(44)));
      }
      LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
          ViewGroup.LayoutParams.WRAP_CONTENT, dp(44));
      lp.setMargins(dp(8), 0, 0, 0);
      statusRow.addView(jobView, lp);
    }
    if (statusRow.getChildCount() == 0) {
      statusWindow.dismiss();
      return;
    }
    if (!statusWindow.isShowing()) {
      statusWindow.showAtLocation(anchor, Gravity.LEFT | Gravity.BOTTOM, 0, dp(10));
    }
    bottomPlace();
  }

  /** The status row in the middle while that leaves the redo capsule clear, else right of it. */
  private void bottomPlace() {
    if (statusWindow == null || !statusWindow.isShowing()) {
      return;
    }
    final View anchor = activity.getWindow().getDecorView();
    statusRow.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED);
    int w = statusRow.getMeasuredWidth();
    int x = (anchor.getWidth() - w) / 2;
    if (redoWindow != null && redoWindow.isShowing()) {
      redoView.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED);
      x = Math.max(x, dp(16) + redoView.getMeasuredWidth() + dp(8));
    }
    x = Math.min(x, anchor.getWidth() - w - dp(16));
    int hh = Math.max(statusRow.getMeasuredHeight(), dp(44));
    statusWindow.update(x, anchor.getHeight() - dp(10) - hh, -1, -1);
  }

  /** The recent reports (a tap on the report capsule), newest first. */
  private void reportsShow(String message) {
    String[] lines = message.split("\n");
    java.util.List<String[]> entries = new java.util.ArrayList<>();
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", 2);
      if (f.length < 2) {
        continue;
      }
      String icon = f[0].equals("2") ? "CANCEL" : f[0].equals("1") ? "ERROR" : "INFO";
      String path = layout.iconOf(icon);
      entries.add(new String[] {f[1], path != null ? path : "", ""});
    }
    if (entries.isEmpty()) {
      entries.add(new String[] {"No reports", "", ""});
    }
    View source = reportView != null && reportView.isAttachedToWindow() ? reportView :
                  activity.getWindow().getDecorView();
    menus.list(source, "Reports", entries, i -> {});
  }

  /* The puck: Shift, Ctrl and Alt for touch, and the Quick Menu key (after the iPad's). It
   * starts as a small dot; a tap opens it, laid out like a D-pad: Shift on top, Ctrl right, Alt
   * bottom, Quick Menu left. Drag the dot (or the middle of the open puck) to move it. */

  private static final int MOD_SHIFT = 1, MOD_CTRL = 2, MOD_ALT = 4;
  private static final int COLOR_LOCKED = 0xFFE08A2E;
  private static final long HOLD_MS = 320, DOUBLE_TAP_MS = 300;

  private final Handler handler = new Handler(Looper.getMainLooper());
  private SharitOverlayWindow puckWindow;
  private boolean puckOpen = false;
  private int puckX = -1, puckY = -1;
  private boolean puckHomeFollows = true;
  private int latched = 0, locked = 0, heldMods = 0;
  private final long[] lastTap = new long[8];

  private TextView puckKey(String text) {
    TextView k = new TextView(activity);
    k.setText(text);
    k.setTextColor(COLOR_TEXT);
    k.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
    k.setGravity(Gravity.CENTER);
    k.setBackground(rounded(COLOR_BUTTON, 24));
    return k;
  }

  private void place(View v, int col, int row) {
    FrameLayout.LayoutParams lp = new FrameLayout.LayoutParams(dp(48), dp(48));
    lp.leftMargin = dp(4 + col * 52 + 2);
    lp.topMargin = dp(4 + row * 52 + 2);
    v.setLayoutParams(lp);
  }

  /* The puck drawn as the iPad's (`SharitPuckView`, `SKPuck.m`). */
  private SharitPuckView puck;
  private android.animation.ValueAnimator puckAnim;
  private int puckDragX, puckDragY;

  /** The window's side: the open disc (170 dp, room for its shadow) or the folded dot's hit area. */
  private int puckSize() {
    return puckOpen ? dp(SharitPuckView.DIAMETER_DP + 16) : dp(44);
  }

  /** The middle of the puck on the screen. */
  private int puckCenterX() {
    return puckX + puckSize() / 2;
  }

  private int puckCenterY() {
    return puckY + puckSize() / 2;
  }

  private void puckCreate() {
    puck = new SharitPuckView(activity, new SharitPuckView.Listener() {
      @Override
      public void centerTap() {
        puckToggle();
      }
      @Override
      public void centerDrag(float dx, float dy, int phase) {
        if (phase == 0) {
          puckDragX = puckX;
          puckDragY = puckY;
          return;
        }
        if (phase == 2) {
          puckLifted = false; /* (The user's spot now.) */
          puckKeepOnScreen(true);
          puckDrawerRoom();
          return;
        }
        puckX = puckDragX + Math.round(dx);
        puckY = puckDragY + Math.round(dy);
        puckHomeFollows = false;
        puckWindow.update(puckX, puckY, -1, -1);
      }
      @Override
      public void centerHold(float rawX, float rawY) {
        /* -=S=- 1.04: a hold on the handle opens the brush pie (the iPad's stick tap). */
        if (brushPie.available()) {
          brushPie.open(rawX, rawY - dp(160));
        }
      }
      @Override
      public void modTap(int bit) {
        sender.send("mod tap " + bit);
      }
      @Override
      public void modLock(int bit) {
        sender.send("mod lock " + bit);
      }
      @Override
      public void modHold(int bit, boolean on) {
        sender.send("mod hold " + bit + " " + (on ? 1 : 0));
      }
      @Override
      public void quickTap() {
        sender.send("quick tap");
      }
      @Override
      public void quickHold() {
        sender.send("quick hold");
      }
    });
    puck.colorOn = COLOR_ON;
    puck.colorLocked = COLOR_LOCKED;
    puckWindow = new SharitOverlayWindow(puck, dp(44), dp(44),
        dp(SharitPuckView.DIAMETER_DP + 16), dp(44));
  }

  /** The iPad's `SKTheme animate:` (0.35 s, a spring with damping 1: critically damped). */
  private static float puckSpring(float t) {
    final double w = 9.0;
    return (float) Math.min(1.0, 1.0 - (1.0 + w * t) * Math.exp(-w * t));
  }

  private void puckAnimate(float from, float to, Runnable done) {
    if (puckAnim != null) {
      puckAnim.cancel();
    }
    puckAnim = android.animation.ValueAnimator.ofFloat(0f, 1f);
    puckAnim.setDuration(350);
    puckAnim.setInterpolator(SharitTouchUi::puckSpring);
    puckAnim.addUpdateListener(a -> {
      puck.progress = from + (to - from) * (float) a.getAnimatedValue();
      puck.invalidate();
    });
    puckAnim.addListener(new android.animation.AnimatorListenerAdapter() {
      boolean cancelled = false;
      @Override
      public void onAnimationCancel(android.animation.Animator a) {
        cancelled = true;
      }
      @Override
      public void onAnimationEnd(android.animation.Animator a) {
        if (!cancelled && done != null) {
          done.run();
        }
      }
    });
    puckAnim.start();
  }

  /** Back fully on screen (8 dp from the edges), sliding as the iPad's `keepOnScreenAnimated:`. */
  private void puckKeepOnScreen(boolean animated) {
    final View d = activity.getWindow().getDecorView();
    final int r = puckOpen ? dp(SharitPuckView.DIAMETER_DP / 2) : dp(SharitPuckView.DOT_DP / 2);
    final int cx = puckCenterX(), cy = puckCenterY();
    final int tx = Math.max(dp(8) + r, Math.min(d.getWidth() - dp(8) - r, cx));
    final int ty = Math.max(dp(8) + r, Math.min(d.getHeight() - dp(8) - r, cy));
    if (tx == cx && ty == cy) {
      return;
    }
    if (!animated) {
      puckX += tx - cx;
      puckY += ty - cy;
      puckWindow.update(puckX, puckY, -1, -1);
      return;
    }
    final int x0 = puckX, y0 = puckY, dx = tx - cx, dy = ty - cy;
    android.animation.ValueAnimator slide = android.animation.ValueAnimator.ofFloat(0f, 1f);
    slide.setDuration(350);
    slide.setInterpolator(SharitTouchUi::puckSpring);
    slide.addUpdateListener(a -> {
      final float f = (float) a.getAnimatedValue();
      puckX = x0 + Math.round(dx * f);
      puckY = y0 + Math.round(dy * f);
      puckWindow.update(puckX, puckY, -1, -1);
    });
    slide.start();
  }

  /* The puck kept above the open drawer (the iPad's `sk_refreshDrawerRoom`): lifted into the
   * room it leaves, 10 dp above its top; back to the user's spot when it closes. A drag of the
   * user's while lifted makes the new spot theirs. */
  private int drawerTopDp = 0;
  private boolean puckLifted = false;
  private int puckHomeCX, puckHomeCY;

  private void puckMoveCenter(int cx, int cy) {
    puckX += cx - puckCenterX();
    puckY += cy - puckCenterY();
    puckWindow.update(puckX, puckY, -1, -1);
  }

  private void puckDrawerRoom() {
    if (puckWindow == null || !puckWindow.isShowing()) {
      return;
    }
    final View d = activity.getWindow().getDecorView();
    final int r = puckOpen ? dp(SharitPuckView.DIAMETER_DP / 2) : dp(SharitPuckView.DOT_DP / 2);
    final int cx = puckCenterX(), cy = puckCenterY();
    if (drawerTopDp > 0) {
      final int lowest = d.getHeight() - dp(drawerTopDp) - dp(10);
      if (cy + r > lowest) {
        if (!puckLifted) {
          puckLifted = true;
          puckHomeCX = cx;
          puckHomeCY = cy;
        }
        puckMoveCenter(cx, lowest - r);
      }
    }
    else if (puckLifted) {
      puckLifted = false;
      puckMoveCenter(puckHomeCX, Math.min(puckHomeCY, d.getHeight() - dp(8) - r));
    }
  }

  /** Opens or folds the puck about its middle: the disc grows from the dot (or shrinks to it),
   * the keys fade, then it slides back on screen. */
  private void puckToggle() {
    final int cx = puckCenterX(), cy = puckCenterY();
    puckOpen = !puckOpen;
    if (puckOpen) {
      final int s = puckSize();
      puckX = cx - s / 2;
      puckY = cy - s / 2;
      puck.progress = 0f;
      puckWindow.update(puckX, puckY, s, s);
      puckWindow.setOpen(true);
      puckAnimate(0f, 1f, () -> {
        puckKeepOnScreen(true);
        puckDrawerRoom();
      });
    }
    else {
      sender.send("mod clear 0");
      puckAnimate(1f, 0f, () -> {
        final int s = puckSize();
        puckX = cx - s / 2;
        puckY = cy - s / 2;
        puckWindow.update(puckX, puckY, s, s);
        puckWindow.setOpen(false);
      });
    }
  }

  /** -=S=- (12-06): the puck hidden in the Gizmos popover ("Puck"). */
  private boolean puckHidden = false;

  private void puckShow() {
    if (puckHidden || (puckWindow != null && puckWindow.isShowing())) {
      return;
    }
    final View anchor = activity.getWindow().getDecorView();
    if (anchor.getWindowToken() == null || anchor.getWidth() == 0) {
      return;
    }
    if (puck == null) {
      puckCreate();
    }
    if (puckX < 0) {
      /* (In the activity's window, split screen too.) */
      puckX = dp(84);
      puckY = anchor.getHeight() - dp(44 + 150);
    }
    puckWindow.setWidth(puckSize());
    puckWindow.setHeight(puckSize());
    puckWindow.showAtLocation(anchor, Gravity.NO_GRAVITY, puckX, puckY);
  }

  private void puckState(String message) {
    String[] f = message.split(" ");
    if (f.length >= 4) {
      try {
        latched = Integer.parseInt(f[1]);
        locked = Integer.parseInt(f[2]);
        heldMods = Integer.parseInt(f[3]);
      }
      catch (NumberFormatException e) {
        return;
      }
    }
    puckShow();
    if (puck == null) {
      return;
    }
    puck.latched = latched;
    puck.locked = locked;
    puck.held = heldMods;
    puck.invalidate();
  }


  /* The axis puck (-=S=- beta 1.04, the iPad's `SKPuckControls` while a transform runs): while a
   * Move, Rotate or Scale runs, a second puck shows beside the puck: up Z, right Y, down X (each
   * its letter in the theme's axis color), left Frame (the selection framed with room round it,
   * the transform going on), the middle Confirm with the locked orientation's name. A finger down
   * on an axis is that axis key's press: the same axis again goes to the next orientation, then
   * off, as Blender's own X, Y and Z keys. Drag its middle to move it. */

  private PopupWindow axisWindow;
  private FrameLayout axisPuck;
  private final TextView[] axisKeys = new TextView[3]; /* X, Y, Z. */
  private TextView axisFrame, axisMiddle;
  private final int[] axisColors = {0xFFFF3352, 0xFF8BDC00, 0xFF2890FF};
  private int axisX = -1, axisY = -1;
  private boolean axisNoZ = false;

  private int axisSize() {
    return dp(3 * 52 + 8);
  }

  private View.OnTouchListener axisKeyTouch(final String command) {
    return (v, e) -> {
      if (e.getActionMasked() == MotionEvent.ACTION_DOWN) {
        v.setAlpha(0.6f);
        sender.send(command);
      }
      else if (e.getActionMasked() == MotionEvent.ACTION_UP ||
               e.getActionMasked() == MotionEvent.ACTION_CANCEL)
      {
        v.setAlpha(1.0f);
      }
      return true;
    };
  }

  /** The middle: a tap confirms, a drag moves the axis puck. */
  private View.OnTouchListener axisMiddleTouch() {
    return new View.OnTouchListener() {
      float downX, downY;
      int startX, startY;
      boolean moved;
      @Override
      public boolean onTouch(View v, MotionEvent e) {
        switch (e.getActionMasked()) {
          case MotionEvent.ACTION_DOWN:
            downX = e.getRawX();
            downY = e.getRawY();
            startX = axisX;
            startY = axisY;
            moved = false;
            return true;
          case MotionEvent.ACTION_MOVE: {
            final float dx = e.getRawX() - downX, dy = e.getRawY() - downY;
            if (!moved && Math.hypot(dx, dy) < dp(8)) {
              return true;
            }
            moved = true;
            axisX = startX + Math.round(dx);
            axisY = startY + Math.round(dy);
            axisWindow.update(axisX, axisY, -1, -1);
            return true;
          }
          case MotionEvent.ACTION_UP:
            if (!moved) {
              sender.send("axis confirm");
            }
            return true;
        }
        return true;
      }
    };
  }

  private void axisCreate() {
    axisPuck = new FrameLayout(activity);
    axisPuck.setBackground(rounded(COLOR_BAR, 40));
    axisPuck.setElevation(dp(6));
    final String[] names = {"X", "Y", "Z"};
    final int[][] cells = {{1, 2}, {2, 1}, {1, 0}}; /* Down X, right Y, up Z. */
    for (int i = 0; i < 3; i++) {
      axisKeys[i] = puckKey(names[i]);
      axisKeys[i].setTextSize(TypedValue.COMPLEX_UNIT_SP, 17);
      axisKeys[i].setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
      place(axisKeys[i], cells[i][0], cells[i][1]);
      axisKeys[i].setOnTouchListener(axisKeyTouch("axis key " + i));
      axisPuck.addView(axisKeys[i]);
    }
    axisFrame = puckKey("Frame");
    axisFrame.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
    place(axisFrame, 0, 1);
    axisFrame.setOnTouchListener(axisKeyTouch("axis frame"));
    axisPuck.addView(axisFrame);
    axisMiddle = puckKey("✓");
    axisMiddle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
    axisMiddle.setBackground(rounded(COLOR_CONFIRM, 24));
    place(axisMiddle, 1, 1);
    axisMiddle.setOnTouchListener(axisMiddleTouch());
    axisPuck.addView(axisMiddle);
    axisWindow = new PopupWindow(axisPuck, axisSize(), axisSize(), false);
    axisWindow.setTouchable(true);
    axisWindow.setOutsideTouchable(false);
    axisWindow.setClippingEnabled(true);
  }

  private static int axisParse(String hex, int fallback) {
    try {
      return 0xFF000000 | Integer.parseInt(hex, 16);
    }
    catch (NumberFormatException e) {
      return fallback;
    }
  }

  /** `axis\t<running>\t<axis>\t<orientation>\t<is_2d>\t<rgb>\t<rgb>\t<rgb>` */
  private void axisShow(String message) {
    final String[] f = message.split("\t", -1);
    final boolean running = f.length >= 2 && f[1].equals("1");
    if (!running) {
      if (axisWindow != null && axisWindow.isShowing()) {
        axisWindow.dismiss();
      }
      return;
    }
    int axis = -1;
    String orientation = "";
    if (f.length >= 5) {
      try {
        axis = Integer.parseInt(f[2]);
      }
      catch (NumberFormatException e) {
        axis = -1;
      }
      orientation = f[3];
      axisNoZ = f[4].equals("1");
    }
    for (int i = 0; i < 3 && 5 + i < f.length; i++) {
      axisColors[i] = axisParse(f[5 + i], axisColors[i]);
    }
    if (axisPuck == null) {
      axisCreate();
    }
    for (int i = 0; i < 3; i++) {
      final boolean lit = i == axis;
      axisKeys[i].setBackground(rounded(lit ? axisColors[i] : COLOR_BUTTON, 24));
      axisKeys[i].setTextColor(lit ? 0xFF101010 : axisColors[i]);
      axisKeys[i].setEnabled(!(i == 2 && axisNoZ));
      axisKeys[i].setAlpha(i == 2 && axisNoZ ? 0.35f : 1.0f);
    }
    axisMiddle.setText(axis >= 0 && !orientation.isEmpty() ?
                           "✓\n" + (orientation.length() > 7 ? orientation.substring(0, 7) :
                                                               orientation) :
                           "✓");
    if (axisWindow.isShowing()) {
      return;
    }
    final View anchor = activity.getWindow().getDecorView();
    if (anchor.getWindowToken() == null || anchor.getWidth() == 0) {
      return;
    }
    if (axisX < 0) {
      /* Beside the puck, above it where there is room (else below), on the screen. */
      final int px = puckX >= 0 ? puckX : dp(84);
      final int py = puckY >= 0 ? puckY : anchor.getHeight() - dp(44 + 150);
      axisX = px;
      axisY = py - axisSize() - dp(8);
      if (axisY < dp(60)) {
        axisY = py + puckSize() + dp(8);
      }
      axisX = Math.max(0, Math.min(axisX, anchor.getWidth() - axisSize()));
      axisY = Math.max(0, Math.min(axisY, anchor.getHeight() - axisSize()));
    }
    axisWindow.showAtLocation(anchor, Gravity.NO_GRAVITY, axisX, axisY);
  }

  /* ------------------------------------------------------------------ */
  /* A question Blender draws as a dialog ("Save changes before closing?") as a native alert, as
   * the iPad's `alert_native`: Blender's button names; the one picked is Blender's own. */

  private android.app.AlertDialog alert;
  private int alertId = 0;

  private void alertShow(String message) {
    String[] lines = message.split("\n");
    String[] head = lines[0].split("\t", -1);
    if (head.length < 4) {
      return;
    }
    final int id = Integer.parseInt(head[1]);
    if (alert != null && alert.isShowing()) {
      alertId = 0;
      alert.dismiss();
    }
    alertId = id;
    android.app.AlertDialog.Builder b = new android.app.AlertDialog.Builder(
        activity, android.R.style.Theme_DeviceDefault_Dialog_Alert);
    b.setTitle(head[2]);
    if (!head[3].isEmpty()) {
      b.setMessage(head[3].replace('\u001f', '\n'));
    }
    /* Up to three buttons: Cancel as the negative, a destructive one as the neutral, the rest
     * (the default) as the positive, as an alert orders them. */
    int positive = -1, negative = -1, neutral = -1;
    String[] labels = new String[lines.length];
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", -1);
      if (f.length < 3) {
        continue;
      }
      labels[i] = f[1];
      if (f[2].contains("c") && negative < 0) {
        negative = i;
      }
      else if (f[2].contains("x") && neutral < 0) {
        neutral = i;
      }
      else if (positive < 0 || f[2].contains("a")) {
        if (positive >= 0 && neutral < 0) {
          neutral = positive;
        }
        positive = i;
      }
      else if (neutral < 0) {
        neutral = i;
      }
    }
    final String[] indexOf = new String[lines.length];
    for (int i = 1; i < lines.length; i++) {
      indexOf[i] = lines[i].split("\t", -1)[0];
    }
    if (positive >= 0) {
      final int at = positive;
      b.setPositiveButton(labels[at], (d, w) -> alertPick(id, indexOf[at]));
    }
    if (negative >= 0) {
      final int at = negative;
      b.setNegativeButton(labels[at], (d, w) -> alertPick(id, indexOf[at]));
    }
    if (neutral >= 0) {
      final int at = neutral;
      b.setNeutralButton(labels[at], (d, w) -> alertPick(id, indexOf[at]));
    }
    b.setOnCancelListener(d -> {
      if (alertId == id) {
        alertId = 0;
        sender.send("m\tcancel\t" + id);
      }
    });
    alert = b.create();
    alert.show();
  }

  private void alertPick(int id, String index) {
    if (alertId != id) {
      return;
    }
    alertId = 0;
    sender.send("m\tqpick\t" + id + "\t" + index);
  }

  private void alertClosed(int id) {
    if (alert != null && alertId == id) {
      alertId = 0;
      alert.dismiss();
    }
  }

  private int stylusButtons = 0;

  /** -=S=- 1.04: the pen's side button opens the brush pie where the pen is (the iPad's
   * squeeze); its second button goes back to the previous tool (the Pencil's double tap). */
  boolean stylus(MotionEvent e) {
    final int now = e.getButtonState()
                    & (MotionEvent.BUTTON_STYLUS_PRIMARY | MotionEvent.BUTTON_STYLUS_SECONDARY
                       | MotionEvent.BUTTON_SECONDARY | MotionEvent.BUTTON_TERTIARY);
    final int pressed = now & ~stylusButtons;
    stylusButtons = now;
    final boolean pen = e.getPointerCount() > 0 && e.getToolType(0) == MotionEvent.TOOL_TYPE_STYLUS;
    if (!pen || pressed == 0 || !brushPie.available()) {
      return false;
    }
    if ((pressed & (MotionEvent.BUTTON_STYLUS_PRIMARY | MotionEvent.BUTTON_SECONDARY)) != 0) {
      if (brushPie.isOpen()) {
        brushPie.close();
      }
      else {
        brushPie.open(e.getRawX(), e.getRawY());
      }
      return true;
    }
    brushPie.previous();
    return true;
  }
}
