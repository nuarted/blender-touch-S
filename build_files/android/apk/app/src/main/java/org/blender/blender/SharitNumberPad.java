/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.GradientDrawable;
import android.text.TextUtils;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.GridLayout;
import android.widget.LinearLayout;
import android.widget.PopupWindow;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * -=S=- Touch on Android: number entry with a pad beside the field, as the iPad's `SKNumberPad`
 * (decision 14, "Numbers"): digits, the decimal point, sign change, + − × ÷, parentheses,
 * backspace, clear, the field's unit buttons, π, Cancel and Done, with the field's name, the
 * expression and a live preview of its result.
 *
 * - The field's text opens selected: a digit replaces it, an operator or unit continues it.
 * - Done (or Return) applies, Cancel (or Escape) restores, a tap outside applies (the iOS way).
 * - A hardware keyboard types into it: digits, operators, parentheses, Backspace.
 * - What is applied is the expression in ASCII ("pi", "*", "/"): Blender parses units and
 *   Python expressions itself.
 */
final class SharitNumberPad {

  interface Finish {
    /** `apply`: the expression to commit (ASCII), else null (cancelled). */
    void finished(String apply);
  }

  private static final String PI = "π", MINUS = "−", TIMES = "×", DIVIDE = "÷";

  private static final int COLOR_BACK = 0xF5242428;
  private static final int COLOR_KEY = 0xFF38383E;
  private static final int COLOR_OPERATOR = 0xFF4A4A52;
  private static final int COLOR_FUNCTION = 0xFF2E2E34;
  private static final int COLOR_ACCENT = 0x420A84FF;
  private static final int COLOR_TEXT = 0xFFF2F2F2;
  private static final int COLOR_DIM = 0xFF8E8E96;
  private static final int COLOR_BAD = 0xFFE06060;

  private final Activity activity;
  private final Finish finish;
  private final StringBuilder text;
  /** The field's text is still selected: a digit replaces it. */
  private boolean fresh = true;
  private boolean done = false;
  private final List<String[]> units;
  private final String fieldUnit;

  private PopupWindow window;
  private TextView expression, preview;

  private SharitNumberPad(Activity activity, String value, Finish finish) {
    this.activity = activity;
    this.finish = finish;
    String v = value == null ? "" : value.trim();
    this.fieldUnit = unitSuffix(v);
    this.units = unitsFor(fieldUnit);
    this.text = new StringBuilder(display(v));
  }

  private static SharitNumberPad current;
  /** Blender's own field (`numpad`): its rectangle in window pixels, else null. */
  private int[] rect;

  /** Opens the pad beside `anchor` for a field titled `title` showing `value`. */
  static SharitNumberPad show(Activity activity, View anchor, String title, String value,
                              Finish finish)
  {
    closeQuietly();
    SharitNumberPad pad = new SharitNumberPad(activity, value, finish);
    current = pad;
    pad.open(anchor, title);
    return pad;
  }

  /** Blender's own number field (`numpad\t<x>\t<y>\t<w>\t<h>\t<label>\t<text>`): the pad beside
   * it; Done sends `numpad\t1\t<text>`, Cancel `numpad\t0`. */
  static void showForBlender(Activity activity, String message, SharitTouchUi.Sender sender) {
    String[] f = message.split("\t", -1);
    if (f.length < 7) {
      return;
    }
    closeQuietly();
    SharitNumberPad pad = new SharitNumberPad(activity, f[6], text -> {
      sender.send(text != null ? "numpad\t1\t" + text : "numpad\t0");
    });
    pad.rect = new int[] {Integer.parseInt(f[1].trim()), Integer.parseInt(f[2].trim()),
                          Integer.parseInt(f[3].trim()), Integer.parseInt(f[4].trim())};
    current = pad;
    pad.open(null, f[5]);
  }

  /** Blender ended the edit first (`numpad_close`): the pad goes, nothing is sent. */
  static void closeQuietly() {
    SharitNumberPad pad = current;
    current = null;
    if (pad != null && !pad.done) {
      pad.done = true;
      if (pad.window != null) {
        pad.window.dismiss();
      }
    }
  }

  /* ------------------------------------------------------------------ */
  /* Text. */

  private static final String[] LENGTHS = {"km", "µm", "mm", "cm", "m"};

  /** The field's display unit from its text ("2.5 cm" -> "cm"), "" when it has none. */
  static String unitSuffix(String v) {
    String s = v.trim();
    if (s.endsWith("°")) {
      return "°";
    }
    for (String u : LENGTHS) {
      if (s.endsWith(u) && s.length() > u.length() &&
          !Character.isLetter(s.charAt(s.length() - u.length() - 1)))
      {
        return u;
      }
    }
    if (s.endsWith("%")) {
      return "%";
    }
    return "";
  }

  /** The unit buttons and how many of the field's unit one of each is. */
  private static List<String[]> unitsFor(String unit) {
    List<String[]> out = new ArrayList<>();
    if (unit.equals("°")) {
      out.add(new String[] {"°", "1"});
      out.add(new String[] {"rad", Double.toString(180.0 / Math.PI)});
    }
    else if (!unit.isEmpty() && !unit.equals("%")) {
      double base = lengthFactor(unit);
      for (String u : new String[] {"m", "cm", "mm"}) {
        out.add(new String[] {u, Double.toString(lengthFactor(u) / base)});
      }
    }
    return out;
  }

  private static double lengthFactor(String u) {
    switch (u) {
      case "km":
        return 1000.0;
      case "cm":
        return 0.01;
      case "mm":
        return 0.001;
      case "µm":
        return 1e-6;
      default:
        return 1.0;
    }
  }

  /** Blender's text as the pad shows it. */
  private static String display(String s) {
    return s.replace("*", TIMES).replace("/", DIVIDE).replace("pi", PI).replace(",", ".");
  }

  /** The pad's text as Blender parses it. */
  private static String ascii(String s) {
    return s.replace(TIMES, "*").replace(DIVIDE, "/").replace(MINUS, "-").replace(PI, "pi")
        .replace("µm", "um").replace("°", "deg");
  }

  /* ------------------------------------------------------------------ */
  /* The preview: the expression evaluated in the field's unit. */

  private String src;
  private int pos;

  private Double evaluate(String s) {
    src = s.replace(" ", "");
    pos = 0;
    try {
      double v = sum();
      return pos == src.length() ? v : null;
    }
    catch (RuntimeException e) {
      return null;
    }
  }

  private double sum() {
    double v = product();
    while (pos < src.length()) {
      char c = src.charAt(pos);
      if (c == '+') {
        pos++;
        v += product();
      }
      else if (c == '-' || c == '−') {
        pos++;
        v -= product();
      }
      else {
        break;
      }
    }
    return v;
  }

  private double product() {
    double v = unary();
    while (pos < src.length()) {
      char c = src.charAt(pos);
      if (c == '*' || c == '×') {
        pos++;
        v *= unary();
      }
      else if (c == '/' || c == '÷') {
        pos++;
        v /= unary();
      }
      else if (c == '(' || c == 'π' || Character.isDigit(c) || c == '.') {
        v *= unary(); /* "2π", "2(3)" */
      }
      else {
        break;
      }
    }
    return v;
  }

  private double unary() {
    if (pos < src.length() && (src.charAt(pos) == '-' || src.charAt(pos) == '−')) {
      pos++;
      return -unary();
    }
    if (pos < src.length() && src.charAt(pos) == '+') {
      pos++;
      return unary();
    }
    return withUnit(atom());
  }

  private double atom() {
    if (pos >= src.length()) {
      throw new RuntimeException("end");
    }
    char c = src.charAt(pos);
    if (c == '(') {
      pos++;
      double v = sum();
      if (pos < src.length() && src.charAt(pos) == ')') {
        pos++;
      }
      return v;
    }
    if (c == 'π') {
      pos++;
      return Math.PI;
    }
    int start = pos;
    while (pos < src.length() && (Character.isDigit(src.charAt(pos)) || src.charAt(pos) == '.'))
    {
      pos++;
    }
    if (start == pos) {
      throw new RuntimeException("number");
    }
    return Double.parseDouble(src.substring(start, pos));
  }

  private double withUnit(double v) {
    String[] best = null;
    for (String[] u : allUnits()) {
      if (src.startsWith(u[0], pos) && (best == null || u[0].length() > best[0].length())) {
        best = u;
      }
    }
    if (best != null) {
      pos += best[0].length();
      return v * Double.parseDouble(best[1]);
    }
    return v;
  }

  private List<String[]> allUnits() {
    List<String[]> all = new ArrayList<>(units);
    if (fieldUnit.equals("%")) {
      all.add(new String[] {"%", "1"});
    }
    else if (!fieldUnit.isEmpty() && !fieldUnit.equals("°")) {
      double base = lengthFactor(fieldUnit);
      for (String u : LENGTHS) {
        all.add(new String[] {u, Double.toString(lengthFactor(u) / base)});
      }
    }
    return all;
  }

  private static String format(double v) {
    if (v == Math.rint(v) && Math.abs(v) < 1e15) {
      return String.format(Locale.ROOT, "%d", (long) v);
    }
    String s = String.format(Locale.ROOT, "%.6f", v);
    s = s.replaceAll("0+$", "");
    return s.endsWith(".") ? s.substring(0, s.length() - 1) : s;
  }

  /* ------------------------------------------------------------------ */
  /* Keys. */

  private void input(String key) {
    switch (key) {
      case "clear":
        text.setLength(0);
        break;
      case "backspace":
        if (fresh) {
          text.setLength(0);
        }
        else if (text.length() > 0) {
          int cut = 1;
          for (String[] u : units) {
            if (text.toString().endsWith(u[0])) {
              cut = u[0].length();
            }
          }
          text.setLength(Math.max(0, text.length() - cut));
        }
        break;
      case "negate": {
        String s = text.toString().trim();
        if (s.startsWith(MINUS + "(") && s.endsWith(")")) {
          s = s.substring(2, s.length() - 1);
        }
        else if (s.startsWith(MINUS) || s.startsWith("-")) {
          s = s.substring(1);
        }
        else if (!s.isEmpty()) {
          boolean plain = evaluateIsAtom(s);
          s = plain ? MINUS + s : MINUS + "(" + s + ")";
        }
        text.setLength(0);
        text.append(s);
        break;
      }
      case "cancel":
        close(false);
        return;
      case "done":
        close(true);
        return;
      default: {
        boolean digit = key.length() == 1 && (Character.isDigit(key.charAt(0)) || key.equals("."));
        if (fresh && (digit || key.equals(PI) || key.equals("("))) {
          text.setLength(0);
        }
        text.append(key);
        break;
      }
    }
    fresh = false;
    refresh();
  }

  private boolean evaluateIsAtom(String s) {
    for (int i = 0; i < s.length(); i++) {
      char c = s.charAt(i);
      if ("+−-×÷*/() ".indexOf(c) >= 0) {
        return false;
      }
    }
    return true;
  }

  private void refresh() {
    String s = text.toString();
    expression.setText(s.isEmpty() ? " " : s);
    expression.setBackground(fresh ? selection() : null);
    Double v = s.isEmpty() ? null : evaluate(s);
    if (s.isEmpty()) {
      preview.setText(" ");
    }
    else if (v == null || v.isNaN() || v.isInfinite()) {
      preview.setTextColor(COLOR_BAD);
      preview.setText("—");
    }
    else {
      preview.setTextColor(COLOR_DIM);
      String unit = fieldUnit.isEmpty() ? "" : (fieldUnit.equals("°") || fieldUnit.equals("%") ?
                                                    fieldUnit : " " + fieldUnit);
      preview.setText("= " + format(v) + unit);
    }
  }

  private GradientDrawable selection() {
    GradientDrawable d = new GradientDrawable();
    d.setColor(0x664772B3);
    d.setCornerRadius(dp(4));
    return d;
  }

  private void close(boolean apply) {
    if (done) {
      return;
    }
    done = true;
    if (current == this) {
      current = null;
    }
    String s = text.toString().trim();
    if (window != null) {
      window.dismiss();
    }
    finish.finished(apply && !s.isEmpty() ? ascii(s) : null);
  }

  /* ------------------------------------------------------------------ */
  /* Views. */

  private void open(View anchor, String title) {
    LinearLayout box = new LinearLayout(activity);
    box.setOrientation(LinearLayout.VERTICAL);
    int pad = dp(10);
    box.setPadding(pad, pad, pad, pad);
    GradientDrawable back = new GradientDrawable();
    back.setColor(COLOR_BACK);
    back.setCornerRadius(dp(14));
    back.setStroke(dp(1), 0x22FFFFFF);
    box.setBackground(back);
    box.setElevation(dp(12));

    TextView name = new TextView(activity);
    name.setText(title == null || title.isEmpty() ? "Value" : title);
    name.setTextColor(COLOR_DIM);
    name.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
    name.setSingleLine(true);
    name.setEllipsize(TextUtils.TruncateAt.END);
    box.addView(name);

    expression = new TextView(activity);
    expression.setTextColor(COLOR_TEXT);
    expression.setTextSize(TypedValue.COMPLEX_UNIT_SP, 24);
    expression.setGravity(Gravity.END);
    expression.setSingleLine(true);
    expression.setEllipsize(TextUtils.TruncateAt.START);
    expression.setPadding(dp(4), dp(2), dp(4), dp(2));
    LinearLayout.LayoutParams elp = new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
    elp.topMargin = dp(4);
    box.addView(expression, elp);

    preview = new TextView(activity);
    preview.setTextColor(COLOR_DIM);
    preview.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
    preview.setGravity(Gravity.END);
    preview.setSingleLine(true);
    preview.setPadding(dp(4), 0, dp(4), dp(6));
    box.addView(preview, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                                                       ViewGroup.LayoutParams.WRAP_CONTENT));

    final int columns = 4;
    final int keyW = dp(62), keyH = dp(46), gap = dp(6);

    /* Units and π. */
    LinearLayout unitRow = new LinearLayout(activity);
    unitRow.setOrientation(LinearLayout.HORIZONTAL);
    List<String> extras = new ArrayList<>();
    for (String[] u : units) {
      extras.add(u[0]);
    }
    extras.add(PI);
    int extraW = (columns * keyW + (columns - 1) * gap - (extras.size() - 1) * gap) /
                 extras.size();
    for (int i = 0; i < extras.size(); i++) {
      String k = extras.get(i);
      LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(extraW, dp(38));
      lp.leftMargin = i == 0 ? 0 : gap;
      unitRow.addView(key(k, k, COLOR_FUNCTION, 15), lp);
    }
    LinearLayout.LayoutParams ulp = new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
    ulp.bottomMargin = gap;
    box.addView(unitRow, ulp);

    String[][] keys = {
        {"C", "clear", "f"},     {"(", "(", "o"},       {")", ")", "o"},  {DIVIDE, DIVIDE, "o"},
        {"7", "7", "d"},         {"8", "8", "d"},       {"9", "9", "d"},  {TIMES, TIMES, "o"},
        {"4", "4", "d"},         {"5", "5", "d"},       {"6", "6", "d"},  {MINUS, MINUS, "o"},
        {"1", "1", "d"},         {"2", "2", "d"},       {"3", "3", "d"},  {"+", "+", "o"},
        {"±", "negate", "f"},    {"0", "0", "d"},       {".", ".", "d"},  {"⌫", "backspace", "f"},
    };
    GridLayout grid = new GridLayout(activity);
    grid.setColumnCount(columns);
    for (int i = 0; i < keys.length; i++) {
      String[] k = keys[i];
      int color = k[2].equals("d") ? COLOR_KEY :
                  (k[2].equals("o") ? COLOR_OPERATOR : COLOR_FUNCTION);
      GridLayout.LayoutParams lp = new GridLayout.LayoutParams();
      lp.width = keyW;
      lp.height = keyH;
      lp.leftMargin = (i % columns) == 0 ? 0 : gap;
      lp.topMargin = i < columns ? 0 : gap;
      grid.addView(key(k[0], k[1], color, 20), lp);
    }
    box.addView(grid);

    LinearLayout actions = new LinearLayout(activity);
    actions.setOrientation(LinearLayout.HORIZONTAL);
    int half = (columns * keyW + (columns - 1) * gap - gap) / 2;
    LinearLayout.LayoutParams clp = new LinearLayout.LayoutParams(half, keyH);
    actions.addView(key("Cancel", "cancel", COLOR_FUNCTION, 16), clp);
    LinearLayout.LayoutParams dlp = new LinearLayout.LayoutParams(half, keyH);
    dlp.leftMargin = gap;
    actions.addView(key("Done", "done", COLOR_ACCENT, 16), dlp);
    LinearLayout.LayoutParams alp = new LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
    alp.topMargin = gap;
    box.addView(actions, alp);

    /* A hardware keyboard types into the pad. */
    box.setFocusable(true);
    box.setFocusableInTouchMode(true);
    box.setOnKeyListener((v, code, e) -> {
      if (e.getAction() != KeyEvent.ACTION_DOWN) {
        return code != KeyEvent.KEYCODE_BACK;
      }
      return hardwareKey(code, e);
    });

    refresh();
    box.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED);
    int w = box.getMeasuredWidth(), h = box.getMeasuredHeight();

    window = new PopupWindow(box, w, h, true);
    window.setBackgroundDrawable(new ColorDrawable(0x00000000));
    window.setOutsideTouchable(true);
    window.setElevation(dp(12));
    /* A tap outside (or Back) applies, as on the iPad. */
    window.setOnDismissListener(() -> close(true));

    View root = activity.getWindow().getDecorView();
    int[] at = new int[2];
    int sw = root.getWidth(), sh = root.getHeight();
    int x, y;
    if (anchor != null || rect != null) {
      int aw, ah;
      if (anchor != null) {
        anchor.getLocationOnScreen(at);
        aw = anchor.getWidth();
        ah = anchor.getHeight();
      }
      else {
        root.getLocationOnScreen(at);
        at[0] += rect[0];
        at[1] += rect[1];
        aw = rect[2];
        ah = rect[3];
      }
      /* Beside the field: to its left when there is room (the panels sit on the right). */
      x = at[0] - w - dp(8);
      if (x < dp(8)) {
        x = Math.min(sw - w - dp(8), at[0] + aw + dp(8));
      }
      if (x < dp(8)) {
        x = Math.max(dp(8), (sw - w) / 2);
      }
      y = at[1] + ah / 2 - h / 2;
    }
    else {
      x = (sw - w) / 2;
      y = (sh - h) / 2;
    }
    y = Math.max(dp(8), Math.min(y, sh - h - dp(8)));
    window.showAtLocation(root, Gravity.LEFT | Gravity.TOP, x, y);
    box.requestFocus();
  }

  private boolean hardwareKey(int code, KeyEvent e) {
    if (code >= KeyEvent.KEYCODE_0 && code <= KeyEvent.KEYCODE_9 && !e.isShiftPressed()) {
      input(Integer.toString(code - KeyEvent.KEYCODE_0));
      return true;
    }
    if (code >= KeyEvent.KEYCODE_NUMPAD_0 && code <= KeyEvent.KEYCODE_NUMPAD_9) {
      input(Integer.toString(code - KeyEvent.KEYCODE_NUMPAD_0));
      return true;
    }
    switch (code) {
      case KeyEvent.KEYCODE_PERIOD:
      case KeyEvent.KEYCODE_COMMA:
      case KeyEvent.KEYCODE_NUMPAD_DOT:
        input(".");
        return true;
      case KeyEvent.KEYCODE_PLUS:
      case KeyEvent.KEYCODE_NUMPAD_ADD:
        input("+");
        return true;
      case KeyEvent.KEYCODE_MINUS:
      case KeyEvent.KEYCODE_NUMPAD_SUBTRACT:
        input(MINUS);
        return true;
      case KeyEvent.KEYCODE_STAR:
      case KeyEvent.KEYCODE_NUMPAD_MULTIPLY:
        input(TIMES);
        return true;
      case KeyEvent.KEYCODE_SLASH:
      case KeyEvent.KEYCODE_NUMPAD_DIVIDE:
        input(DIVIDE);
        return true;
      case KeyEvent.KEYCODE_NUMPAD_LEFT_PAREN:
        input("(");
        return true;
      case KeyEvent.KEYCODE_NUMPAD_RIGHT_PAREN:
        input(")");
        return true;
      case KeyEvent.KEYCODE_DEL:
        input("backspace");
        return true;
      case KeyEvent.KEYCODE_ENTER:
      case KeyEvent.KEYCODE_NUMPAD_ENTER:
        input("done");
        return true;
      case KeyEvent.KEYCODE_ESCAPE:
        input("cancel");
        return true;
    }
    if (e.isShiftPressed()) {
      if (code == KeyEvent.KEYCODE_9) {
        input("(");
        return true;
      }
      if (code == KeyEvent.KEYCODE_0) {
        input(")");
        return true;
      }
      if (code == KeyEvent.KEYCODE_8) {
        input(TIMES);
        return true;
      }
      if (code == KeyEvent.KEYCODE_EQUALS) {
        input("+");
        return true;
      }
    }
    return false;
  }

  private TextView key(String label, final String input, int color, int sp) {
    TextView k = new TextView(activity);
    k.setText(label);
    k.setTextColor(COLOR_TEXT);
    k.setTextSize(TypedValue.COMPLEX_UNIT_SP, sp);
    k.setGravity(Gravity.CENTER);
    if (input.equals("done")) {
      k.setTypeface(Typeface.DEFAULT_BOLD);
    }
    GradientDrawable d = new GradientDrawable();
    d.setColor(color);
    d.setCornerRadius(dp(10));
    k.setBackground(d);
    k.setOnClickListener(v -> {
      v.performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP);
      input(input);
    });
    return k;
  }

  private int dp(float value) {
    return Math.round(TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP, value, activity.getResources().getDisplayMetrics()));
  }
}
