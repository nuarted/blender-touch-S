/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.SharedPreferences;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.GradientDrawable;
import android.os.Environment;
import android.text.Editable;
import android.text.TextUtils;
import android.text.TextWatcher;
import android.text.format.DateUtils;
import android.text.format.Formatter;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.inputmethod.EditorInfo;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.PopupWindow;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.File;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * -=S=- Touch on Android: Blender's file selector as a native file sheet, as the iPad's
 * `sharit_files.mm` shows the system's document picker (Blender's half:
 * `sharit_android_files.cc`). Open a file (a tap opens it), several files (taps select them),
 * a folder, a file to save (its name, the folder browsed is where it goes; Blender's own question
 * before a file is replaced), and Link / Append: a .blend, then what it holds, one kind at a
 * time. Places on the left: Recent, the device's storage and its usual folders.
 */
final class SharitFiles {

  private static final int COLOR_SHEET = 0xFF202024;
  private static final int COLOR_SIDE = 0xFF1A1A1E;
  private static final int COLOR_ROW = 0xFF2A2A30;
  private static final int COLOR_SELECTED = 0xFF35507A;
  private static final int COLOR_ACCENT = 0xFF4772B3;
  private static final int COLOR_TEXT = 0xFFF2F2F2;
  private static final int COLOR_DIM = 0xFF9A9AA2;
  private static final String PREFS = "sharit_files";

  private final Activity activity;
  private final SharitTouchUi.Sender sender;
  private PopupWindow window;
  private boolean answered = true;

  /* The selector. */
  private String kind = "file";
  private String title = "";
  private String confirm = "Open";
  private String extension = "";
  private boolean checkExisting = false;
  private final Set<String> extensions = new HashSet<>();
  private final Map<String, Bitmap> icons = new HashMap<>();
  private String[] iconPaths = new String[0];

  /* What it shows. */
  private File folder;
  private boolean recent = false;
  private final LinkedHashSet<String> selected = new LinkedHashSet<>();
  private EditText nameField;
  private LinearLayout list;
  private LinearLayout side;
  private TextView pathLabel;
  private TextView confirmButton;
  private TextView titleLabel;
  private LinearLayout bodyBox;

  /* Link / Append: the library's contents. */
  private String libPath;
  private final List<String> libGroups = new ArrayList<>();
  private final List<String[]> libNames = new ArrayList<>();
  private int libGroup = 0;

  /* The operator's own options (Blender's File Browser's side panel), as the panel engine's
   * rows (`fil`). */
  private final SharitPanels options;
  private View optionsPane;
  private boolean optionsWanted = true;

  SharitFiles(Activity activity, SharitTouchUi.Sender sender) {
    this.activity = activity;
    this.sender = sender;
    this.options = new SharitPanels(activity, sender, false, false, true);
  }

  /** `fil` rows: shown in the pane at the right while there are any. */
  void options(String message) {
    if (answered || window == null) {
      return;
    }
    options.handle(message);
    optionsUpdate();
  }

  /** An option's list (`pick`) while the sheet shows. */
  boolean pick(String message) {
    if (answered || window == null || !options.filesShown()) {
      return false;
    }
    options.handle(message);
    return true;
  }

  private boolean optionsBeside = true;
  private int cardHeight = 0;

  private void optionsUpdate() {
    if (optionsPane == null) {
      return;
    }
    boolean shown = optionsWanted && options.filesHasRows();
    optionsPane.setVisibility(shown ? View.VISIBLE : View.GONE);
    if (shown && !optionsBeside) {
      /* Under the folder: as tall as the rows, at most two fifths of the sheet. */
      int height = Math.min(dp(44) + options.filesRowCount() * dp(46), cardHeight * 2 / 5);
      ViewGroup.LayoutParams lp = optionsPane.getLayoutParams();
      if (lp.height != height) {
        lp.height = height;
        optionsPane.setLayoutParams(lp);
      }
    }
  }

  private SharedPreferences prefs() {
    return activity.getSharedPreferences(PREFS, Activity.MODE_PRIVATE);
  }

  /** `files_close`: Blender ended the selector itself. */
  void close() {
    answered = true;
    options.filesClose();
    if (window != null && window.isShowing()) {
      window.dismiss();
    }
    window = null;
  }

  private void answer(String what) {
    if (answered) {
      return;
    }
    answered = true;
    options.filesClose();
    keyboardHide();
    if (window != null) {
      window.dismiss();
    }
    window = null;
    sender.send("files\t" + what);
  }

  /** The name field's keyboard goes with the sheet. */
  private void keyboardHide() {
    android.view.inputmethod.InputMethodManager imm =
        (android.view.inputmethod.InputMethodManager) activity.getSystemService(
            android.content.Context.INPUT_METHOD_SERVICE);
    View focus = nameField != null ? nameField : activity.getWindow().getDecorView();
    if (imm != null && focus.getWindowToken() != null) {
      imm.hideSoftInputFromWindow(focus.getWindowToken(), 0);
    }
    if (imm != null) {
      imm.hideSoftInputFromWindow(activity.getWindow().getDecorView().getWindowToken(), 0);
    }
  }

  private void remember(List<String> paths) {
    if (paths.isEmpty()) {
      return;
    }
    SharedPreferences p = prefs();
    String key = kind.equals("save") ? "save_folder" : "open_folder";
    File first = new File(paths.get(0));
    String dir = kind.equals("folder") ? first.getPath() : first.getParent();
    List<String> recents = new ArrayList<>();
    if (!kind.equals("folder")) {
      recents.addAll(paths);
    }
    for (String r : p.getString("recent", "").split("\n")) {
      if (!r.isEmpty() && !recents.contains(r) && recents.size() < 30) {
        recents.add(r);
      }
    }
    p.edit().putString(key, dir).putString("recent", TextUtils.join("\n", recents)).apply();
  }

  private void pick(List<String> paths) {
    remember(paths);
    answer("pick\t" + TextUtils.join("\t", paths));
  }

  void open(final String message) {
    final View root = activity.getWindow().getDecorView();
    if (root.getWindowToken() == null || root.getWidth() == 0) {
      root.postDelayed(() -> open(message), 200);
      return;
    }
    close();
    answered = false;
    String[] f = message.split("\t", -1);
    kind = f.length > 1 ? f[1] : "file";
    title = f.length > 2 ? f[2] : "";
    confirm = f.length > 3 ? f[3] : "Open";
    String start = f.length > 4 ? f[4] : "";
    String name = f.length > 5 ? f[5] : "";
    extension = f.length > 6 ? f[6] : "";
    checkExisting = f.length > 7 && f[7].equals("1");
    extensions.clear();
    if (f.length > 8 && !f[8].isEmpty()) {
      for (String e : f[8].split(",")) {
        extensions.add(e.toLowerCase(Locale.ROOT));
      }
    }
    iconPaths = f.length > 9 ? f[9].split(",", -1) : new String[0];
    selected.clear();
    libPath = null;
    recent = false;

    File storage = Environment.getExternalStorageDirectory();
    String remembered = prefs().getString(kind.equals("save") ? "save_folder" : "open_folder", "");
    File dir = null;
    for (String candidate : new String[] {start, remembered}) {
      if (!candidate.isEmpty() && new File(candidate).isDirectory()) {
        dir = new File(candidate);
        break;
      }
    }
    if (dir == null) {
      dir = kind.equals("save") ?
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS) :
                storage;
      if (!dir.isDirectory()) {
        dir = storage;
      }
    }
    folder = dir;

    FrameLayout backdrop = new FrameLayout(activity);
    backdrop.setBackgroundColor(0x66000000);
    backdrop.setOnClickListener(v -> answer("cancel"));

    LinearLayout card = new LinearLayout(activity);
    card.setOrientation(LinearLayout.VERTICAL);
    card.setBackground(rounded(COLOR_SHEET, 20));
    card.setElevation(dp(16));
    card.setClickable(true);
    card.setClipToOutline(true);

    /* The bar: Cancel, the title, the confirming button. */
    LinearLayout bar = new LinearLayout(activity);
    bar.setOrientation(LinearLayout.HORIZONTAL);
    bar.setGravity(Gravity.CENTER_VERTICAL);
    bar.setPadding(dp(14), dp(10), dp(14), dp(10));
    TextView cancel = button("Cancel", false);
    cancel.setOnClickListener(v -> {
      if (libPath != null) {
        libPath = null;
        showBrowse();
        return;
      }
      answer("cancel");
    });
    bar.addView(cancel, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38)));
    titleLabel = new TextView(activity);
    titleLabel.setText(title);
    titleLabel.setTextColor(COLOR_TEXT);
    titleLabel.setTextSize(TypedValue.COMPLEX_UNIT_SP, 17);
    titleLabel.setTypeface(Typeface.DEFAULT_BOLD);
    titleLabel.setGravity(Gravity.CENTER);
    titleLabel.setSingleLine(true);
    titleLabel.setEllipsize(TextUtils.TruncateAt.END);
    bar.addView(titleLabel, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
    confirmButton = button(confirm, true);
    confirmButton.setOnClickListener(v -> confirmPressed());
    bar.addView(confirmButton,
                new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(38)));
    card.addView(bar);
    card.addView(line());

    /* Save: the name. */
    if (kind.equals("save")) {
      LinearLayout nameRow = new LinearLayout(activity);
      nameRow.setOrientation(LinearLayout.HORIZONTAL);
      nameRow.setGravity(Gravity.CENTER_VERTICAL);
      nameRow.setPadding(dp(16), dp(10), dp(16), dp(10));
      TextView label = new TextView(activity);
      label.setText("Name");
      label.setTextColor(COLOR_DIM);
      label.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
      nameRow.addView(label, new LinearLayout.LayoutParams(dp(64), ViewGroup.LayoutParams.WRAP_CONTENT));
      nameField = new EditText(activity);
      nameField.setText(name);
      nameField.setSingleLine(true);
      nameField.setSelectAllOnFocus(true);
      nameField.setTextColor(COLOR_TEXT);
      nameField.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
      nameField.setBackground(rounded(COLOR_ROW, 10));
      nameField.setPadding(dp(12), dp(8), dp(12), dp(8));
      nameField.setImeOptions(EditorInfo.IME_ACTION_DONE);
      nameField.setOnEditorActionListener((v, actionId, event) -> {
        confirmPressed();
        return true;
      });
      nameField.addTextChangedListener(new TextWatcher() {
        @Override
        public void beforeTextChanged(CharSequence s, int a, int b, int c) {}
        @Override
        public void onTextChanged(CharSequence s, int a, int b, int c) {}
        @Override
        public void afterTextChanged(Editable s) {
          confirmButton.setEnabled(s.toString().trim().length() > 0);
          confirmButton.setAlpha(confirmButton.isEnabled() ? 1f : 0.4f);
        }
      });
      nameRow.addView(nameField, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
      if (!extension.isEmpty()) {
        TextView ext = new TextView(activity);
        ext.setText(extension);
        ext.setTextColor(COLOR_DIM);
        ext.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        ext.setPadding(dp(8), 0, 0, 0);
        nameRow.addView(ext);
      }
      card.addView(nameRow);
      card.addView(line());
    }
    else {
      nameField = null;
    }

    int sw = root.getWidth(), sh = root.getHeight();
    int w = Math.min(dp(1000), sw - dp(32));
    int h = Math.min(sh - dp(160), dp(820));
    /* Wide: the options at the right, as Blender's File Browser has them; narrow (a tablet held
     * upright): under the folder, as the iPad's Save sheet stacks them. */
    optionsBeside = w >= dp(900);
    cardHeight = h;

    /* Places on the left, the folder on the right. */
    LinearLayout body = new LinearLayout(activity);
    body.setOrientation(LinearLayout.HORIZONTAL);
    side = new LinearLayout(activity);
    side.setOrientation(LinearLayout.VERTICAL);
    side.setBackgroundColor(COLOR_SIDE);
    side.setPadding(dp(8), dp(10), dp(8), dp(10));
    ScrollView sideScroll = new ScrollView(activity);
    sideScroll.setBackgroundColor(COLOR_SIDE);
    sideScroll.addView(side);
    body.addView(sideScroll, new LinearLayout.LayoutParams(dp(optionsBeside ? 190 : 160),
                                                           ViewGroup.LayoutParams.MATCH_PARENT));

    LinearLayout right = new LinearLayout(activity);
    right.setOrientation(LinearLayout.VERTICAL);
    bodyBox = new LinearLayout(activity);
    bodyBox.setOrientation(LinearLayout.VERTICAL);
    right.addView(bodyBox, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));
    body.addView(right, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f));
    LinearLayout pane = new LinearLayout(activity);
    pane.setOrientation(LinearLayout.VERTICAL);
    pane.setBackgroundColor(COLOR_SIDE);
    pane.setPadding(dp(8), dp(8), dp(8), 0);
    TextView optionsTitle = new TextView(activity);
    optionsTitle.setText("Options");
    optionsTitle.setTextColor(COLOR_DIM);
    optionsTitle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
    optionsTitle.setPadding(dp(8), dp(2), 0, dp(6));
    pane.addView(optionsTitle);
    pane.addView(options.filesView(), new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));
    optionsPane = pane;
    optionsPane.setVisibility(View.GONE);
    if (optionsBeside) {
      body.addView(pane, new LinearLayout.LayoutParams(dp(300), ViewGroup.LayoutParams.MATCH_PARENT));
    }
    else {
      right.addView(line());
      right.addView(pane, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(120)));
    }
    card.addView(body, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));

    FrameLayout.LayoutParams clp = new FrameLayout.LayoutParams(w, h);
    clp.gravity = Gravity.CENTER;
    backdrop.addView(card, clp);

    window = new PopupWindow(backdrop, ViewGroup.LayoutParams.MATCH_PARENT,
                             ViewGroup.LayoutParams.MATCH_PARENT, true);
    window.setBackgroundDrawable(new ColorDrawable(0x00000000));
    window.setOnDismissListener(() -> {
      keyboardHide();
      if (!answered) {
        answered = true;
        sender.send("files\tcancel");
      }
    });
    showBrowse();
    window.showAtLocation(root, Gravity.LEFT | Gravity.TOP, 0, 0);
  }

  /* ------------------------------------------------------------------ */
  /* Browsing. */

  private void showBrowse() {
    titleLabel.setText(title);
    confirmButton.setText(confirm);
    sideBuild();
    bodyBox.removeAllViews();
    LinearLayout pathRow = new LinearLayout(activity);
    pathRow.setOrientation(LinearLayout.HORIZONTAL);
    pathRow.setGravity(Gravity.CENTER_VERTICAL);
    pathRow.setPadding(dp(10), dp(8), dp(12), dp(8));
    TextView up = button("‹", false);
    up.setTextSize(TypedValue.COMPLEX_UNIT_SP, 20);
    up.setOnClickListener(v -> {
      if (recent) {
        return;
      }
      File parent = folder.getParentFile();
      if (parent != null && parent.canRead()) {
        go(parent);
      }
    });
    pathRow.addView(up, new LinearLayout.LayoutParams(dp(44), dp(36)));
    pathLabel = new TextView(activity);
    pathLabel.setTextColor(COLOR_TEXT);
    pathLabel.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
    pathLabel.setSingleLine(true);
    pathLabel.setEllipsize(TextUtils.TruncateAt.START);
    pathLabel.setPadding(dp(10), 0, 0, 0);
    pathRow.addView(pathLabel, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
    if (kind.equals("save") || kind.equals("folder")) {
      TextView newFolder = button("New Folder", false);
      newFolder.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
      newFolder.setOnClickListener(v -> newFolder());
      pathRow.addView(newFolder, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(34)));
    }
    bodyBox.addView(pathRow);
    bodyBox.addView(line());
    list = new LinearLayout(activity);
    list.setOrientation(LinearLayout.VERTICAL);
    list.setPadding(dp(6), dp(4), dp(6), dp(4));
    ScrollView scroll = new ScrollView(activity);
    scroll.addView(list);
    bodyBox.addView(scroll, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));
    listBuild();
  }

  private void sideBuild() {
    side.removeAllViews();
    sideTitle("Places");
    if (!kind.equals("save") && !kind.equals("folder")) {
      sideItem("Recent", null);
    }
    File storage = Environment.getExternalStorageDirectory();
    sideItem("Internal Storage", storage);
    String[][] places = {{"Documents", Environment.DIRECTORY_DOCUMENTS},
                         {"Download", Environment.DIRECTORY_DOWNLOADS},
                         {"Pictures", Environment.DIRECTORY_PICTURES},
                         {"DCIM", Environment.DIRECTORY_DCIM},
                         {"Movies", Environment.DIRECTORY_MOVIES},
                         {"Music", Environment.DIRECTORY_MUSIC}};
    for (String[] p : places) {
      File dir = Environment.getExternalStoragePublicDirectory(p[1]);
      if (dir.isDirectory()) {
        sideItem(p[0], dir);
      }
    }
    File dropbox = new File(storage, "Dropbox");
    if (dropbox.isDirectory()) {
      sideItem("Dropbox", dropbox);
    }
    /* Removable storage: the volumes beside the device's own. */
    File[] volumes = activity.getExternalFilesDirs(null);
    for (File v : volumes) {
      if (v == null) {
        continue;
      }
      String path = v.getPath();
      int at = path.indexOf("/Android/");
      if (at > 0) {
        File volume = new File(path.substring(0, at));
        if (!volume.equals(storage) && volume.canRead()) {
          sideItem("SD Card", volume);
        }
      }
    }
    sideItem("Blender", activity.getFilesDir());
  }

  private void sideTitle(String text) {
    TextView t = new TextView(activity);
    t.setText(text);
    t.setTextColor(COLOR_DIM);
    t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
    t.setPadding(dp(10), dp(4), 0, dp(6));
    side.addView(t);
  }

  private void sideItem(String label, final File dir) {
    TextView t = new TextView(activity);
    t.setText(label);
    t.setTextColor(COLOR_TEXT);
    t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
    t.setSingleLine(true);
    t.setEllipsize(TextUtils.TruncateAt.END);
    t.setGravity(Gravity.CENTER_VERTICAL);
    t.setPadding(dp(10), 0, dp(6), 0);
    boolean current = dir == null ? recent : (!recent && folder != null && folder.equals(dir));
    t.setBackground(rounded(current ? COLOR_SELECTED : 0x00000000, 9));
    t.setOnClickListener(v -> {
      if (dir == null) {
        recent = true;
        sideBuild();
        listBuild();
      }
      else {
        go(dir);
      }
    });
    side.addView(t, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(40)));
  }

  private void go(File dir) {
    recent = false;
    folder = dir;
    selected.clear();
    sideBuild();
    listBuild();
  }

  private boolean allowed(File file) {
    if (extensions.isEmpty()) {
      return true;
    }
    String n = file.getName().toLowerCase(Locale.ROOT);
    int dot = n.lastIndexOf('.');
    return dot >= 0 && extensions.contains(n.substring(dot + 1));
  }

  private void listBuild() {
    list.removeAllViews();
    List<File> entries = new ArrayList<>();
    if (recent) {
      pathLabel.setText("Recent");
      for (String r : prefs().getString("recent", "").split("\n")) {
        File file = new File(r);
        if (!r.isEmpty() && file.isFile() && allowed(file)) {
          entries.add(file);
        }
      }
    }
    else {
      pathLabel.setText(folder.getPath());
      File[] files = folder.listFiles();
      if (files != null) {
        List<File> dirs = new ArrayList<>(), plain = new ArrayList<>();
        for (File file : files) {
          if (file.getName().startsWith(".")) {
            continue;
          }
          (file.isDirectory() ? dirs : plain).add(file);
        }
        java.util.Comparator<File> byName = (a, b) -> a.getName().compareToIgnoreCase(b.getName());
        dirs.sort(byName);
        plain.sort(byName);
        entries.addAll(dirs);
        entries.addAll(plain);
      }
    }
    if (entries.isEmpty()) {
      TextView empty = new TextView(activity);
      empty.setText(recent ? "No Recent Files" : (folder.canRead() ? "Empty Folder" : "Can't Read This Folder"));
      empty.setTextColor(COLOR_DIM);
      empty.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
      empty.setGravity(Gravity.CENTER);
      empty.setPadding(0, dp(40), 0, 0);
      list.addView(empty);
    }
    for (File file : entries) {
      list.addView(row(file));
    }
    confirmUpdate();
  }

  private void confirmUpdate() {
    boolean enabled;
    switch (kind) {
      case "files":
        enabled = !selected.isEmpty();
        confirmButton.setText(selected.size() > 1 ? confirm + " (" + selected.size() + ")" : confirm);
        break;
      case "folder":
        enabled = !recent && folder.canRead();
        break;
      case "save":
        enabled = !recent && folder.canWrite() && nameField != null &&
                  nameField.getText().toString().trim().length() > 0;
        break;
      default:
        enabled = !selected.isEmpty();
        break;
    }
    /* A file to open (or a library to read) opens at a tap. */
    confirmButton.setVisibility(kind.equals("file") || kind.equals("library") ? View.INVISIBLE :
                                                                              View.VISIBLE);
    confirmButton.setEnabled(enabled);
    confirmButton.setAlpha(enabled ? 1f : 0.4f);
  }

  private Bitmap icon(int index) {
    if (index >= iconPaths.length || iconPaths[index].isEmpty()) {
      return null;
    }
    String path = iconPaths[index];
    if (!icons.containsKey(path)) {
      icons.put(path, BitmapFactory.decodeFile(path));
    }
    return icons.get(path);
  }

  private int iconIndex(File file) {
    if (file.isDirectory()) {
      return 0;
    }
    String n = file.getName().toLowerCase(Locale.ROOT);
    String e = n.lastIndexOf('.') >= 0 ? n.substring(n.lastIndexOf('.') + 1) : "";
    if (e.startsWith("blend")) {
      return 1;
    }
    if (Arrays.asList("png", "jpg", "jpeg", "exr", "hdr", "tif", "tiff", "tga", "bmp", "webp",
                      "psd", "gif", "svg", "heic").contains(e)) {
      return 3;
    }
    if (Arrays.asList("mov", "mp4", "m4v", "avi", "mkv", "webm", "mpg", "mpeg").contains(e)) {
      return 4;
    }
    if (Arrays.asList("wav", "mp3", "aac", "m4a", "flac", "ogg", "opus").contains(e)) {
      return 5;
    }
    if (Arrays.asList("txt", "json", "xml", "csv", "md", "glsl", "osl").contains(e)) {
      return 6;
    }
    if (e.equals("py")) {
      return 7;
    }
    if (Arrays.asList("ttf", "otf", "woff", "woff2").contains(e)) {
      return 8;
    }
    if (Arrays.asList("obj", "fbx", "stl", "ply", "gltf", "glb", "usd", "usda", "usdc", "usdz",
                      "abc", "dae", "3ds").contains(e)) {
      return 9;
    }
    return 2;
  }

  private View row(final File file) {
    final boolean dir = file.isDirectory();
    final boolean usable = dir || (!kind.equals("folder") && allowed(file));
    LinearLayout row = new LinearLayout(activity);
    row.setOrientation(LinearLayout.HORIZONTAL);
    row.setGravity(Gravity.CENTER_VERTICAL);
    row.setPadding(dp(10), dp(4), dp(12), dp(4));
    row.setAlpha(usable ? 1f : 0.38f);
    boolean isSelected = selected.contains(file.getPath());
    row.setBackground(rounded(isSelected ? COLOR_SELECTED : 0x00000000, 10));

    ImageView image = new ImageView(activity);
    image.setScaleType(ImageView.ScaleType.FIT_CENTER);
    Bitmap b = icon(iconIndex(file));
    if (b != null) {
      image.setImageBitmap(b);
    }
    LinearLayout.LayoutParams ilp = new LinearLayout.LayoutParams(dp(26), dp(26));
    ilp.setMargins(0, 0, dp(12), 0);
    row.addView(image, ilp);

    LinearLayout text = new LinearLayout(activity);
    text.setOrientation(LinearLayout.VERTICAL);
    TextView name = new TextView(activity);
    name.setText(file.getName());
    name.setTextColor(COLOR_TEXT);
    name.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
    name.setSingleLine(true);
    name.setEllipsize(TextUtils.TruncateAt.MIDDLE);
    text.addView(name);
    TextView detail = new TextView(activity);
    String when = DateUtils.getRelativeTimeSpanString(file.lastModified(), System.currentTimeMillis(),
                                                      DateUtils.MINUTE_IN_MILLIS).toString();
    detail.setText(dir ? when : (Formatter.formatShortFileSize(activity, file.length()) + "  ·  " + when +
                                 (recent ? "  ·  " + file.getParent() : "")));
    detail.setTextColor(COLOR_DIM);
    detail.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
    detail.setSingleLine(true);
    detail.setEllipsize(TextUtils.TruncateAt.START);
    text.addView(detail);
    row.addView(text, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

    if (dir) {
      TextView chevron = new TextView(activity);
      chevron.setText("›");
      chevron.setTextColor(COLOR_DIM);
      chevron.setTextSize(TypedValue.COMPLEX_UNIT_SP, 20);
      row.addView(chevron);
    }
    else if (kind.equals("files") && isSelected) {
      TextView check = new TextView(activity);
      check.setText("✓");
      check.setTextColor(COLOR_TEXT);
      check.setTextSize(TypedValue.COMPLEX_UNIT_SP, 17);
      row.addView(check);
    }

    if (usable) {
      row.setOnClickListener(v -> tapped(file));
    }
    row.setLayoutParams(new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(56)));
    return row;
  }

  private void tapped(File file) {
    if (file.isDirectory()) {
      go(file);
      return;
    }
    switch (kind) {
      case "files":
        if (!selected.remove(file.getPath())) {
          selected.add(file.getPath());
        }
        listBuild();
        break;
      case "save": {
        /* A file there: its name, to replace it. */
        String n = file.getName();
        if (!extension.isEmpty() && n.toLowerCase(Locale.ROOT).endsWith(extension.toLowerCase(Locale.ROOT))) {
          n = n.substring(0, n.length() - extension.length());
        }
        if (nameField != null) {
          nameField.setText(n);
        }
        break;
      }
      case "library":
        libPath = file.getPath();
        remember(java.util.Collections.singletonList(libPath));
        libLoading();
        sender.send("files\tlib\t" + libPath);
        break;
      default:
        pick(java.util.Collections.singletonList(file.getPath()));
        break;
    }
  }

  private void confirmPressed() {
    if (!confirmButton.isEnabled()) {
      return;
    }
    if (libPath != null) {
      libConfirm();
      return;
    }
    switch (kind) {
      case "files":
        pick(new ArrayList<>(selected));
        break;
      case "folder":
        pick(java.util.Collections.singletonList(folder.getPath()));
        break;
      case "save":
        save();
        break;
      default:
        if (!selected.isEmpty()) {
          pick(new ArrayList<>(selected));
        }
        break;
    }
  }

  private void save() {
    String n = nameField.getText().toString().trim();
    if (n.isEmpty()) {
      return;
    }
    if (!extension.isEmpty() && !n.toLowerCase(Locale.ROOT).endsWith(extension.toLowerCase(Locale.ROOT))) {
      n += extension;
    }
    final File target = new File(folder, n);
    if (checkExisting && target.exists()) {
      new AlertDialog.Builder(activity)
          .setTitle("Replace \"" + target.getName() + "\"?")
          .setMessage("A file with this name is already there. Replacing it can't be undone.")
          .setNegativeButton("Cancel", null)
          .setPositiveButton("Replace", (d, w) -> pick(java.util.Collections.singletonList(target.getPath())))
          .show();
      return;
    }
    pick(java.util.Collections.singletonList(target.getPath()));
  }

  private void newFolder() {
    final EditText field = new EditText(activity);
    field.setSingleLine(true);
    field.setText("New Folder");
    field.selectAll();
    new AlertDialog.Builder(activity)
        .setTitle("New Folder")
        .setView(field)
        .setNegativeButton("Cancel", null)
        .setPositiveButton("Create", (d, w) -> {
          String n = field.getText().toString().trim();
          if (!n.isEmpty()) {
            File made = new File(folder, n);
            if (made.mkdirs() || made.isDirectory()) {
              go(made);
            }
          }
        })
        .show();
  }

  /* ------------------------------------------------------------------ */
  /* Link / Append: what the library holds. */

  private void libLoading() {
    bodyBox.removeAllViews();
    TextView t = new TextView(activity);
    t.setText("Reading " + new File(libPath).getName() + "…");
    t.setTextColor(COLOR_DIM);
    t.setGravity(Gravity.CENTER);
    t.setPadding(0, dp(40), 0, 0);
    bodyBox.addView(t);
  }

  /** `files_lib\t<path>\t<confirm>` and a line a kind. */
  void library(String message) {
    if (answered || window == null) {
      return;
    }
    String[] lines = message.split("\n");
    String[] head = lines[0].split("\t", -1);
    libPath = head.length > 1 ? head[1] : libPath;
    libGroups.clear();
    libNames.clear();
    for (int i = 1; i < lines.length; i++) {
      String[] f = lines[i].split("\t", -1);
      if (f[0].equals("G") && f.length > 2) {
        libGroups.add(f[1]);
        libNames.add(Arrays.copyOfRange(f, 2, f.length));
      }
    }
    libGroup = Math.max(0, libGroups.indexOf("Object"));
    selected.clear();
    libShow();
  }

  private void libShow() {
    titleLabel.setText(new File(libPath).getName());
    confirmButton.setVisibility(View.VISIBLE);
    bodyBox.removeAllViews();
    if (libGroups.isEmpty()) {
      TextView t = new TextView(activity);
      t.setText("Nothing to " + confirm.toLowerCase(Locale.ROOT) + " in this file");
      t.setTextColor(COLOR_DIM);
      t.setGravity(Gravity.CENTER);
      t.setPadding(0, dp(40), 0, 0);
      bodyBox.addView(t);
      confirmButton.setEnabled(false);
      confirmButton.setAlpha(0.4f);
      return;
    }
    LinearLayout chips = new LinearLayout(activity);
    chips.setOrientation(LinearLayout.HORIZONTAL);
    chips.setPadding(dp(10), dp(8), dp(10), dp(8));
    for (int i = 0; i < libGroups.size(); i++) {
      final int index = i;
      TextView chip = button(libGroups.get(i), i == libGroup);
      chip.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
      chip.setOnClickListener(v -> {
        libGroup = index;
        selected.clear();
        libShow();
      });
      LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(32));
      lp.setMargins(0, 0, dp(6), 0);
      chips.addView(chip, lp);
    }
    HorizontalScrollView chipScroll = new HorizontalScrollView(activity);
    chipScroll.setHorizontalScrollBarEnabled(false);
    chipScroll.addView(chips);
    bodyBox.addView(chipScroll);
    bodyBox.addView(line());
    LinearLayout names = new LinearLayout(activity);
    names.setOrientation(LinearLayout.VERTICAL);
    names.setPadding(dp(6), dp(4), dp(6), dp(4));
    for (final String n : libNames.get(libGroup)) {
      boolean on = selected.contains(n);
      TextView r = new TextView(activity);
      r.setText((on ? "✓  " : "    ") + n);
      r.setTextColor(COLOR_TEXT);
      r.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
      r.setGravity(Gravity.CENTER_VERTICAL);
      r.setPadding(dp(12), 0, dp(12), 0);
      r.setSingleLine(true);
      r.setEllipsize(TextUtils.TruncateAt.END);
      r.setBackground(rounded(on ? COLOR_SELECTED : 0x00000000, 10));
      r.setOnClickListener(v -> {
        if (!selected.remove(n)) {
          selected.add(n);
        }
        libShow();
      });
      names.addView(r, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(46)));
    }
    ScrollView scroll = new ScrollView(activity);
    scroll.addView(names);
    bodyBox.addView(scroll, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));
    confirmButton.setText(selected.size() > 1 ? confirm + " (" + selected.size() + ")" : confirm);
    confirmButton.setEnabled(!selected.isEmpty());
    confirmButton.setAlpha(selected.isEmpty() ? 0.4f : 1f);
  }

  private void libConfirm() {
    if (selected.isEmpty()) {
      return;
    }
    answer("libpick\t" + libPath + "\t" + libGroups.get(libGroup) + "\t" + TextUtils.join("\t", selected));
  }

  /* ------------------------------------------------------------------ */

  private View line() {
    View v = new View(activity);
    v.setBackgroundColor(0xFF34343A);
    v.setLayoutParams(new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1));
    return v;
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
