/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.app.AlertDialog;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.PorterDuff;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.text.InputType;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.Menu;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.view.inputmethod.EditorInfo;
import android.widget.EditText;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupMenu;
import android.widget.PopupWindow;
import android.widget.ScrollView;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * -=S=- Touch on Android: the Properties tabs as native rows (Blender's half:
 * `source/blender/editors/sharit/android/sharit_android_panels.cc`, which reads SHARiT's panel
 * descriptions). A sheet at the right edge, over Blender's Properties editor: the tabs at the top,
 * the tab's sections and rows below. A number is dragged sideways to change it, or tapped to type
 * one; a choice opens its items; a switch flips.
 */
final class SharitPanels {

  private static final int COLOR_SHEET = 0xFF202024;
  private static final int COLOR_SECTION = 0xFF2C2C31;
  private static final int COLOR_FIELD = 0xFF3A3A40;
  private static final int COLOR_ON = 0x420A84FF;
  private static final int COLOR_LIT_CONTENT = 0xFFFFB02B;
  private static final int COLOR_TEXT = 0xFFF2F2F2;
  private static final int COLOR_DIM = 0xFF9A9AA2;

  private static final String[][] TAB_LABELS = {
      {"TOOL", "Tool"}, {"RENDER", "Render"}, {"OUTPUT", "Output"}, {"VIEW_LAYER", "Layer"},
      {"SCENE", "Scene"}, {"WORLD", "World"}, {"COLLECTION", "Coll."}, {"OBJECT", "Object"},
      {"MODIFIER", "Modif."}, {"SHADERFX", "FX"}, {"PARTICLES", "Partic."},
      {"PHYSICS", "Physics"}, {"CONSTRAINT", "Constr."}, {"DATA", "Data"}, {"BONE", "Bone"},
      {"BONE_CONSTRAINT", "B.Con."}, {"MATERIAL", "Material"}, {"TEXTURE", "Texture"},
  };

  private final Activity activity;
  private final SharitTouchUi.Sender sender;

  private PopupWindow handleWindow;
  private TextView handleView;
  private PopupWindow sheetWindow;
  private LinearLayout sheet;
  private LinearLayout tabBar;
  private PopupWindow railWindow;
  private LinearLayout sceneStrip;
  private View sceneStripBox;
  private String lastSceneTab = "RENDER";
  /** -=S=- 1.04: the 3D view's sidebar category shown last (`SB:<category>`). */
  private String lastSidebarTab = "";
  private String sceneIcon = "";
  private static final String[] SCENE_TABS = {
      "RENDER", "OUTPUT", "SCENE", "VIEW_LAYER", "COMPOSITOR", "WORLD"};

  private static boolean isSceneTab(String name) {
    for (String t : SCENE_TABS) {
      if (t.equals(name)) {
        return true;
      }
    }
    return false;
  }

  /** Blender's icons Java asked for (`icon\tNAME=path...`): the rail's Scene button's. */
  void icons(String message) {
    for (String part : message.split("\t")) {
      if (part.startsWith("SCENE_DATA=")) {
        sceneIcon = part.substring(11);
      }
    }
  }
  private ScrollView scroll;
  private LinearLayout rows;

  private boolean open = false;
  /** The layout's right column stands in for the handle. */
  boolean handleHidden = true;
  private String gen = "";
  private String tabsShown = "";
  private String activeTab = "";
  private String tabIcons = "";
  private final Map<String, Bitmap> bitmaps = new HashMap<>();
  /** The value views of the rows shown, by row id (updated in place while the gen holds). */
  private final Map<Integer, TextView> values = new HashMap<>();
  private final Map<Integer, String[]> rowFields = new HashMap<>();
  /** A number being dragged: its row id (its value isn't replaced by Blender's meanwhile). */
  private int dragging = -1;
  /** The line the toggles of a line of toggles go on (`g` starts it, `j` adds to it). */
  private LinearLayout toggleLine;
  /** The line of operator buttons being filled (flags `g` starts one, `j` joins it). */
  private LinearLayout opLine;
  /** The value row added last: a trailing toggle (flag `t`) goes at its end. */
  private LinearLayout lastLine;

  SharitPanels(Activity activity, SharitTouchUi.Sender sender) {
    this(activity, sender, false);
  }

  /** `popover`: a header popover's card (`pop` rows: Blender's popover kept open, hidden). */
  SharitPanels(Activity activity, SharitTouchUi.Sender sender, boolean popover) {
    this(activity, sender, popover, false);
  }

  /** `prefs`: Touch's Preferences sheet (`prf` rows, the sections in a sidebar). */
  SharitPanels(Activity activity, SharitTouchUi.Sender sender, boolean popover, boolean prefs) {
    this(activity, sender, popover, prefs, false);
  }

  /** `files`: a file sheet's options (`fil` rows: the operator's own properties), its rows in a
   * view the file sheet places (#filesView). */
  SharitPanels(Activity activity, SharitTouchUi.Sender sender, boolean popover, boolean prefs,
               boolean files) {
    this.activity = activity;
    this.sender = sender;
    this.popover = popover;
    this.prefs = prefs;
    this.files = files;
  }

  /** The options' rows as a view of their own (the file sheet holds it); shown at once. */
  View filesView() {
    scroll = new ScrollView(activity);
    rows = new LinearLayout(activity);
    rows.setOrientation(LinearLayout.VERTICAL);
    rows.setPadding(dp(4), 0, dp(4), dp(24));
    scroll.addView(rows);
    gen = "";
    open = true;
    return scroll;
  }

  void filesClose() {
    open = false;
    gen = "";
  }

  boolean filesShown() {
    return files && open;
  }

  boolean filesHasRows() {
    return !rowFields.isEmpty();
  }

  int filesRowCount() {
    return rows == null ? 0 : rows.getChildCount();
  }

  private final boolean popover;
  private final boolean prefs;
  private final boolean files;
  private int popId = 0, popX = 0, popY = 0;
  private boolean popAbove = false;
  private boolean quiet = false;

  /** `popopen\t<id>\t<x>\t<y>\t<set>`: Blender opened a popover with a native set. */
  void popoverOpen(String message) {
    String[] f = message.split("\t", -1);
    if (f.length < 4) {
      return;
    }
    popoverDismiss();
    popId = Integer.parseInt(f[1]);
    popX = Integer.parseInt(f[2]);
    popY = Integer.parseInt(f[3]);
    popAbove = false;
    open = true;
    gen = "";
    if (sheetWindow == null) {
      sheetCreate();
    }
    /* `popopen\t<id>\t<x>\t<y>\t<set>\t<confirm>`: an operator's dialog has a confirm label. */
    boolean dialog = f.length > 5 && !f[5].isEmpty();
    if (dialogFooter != null) {
      dialogFooter.setVisibility(dialog ? View.VISIBLE : View.GONE);
      if (dialog) {
        dialogConfirm.setText(f[5]);
        /* Centred, as Blender centres its dialogs. */
        popX = (activity.getWindow().getDecorView().getWidth() - dp(330)) / 2;
      }
    }
    sheetShow();
  }

  private LinearLayout dialogFooter;
  private TextView dialogConfirm;

  private TextView footerButton(String text, boolean accent) {
    TextView b = new TextView(activity);
    b.setText(text);
    b.setGravity(Gravity.CENTER);
    b.setTextColor(0xFFF2F2F2);
    b.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
    b.setBackground(rounded(accent ? 0xFF4772B3 : 0xFF3A3A40, 12));
    return b;
  }

  /** A card Java opens itself (Adjust Last Operation), with Blender's panel set `set`. */
  /** A card Java opens itself (Adjust Last Operation): `y` is its bottom (it hangs above the
   * capsule that opened it). */
  void popoverOpenAt(String set, int x, int y) {
    popoverDismiss();
    popId = 0;
    popX = x;
    popY = y;
    popAbove = true;
    open = true;
    gen = "";
    sender.send("p\tpopover\t0\t-1\t" + set);
    sheetShow();
  }

  boolean popoverShown() {
    return open;
  }

  /** Blender closed popover `id` (or another one replaced it). */
  void popoverClosed(int id) {
    if (popover && id == popId) {
      popoverDismiss();
    }
  }

  private void popoverDismiss() {
    if (sheetWindow != null && sheetWindow.isShowing()) {
      quiet = true;
      sheetWindow.dismiss();
      quiet = false;
    }
    open = false;
  }

  /** The card as tall as its rows, within the window. */
  private void popoverFit() {
    final View anchor = activity.getWindow().getDecorView();
    int w = dp(330);
    rows.measure(View.MeasureSpec.makeMeasureSpec(w - dp(16), View.MeasureSpec.EXACTLY),
        View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED));
    int footer = 0;
    if (dialogFooter != null && dialogFooter.getVisibility() == View.VISIBLE) {
      dialogFooter.measure(View.MeasureSpec.makeMeasureSpec(w - dp(16), View.MeasureSpec.EXACTLY),
          View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED));
      footer = dialogFooter.getMeasuredHeight();
    }
    int h = Math.min(rows.getMeasuredHeight() + footer + dp(16), anchor.getHeight() - dp(24));
    h = Math.max(h, dp(80));
    int x = Math.max(dp(8), Math.min(popX, anchor.getWidth() - w - dp(8)));
    int y = Math.max(dp(8), Math.min(popAbove ? popY - h : popY, anchor.getHeight() - h - dp(8)));
    if (sheetWindow.isShowing()) {
      sheetWindow.update(x, y, w, h);
    }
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

  private void send(String verb, String id, String arg) {
    sender.send("p\t" + verb + "\t" + gen + "\t" + id + "\t" + arg);
  }

  /* ------------------------------------------------------------------ */
  /* The handle and the sheet. */

  /** Shows the handle at the right edge (once Blender's window is up). */
  void showHandle() {
    if (handleHidden) {
      return; /* Classic Touch's right column has the Properties button (`SharitLayout`). */
    }
    final View anchor = activity.getWindow().getDecorView();
    if (anchor.getWindowToken() == null || anchor.getWidth() == 0) {
      return;
    }
    if (handleWindow == null) {
      handleView = new TextView(activity);
      handleView.setText("≡");
      handleView.setTextColor(COLOR_TEXT);
      handleView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 20);
      handleView.setGravity(Gravity.CENTER);
      handleView.setBackground(rounded(0xEE242428, 14));
      handleView.setOnClickListener(v -> toggle());
      handleWindow = new PopupWindow(handleView, dp(36), dp(56), false);
      handleWindow.setTouchable(true);
    }
    if (!handleWindow.isShowing()) {
      handleWindow.showAtLocation(anchor, Gravity.END | Gravity.TOP, dp(2), dp(120));
    }
  }

  boolean isOpen() {
    return open;
  }

  void toggle() {
    open = !open;
    if (open) {
      sheetShow();
      sender.send("p\tshow\t0\t-1\t1");
    }
    else {
      sender.send("p\tshow\t0\t-1\t0");
      if (sheetWindow != null) {
        sheetWindow.dismiss();
      }
      if (railWindow != null) {
        railWindow.dismiss();
      }
    }
    if (handleView != null) {
      handleView.setBackground(rounded(open ? COLOR_ON : 0xEE242428, 14));
    }
  }

  private void sheetCreate() {
    sheet = new LinearLayout(activity);
    sheet.setOrientation(LinearLayout.HORIZONTAL);
    sheet.setBackground(rounded(COLOR_SHEET, 14));
    sheet.setPadding(dp(6), dp(8), dp(8), dp(8));

    /* The tabs (the iPad's `_tab_rail`): a glass rail of their own, left of the sheet; the scene
     * tabs one Scene button there, and a strip of capsules over the rows while one shows
     * (`SHSceneStrip`). */
    sheet.setOrientation(LinearLayout.VERTICAL);
    if (!popover) {
      tabBar = new LinearLayout(activity);
      tabBar.setOrientation(LinearLayout.VERTICAL);
      tabBar.setBackground(rounded(0xE0202024, 15));
      tabBar.setPadding(dp(3), dp(6), dp(3), dp(6));
      ScrollView tabScroll = new ScrollView(activity);
      tabScroll.setVerticalScrollBarEnabled(false);
      tabScroll.addView(tabBar);
      railWindow = new PopupWindow(tabScroll, dp(52), ViewGroup.LayoutParams.WRAP_CONTENT, false);
      railWindow.setTouchable(true);
      sceneStrip = new LinearLayout(activity);
      sceneStrip.setOrientation(LinearLayout.HORIZONTAL);
      sceneStrip.setGravity(Gravity.CENTER_VERTICAL);
      sceneStrip.setPadding(dp(2), 0, dp(2), 0);
      android.widget.HorizontalScrollView stripScroll =
          new android.widget.HorizontalScrollView(activity);
      stripScroll.setHorizontalScrollBarEnabled(false);
      stripScroll.setBackground(rounded(0x33FFFFFF, 22));
      stripScroll.addView(sceneStrip);
      sceneStripBox = stripScroll;
      LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(
          ViewGroup.LayoutParams.MATCH_PARENT, dp(44));
      slp.setMargins(0, 0, 0, dp(8));
      sheet.addView(stripScroll, slp);
      stripScroll.setVisibility(View.GONE);
    }

    scroll = new ScrollView(activity);
    rows = new LinearLayout(activity);
    rows.setOrientation(LinearLayout.VERTICAL);
    rows.setPadding(0, dp(6), 0, dp(24));
    scroll.addView(rows);
    sheet.addView(scroll,
        new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));

    if (popover) {
      /* An operator's settings dialog (the iPad's settings sheet): Cancel and Blender's confirm
       * button under the rows; hidden for a header popover. */
      dialogFooter = new LinearLayout(activity);
      dialogFooter.setOrientation(LinearLayout.HORIZONTAL);
      dialogFooter.setPadding(0, dp(8), 0, 0);
      TextView cancel = footerButton("Cancel", false);
      cancel.setOnClickListener(v -> {
        if (sheetWindow != null) {
          sheetWindow.dismiss(); /* (Blender's cancel, as a tap outside.) */
        }
      });
      dialogConfirm = footerButton("OK", true);
      dialogConfirm.setOnClickListener(v -> {
        int id = popId;
        quiet = true;
        sheetWindow.dismiss();
        quiet = false;
        open = false;
        sender.send("m\tdlgok\t" + id);
      });
      LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(0, dp(44), 1f);
      blp.setMargins(dp(4), 0, dp(4), 0);
      dialogFooter.addView(cancel, blp);
      LinearLayout.LayoutParams clp = new LinearLayout.LayoutParams(0, dp(44), 1f);
      clp.setMargins(dp(4), 0, dp(4), 0);
      dialogFooter.addView(dialogConfirm, clp);
      dialogFooter.setVisibility(View.GONE);
      sheet.addView(dialogFooter, new LinearLayout.LayoutParams(
          ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
    }

    sheetWindow = new PopupWindow(sheet, dp(340), ViewGroup.LayoutParams.MATCH_PARENT, popover);
    sheetWindow.setTouchable(true);
    if (popover) {
      /* A tap outside closes the card (and Blender's popover), and goes no further. */
      sheetWindow.setOutsideTouchable(true);
      sheetWindow.setElevation(dp(8));
      sheetWindow.setOnDismissListener(() -> {
        if (!quiet && open) {
          open = false;
          sender.send(popId != 0 ? "m\tcancel\t" + popId : "p\tpopover\t0\t-1\t");
        }
      });
    }
  }

  /* The dock's Properties part (window pixels), the sheet's place once Blender laid it out. */
  private int dockX, dockY, dockW, dockH;

  /** `dock\t<x>\t<y>\t<w>\t<h>` from Blender. */
  void dock(String message) {
    String[] f = message.split("\t");
    if (f.length < 5) {
      return;
    }
    dockX = Integer.parseInt(f[1]);
    dockY = Integer.parseInt(f[2]);
    dockW = Integer.parseInt(f[3]);
    dockH = Integer.parseInt(f[4]);
    if (open) {
      sheetShow();
    }
  }

  private void sheetShow() {
    final View anchor = activity.getWindow().getDecorView();
    if (anchor.getWindowToken() == null) {
      return;
    }
    if (sheetWindow == null) {
      sheetCreate();
    }
    int x, y, w, h;
    if (popover) {
      w = dp(330);
      h = dp(120);
      x = Math.max(dp(8), Math.min(popX, anchor.getWidth() - w - dp(8)));
      y = popAbove ? Math.max(dp(8), popY - h) : popY;
    }
    else if (dockW > 0 && dockH > 0) {
      x = dockX;
      y = dockY;
      w = dockW;
      h = dockH;
    }
    else {
      w = dp(340);
      h = anchor.getHeight() - dp(64 + 24);
      x = anchor.getWidth() - dp(68) - w;
      y = dp(64);
    }
    if (sheetWindow.isShowing()) {
      sheetWindow.update(x, y, w, h);
    }
    else {
      sheetWindow.setWidth(w);
      sheetWindow.setHeight(h);
      sheetWindow.showAtLocation(anchor, Gravity.LEFT | Gravity.TOP, x, y);
    }
    if (railWindow != null) {
      /* 44 dp a tab, 52 dp wide, no taller than Properties; 8 dp left of it. */
      int rx = x - dp(8) - dp(52);
      tabBar.measure(View.MeasureSpec.makeMeasureSpec(dp(52), View.MeasureSpec.EXACTLY),
                     View.MeasureSpec.UNSPECIFIED);
      int rh = Math.min(tabBar.getMeasuredHeight(), h);
      if (railWindow.isShowing()) {
        railWindow.update(rx, y, dp(52), rh);
      }
      else {
        railWindow.setHeight(rh);
        railWindow.showAtLocation(anchor, Gravity.LEFT | Gravity.TOP, rx, y);
      }
    }
  }

  /* ------------------------------------------------------------------ */
  /* Messages from Blender. */

  void handle(String message) {
    if (message.startsWith("pan_hide")) {
      return;
    }
    if (message.startsWith("pick\t")) {
      pickShow(message);
      return;
    }
    if (!open || !message.startsWith(
                     popover ? "pop\t" : (prefs ? "prf\t" : (files ? "fil\t" : "pan\t"))))
    {
      return;
    }
    if (!popover && !prefs && !files) {
      sheetShow();
    }
    String[] lines = message.split("\n");
    String[] head = lines[0].split("\t", -1);
    String newGen = head.length > 1 ? head[1] : "";
    String tabs = head.length > 3 ? head[3] : "";
    String tab = head.length > 4 ? head[4] : "";
    String icons = head.length > 5 ? head[5] : "";
    if (!popover && !prefs && !files &&
        (!tabs.equals(tabsShown) || !tab.equals(activeTab) || !icons.equals(tabIcons))) {
      tabsShown = tabs;
      activeTab = tab;
      tabIcons = icons;
      tabsBuild();
    }
    if (newGen.equals(gen)) {
      /* The same rows: only the values. */
      for (int i = 1; i < lines.length; i++) {
        String[] f = lines[i].split("\t", -1);
        if (f.length < 7 || !f[0].equals("R")) {
          continue;
        }
        int id = Integer.parseInt(f[1]);
        rowFields.put(id, f);
        TextView v = values.get(id);
        if (v != null && id != dragging) {
          valueShow(v, f);
        }
        ImageView it = iconToggles.get(id);
        if (it != null) {
          it.setBackground(rounded(f[4].equals("1") ? COLOR_ON : COLOR_FIELD, 8));
        }
      }
      return;
    }
    gen = newGen;
    int scrollY = scroll.getScrollY();
    rows.removeAllViews();
    values.clear();
    iconToggles.clear();
    rowFields.clear();
    opLine = null;
    lastLine = null;
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", -1);
      if (f.length >= 7 && f[0].equals("S")) {
        sectionAdd(f);
      }
      else if (f.length >= 7 && f[0].equals("R")) {
        rowAdd(f);
      }
    }
    if (rows.getChildCount() == 0) {
      TextView t = label(prefs || files ? "" : "Blender's own panels for this tab", COLOR_DIM);
      rows.addView(t);
    }
    scroll.post(() -> scroll.scrollTo(0, scrollY));
    if (popover) {
      popoverFit();
    }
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

  private View tabButton(String iconPath, String text, boolean on, View.OnClickListener click) {
    View t;
    Bitmap b = bitmap(iconPath);
    if (b != null) {
      ImageView img = new ImageView(activity);
      img.setImageBitmap(b);
      img.setColorFilter(on ? COLOR_LIT_CONTENT : COLOR_TEXT, PorterDuff.Mode.SRC_IN);
      img.setPadding(dp(11), dp(11), dp(11), dp(11));
      t = img;
    }
    else {
      TextView tv = new TextView(activity);
      tv.setText(text.substring(0, Math.min(2, text.length())));
      tv.setTextColor(COLOR_TEXT);
      tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
      tv.setGravity(Gravity.CENTER);
      t = tv;
    }
    t.setContentDescription(text);
    t.setBackground(rounded(on ? COLOR_ON : 0x00000000, 11));
    t.setOnClickListener(click);
    return t;
  }

  private static String tabLabel(String name) {
    for (String[] l : TAB_LABELS) {
      if (l[0].equals(name)) {
        return l[1];
      }
    }
    return name;
  }

  private void tabsBuild() {
    tabBar.removeAllViews();
    sceneStrip.removeAllViews();
    String[] names = tabsShown.split(",");
    String[] icons = tabIcons.split(",", -1);
    boolean sceneAdded = false;
    final boolean currentIsScene = isSceneTab(activeTab);
    if (currentIsScene) {
      lastSceneTab = activeTab;
    }
    /* -=S=- 1.04 (interface, 12-09): the 3D view's own sidebar, natively: one rail button, its
     * categories a strip of capsules, the add-ons' behind one More capsule. */
    final boolean currentIsSidebar = activeTab.startsWith("SB:") || activeTab.startsWith("SB+:");
    if (currentIsSidebar) {
      lastSidebarTab = activeTab;
    }
    final List<String> addonCats = new ArrayList<>();
    for (String n : names) {
      if (n.startsWith("SB+:")) {
        addonCats.add(n.substring(4));
      }
    }
    boolean sidebarAdded = false;
    for (int i = 0; i < names.length; i++) {
      final String name = names[i];
      if (name.isEmpty()) {
        continue;
      }
      String icon = i < icons.length ? icons[i] : "";
      if (name.startsWith("SB:") || name.startsWith("SB+:")) {
        boolean addon = name.startsWith("SB+:");
        if (currentIsSidebar && !addon) {
          sceneStrip.addView(capsule(name.substring(3), name.equals(activeTab),
                                     v -> sender.send("p\ttab\t0\t-1\t" + name)),
                             capsuleParams());
        }
        if (!sidebarAdded) {
          sidebarAdded = true;
          final String first = name;
          View rb = tabButton(icon, "Sidebar", currentIsSidebar, v -> sender.send(
              "p\ttab\t0\t-1\t" + (lastSidebarTab.isEmpty() ? first : lastSidebarTab)));
          tabBar.addView(rb, new LinearLayout.LayoutParams(dp(44), dp(44)));
        }
        continue;
      }
      if (isSceneTab(name)) {
        if (!currentIsScene) {
          /* (The strip shows the scene tabs only while one is current.) */
          if (!sceneAdded) {
            sceneAdded = true;
            View t2 = tabButton(sceneIcon, "Scene", false,
                                v -> sender.send("p\ttab\t0\t-1\t" + lastSceneTab));
            tabBar.addView(t2, new LinearLayout.LayoutParams(dp(44), dp(44)));
          }
          continue;
        }
        /* The strip's capsule: the icon and its short name, the current one filled. */
        LinearLayout c = new LinearLayout(activity);
        c.setOrientation(LinearLayout.HORIZONTAL);
        c.setGravity(Gravity.CENTER_VERTICAL);
        c.setPadding(dp(10), 0, dp(10), 0);
        Bitmap bm = bitmap(icon);
        if (bm != null) {
          ImageView img = new ImageView(activity);
          img.setImageBitmap(bm);
          img.setColorFilter(COLOR_TEXT, PorterDuff.Mode.SRC_IN);
          LinearLayout.LayoutParams ilp = new LinearLayout.LayoutParams(dp(16), dp(16));
          ilp.setMargins(0, 0, dp(5), 0);
          c.addView(img, ilp);
        }
        TextView t = label(tabLabel(name), name.equals(activeTab) ? COLOR_LIT_CONTENT : COLOR_TEXT);
        c.addView(t);
        c.setBackground(rounded(name.equals(activeTab) ? COLOR_ON : 0x00000000, 20));
        c.setOnClickListener(v -> sender.send("p\ttab\t0\t-1\t" + name));
        LinearLayout.LayoutParams clp = new LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, dp(40));
        clp.setMargins(dp(1), 0, dp(1), 0);
        sceneStrip.addView(c, clp);
        if (sceneAdded) {
          continue;
        }
        /* The rail's one Scene button, where the first scene tab was: the scene tab shown last. */
        sceneAdded = true;
        View t2 = tabButton(sceneIcon, "Scene", currentIsScene,
                            v -> sender.send("p\ttab\t0\t-1\t" + lastSceneTab));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(44), dp(44));
        tabBar.addView(t2, lp);
        continue;
      }
      View t = tabButton(icon, tabLabel(name), name.equals(activeTab),
                         v -> sender.send("p\ttab\t0\t-1\t" + name));
      tabBar.addView(t, new LinearLayout.LayoutParams(dp(44), dp(44)));
    }
    if (currentIsSidebar && !addonCats.isEmpty()) {
      /* More: the add-ons' categories; a pick replaces the sidebar's category. */
      boolean addonShown = activeTab.startsWith("SB+:");
      sceneStrip.addView(capsule(addonShown ? activeTab.substring(4) + " \u2022\u2022\u2022" :
                                              "\u2022\u2022\u2022",
                                 addonShown, v -> {
        List<String[]> entries = new ArrayList<>();
        for (String c : addonCats) {
          entries.add(new String[] {c, "", activeTab.equals("SB+:" + c) ? "c" : ""});
        }
        menus.list(v, "More", entries,
                   k -> sender.send("p\ttab\t0\t-1\tSB+:" + addonCats.get(k)));
      }), capsuleParams());
    }
    sceneStripBox.setVisibility(currentIsScene || currentIsSidebar ? View.VISIBLE : View.GONE);
  }

  private View capsule(String text, boolean on, View.OnClickListener click) {
    LinearLayout c = new LinearLayout(activity);
    c.setOrientation(LinearLayout.HORIZONTAL);
    c.setGravity(Gravity.CENTER_VERTICAL);
    c.setPadding(dp(12), 0, dp(12), 0);
    c.addView(label(text, on ? COLOR_LIT_CONTENT : COLOR_TEXT));
    c.setBackground(rounded(on ? COLOR_ON : 0x00000000, 20));
    c.setOnClickListener(click);
    return c;
  }

  private LinearLayout.LayoutParams capsuleParams() {
    LinearLayout.LayoutParams clp = new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.WRAP_CONTENT, dp(40));
    clp.setMargins(dp(1), 0, dp(1), 0);
    return clp;
  }

  /* ------------------------------------------------------------------ */
  /* Sections and rows. */

  private TextView label(String text, int color) {
    TextView t = new TextView(activity);
    t.setText(text);
    t.setTextColor(color);
    t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
    t.setSingleLine(true);
    t.setEllipsize(android.text.TextUtils.TruncateAt.END);
    t.setGravity(Gravity.CENTER_VERTICAL);
    return t;
  }

  private void sectionAdd(String[] f) {
    final int depth = Integer.parseInt(f[1]);
    final String key = f[2];
    final boolean isOpen = f[4].equals("1");
    final String headerId = f[5];
    LinearLayout h = new LinearLayout(activity);
    h.setOrientation(LinearLayout.HORIZONTAL);
    h.setGravity(Gravity.CENTER_VERTICAL);
    h.setBackground(rounded(COLOR_SECTION, 10));
    h.setPadding(dp(8 + depth * 12), 0, dp(8), 0);
    TextView chevron = label(isOpen ? "▾" : "▸", COLOR_DIM);
    chevron.setPadding(0, 0, dp(8), 0);
    h.addView(chevron);
    if (!headerId.equals("-1")) {
      TextView box = check(f[6].equals("1"));
      box.setOnClickListener(v -> send("toggle", headerId, ""));
      LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(dp(24), dp(24));
      blp.setMargins(0, 0, dp(8), 0);
      h.addView(box, blp);
    }
    /* A modifier's or constraint's own header: its type icon, its name (a tap renames it) and
     * the ⋯ menu (the iPad's `sk_modifierHeader`). */
    final String icon = f.length > 7 ? f[7] : "";
    final String nameId = f.length > 8 ? f[8] : "-1";
    final String menu = f.length > 9 ? f[9] : "";
    Bitmap ib = bitmap(icon);
    if (ib != null) {
      ImageView img = new ImageView(activity);
      img.setImageBitmap(ib);
      img.setColorFilter(COLOR_TEXT, PorterDuff.Mode.SRC_IN);
      LinearLayout.LayoutParams ilp = new LinearLayout.LayoutParams(dp(18), dp(18));
      ilp.setMargins(0, 0, dp(8), 0);
      h.addView(img, ilp);
    }
    TextView title = label(f[3], COLOR_TEXT);
    title.setTypeface(Typeface.DEFAULT_BOLD);
    if (!nameId.equals("-1")) {
      final String name = f[3];
      title.setOnClickListener(v -> typeIn(Integer.parseInt(nameId), "Name", name, false));
    }
    h.addView(title, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f));
    if (!menu.isEmpty()) {
      TextView more = label("⋯", COLOR_TEXT);
      more.setTextSize(TypedValue.COMPLEX_UNIT_SP, 20);
      more.setGravity(Gravity.CENTER);
      more.setOnClickListener(v -> itemMenu(v, f[3], menu));
      h.addView(more, new LinearLayout.LayoutParams(dp(44), dp(40)));
    }
    h.setOnClickListener(v -> sender.send(
        "p\tfold\t0\t-1\t" + key + "\t" + (isOpen ? "0" : "1")));
    LinearLayout.LayoutParams lp =
        new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(40));
    lp.setMargins(0, dp(6), 0, dp(2));
    rows.addView(h, lp);
  }

  /** A card's ⋯ menu: `label\x1ficon\x1frow id` entries (`-`: a separator). */
  private void itemMenu(View source, String title, String menu) {
    final List<String[]> entries = new ArrayList<>();
    final List<String> ids = new ArrayList<>();
    for (String e : menu.split("\u001e")) {
      if (e.equals("-")) {
        entries.add(new String[] {"-", "", ""});
        ids.add("");
        continue;
      }
      String[] p = e.split("\u001f", -1);
      if (p.length < 3) {
        continue;
      }
      entries.add(new String[] {p[0], p[1], ""});
      ids.add(p[2]);
    }
    if (menus != null) {
      menus.list(source, title, entries, i -> {
        if (!ids.get(i).isEmpty()) {
          send("op", ids.get(i), "");
        }
      });
    }
  }

  SharitMenus menus;
  private final Map<Integer, ImageView> iconToggles = new HashMap<>();

  private TextView check(boolean on) {
    TextView box = new TextView(activity);
    box.setText(on ? "✓" : "");
    box.setTextColor(COLOR_TEXT);
    box.setGravity(Gravity.CENTER);
    box.setBackground(rounded(on ? COLOR_ON : COLOR_FIELD, 6));
    return box;
  }

  private LinearLayout line() {
    LinearLayout l = new LinearLayout(activity);
    l.setOrientation(LinearLayout.HORIZONTAL);
    l.setGravity(Gravity.CENTER_VERTICAL);
    l.setPadding(dp(8), 0, dp(4), 0);
    return l;
  }

  private void lineAdd(View v, int height) {
    LinearLayout.LayoutParams lp =
        new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(height));
    lp.setMargins(0, dp(2), 0, dp(2));
    rows.addView(v, lp);
  }

  private TextView field() {
    TextView v = new TextView(activity);
    v.setTextColor(COLOR_TEXT);
    v.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
    v.setSingleLine(true);
    v.setEllipsize(android.text.TextUtils.TruncateAt.END);
    v.setGravity(Gravity.CENTER);
    v.setPadding(dp(8), 0, dp(8), 0);
    v.setBackground(rounded(COLOR_FIELD, 8));
    return v;
  }

  /** Shows a row's value in its view (types B, N, E, T, P, I). */
  private void valueShow(TextView v, String[] f) {
    char type = f[2].charAt(0);
    switch (type) {
      case 'B':
        if (f[5].contains("g") || f[5].contains("j")) {
          /* A toggle of a line of toggles: its label stays, its fill says on. */
          v.setBackground(rounded(f[4].equals("1") ? COLOR_ON : COLOR_FIELD, 8));
          break;
        }
        v.setText(f[4].equals("1") ? "✓" : "");
        v.setBackground(rounded(f[4].equals("1") ? COLOR_ON : COLOR_FIELD, 6));
        break;
      case 'I':
        v.setBackground(rounded(f[4].equals("1") ? COLOR_ON : COLOR_FIELD, 8));
        break;
      case 'N':
        v.setText(f[4]);
        break;
      case 'C': {
        /* The swatch: the color over a checkerboard-less dark field (alpha shows as a lighter
         * color), the hex value small on it. */
        int c = SharitColor.parse(f[4]);
        GradientDrawable d = new GradientDrawable();
        d.setColor(c);
        d.setCornerRadius(dp(8));
        d.setStroke(dp(1), 0x55FFFFFF);
        v.setBackground(d);
        v.setText("");
        break;
      }
      case 'E':
        if (f[5].contains("e")) {
          break; /* Segments: rebuilt with the rows. */
        }
        v.setText(f[4] + "  ▾");
        break;
      case 'T':
        v.setText(f[6].contains("S") ? f[4] + "  ▾" : f[4]);
        break;
      case 'P':
        /* A data-block picker: its name, or what a tap offers while it is empty. */
        v.setText(f[4].isEmpty() ? (f[6].contains("N") ? "＋ New  ▾" : "—  ▾") : f[4] + "  ▾");
        break;
      default:
        v.setText(f[4]);
    }
  }

  private void rowAdd(final String[] f) {
    final int id = Integer.parseInt(f[1]);
    final String sid = f[1];
    final char type = f[2].charAt(0);
    final String text = f[3];
    final String flags = f[5];
    rowFields.put(id, f);
    final boolean editable = !flags.contains("x");
    View rowView;
    switch (type) {
      case '-': {
        View gap = new View(activity);
        rows.addView(gap, new LinearLayout.LayoutParams(1, dp(8)));
        return;
      }
      case 'i':
      case 'L': {
        TextView t = label(text, COLOR_DIM);
        t.setPadding(dp(8), 0, dp(8), 0);
        lineAdd(t, 30);
        rowView = t;
        break;
      }
      case 'O': {
        TextView b = field();
        b.setText(text.isEmpty() ? f[6] : text);
        if (editable) {
          b.setOnClickListener(v -> send("op", sid, ""));
        }
        if (flags.contains("g") || flags.contains("j")) {
          /* Buttons side by side on one line (a list's add, remove, move; Blender's rows of
           * operators). */
          if (flags.contains("g") || opLine == null) {
            opLine = line();
            lineAdd(opLine, 42);
          }
          LinearLayout.LayoutParams olp = new LinearLayout.LayoutParams(0, dp(38), 1f);
          olp.setMargins(opLine.getChildCount() > 0 ? dp(4) : 0, 0, 0, 0);
          opLine.addView(b, olp);
          rowView = b;
          break;
        }
        LinearLayout l = line();
        l.addView(b, new LinearLayout.LayoutParams(0, dp(38), 1f));
        lineAdd(l, 42);
        rowView = l;
        break;
      }
      case 'I': {
        TextView b = field();
        b.setGravity(Gravity.CENTER_VERTICAL);
        b.setText(text);
        valueShow(b, f);
        values.put(id, b);
        b.setOnClickListener(v -> send("item", sid, ""));
        LinearLayout l = line();
        l.addView(b, new LinearLayout.LayoutParams(0, dp(36), 1f));
        lineAdd(l, 38);
        rowView = l;
        break;
      }
      case 'B':
        if (flags.contains("t")) {
          /* A toggle at the end of the value row before it (Location's lock, a vertex group's
           * Invert). */
          if (lastLine == null) {
            return;
          }
          final ImageView tseg = new ImageView(activity);
          Bitmap tb = bitmap(f[6]);
          if (tb != null) {
            tseg.setImageBitmap(tb);
            tseg.setColorFilter(COLOR_TEXT, PorterDuff.Mode.SRC_IN);
          }
          tseg.setPadding(dp(7), dp(7), dp(7), dp(7));
          tseg.setBackground(rounded(f[4].equals("1") ? COLOR_ON : COLOR_FIELD, 8));
          if (editable) {
            tseg.setOnClickListener(v -> send("toggle", sid, ""));
          }
          LinearLayout.LayoutParams tlp = new LinearLayout.LayoutParams(dp(36), dp(36));
          tlp.setMargins(dp(4), 0, 0, 0);
          lastLine.addView(tseg, tlp);
          iconToggles.put(id, tseg);
          rowView = tseg;
          break;
        }
        if (flags.contains("g") || flags.contains("j")) {
          if (flags.contains("g") || toggleLine == null) {
            toggleLine = line();
            /* An icon toggles row's own label (Selectability & Visibility's type) before its
             * icon, else a modifier's "Show". */
            final int sep = f[6].indexOf('\u001e');
            TextView title = label(flags.contains("k") ? (sep > 0 ? f[6].substring(0, sep) : "Show")
                                                       : f[6], COLOR_TEXT);
            toggleLine.addView(title,
                new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f));
            lineAdd(toggleLine, 40);
          }
          if (flags.contains("k")) {
            /* An icon toggle (a modifier's Edit Mode, Viewport, Render). */
            final ImageView iseg = new ImageView(activity);
            final int isep = f[6].indexOf('\u001e');
            Bitmap sb = bitmap(isep >= 0 ? f[6].substring(isep + 1) : f[6]);
            if (sb != null) {
              iseg.setImageBitmap(sb);
              iseg.setColorFilter(COLOR_TEXT, PorterDuff.Mode.SRC_IN);
            }
            iseg.setPadding(dp(8), dp(6), dp(8), dp(6));
            iseg.setBackground(rounded(f[4].equals("1") ? COLOR_ON : COLOR_FIELD, 8));
            if (flags.contains("d")) {
              iseg.setAlpha(0.45f); /* (Dimmed, still answering, as Blender's `active`.) */
            }
            if (editable) {
              iseg.setOnClickListener(v -> send("toggle", sid, ""));
            }
            LinearLayout.LayoutParams islp = new LinearLayout.LayoutParams(dp(44), dp(32));
            islp.setMargins(dp(3), 0, 0, 0);
            toggleLine.addView(iseg, islp);
            iconToggles.put(id, iseg);
            rowView = iseg;
            break;
          }
          TextView seg = new TextView(activity);
          seg.setText(text);
          seg.setTextColor(COLOR_TEXT);
          seg.setGravity(Gravity.CENTER);
          seg.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
          valueShow(seg, f);
          values.put(id, seg);
          if (editable) {
            seg.setOnClickListener(v -> send("toggle", sid, ""));
          }
          LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(dp(44), dp(32));
          slp.setMargins(dp(3), 0, 0, 0);
          toggleLine.addView(seg, slp);
          rowView = seg;
          break;
        }
      /* fall through */
      case 'b': {
        LinearLayout l = line();
        TextView box = check(false);
        valueShow(box, f);
        values.put(id, box);
        l.addView(box, new LinearLayout.LayoutParams(dp(26), dp(26)));
        TextView t = label(text, COLOR_TEXT);
        t.setPadding(dp(10), 0, 0, 0);
        l.addView(t, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f));
        if (editable) {
          l.setOnClickListener(v -> send("toggle", sid, ""));
        }
        lineAdd(l, 40);
        rowView = l;
        break;
      }
      case 'E':
        if (flags.contains("e")) {
          rowView = segmentsAdd(f);
          break;
        }
        /* Fall through: a pull-down. */
      case 'C': {
        LinearLayout l = line();
        TextView t = label(text, COLOR_DIM);
        t.setGravity(Gravity.CENTER_VERTICAL | Gravity.END);
        t.setPadding(0, 0, dp(10), 0);
        l.addView(t, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 0.42f));
        TextView v = field();
        valueShow(v, f);
        values.put(id, v);
        l.addView(v, new LinearLayout.LayoutParams(0, dp(36), 0.58f));
        lastLine = l;
        if (editable) {
          v.setOnClickListener(x -> {
            final String[] now = rowFields.get(id);
            new SharitColor(activity).show(v, now[3], now[6], new SharitColor.Listener() {
              @Override
              public void changed(String rgba) {
                send("color", sid, rgba);
              }

              @Override
              public void done() {
                send("end", sid, "");
              }
            });
          });
        }
        lineAdd(l, 40);
        rowView = l;
        break;
      }
      case 'N':
      case 'T':
      case 'P': {
        LinearLayout l = line();
        /* (A picker without a label, the Material tab's own, takes the whole line.) */
        final boolean wide = type == 'P' && text.isEmpty();
        if (!wide) {
          TextView t = label(text, COLOR_DIM);
          t.setGravity(Gravity.CENTER_VERTICAL | Gravity.END);
          t.setPadding(0, 0, dp(10), 0);
          l.addView(t,
              new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 0.42f));
        }
        TextView v = field();
        valueShow(v, f);
        values.put(id, v);
        l.addView(v, new LinearLayout.LayoutParams(0, dp(36), wide ? 1f : 0.58f));
        lastLine = l;
        if (editable) {
          if (type == 'N') {
            v.setOnTouchListener(numberTouch(id));
          }
          else if (type == 'E') {
            v.setOnClickListener(x -> enumMenu(v, id));
          }
          else if (type == 'T' && f[6].contains("S")) {
            /* A name picked from Blender's collection (`prop_search`). */
            v.setOnClickListener(x -> {
              pickAnchor = v;
              send("pick", sid, "");
            });
          }
          else if (type == 'T') {
            v.setOnClickListener(x -> typeIn(id, rowFields.get(id)[3], rowFields.get(id)[4], false));
          }
          else {
            v.setOnClickListener(x -> {
              pickAnchor = v;
              send("pick", sid, "");
            });
          }
        }
        lineAdd(l, 40);
        rowView = l;
        break;
      }
      default:
        return;
    }
    if (flags.contains("d") || flags.contains("x")) {
      rowView.setAlpha(0.45f);
    }
  }

  private View segmentsAdd(String[] f) {
    final String sid = f[1];
    LinearLayout l = line();
    if (!f[3].isEmpty()) {
      TextView t = label(f[3], COLOR_DIM);
      t.setPadding(0, 0, dp(8), 0);
      l.addView(t);
    }
    HorizontalScrollView hs = new HorizontalScrollView(activity);
    hs.setHorizontalScrollBarEnabled(false);
    LinearLayout segs = new LinearLayout(activity);
    for (String item : f[6].split("\u001e")) {
      String[] p = item.split("\u001f", -1);
      if (p.length < 2) {
        continue;
      }
      TextView s = field();
      s.setText(p[1]);
      s.setBackground(rounded(p[1].equals(f[4]) ? COLOR_ON : COLOR_FIELD, 8));
      final String identifier = p[0];
      s.setOnClickListener(v -> send("enum", sid, identifier));
      LinearLayout.LayoutParams lp =
          new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(34));
      lp.setMargins(0, 0, dp(3), 0);
      segs.addView(s, lp);
    }
    hs.addView(segs);
    l.addView(hs, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
    lineAdd(l, 40);
    return l;
  }

  /* ------------------------------------------------------------------ */
  /* Editing. */

  /** A number: dragged sideways it changes by its step per few points; a tap types one. */
  private View.OnTouchListener numberTouch(final int id) {
    return new View.OnTouchListener() {
      float downX;
      double start;
      boolean moved;

      @Override
      public boolean onTouch(View v, MotionEvent e) {
        String[] f = rowFields.get(id);
        if (f == null) {
          return false;
        }
        String[] x = f[6].split(";");
        double step = Double.parseDouble(x[1]);
        double hardMin = Double.parseDouble(x[4]);
        double hardMax = Double.parseDouble(x[5]);
        double softMin = Double.parseDouble(x[2]);
        double softMax = Double.parseDouble(x[3]);
        boolean isInt = x[6].equals("1");
        boolean slider = x.length > 7 && x[7].equals("1");
        switch (e.getActionMasked()) {
          case MotionEvent.ACTION_DOWN:
            downX = e.getX();
            start = Double.parseDouble(x[0]);
            moved = false;
            v.getParent().requestDisallowInterceptTouchEvent(true);
            return true;
          case MotionEvent.ACTION_MOVE: {
            float dx = e.getX() - downX;
            if (!moved && Math.abs(dx) < dp(8)) {
              return true;
            }
            moved = true;
            dragging = id;
            double value;
            if (slider && softMax > softMin) {
              value = start + (softMax - softMin) * dx / v.getWidth();
            }
            else {
              double perPx = (isInt ? Math.max(step, 1.0) / dp(12) : step / dp(2));
              value = start + dx * perPx;
            }
            value = Math.max(hardMin, Math.min(hardMax, value));
            if (isInt) {
              value = Math.round(value);
            }
            ((TextView) v).setText(isInt ? String.valueOf((long) value) :
                                           String.format("%.3f", value));
            send("set", Integer.toString(id), Double.toString(value));
            return true;
          }
          case MotionEvent.ACTION_UP:
            v.getParent().requestDisallowInterceptTouchEvent(false);
            if (moved) {
              dragging = -1;
              send("end", Integer.toString(id), "");
            }
            else {
              numberPad(v, id, f[3], f[4]);
            }
            return true;
          case MotionEvent.ACTION_CANCEL:
            dragging = -1;
            if (moved) {
              send("end", Integer.toString(id), "");
            }
            return true;
        }
        return false;
      }
    };
  }

  /** A number field's typed entry: the pad beside the field (the iPad's `SKNumberPad`). */
  private void numberPad(View anchor, final int id, String title, String value) {
    SharitNumberPad.show(activity, anchor, title, value, text -> {
      if (text != null) {
        send("text", Integer.toString(id), text);
      }
    });
  }

  private void typeIn(final int id, String title, String value, boolean number) {
    final EditText edit = new EditText(activity);
    edit.setText(value);
    edit.setSelectAllOnFocus(true);
    edit.setSingleLine(true);
    edit.setImeOptions(EditorInfo.IME_ACTION_DONE);
    if (number) {
      /* Text, so units and expressions work ("2cm", "90*2"). */
      edit.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
    }
    final AlertDialog dialog = new AlertDialog.Builder(activity)
        .setTitle(title.isEmpty() ? "Value" : title)
        .setView(edit)
        .setPositiveButton("OK", (d, w) -> send("text", Integer.toString(id),
                                                edit.getText().toString()))
        .setNegativeButton("Cancel", null)
        .create();
    edit.setOnEditorActionListener((v, action, event) -> {
      send("text", Integer.toString(id), edit.getText().toString());
      dialog.dismiss();
      return true;
    });
    dialog.getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_VISIBLE);
    dialog.show();
    edit.requestFocus();
  }

  private void enumMenu(View anchor, final int id) {
    String[] f = rowFields.get(id);
    if (f == null) {
      return;
    }
    PopupMenu menu = new PopupMenu(activity, anchor);
    final List<String> ids = new ArrayList<>();
    for (String item : f[6].split("\u001e")) {
      String[] p = item.split("\u001f", -1);
      if (p.length < 2) {
        continue;
      }
      menu.getMenu().add(Menu.NONE, ids.size(), ids.size(), p[1]);
      ids.add(p[0]);
    }
    menu.setOnMenuItemClickListener(item -> {
      send("enum", Integer.toString(id), ids.get(item.getItemId()));
      return true;
    });
    menu.show();
  }

  private View pickAnchor;

  private void pickShow(String message) {
    String[] f = message.split("\t", -1);
    if (f.length < 3 || pickAnchor == null) {
      return;
    }
    final String id = f[1];
    PopupMenu menu = new PopupMenu(activity, pickAnchor);
    /* The picker's New and Open (`template_ID`'s), then none, then the data-blocks. */
    String[] row = null;
    try {
      row = rowFields.get(Integer.parseInt(id));
    }
    catch (NumberFormatException e) {
    }
    final String ops = row != null && row[2].equals("P") ? row[6] : "";
    int order = 0;
    if (ops.contains("N")) {
      menu.getMenu().add(Menu.NONE, -2, order++, "＋ New");
    }
    if (ops.contains("O")) {
      menu.getMenu().add(Menu.NONE, -3, order++, "Open…");
    }
    menu.getMenu().add(Menu.NONE, -1, order++, "— None —");
    String[] names = f[2].isEmpty() ? new String[0] : f[2].split("\u001e");
    for (int i = 0; i < names.length; i++) {
      menu.getMenu().add(Menu.NONE, i, order++, names[i]);
    }
    menu.setOnMenuItemClickListener(item -> {
      send("ptr", id, Integer.toString(item.getItemId()));
      return true;
    });
    menu.show();
  }

  /* ------------------------------------------------------------------ */
  /* Touch's Preferences (the iPad's `sharit_preferences.mm`): a sheet with Blender's sections in
   * a sidebar and the chosen section's rows beside it, Save while the preferences aren't saved
   * by themselves, a menu (Auto-Save Preferences, Revert to Saved, Load Factory) and Done. */

  private LinearLayout prefsSidebar;
  private TextView prefsSave, prefsTitle;
  private String prefsActive = "";
  private boolean prefsAutosave = true, prefsDirty = false;
  private final List<String[]> prefsSections = new ArrayList<>();

  /** `prefs_open\t<active>` and per section `<id>\t<name>\t<icon>\t<group start>`. */
  void prefsOpen(String message) {
    String[] lines = message.split("\n");
    String[] head = lines[0].split("\t", -1);
    prefsActive = head.length > 1 ? head[1] : "";
    prefsSections.clear();
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", -1);
      if (f.length >= 4) {
        prefsSections.add(f);
      }
    }
    if (sheetWindow == null) {
      prefsSheetCreate();
    }
    open = true;
    gen = "";
    prefsSidebarBuild();
    prefsShow();
  }

  /** `prefs_state\t<auto-save>\t<unsaved>`. */
  void prefsState(String message) {
    String[] f = message.split("\t", -1);
    if (f.length < 3) {
      return;
    }
    prefsAutosave = f[1].equals("1");
    prefsDirty = f[2].equals("1");
    if (prefsSave != null) {
      prefsSave.setVisibility(!prefsAutosave && prefsDirty ? View.VISIBLE : View.GONE);
    }
  }

  private void prefsSidebarBuild() {
    prefsSidebar.removeAllViews();
    for (final String[] f : prefsSections) {
      if (f[3].equals("1") && prefsSidebar.getChildCount() > 0) {
        View gap = new View(activity);
        prefsSidebar.addView(gap, new LinearLayout.LayoutParams(1, dp(14)));
      }
      LinearLayout item = new LinearLayout(activity);
      item.setOrientation(LinearLayout.HORIZONTAL);
      item.setGravity(Gravity.CENTER_VERTICAL);
      item.setPadding(dp(10), 0, dp(10), 0);
      boolean on = f[0].equals(prefsActive);
      item.setBackground(rounded(on ? COLOR_ON : 0x00000000, 10));
      Bitmap b = bitmap(f[2]);
      if (b != null) {
        ImageView img = new ImageView(activity);
        img.setImageBitmap(b);
        img.setColorFilter(COLOR_TEXT, PorterDuff.Mode.SRC_IN);
        LinearLayout.LayoutParams ilp = new LinearLayout.LayoutParams(dp(18), dp(18));
        ilp.setMargins(0, 0, dp(10), 0);
        item.addView(img, ilp);
      }
      TextView t = new TextView(activity);
      t.setText(f[1]);
      t.setTextColor(COLOR_TEXT);
      t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
      t.setSingleLine(true);
      t.setEllipsize(android.text.TextUtils.TruncateAt.END);
      item.addView(t);
      item.setOnClickListener(v -> {
        if (f[0].equals(prefsActive)) {
          return;
        }
        prefsActive = f[0];
        prefsTitle.setText(f[1]);
        gen = "";
        rows.removeAllViews();
        prefsSidebarBuild();
        sender.send("prefs\tsection\t" + f[0]);
        scroll.scrollTo(0, 0);
      });
      if (on) {
        prefsTitle.setText(f[1]);
      }
      prefsSidebar.addView(item, new LinearLayout.LayoutParams(
          ViewGroup.LayoutParams.MATCH_PARENT, dp(42)));
    }
  }

  private TextView prefsBarButton(String text, boolean accent) {
    TextView b = new TextView(activity);
    b.setText(text);
    b.setGravity(Gravity.CENTER);
    b.setTextColor(accent ? 0xFFFFFFFF : COLOR_TEXT);
    b.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
    b.setPadding(dp(16), 0, dp(16), 0);
    b.setBackground(rounded(accent ? 0xFF4772B3 : 0xFF3A3A40, 17));
    return b;
  }

  private void prefsSheetCreate() {
    /* A dim backdrop over Blender's window (a sheet is modal), the card in its middle. */
    android.widget.FrameLayout root = new android.widget.FrameLayout(activity);
    root.setBackgroundColor(0x66000000);
    root.setClickable(true);

    sheet = new LinearLayout(activity);
    sheet.setOrientation(LinearLayout.VERTICAL);
    sheet.setBackground(rounded(COLOR_SHEET, 18));
    sheet.setPadding(dp(10), dp(10), dp(10), dp(10));
    sheet.setClickable(true);
    sheet.setElevation(dp(16));

    /* The bar: the section's name, Save, the menu, Done. */
    LinearLayout bar = new LinearLayout(activity);
    bar.setOrientation(LinearLayout.HORIZONTAL);
    bar.setGravity(Gravity.CENTER_VERTICAL);
    bar.setPadding(dp(8), 0, 0, dp(8));
    TextView title = new TextView(activity);
    title.setText("Preferences");
    title.setTextColor(COLOR_TEXT);
    title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 18);
    title.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
    bar.addView(title, new LinearLayout.LayoutParams(dp(220), ViewGroup.LayoutParams.WRAP_CONTENT));
    prefsTitle = new TextView(activity);
    prefsTitle.setTextColor(COLOR_DIM);
    prefsTitle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
    prefsTitle.setSingleLine(true);
    bar.addView(prefsTitle, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
    prefsSave = prefsBarButton("Save Preferences", false);
    prefsSave.setVisibility(View.GONE);
    prefsSave.setOnClickListener(v -> sender.send("prefs\tsave"));
    LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.WRAP_CONTENT, dp(34));
    blp.setMargins(dp(6), 0, 0, 0);
    bar.addView(prefsSave, blp);
    final TextView more = prefsBarButton("⋯", false);
    more.setOnClickListener(v -> prefsMenu(more));
    LinearLayout.LayoutParams mlp = new LinearLayout.LayoutParams(dp(44), dp(34));
    mlp.setMargins(dp(6), 0, 0, 0);
    bar.addView(more, mlp);
    TextView done = prefsBarButton("Done", true);
    done.setOnClickListener(v -> prefsClose());
    LinearLayout.LayoutParams dlp = new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.WRAP_CONTENT, dp(34));
    dlp.setMargins(dp(6), 0, 0, 0);
    bar.addView(done, dlp);
    sheet.addView(bar, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                                                     ViewGroup.LayoutParams.WRAP_CONTENT));

    LinearLayout body = new LinearLayout(activity);
    body.setOrientation(LinearLayout.HORIZONTAL);
    ScrollView side = new ScrollView(activity);
    side.setVerticalScrollBarEnabled(false);
    prefsSidebar = new LinearLayout(activity);
    prefsSidebar.setOrientation(LinearLayout.VERTICAL);
    prefsSidebar.setPadding(0, 0, dp(8), dp(16));
    side.addView(prefsSidebar);
    body.addView(side, new LinearLayout.LayoutParams(dp(220), ViewGroup.LayoutParams.MATCH_PARENT));

    scroll = new ScrollView(activity);
    rows = new LinearLayout(activity);
    rows.setOrientation(LinearLayout.VERTICAL);
    rows.setPadding(dp(4), 0, dp(4), dp(24));
    scroll.addView(rows);
    scroll.setBackground(rounded(0x22000000, 12));
    body.addView(scroll, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f));
    sheet.addView(body, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));

    root.addView(sheet, new android.widget.FrameLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
    sheetWindow = new PopupWindow(root, ViewGroup.LayoutParams.MATCH_PARENT,
                                  ViewGroup.LayoutParams.MATCH_PARENT, false);
    sheetWindow.setTouchable(true);
  }

  private void prefsShow() {
    final View anchor = activity.getWindow().getDecorView();
    if (anchor.getWindowToken() == null) {
      return;
    }
    int sw = anchor.getWidth(), sh = anchor.getHeight();
    int w = Math.min(dp(860), sw - dp(32));
    int h = Math.min(dp(900), sh - dp(96));
    android.widget.FrameLayout.LayoutParams lp = new android.widget.FrameLayout.LayoutParams(w, h);
    lp.gravity = Gravity.CENTER;
    sheet.setLayoutParams(lp);
    if (!sheetWindow.isShowing()) {
      sheetWindow.showAtLocation(anchor, Gravity.LEFT | Gravity.TOP, 0, 0);
    }
  }

  private void prefsClose() {
    open = false;
    if (sheetWindow != null && sheetWindow.isShowing()) {
      sheetWindow.dismiss();
    }
    sender.send("prefs\tclose");
  }

  private void prefsMenu(View anchor) {
    android.widget.PopupMenu menu = new android.widget.PopupMenu(activity, anchor);
    menu.getMenu().add(Menu.NONE, 1, 1, "Auto-Save Preferences").setCheckable(true)
        .setChecked(prefsAutosave);
    menu.getMenu().add(Menu.NONE, 2, 2, "Revert to Saved Preferences");
    menu.getMenu().add(Menu.NONE, 3, 3, "Load Factory Preferences");
    menu.setOnMenuItemClickListener(item -> {
      switch (item.getItemId()) {
        case 1:
          sender.send("prefs\tautosave\t" + (prefsAutosave ? "0" : "1"));
          break;
        case 2:
          sender.send("prefs\trevert");
          break;
        case 3:
          sender.send("prefs\tfactory");
          break;
      }
      return true;
    });
    menu.show();
  }
}
