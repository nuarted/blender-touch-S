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
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupWindow;
import android.widget.ScrollView;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * -=S=- Touch on Android: Classic Touch's layout over the full-window 3D view, as the iPad's
 * (`sharit_touch_layout.mm`, `buildInView:`):
 *
 * - the top row (40 dp, no gradient on Android, no glass): the file group on the left (the app mark, New,
 *   Open, Save, Import, Export and the ≡ Menus list), the workspace and the file's name in the
 *   middle, Scene, Render, Help and Preferences on the right;
 * - under it the 3D view's groups: the mode (its icon) and ≡ the editor's menus on the left, then
 *   the mode's own group (the select modes, a brush's Radius and Strength) and its popovers;
 *   orientation, pivot, snapping and proportional editing in the middle; Selectability, gizmos,
 *   overlays, the mode's overlays, X-ray and shading on the right. Snapping, proportional
 *   editing, gizmos, overlays and shading switch on a tap and open their options on a hold;
 * - the Tools button with the tool column under it (folded at launch), Undo and Redo under it;
 * - the right column: the dock's Outliner and Properties and the drawer.
 *
 * Blender's half is `sharit_android_panels.cc` (the groups are the sections of the panel
 * description `android_header_view3d`; the tools are Blender's own toolbar list).
 */
final class SharitLayout {

  private static final int COLOR_GLASS = 0xE0202024;
  private static final int COLOR_BUTTON = 0x00000000;
  private static final int COLOR_ON = 0x420A84FF;
  private static final int COLOR_TEXT = 0xFFF2F2F2;
  /** -=S=- 1.04 (12-09): the content on the lit glass, the lit menu row's yellow. */
  private static final int COLOR_LIT_CONTENT = 0xFFFFB02B;
  private static final int COLOR_DIM = 0xFFA8A8B0;

  /* The iPad's measures (points there, dp here). */
  private static final int TOP_ROW = 40, TOP_ITEM = 38, TOP_ICON_W = 40;
  private static final int GAP = 8, GROUP = 44, EDGE = 16, TOP_EDGE = 12;
  private static final int TOOL_ROW = 44, TOOL_COLUMN_W = 50, TOOL_SECTION_GAP = 10;

  /* The header description's sections, in its order (`k_header_view3d`). */
  private static final int S_TOP_LEFT = 0, S_TOP_MENUS = 1, S_TOP_CENTRE = 2, S_TOP_RIGHT = 3,
                           S_MODE = 4, S_MODE_GROUP = 5, S_MODE_OPTS = 6, S_TRANSFORM = 7,
                           S_VIEW = 8, S_UNDO = 9, S_RIGHT_TOP = 10, S_NUM = 11;

  private final Activity activity;
  private final SharitTouchUi.Sender sender;
  private final SharitPanels panels;
  private final SharitMenus menus;

  private boolean started = false;
  private final Map<String, Bitmap> bitmaps = new HashMap<>();
  private final Map<String, String> iconPaths = new HashMap<>();

  private String headerGen = "";
  private String headerShown = "";
  private String fileName = "Untitled";
  private final List<List<String[]>> sections = new ArrayList<>();

  /** A floating piece: its own window (touches outside it reach Blender). */
  private final class Floating {
    final PopupWindow window;
    final FrameLayout box;
    int x, y;

    Floating(boolean touchable) {
      box = new FrameLayout(activity);
      window = new PopupWindow(box, ViewGroup.LayoutParams.WRAP_CONTENT,
                               ViewGroup.LayoutParams.WRAP_CONTENT, false);
      window.setTouchable(touchable);
      window.setClippingEnabled(false);
    }

    void set(View content) {
      box.removeAllViews();
      if (content != null) {
        box.addView(content);
      }
    }

    int width() {
      box.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED);
      return box.getMeasuredWidth();
    }

    void place(int x, int y, boolean show) {
      final View anchor = activity.getWindow().getDecorView();
      if (!show || box.getChildCount() == 0) {
        if (window.isShowing()) {
          window.dismiss();
        }
        return;
      }
      this.x = x;
      this.y = y;
      if (!window.isShowing()) {
        window.showAtLocation(anchor, Gravity.LEFT | Gravity.TOP, x, y);
      }
      else {
        window.update(x, y, -1, -1);
      }
    }
  }

  private Floating gradient, topLeft, topCentre, topRight;
  private Floating gMode, gModeGroup, gModeOpts, gTransform, gView;
  private Floating tools, undo, right;
  /** The pane bars (the iPad's `sharit_pane_bar.mm`): along the drawer's top, and along the top
   * of an editor put full screen. */
  private Floating drawerBar, mainBar;
  private String[] paneFields, mainFields;
  private String drawerGen = "", drawerShown = "";
  private final List<List<String[]>> drawerSections = new ArrayList<>();
  /** The 3D view put full screen: Exit Full Screen in its mode group. */
  private boolean v3dExit = false;
  private static final int PANE_BAR = 46, PANE_BUTTON = 44;

  /* Fold states of the first row (#fitFirstRow). */
  private boolean optsFolded = false, viewFolded = false;

  /* The tool column. */
  private LinearLayout column;
  private ScrollView columnScroll;
  private boolean toolsOpen = false;
  private String toolsShown = "";

  /* The right column's state. */
  private boolean outlinerOpen = false, drawerOpen = false;
  /** The connected game controllers (the iPad's `sharit_gamepad_status.mm`). */
  private SharitGamepad gamepad;

  /** Told where Undo and Redo are (the puck's home is just right of them, as the iPad's). */
  interface UndoPlaced {
    void placed(int x, int y, int w, int h);
  }

  UndoPlaced undoPlaced;

  SharitLayout(Activity activity, SharitTouchUi.Sender sender, SharitPanels panels,
               SharitMenus menus)
  {
    this.activity = activity;
    this.sender = sender;
    this.panels = panels;
    this.menus = menus;
  }

  /* ------------------------------------------------------------------ */
  /* Helpers. */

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
    if (path == null || !path.startsWith("/")) {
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

  private void send(String verb, String id, String arg) {
    String gen = headerGen;
    if (id.startsWith("D")) {
      /* A row of the drawer's header (#drawerHeader): its own rows' generation. */
      gen = drawerGen;
      id = id.substring(1);
    }
    sender.send("p\t" + verb + "\t" + gen + "\t" + id + "\t" + arg);
  }

  /** "x,y": a view's bottom left in Blender's window pixels (top-left origin). */
  private String below(View v) {
    menus.anchorNext(v);
    int[] at = SharitMenus.inActivity(activity, v);
    return at[0] + "," + (at[1] + v.getHeight());
  }

  /** -=S=- 1.04 (12-09): the More glyph, three dots in a row (`SKMoreSymbol`), for every button
   * that opens a menu of more choices. */
  private View more(String name, int size, int glyph) {
    TextView t = new TextView(activity);
    t.setText("\u2022\u2022\u2022");
    t.setTextColor(COLOR_TEXT);
    t.setTextSize(TypedValue.COMPLEX_UNIT_DIP, glyph * 0.5f);
    t.setSingleLine(true);
    t.setLetterSpacing(0.05f);
    t.setGravity(Gravity.CENTER);
    t.setIncludeFontPadding(false);
    t.setContentDescription(name);
    t.setBackground(rounded(COLOR_BUTTON, 11));
    return t;
  }

  /** A square icon button (`sk_icon`): the icon white, lit by the accent while `on`. */
  private View icon(String path, String name, boolean on, int size, int glyph) {
    Bitmap b = bitmap(path);
    View v;
    if (b != null) {
      ImageView img = new ImageView(activity);
      img.setImageBitmap(b);
      img.setScaleType(ImageView.ScaleType.FIT_CENTER);
      int pad = (dp(size) - dp(glyph)) / 2;
      img.setPadding(pad, pad, pad, pad);
      if (!path.contains("SHARIT_MARK")) {
        img.setColorFilter(on ? COLOR_LIT_CONTENT : COLOR_TEXT, PorterDuff.Mode.SRC_IN);
      }
      v = img;
    }
    else {
      TextView t = new TextView(activity);
      t.setText(name.length() > 2 ? name.substring(0, 2) : name);
      t.setTextColor(on ? COLOR_LIT_CONTENT : COLOR_TEXT);
      t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
      t.setGravity(Gravity.CENTER);
      t.setSingleLine(true);
      v = t;
    }
    v.setContentDescription(name);
    v.setBackground(rounded(on ? COLOR_ON : COLOR_BUTTON, 11));
    return v;
  }

  private LinearLayout row(boolean vertical) {
    LinearLayout g = new LinearLayout(activity);
    g.setOrientation(vertical ? LinearLayout.VERTICAL : LinearLayout.HORIZONTAL);
    g.setGravity(Gravity.CENTER);
    return g;
  }

  /** A glass group (`sk_group`): 15 dp radius, 3 dp padding, `GROUP` tall. */
  private LinearLayout glass(boolean vertical) {
    LinearLayout g = row(vertical);
    g.setBackground(rounded(COLOR_GLASS, 15));
    g.setPadding(dp(3), dp(3), dp(3), dp(3));
    return g;
  }

  private void add(LinearLayout g, View v, int w, int h) {
    g.addView(v, new LinearLayout.LayoutParams(w < 0 ? w : dp(w), h < 0 ? h : dp(h)));
  }

  /** Blender's icon by name, asked for once (`p iconreq`). */
  String iconOf(String name) {
    return iconPaths.get(name);
  }

  void icons(String message) {
    for (String part : message.split("\t")) {
      int eq = part.indexOf('=');
      if (eq > 0) {
        iconPaths.put(part.substring(0, eq), part.substring(eq + 1));
      }
    }
    if (started) {
      buildTools();
      String t = toolsShown;
      toolsShown = "";
      tools(t);
      rebuild();
    }
  }

  void file(String message) {
    String[] f = message.split("\t", -1);
    fileName = f.length > 1 ? f[1] : "Untitled";
    if (started) {
      buildTopCentre();
      relayout();
    }
  }

  /* ------------------------------------------------------------------ */
  /* Start. */

  /** Called once Blender's window is up (the first message from Blender). */
  void start() {
    if (started) {
      return;
    }
    final View anchor = activity.getWindow().getDecorView();
    if (anchor.getWindowToken() == null || anchor.getWidth() == 0) {
      return;
    }
    started = true;
    gamepad = new SharitGamepad(activity, () -> rebuild());
    float density = activity.getResources().getDisplayMetrics().density;
    sender.send("p\ticons\t0\t-1\t" + activity.getCacheDir().getAbsolutePath());
    sender.send("frame 1 " + density);
    sender.send("p\theader\t0\t-1\t1");
    sender.send("p\ttools\t0\t-1\t1");
    sender.send("p\ticonreq\t0\t-1\tPROPERTIES,OUTLINER,TIME,WINDOW,COLLAPSEMENU,OPTIONS,SHARIT_TOOLBOX," +
                "WORKSPACE,OVERLAY,MOD_MIRROR,SCENE_DATA,DOWNARROW_HLT,CANCEL,ERROR,INFO,PANEL_CLOSE," +
                "FULLSCREEN_ENTER,FULLSCREEN_EXIT");

    gradient = new Floating(false);
    View shade = new View(activity);
    GradientDrawable g = new GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,
                                              new int[] {0x99000000, 0x00000000});
    shade.setBackground(g);
    gradient.set(shade);
    topLeft = new Floating(true);
    topCentre = new Floating(true);
    topRight = new Floating(true);
    gMode = new Floating(true);
    gModeGroup = new Floating(true);
    gModeOpts = new Floating(true);
    gTransform = new Floating(true);
    gView = new Floating(true);
    tools = new Floating(true);
    undo = new Floating(true);
    right = new Floating(true);
    drawerBar = new Floating(true);
    mainBar = new Floating(true);
    for (int i = 0; i < 5; i++) {
      drawerSections.add(new ArrayList<>());
    }
    for (int i = 0; i < S_NUM; i++) {
      sections.add(new ArrayList<>());
    }
    buildTools();
    rebuild();
    anchor.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> {
      if (r - l != or - ol || b - t != ob - ot) {
        relayout();
      }
    });
  }

  private void rebuild() {
    buildTop();
    buildGroups();
    buildUndo();
    buildRight();
    buildPaneBars();
    relayout();
  }

  /* ------------------------------------------------------------------ */
  /* The pane bars (`panebar`, `mainbar`, `dhd`: `sharit_android_editors.cc`). */

  /** `dhd\t<gen>\t<spacetype>` and its rows: the drawer editor's described header. */
  void drawerHeader(String message) {
    if (!started || message.equals(drawerShown)) {
      return;
    }
    drawerShown = message;
    String[] lines = message.split("\n");
    String[] head = lines[0].split("\t", -1);
    drawerGen = head.length > 1 ? head[1] : "";
    for (List<String[]> s : drawerSections) {
      s.clear();
    }
    int section = 0;
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", -1);
      if (f[0].equals("G")) {
        section = Math.min(drawerSections.size() - 1, Integer.parseInt(f[1]));
        continue;
      }
      if (f.length >= 7 && f[0].equals("R")) {
        f[1] = "D" + f[1];
        drawerSections.get(section).add(f);
      }
    }
    buildPaneBars();
  }

  /** `panebar\t<0|1>\t<x>\t<y>\t<w>\t<name>\t<icon>\t<native>\t<tabs>` */
  void paneBar(String message) {
    String[] f = message.split("\t", -1);
    paneFields = f.length >= 9 && f[1].equals("1") ? f : null;
    if (started) {
      buildPaneBars();
    }
  }

  /** `mainbar\t<0|1>\t<3D view exit 0|1>\t<x>\t<y>\t<w>\t<name>\t<icon>` */
  void mainBar(String message) {
    String[] f = message.split("\t", -1);
    mainFields = f.length >= 8 && f[1].equals("1") ? f : null;
    boolean exit = f.length > 2 && f[2].equals("1");
    if (exit != v3dExit) {
      v3dExit = exit;
      if (started) {
        rebuild();
        return;
      }
    }
    if (started) {
      buildPaneBars();
    }
  }

  private static int num(String s) {
    try {
      return Integer.parseInt(s);
    }
    catch (NumberFormatException e) {
      return 0;
    }
  }

  /** The editor's name in the bar's glass: its icon and name, not a control. */
  private View paneName(String name, String icon) {
    LinearLayout c = row(false);
    c.setBackground(rounded(COLOR_GLASS, 15));
    c.setPadding(dp(12), 0, dp(16), 0);
    Bitmap bm = bitmap(icon);
    if (bm != null) {
      ImageView img = new ImageView(activity);
      img.setImageBitmap(bm);
      img.setColorFilter(COLOR_TEXT, PorterDuff.Mode.SRC_IN);
      LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(20), dp(20));
      lp.setMargins(0, 0, dp(8), 0);
      c.addView(img, lp);
    }
    TextView t = new TextView(activity);
    t.setText(name);
    t.setTextColor(COLOR_TEXT);
    t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
    t.setSingleLine(true);
    c.addView(t);
    c.setContentDescription(name);
    return c;
  }

  /** The pane's editors as tabs (a segmented control in glass), the showing one lit; by icon
   * alone when `iconsOnly`. */
  private View paneTabs(String[] items, boolean iconsOnly) {
    LinearLayout c = row(false);
    c.setBackground(rounded(COLOR_GLASS, 15));
    c.setPadding(dp(3), dp(3), dp(3), dp(3));
    for (String item : items) {
      final String[] p = item.split("\u001f", -1);
      if (p.length < 4) {
        continue;
      }
      LinearLayout seg = row(false);
      seg.setPadding(dp(iconsOnly ? 8 : 10), 0, dp(iconsOnly ? 8 : 12), 0);
      seg.setBackground(rounded(p[3].equals("1") ? COLOR_ON : COLOR_BUTTON, 19));
      Bitmap bm = bitmap(p[2]);
      if (bm != null) {
        ImageView img = new ImageView(activity);
        img.setImageBitmap(bm);
        img.setColorFilter(COLOR_TEXT, PorterDuff.Mode.SRC_IN);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(20), dp(20));
        if (!iconsOnly) {
          lp.setMargins(0, 0, dp(6), 0);
        }
        seg.addView(img, lp);
      }
      if (!iconsOnly || bm == null) {
        TextView t = new TextView(activity);
        t.setText(p[1]);
        t.setTextColor(COLOR_TEXT);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        t.setSingleLine(true);
        seg.addView(t);
      }
      seg.setContentDescription(p[1]);
      if (!p[3].equals("1")) {
        seg.setOnClickListener(v -> sender.send("editors_pick " + p[0]));
      }
      c.addView(seg, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT,
                                                   dp(PANE_BUTTON - 6)));
    }
    return c;
  }

  /** The bar's one button, always in reach: Fill Screen, or Exit Full Screen. */
  private View paneButton(boolean exits) {
    String name = exits ? "Exit Full Screen" : "Fill Screen";
    String path = iconOf(exits ? "FULLSCREEN_EXIT" : "FULLSCREEN_ENTER");
    View b = icon(path, exits ? "\u2921" : "\u2922", false, PANE_BUTTON, 22);
    b.setBackground(rounded(COLOR_GLASS, 15));
    b.setContentDescription(name);
    b.setOnClickListener(v -> sender.send(exits ? "pane_exit" : "pane_fill"));
    return b;
  }

  /** A bar `w` wide: `lead` at its start, `middle` (scrolling) between, the button at its end. */
  private View paneRow(int w, View lead, View middle, boolean exits) {
    LinearLayout r = row(false);
    r.setGravity(Gravity.CENTER_VERTICAL);
    r.setPadding(dp(8), 0, dp(8), 0);
    r.setLayoutParams(new FrameLayout.LayoutParams(w, dp(PANE_BAR)));
    r.addView(lead, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT,
                                                  dp(PANE_BUTTON)));
    LinearLayout.LayoutParams mp = new LinearLayout.LayoutParams(0, dp(PANE_BAR), 1f);
    mp.setMargins(dp(8), 0, dp(8), 0);
    r.addView(middle != null ? middle : new View(activity), mp);
    add(r, paneButton(exits), PANE_BUTTON, PANE_BUTTON);
    return r;
  }

  private void buildPaneBars() {
    if (!started) {
      return;
    }
    final String[] f = paneFields;
    if (f == null) {
      drawerBar.set(null);
      drawerBar.place(0, 0, false);
    }
    else {
      int w = num(f[4]);
      String[] tabs = f[8].isEmpty() ? new String[0] : f[8].split("\u001e");
      View lead;
      if (tabs.length > 1) {
        lead = paneTabs(tabs, false);
        lead.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED);
        if (lead.getMeasuredWidth() > w * 0.45f) {
          lead = paneTabs(tabs, true); /* A narrow pane: the editors by their icons. */
        }
      }
      else {
        lead = paneName(f[5], f[6]);
      }
      View middle = null;
      if (f[7].equals("1")) {
        /* The editor's own groups, scrolling when the pane is too narrow for all of them. */
        LinearLayout groups = row(false);
        groups.setGravity(Gravity.CENTER_VERTICAL);
        for (int i = 0; i < drawerSections.size(); i++) {
          LinearLayout g = glass(false);
          if (i == 0) {
            for (final String[] row : drawerSections.get(0)) {
              View c = control(row, 38, 22);
              if (c == null) {
                continue;
              }
              if (row[2].charAt(0) == 'O') {
                /* ≡ the editor's menus (Blender's `*_MT_editor_menus`) as a native list. */
                c = more(row[3], 38, 22);
                c.setOnClickListener(v -> send("op", row[1], below(v)));
              }
              add(g, c, 38, 38);
            }
          }
          else {
            fill(g, drawerSections.get(i), 38, 22);
          }
          if (g.getChildCount() == 0) {
            continue;
          }
          LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
              ViewGroup.LayoutParams.WRAP_CONTENT, dp(GROUP));
          lp.setMargins(groups.getChildCount() > 0 ? dp(GAP) : 0, 0, 0, 0);
          groups.addView(g, lp);
        }
        android.widget.HorizontalScrollView scroll =
            new android.widget.HorizontalScrollView(activity);
        scroll.setHorizontalScrollBarEnabled(false);
        scroll.setFillViewport(false);
        scroll.addView(groups, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT,
                                                            dp(PANE_BAR), Gravity.CENTER_VERTICAL));
        middle = scroll;
      }
      drawerBar.set(paneRow(w, lead, middle, false));
      drawerBar.place(num(f[2]), num(f[3]), true);
    }
    final String[] m = mainFields;
    if (m == null) {
      mainBar.set(null);
      mainBar.place(0, 0, false);
    }
    else {
      mainBar.set(paneRow(num(m[5]), paneName(m[6], m[7]), null, true));
      mainBar.place(num(m[3]), num(m[4]) - dp(PANE_BAR), true);
    }
  }

  /* ------------------------------------------------------------------ */
  /* The header's rows (`hdr`): R <id> <type> <label> <value> <flags> <extra>, grouped by "G". */

  void header(String message) {
    if (!started || message.equals(headerShown)) {
      return;
    }
    headerShown = message;
    String[] lines = message.split("\n");
    String[] head = lines[0].split("\t", -1);
    headerGen = head.length > 1 ? head[1] : "";
    for (List<String[]> s : sections) {
      s.clear();
    }
    int section = 0;
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", -1);
      if (f[0].equals("G")) {
        section = Math.min(S_NUM - 1, Integer.parseInt(f[1]));
        continue;
      }
      if (f.length >= 7 && f[0].equals("R")) {
        sections.get(section).add(f);
      }
    }
    rebuild();
  }

  private static boolean isHold(String[] f) {
    return f[3].equals("@hold");
  }

  /** One row as a control: an icon button, a toggle, an enum's current icon, a number field. */
  private View control(final String[] f, int size, int glyph) {
    final String id = f[1];
    final char type = f[2].charAt(0);
    final String label = f[3];
    final String value = f[4];
    final String extra = f[6];
    switch (type) {
      case 'O': {
        final View b = icon(extra, label, value.equals("1"), size, glyph);
        b.setOnClickListener(v -> send("op", id, below(v)));
        return b;
      }
      case 'B': {
        View b = icon(extra, label, value.equals("1"), size, glyph);
        b.setOnClickListener(v -> send("toggle", id, ""));
        return b;
      }
      case 'E': {
        final List<String[]> items = enumItems(extra);
        String current = "";
        for (String[] p : items) {
          if (p[1].equals(value) && p.length > 2) {
            current = p[2];
          }
        }
        View b = icon(current, value, false, size, glyph);
        b.setOnClickListener(v -> enumList(v, f));
        return b;
      }
      case 'N':
        return numberField(f);
      default:
        return null;
    }
  }

  private static List<String[]> enumItems(String extra) {
    List<String[]> items = new ArrayList<>();
    for (String item : extra.split("\u001e")) {
      String[] p = item.split("\u001f", -1);
      if (p.length >= 2) {
        items.add(p);
      }
    }
    return items;
  }

  /** An enum's choices as a native list (the iPad's `sk_enum`), the current one checked. */
  private void enumList(View source, final String[] f) {
    final List<String[]> items = enumItems(f[6]);
    List<String[]> entries = new ArrayList<>();
    for (String[] p : items) {
      entries.add(new String[] {p[1], p.length > 2 ? p[2] : "", p[1].equals(f[4]) ? "c" : ""});
    }
    String title = isHold(f) ? "" : f[3];
    menus.list(source, title, entries, i -> send("enum", f[1], items.get(i)[0]));
  }

  /** A hold on `v` opens the options row `f` (a popover, or an enum's list: the falloff). */
  private void holdOpens(View v, final String[] f) {
    v.setOnLongClickListener(x -> {
      if (f[2].charAt(0) == 'E') {
        enumList(x, f);
      }
      else {
        send("op", f[1], below(x));
      }
      return true;
    });
  }

  /** A brush's Radius or Strength (`sk_brushField`): its name and value; a horizontal drag
   * changes it, a tap types it in. */
  private View numberField(final String[] f) {
    final TextView t = new TextView(activity);
    t.setText(f[3] + "  " + f[4]);
    t.setTextColor(COLOR_TEXT);
    t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
    t.setGravity(Gravity.CENTER);
    t.setSingleLine(true);
    t.setPadding(dp(12), 0, dp(12), 0);
    t.setBackground(rounded(0x33FFFFFF, 11));
    t.setOnTouchListener(new View.OnTouchListener() {
      float downX;
      double start;
      boolean moved;

      @Override
      public boolean onTouch(View v, MotionEvent e) {
        String[] x = f[6].split(";");
        if (x.length < 7) {
          return false;
        }
        double step = Double.parseDouble(x[1]);
        double softMin = Double.parseDouble(x[2]), softMax = Double.parseDouble(x[3]);
        double hardMin = Double.parseDouble(x[4]), hardMax = Double.parseDouble(x[5]);
        boolean isInt = x[6].equals("1");
        switch (e.getActionMasked()) {
          case MotionEvent.ACTION_DOWN:
            downX = e.getRawX();
            start = Double.parseDouble(x[0]);
            moved = false;
            return true;
          case MotionEvent.ACTION_MOVE: {
            float dx = e.getRawX() - downX;
            if (!moved && Math.abs(dx) < dp(8)) {
              return true;
            }
            moved = true;
            double value;
            if (softMax > softMin && !isInt) {
              value = start + (softMax - softMin) * dx / dp(240);
            }
            else {
              value = start + dx * Math.max(step, 1.0) / dp(4);
            }
            value = Math.max(hardMin, Math.min(hardMax, value));
            if (isInt) {
              value = Math.round(value);
            }
            t.setText(f[3] + "  " + (isInt ? String.valueOf((long) value) :
                                              String.format("%.3f", value)));
            send("set", f[1], Double.toString(value));
            return true;
          }
          case MotionEvent.ACTION_UP:
            if (moved) {
              send("end", f[1], "");
            }
            return true;
          default:
            return true;
        }
      }
    });
    return t;
  }

  /** The rows of a section as controls in `g`, holds attached to the control before them. */
  private int fill(LinearLayout g, List<String[]> rows, int size, int glyph) {
    View last = null;
    int n = 0;
    for (String[] f : rows) {
      if (isHold(f)) {
        if (last != null) {
          holdOpens(last, f);
        }
        continue;
      }
      View c = control(f, size, glyph);
      if (c == null) {
        continue;
      }
      if (f[2].charAt(0) == 'N') {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, dp(size));
        lp.setMargins(dp(2), 0, dp(2), 0);
        g.addView(c, lp);
      }
      else {
        add(g, c, size, size);
      }
      last = c;
      n++;
    }
    return n;
  }

  /** A ≡ button whose list holds `rows` (operators: Blender's menus, or popovers). */
  private View foldButton(final String title, final List<String[]> rows, int size, int glyph) {
    /* -=S=- 1.04: Mode Options has its own glyph (sliders), the other menus the More glyph. */
    final View b = title.equals("Mode Options") && iconOf("OPTIONS") != null ?
                       icon(iconOf("OPTIONS"), title, false, size, glyph) :
                       more(title, size, glyph);
    b.setOnClickListener(v -> {
      List<String[]> entries = new ArrayList<>();
      final List<String[]> picks = new ArrayList<>();
      for (String[] f : rows) {
        if (isHold(f)) {
          continue;
        }
        entries.add(new String[] {f[3], f[6].startsWith("/") ? f[6] : "", ""});
        picks.add(f);
      }
      menus.list(v, title, entries, i -> {
        String[] f = picks.get(i);
        char type = f[2].charAt(0);
        if (type == 'B') {
          send("toggle", f[1], "");
        }
        else if (type == 'E') {
          enumList(b, f);
        }
        else {
          send("op", f[1], below(b));
        }
      });
    });
    return b;
  }

  /* ------------------------------------------------------------------ */
  /* The top row. */

  private TextView workButton;
  private boolean workPencil = false;

  private void workButtonShow() {
    if (workButton != null) {
      workButton.setText(workPencil ? "✎" : "☝");
      workButton.setContentDescription(workPencil ? "Pencil mode" : "Touch mode");
    }
  }

  /** `workwith\t<0|1>`: Blender's Work with (1: Pencil mode). */
  /** -=S=- 1.04: Undo and Redo hidden by default (the Gizmos popover's "Undo and Redo"). */
  boolean undoHidden = false;

  void workWith(String message) {
    String[] f = message.split("\t");
    workPencil = f.length > 1 && f[1].equals("1");
    workButtonShow();
    boolean hide = f.length > 3 && f[3].equals("1");
    if (hide != undoHidden) {
      undoHidden = hide;
      buildUndo();
      relayout();
    }
  }

  private void buildTop() {
    /* Left: the file group and ≡ Menus. */
    LinearLayout l = row(false);
    l.setBackground(rounded(COLOR_GLASS, 15));
    l.setPadding(dp(4), 0, dp(4), 0);
    for (String[] f : sections.get(S_TOP_LEFT)) {
      View c = control(f, TOP_ITEM, 26);
      if (c != null) {
        add(l, c, TOP_ICON_W, TOP_ITEM);
      }
    }
    if (!sections.get(S_TOP_MENUS).isEmpty()) {
      add(l, foldButton("Menus", sections.get(S_TOP_MENUS), TOP_ITEM, 26), TOP_ICON_W, TOP_ITEM);
    }
    topLeft.set(l);
    buildTopCentre();
    /* Right: Scene, Render, Help, Preferences. */
    LinearLayout r = row(false);
    r.setBackground(rounded(COLOR_GLASS, 15));
    r.setPadding(dp(4), 0, dp(4), 0);
    if (gamepad != null && gamepad.connected()) {
      /* A game controller is connected: its symbol; a tap lists them with their battery. */
      ImageView pad = new ImageView(activity);
      pad.setImageDrawable(SharitGamepad.symbol(COLOR_TEXT));
      pad.setPadding(dp(9), dp(9), dp(9), dp(9));
      pad.setContentDescription("Game Controllers");
      pad.setOnClickListener(v -> {
        List<String[]> entries = new ArrayList<>();
        for (android.view.InputDevice d : gamepad.controllers()) {
          entries.add(new String[] {gamepad.line(d), "", ""});
        }
        menus.list(v, "Game Controllers", entries, i -> {});
      });
      add(r, pad, TOP_ICON_W, TOP_ITEM);
    }
    {
      /* -=S=- 1.04: Touch mode (a finger works: selects, moves, models) or Pencil mode (the
       * stylus works, fingers navigate). A tap switches. */
      workButton = new TextView(activity);
      workButton.setGravity(Gravity.CENTER);
      workButton.setTextColor(COLOR_TEXT);
      workButton.setTextSize(TypedValue.COMPLEX_UNIT_SP, 18);
      workButtonShow();
      final boolean[] stylus = {false};
      workButton.setOnTouchListener((v, e) -> {
        if (e.getActionMasked() == android.view.MotionEvent.ACTION_DOWN) {
          int tool = e.getToolType(0);
          stylus[0] = tool == android.view.MotionEvent.TOOL_TYPE_STYLUS ||
                      tool == android.view.MotionEvent.TOOL_TYPE_ERASER;
        }
        return false;
      });
      workButton.setOnClickListener(v -> {
        /* In Touch mode the stylus's press goes to Pencil mode; a finger's shows a short tip
         * and changes nothing. In Pencil mode either goes back (test_work_mode_button). */
        if (!workPencil && !stylus[0]) {
          android.widget.Toast.makeText(activity, "Press with the pen to switch to Pencil mode",
                                        android.widget.Toast.LENGTH_SHORT).show();
          return;
        }
        workPencil = !workPencil;
        workButtonShow();
        sender.send(workPencil ? "workwith pencil" : "workwith fingers");
      });
      add(r, workButton, TOP_ICON_W, TOP_ITEM);
    }
    for (final String[] f : sections.get(S_TOP_RIGHT)) {
      View c;
      if (f[2].charAt(0) == 'P') {
        c = icon(iconOf("SCENE_DATA") != null ? iconOf("SCENE_DATA") : "", f[3], false, TOP_ITEM, 26);
        c = pointerButton(c, f);
      }
      else {
        c = control(f, TOP_ITEM, 26);
      }
      if (c != null) {
        add(r, c, TOP_ICON_W, TOP_ITEM);
      }
    }
    topRight.set(r);
  }

  private void buildTopCentre() {
    LinearLayout c = row(false);
    for (final String[] f : sections.get(S_TOP_CENTRE)) {
      if (f[2].charAt(0) != 'P') {
        continue;
      }
      LinearLayout ws = row(false);
      ws.setBackground(rounded(COLOR_GLASS, 15));
      ws.setPadding(dp(12), 0, dp(14), 0);
      Bitmap bm = bitmap(iconOf("WORKSPACE"));
      if (bm != null) {
        ImageView img = new ImageView(activity);
        img.setImageBitmap(bm);
        img.setColorFilter(COLOR_TEXT, PorterDuff.Mode.SRC_IN);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(18), dp(18));
        lp.setMargins(0, 0, dp(8), 0);
        ws.addView(img, lp);
      }
      TextView t = new TextView(activity);
      t.setText(f[4].isEmpty() ? "Layout" : f[4]);
      t.setTextColor(COLOR_TEXT);
      t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
      t.setSingleLine(true);
      ws.addView(t);
      pointerButton(ws, f);
      c.addView(ws, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT,
                                                  dp(TOP_ITEM)));
    }
    TextView file = new TextView(activity);
    file.setText(fileName);
    file.setTextColor(COLOR_DIM);
    file.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
    file.setSingleLine(true);
    file.setEllipsize(TextUtils.TruncateAt.MIDDLE);
    file.setMaxWidth(dp(260));
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
    lp.setMargins(dp(10), 0, 0, 0);
    c.addView(file, lp);
    topCentre.set(c);
  }

  /* A pointer row's picker (the workspace, the scene): Blender lists the candidates (`pick`). */
  private String[] pickRow;
  private View pickSource;

  private View pointerButton(View b, final String[] f) {
    b.setOnClickListener(v -> {
      pickRow = f;
      pickSource = v;
      send("pick", f[1], "");
    });
    return b;
  }

  /** Blender's answer to `pick`: true if it was this layout's. */
  boolean pick(String message) {
    if (pickRow == null) {
      return false;
    }
    final String[] f = pickRow;
    pickRow = null;
    String[] m = message.split("\t", -1);
    String own = f[1].startsWith("D") ? f[1].substring(1) : f[1];
    if (m.length < 3 || !m[1].equals(own) || pickSource == null) {
      return true;
    }
    String[] names = m[2].isEmpty() ? new String[0] : m[2].split("\u001e");
    List<String[]> entries = new ArrayList<>();
    String icon = f[3].equals("Scene") && iconOf("SCENE_DATA") != null ? iconOf("SCENE_DATA") : "";
    for (String n : names) {
      entries.add(new String[] {n, icon, n.equals(f[4]) ? "c" : ""});
    }
    menus.list(pickSource, f[3], entries, i -> send("ptr", f[1], Integer.toString(i)));
    return true;
  }

  /* ------------------------------------------------------------------ */
  /* The 3D view's groups under the top row. */

  private void buildGroups() {
    /* The mode (its icon, a tap lists the object's modes) and ≡ the editor's menus. */
    LinearLayout m = glass(false);
    if (v3dExit) {
      /* The 3D view put full screen: the way back first in its row (the iPad's `_view3d_exit`). */
      View exit = icon(iconOf("FULLSCREEN_EXIT"), "Exit Full Screen", false, 38, 22);
      exit.setOnClickListener(v -> sender.send("pane_exit"));
      add(m, exit, 38, 38);
    }
    for (final String[] f : sections.get(S_MODE)) {
      View c = control(f, 38, 22);
      if (c != null) {
        if (f[2].charAt(0) == 'O') {
          /* ≡ View, Select, Add...: Blender's `VIEW3D_MT_editor_menus` as a native list. */
          c = more(f[3], 38, 22);
          c.setOnClickListener(v -> send("op", f[1], below(v)));
        }
        add(m, c, 38, 38);
      }
    }
    gMode.set(m.getChildCount() > 0 ? m : null);

    LinearLayout mg = glass(false);
    fill(mg, sections.get(S_MODE_GROUP), 38, 22);
    gModeGroup.set(mg.getChildCount() > 0 ? mg : null);

    LinearLayout mo = glass(false);
    if (optsFolded) {
      if (!sections.get(S_MODE_OPTS).isEmpty()) {
        add(mo, foldButton("Mode Options", sections.get(S_MODE_OPTS), 38, 22), 38, 38);
      }
    }
    else {
      fill(mo, sections.get(S_MODE_OPTS), 38, 22);
    }
    gModeOpts.set(mo.getChildCount() > 0 ? mo : null);

    LinearLayout t = glass(false);
    fill(t, sections.get(S_TRANSFORM), 38, 22);
    gTransform.set(t.getChildCount() > 0 ? t : null);

    LinearLayout v = glass(false);
    if (viewFolded) {
      View b = icon(iconOf("OVERLAY"), "Selectability & Visibility, Gizmos, Overlays, X-Ray, Shading",
                    false, 38, 22);
      final List<String[]> rows = sections.get(S_VIEW);
      b.setOnClickListener(x -> viewFoldedList(x, rows));
      add(v, b, 38, 38);
    }
    else {
      fill(v, sections.get(S_VIEW), 38, 22);
    }
    gView.set(v.getChildCount() > 0 ? v : null);
  }

  /** The display group folded into one button: its items as a list (the iPad's
   * `sk_viewGroupMenuFrom`), each hold's options as an entry of its own. */
  private void viewFoldedList(final View source, List<String[]> rows) {
    List<String[]> entries = new ArrayList<>();
    final List<String[]> picks = new ArrayList<>();
    String prev = "";
    for (String[] f : rows) {
      String name = isHold(f) ? prev + " Options" : f[3];
      if (!isHold(f)) {
        prev = f[3];
      }
      String icon = f[2].charAt(0) == 'E' ? "" : f[6];
      entries.add(new String[] {name, icon.startsWith("/") ? icon : "", f[4].equals("1") ? "c" : ""});
      picks.add(f);
    }
    menus.list(source, "", entries, i -> {
      String[] f = picks.get(i);
      switch (f[2].charAt(0)) {
        case 'B':
          send("toggle", f[1], "");
          break;
        case 'E':
          enumList(source, f);
          break;
        default:
          send("op", f[1], below(source));
      }
    });
  }

  /* ------------------------------------------------------------------ */
  /* The tool column: the Tools button, the tools under it (folded at launch). */

  private View toolsToggle;

  private void buildTools() {
    LinearLayout box = row(true);
    box.setGravity(Gravity.CENTER_HORIZONTAL | Gravity.TOP);
    LinearLayout toggleGlass = glass(true);
    toolsToggle = icon(iconOf("SHARIT_TOOLBOX"), "Tools", false, TOOL_ROW, 30);
    toolsToggle.setOnClickListener(v -> {
      toolsOpen = !toolsOpen;
      toolsShowState();
      relayout();
    });
    add(toggleGlass, toolsToggle, TOOL_ROW, TOOL_ROW);
    box.addView(toggleGlass, new LinearLayout.LayoutParams(dp(TOOL_COLUMN_W),
                                                           ViewGroup.LayoutParams.WRAP_CONTENT));
    columnScroll = new ScrollView(activity);
    columnScroll.setVerticalScrollBarEnabled(false);
    /* -=S=- 1.04 (12-09): the scroll cue is a glow in the lit row's yellow, no bar. */
    if (android.os.Build.VERSION.SDK_INT >= 29) {
      columnScroll.setEdgeEffectColor(COLOR_LIT_CONTENT);
    }
    columnScroll.setVerticalFadingEdgeEnabled(true);
    columnScroll.setFadingEdgeLength(dp(24));
    column = row(true);
    column.setGravity(Gravity.CENTER_HORIZONTAL | Gravity.TOP);
    columnScroll.addView(column);
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
        dp(TOOL_COLUMN_W), ViewGroup.LayoutParams.WRAP_CONTENT);
    lp.setMargins(0, dp(TOOL_SECTION_GAP), 0, 0);
    box.addView(columnScroll, lp);
    tools.set(box);
    toolsShowState();
  }

  private void toolsShowState() {
    columnScroll.setVisibility(toolsOpen ? View.VISIBLE : View.GONE);
    if (toolsToggle != null) {
      toolsToggle.setBackground(rounded(COLOR_BUTTON, 11));
    }
  }

  private static final class Tool {
    String idname, label, icon;
  }

  void tools(String message) {
    if (!started || message.isEmpty() || message.equals(toolsShown)) {
      return;
    }
    toolsShown = message;
    String[] lines = message.split("\n");
    String[] head = lines[0].split("\t", -1);
    final String active = head.length > 2 ? head[2] : "";
    /* Groups in order; a "-" starts a new glass section. */
    List<List<List<Tool>>> secs = new ArrayList<>();
    secs.add(new ArrayList<>());
    int lastGroup = -1;
    for (int i = 1; i < lines.length; i++) {
      String line = lines[i];
      if (line.equals("-")) {
        secs.add(new ArrayList<>());
        lastGroup = -1;
        continue;
      }
      String[] f = line.split("\t", -1);
      if (f.length < 4) {
        continue;
      }
      int group = Integer.parseInt(f[0]);
      Tool t = new Tool();
      t.idname = f[1];
      t.label = f[2];
      t.icon = f[3];
      List<List<Tool>> sec = secs.get(secs.size() - 1);
      if (group != lastGroup || sec.isEmpty()) {
        sec.add(new ArrayList<>());
        lastGroup = group;
      }
      sec.get(sec.size() - 1).add(t);
    }
    column.removeAllViews();
    for (List<List<Tool>> sec : secs) {
      if (sec.isEmpty()) {
        continue;
      }
      LinearLayout glass = glass(true);
      for (final List<Tool> grp : sec) {
        Tool shown = grp.get(0);
        for (Tool t : grp) {
          if (t.idname.equals(active)) {
            shown = t;
          }
        }
        final Tool tool = shown;
        boolean on = tool.idname.equals(active);
        FrameLayout cell = new FrameLayout(activity);
        Bitmap bm = bitmap(tool.icon);
        if (bm != null) {
          ImageView img = new ImageView(activity);
          img.setImageBitmap(bm);
          img.setPadding(dp(5), dp(5), dp(5), dp(5));
          cell.addView(img, new FrameLayout.LayoutParams(dp(TOOL_ROW), dp(TOOL_ROW)));
        }
        else {
          TextView t = new TextView(activity);
          t.setText(tool.label.length() > 3 ? tool.label.substring(0, 3) : tool.label);
          t.setTextColor(COLOR_TEXT);
          t.setGravity(Gravity.CENTER);
          cell.addView(t, new FrameLayout.LayoutParams(dp(TOOL_ROW), dp(TOOL_ROW)));
        }
        if (grp.size() > 1) {
          /* A group: Blender's corner mark; a hold lists its tools. */
          TextView mark = new TextView(activity);
          mark.setText("◢");
          mark.setTextColor(0xAAF2F2F2);
          mark.setTextSize(TypedValue.COMPLEX_UNIT_SP, 7);
          cell.addView(mark, new FrameLayout.LayoutParams(
              ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
              Gravity.END | Gravity.BOTTOM));
          cell.setOnLongClickListener(v -> {
            List<String[]> entries = new ArrayList<>();
            for (Tool t : grp) {
              entries.add(new String[] {t.label, t.icon, t.idname.equals(active) ? "c" : ""});
            }
            menus.list(v, "", entries,
                       i -> sender.send("p\ttool\t0\t-1\t" + grp.get(i).idname));
            return true;
          });
        }
        cell.setBackground(rounded(on ? COLOR_ON : COLOR_BUTTON, 11));
        cell.setContentDescription(tool.label);
        cell.setOnClickListener(v -> sender.send("p\ttool\t0\t-1\t" + tool.idname));
        glass.addView(cell, new LinearLayout.LayoutParams(dp(TOOL_ROW), dp(TOOL_ROW)));
      }
      LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
          dp(TOOL_COLUMN_W), ViewGroup.LayoutParams.WRAP_CONTENT);
      lp.setMargins(0, 0, 0, dp(TOOL_SECTION_GAP));
      column.addView(glass, lp);
    }
    relayout();
  }

  /* ------------------------------------------------------------------ */
  /* Undo and Redo, stacked in their own glass at the column's foot. */

  private void buildUndo() {
    LinearLayout u = glass(true);
    for (String[] f : sections.get(S_UNDO)) {
      View c = control(f, TOOL_ROW, 26);
      if (c != null) {
        add(u, c, TOOL_ROW, TOOL_ROW);
      }
    }
    undo.set(u.getChildCount() > 0 && !undoHidden ? u : null);
  }

  /* ------------------------------------------------------------------ */
  /* The right column: the mode's Symmetry (Sculpt), the dock's Outliner and Properties, the
   * drawer. */

  private void buildRight() {
    LinearLayout r = glass(true);
    fill(r, sections.get(S_RIGHT_TOP), 38, 22);
    View o = icon(iconOf("OUTLINER"), "Outliner", outlinerOpen, 38, 22);
    o.setOnClickListener(v -> {
      outlinerOpen = !outlinerOpen;
      sender.send("dock outliner");
      buildRight();
      relayout();
    });
    add(r, o, 38, 38);
    View p = icon(iconOf("PROPERTIES"), "Properties", panels.isOpen(), 38, 22);
    p.setOnClickListener(v -> {
      panels.toggle();
      sender.send("dock properties");
      buildRight();
      relayout();
    });
    add(r, p, 38, 38);
    View d = icon(iconOf("TIME"), "Drawer", drawerOpen, 38, 22);
    d.setOnClickListener(v -> {
      drawerOpen = !drawerOpen;
      sender.send("drawer");
      buildRight();
      relayout();
    });
    add(r, d, 38, 38);
    View e = icon(iconOf("WINDOW"), "Editors", false, 38, 22);
    e.setOnClickListener(v -> {
      editorsSource = v;
      sender.send("editors");
    });
    add(r, e, 38, 38);
    right.set(r);
  }

  private View editorsSource;

  /** `drawerstate\t<0|1>`: the drawer opened or closed by Blender's side (an Editors pick). */
  void drawerState(String message) {
    boolean open = message.endsWith("1");
    if (open != drawerOpen) {
      drawerOpen = open;
      buildRight();
      relayout();
    }
  }

  /** The Editors list (`editors` and its lines, `sharit_android_editors.cc`): the drawer's
   * editors, "Show in the Drawer" with Blender's groups as submenus, Blender's own regions and
   * Full Screen, as the iPad's `sk_editorsMenuFrom:`. */
  void editors(String message) {
    final View source = editorsSource != null ? editorsSource : right.box;
    final List<String[]> entries = new ArrayList<>();
    final List<String> ids = new ArrayList<>();
    final List<String> groups = new ArrayList<>();
    final java.util.Map<String, List<String[]>> groupItems = new java.util.HashMap<>();
    String[] lines = message.split("\n");
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", -1);
      if (f[0].equals("S") && f.length > 1) {
        entries.add(new String[] {"-", f[1], ""});
        ids.add("");
        if (f[1].equals("Any Editor")) {
          entries.add(new String[] {"Show in the Drawer", (iconOf("WINDOW") != null ? iconOf("WINDOW") : ""), "s"});
          ids.add("x:any");
        }
      }
      else if (f[0].equals("I") && f.length > 4) {
        entries.add(new String[] {f[2], f[3], f[4].equals("1") ? "c" : ""});
        ids.add(f[1]);
      }
      else if (f[0].equals("A") && f.length > 5) {
        if (!groupItems.containsKey(f[1])) {
          groups.add(f[1]);
          groupItems.put(f[1], new ArrayList<>());
        }
        groupItems.get(f[1]).add(new String[] {f[2], f[3], f[4], f[5]});
      }
    }
    menus.list(source, "Editors", entries, i -> {
      String id = ids.get(i);
      if (id.equals("x:any")) {
        List<String[]> g = new ArrayList<>();
        for (String name : groups) {
          boolean on = false;
          for (String[] t : groupItems.get(name)) {
            on |= t[3].equals("1");
          }
          g.add(new String[] {name, "", on ? "cs" : "s"});
        }
        menus.list(source, "Show in the Drawer", g, gi -> {
          final List<String[]> types = groupItems.get(groups.get(gi));
          List<String[]> t = new ArrayList<>();
          for (String[] e : types) {
            t.add(new String[] {e[1], e[2], e[3].equals("1") ? "c" : ""});
          }
          menus.list(source, groups.get(gi), t, ti -> sender.send("editors_pick " + types.get(ti)[0]));
        });
      }
      else if (!id.isEmpty()) {
        sender.send("editors_pick " + id);
      }
    });
  }

  /* ------------------------------------------------------------------ */
  /* Placing everything (the iPad's constraints, `sk_fitFirstRow`). */

  private void relayout() {
    if (!started) {
      return;
    }
    final View anchor = activity.getWindow().getDecorView();
    int w = anchor.getWidth(), h = anchor.getHeight();
    if (w == 0) {
      return;
    }
    /* The top row. */
    /* No dark gradient behind it on Android (the user's call, 12-10): the row floats as is. */
    gradient.place(0, 0, false);
    int topY = dp(TOP_ROW - 1 - TOP_ITEM);
    topLeft.place(dp(TOP_EDGE), topY, true);
    topRight.place(w - dp(TOP_EDGE) - topRight.width(), topY, true);
    topCentre.place((w - topCentre.width()) / 2, topY, true);

    /* The first row of groups. */
    int y = dp(TOP_ROW + GAP);
    int x = dp(EDGE);
    gMode.place(x, y, true);
    int leftEnd = x + gMode.width();
    boolean group = gModeGroup.box.getChildCount() > 0;
    if (group) {
      gModeGroup.place(leftEnd + dp(10), y, true);
      leftEnd += dp(10) + gModeGroup.width();
    }
    else {
      gModeGroup.place(0, 0, false);
    }
    int optsW = gModeOpts.box.getChildCount() > 0 ? gModeOpts.width() : 0;
    int neededEnd = leftEnd + (optsW > 0 ? dp(10) + optsW : 0);
    int viewW = gView.width();
    int viewX = w - dp(EDGE) - viewW;
    int centreW = gTransform.box.getChildCount() > 0 ? gTransform.width() : 0;
    int wantLeft = neededEnd + dp(GAP);
    int middle = w / 2;
    int shiftMin = wantLeft - (middle - centreW / 2);
    int shiftMax = (viewX - dp(GAP)) - (middle + centreW / 2);
    boolean fits = centreW > 0 ? shiftMin <= shiftMax : neededEnd <= viewX - dp(GAP);
    if (!fits && !optsFolded && optsW > 0) {
      optsFolded = true;
      buildGroups();
      relayout();
      return;
    }
    if (!fits && !viewFolded) {
      viewFolded = true;
      buildGroups();
      relayout();
      return;
    }
    if (optsW > 0) {
      gModeOpts.place(leftEnd + dp(10), y, true);
    }
    else {
      gModeOpts.place(0, 0, false);
    }
    int shift = centreW > 0 ? Math.min(Math.max(0, shiftMin), Math.max(0, shiftMax)) : 0;
    gTransform.place(middle - centreW / 2 + shift, y, centreW > 0);
    gView.place(viewX, y, true);

    /* The left column: the Tools button under the first row, the tools under it, Undo and
     * Redo under them. */
    int colY = y + dp(GROUP + GAP);
    int undoH = dp(2 * TOOL_ROW + 6);
    int roomBottom = h - dp(24);
    /* -=S=- 1.04: the arrows hidden, the column's room runs to the window's bottom edge. */
    int columnMax = undoHidden ? h - colY - dp(TOOL_ROW + 6 + TOOL_SECTION_GAP) :
                                 roomBottom - undoH - dp(TOOL_SECTION_GAP) - colY -
                                     dp(TOOL_ROW + 6 + TOOL_SECTION_GAP);
    column.measure(View.MeasureSpec.makeMeasureSpec(dp(TOOL_COLUMN_W), View.MeasureSpec.EXACTLY),
                   View.MeasureSpec.UNSPECIFIED);
    int colH = toolsOpen ? Math.min(column.getMeasuredHeight(), Math.max(dp(TOOL_ROW), columnMax))
                         : 0;
    columnScroll.getLayoutParams().height = colH;
    columnScroll.requestLayout();
    tools.window.update(dp(EDGE), colY, -1, -1);
    tools.place(dp(EDGE), colY, true);
    int toolsH = dp(TOOL_ROW + 6) + (toolsOpen ? dp(TOOL_SECTION_GAP) + colH : 0);
    undo.place(dp(EDGE), colY + toolsH + dp(TOOL_SECTION_GAP), true);
    if (undoPlaced != null) {
      undoPlaced.placed(dp(EDGE), undoHidden ? h - dp(24 + 44) : undo.y, dp(TOOL_COLUMN_W), undoHidden ? dp(44) : undoH);
    }

    /* The right column, level with the Tools button. */
    right.place(w - dp(EDGE) - right.width(), colY, true);

    chromeSend(w);
  }

  /** Where the native chrome ends, for Blender's own overlays in the 3D view (`frame_set_chrome`). */
  private void chromeSend(int widthPx) {
    float density = activity.getResources().getDisplayMetrics().density;
    float width = widthPx / density;
    sender.send("chrome " + (TOP_ROW + GAP + GROUP) + " " + (EDGE + TOOL_COLUMN_W) + " " +
                (width - EDGE - 50));
  }
}
