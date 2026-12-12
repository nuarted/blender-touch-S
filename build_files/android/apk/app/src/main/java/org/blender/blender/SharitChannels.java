/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.PorterDuff;
import android.graphics.PorterDuffColorFilter;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Handler;
import android.os.Looper;
import android.text.Editable;
import android.text.TextUtils;
import android.text.TextWatcher;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputMethodManager;
import android.widget.EditText;
import android.widget.TextView;
import android.widget.FrameLayout;
import android.widget.PopupWindow;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * The animation editors' channels as a native list in Touch (the iPad's A1b,
 * `sharit_action_editor.mm`), from `sharit_android_channels.cc`: a column over Blender's channels
 * region, one row a channel at Blender's own place for it, with its triangle, colour, name and
 * toggles; the filter field along the region's top. A drag scrolls the list, a tap on a toggle runs
 * Blender's button for it, a tap on a row is Blender's click there, a second tap renames it, a hold
 * opens its menu.
 *
 * `chan\t<slot>\t1\t<x>\t<y>\t<w>\t<h>\t<band px>\t<scale %>\t<filter>` and its rows
 * `R\t<index>\t<top px>\t<height px>\t<indent px>\t<flags>\t<name>\t<colour>\t<band>\t<toggles>`.
 */
final class SharitChannels {

  private final Activity activity;
  private final SharitTouchUi.Sender sender;
  private final Slot[] slots = new Slot[2];
  private final Map<String, Bitmap> bitmaps = new HashMap<>();

  private static final int SETTING_EXPAND = 3;
  private static final int COLOR_ON = 0xFF4772B3;

  SharitChannels(Activity activity, SharitTouchUi.Sender sender) {
    this.activity = activity;
    this.sender = sender;
  }

  private float dp(float v) {
    return TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v,
                                     activity.getResources().getDisplayMetrics());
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

  void handle(String message) {
    String[] lines = message.split("\n");
    String[] f = lines[0].split("\t", -1);
    if (f.length < 3) {
      return;
    }
    int i = f[1].equals("m") ? 0 : 1;
    if (!f[2].equals("1") || f.length < 10) {
      if (slots[i] != null) {
        slots[i].hide();
      }
      return;
    }
    if (slots[i] == null) {
      slots[i] = new Slot(f[1]);
    }
    slots[i].set(f, lines);
  }

  private static final class Toggle {
    char side;
    int setting;
    boolean on;
    String icon;
  }

  private static final class Row {
    int index, top, height, indent;
    boolean expandable, expanded, selected, renaming, dim;
    String name;
    int color = 0, band = 0;
    boolean hasColor, hasBand;
    final List<Toggle> left = new ArrayList<>(), right = new ArrayList<>();
  }

  private final class Slot {
    final String id;
    final PopupWindow window;
    final FrameLayout root;
    final ListView list;
    final EditText filter, rename;
    /** -=S=- 1.04: the search's Invert, beside the field. */
    final TextView invert;
    int x, y, w, h, bandPx;
    /** Blender's UI scale (UI_SCALE_FAC), for its icon width. */
    float scale = 1f;
    String renamingName = null;
    int renamingIndex = -1;

    Slot(String id) {
      this.id = id;
      root = new FrameLayout(activity);
      /* (Takes the focus a field gives up, so it never falls to the other field.) */
      root.setFocusableInTouchMode(true);
      list = new ListView(activity, this);
      root.addView(list, new FrameLayout.LayoutParams(-1, -1));
      filter = new EditText(activity);
      filter.setSingleLine(true);
      filter.setHint("Search");
      filter.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
      filter.setTextColor(0xFFF2F2F2);
      filter.setHintTextColor(0x80EBEBF5);
      filter.setPadding(Math.round(dp(10)), 0, Math.round(dp(10)), 0);
      filter.setIncludeFontPadding(false);
      filter.setMinHeight(0);
      filter.setMinimumHeight(0);
      filter.setGravity(Gravity.CENTER_VERTICAL);
      GradientDrawable g = new GradientDrawable();
      g.setColor(0xFF1C1C1E);
      g.setCornerRadius(dp(8));
      filter.setBackground(g);
      filter.setImeOptions(EditorInfo.IME_ACTION_DONE);
      filter.addTextChangedListener(new TextWatcher() {
        @Override
        public void beforeTextChanged(CharSequence s, int a, int b, int c) {}

        @Override
        public void onTextChanged(CharSequence s, int a, int b, int c) {}

        @Override
        public void afterTextChanged(Editable s) {
          if (filter.hasFocus()) {
            send("filter\t" + s.toString().replace('\t', ' '));
          }
        }
      });
      filter.setOnTouchListener((v, e) -> {
        if (e.getActionMasked() == MotionEvent.ACTION_DOWN) {
          focusable(true);
          filter.postDelayed(() -> {
            filter.requestFocus();
            keyboard(filter, true);
          }, 120);
        }
        return false;
      });
      filter.setOnEditorActionListener((v, action, e) -> {
        keyboard(filter, false);
        root.requestFocus();
        focusable(false);
        return true;
      });
      root.addView(filter);
      invert = new TextView(activity);
      invert.setText("\u21C4");
      invert.setGravity(Gravity.CENTER);
      invert.setTextColor(0xFFF2F2F2);
      invert.setContentDescription("Invert");
      invert.setOnClickListener(v -> send("invert"));
      root.addView(invert);
      rename = new EditText(activity);
      rename.setSingleLine(true);
      rename.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
      rename.setTextColor(0xFFFFFFFF);
      rename.setPadding(Math.round(dp(6)), 0, Math.round(dp(6)), 0);
      rename.setIncludeFontPadding(false);
      rename.setMinHeight(0);
      rename.setMinimumHeight(0);
      rename.setGravity(Gravity.CENTER_VERTICAL);
      GradientDrawable rg = new GradientDrawable();
      rg.setColor(0xFF2C2C2E);
      rg.setStroke(Math.round(dp(1)), COLOR_ON);
      rg.setCornerRadius(dp(4));
      rename.setBackground(rg);
      rename.setSelectAllOnFocus(true);
      rename.setImeOptions(EditorInfo.IME_ACTION_DONE);
      rename.setVisibility(View.GONE);
      rename.setOnEditorActionListener((v, action, e) -> {
        if (renamingIndex >= 0) {
          send("rename\t" + renamingIndex + "\t" + renamingName + "\t" +
               rename.getText().toString().replace('\t', ' '));
        }
        endRename();
        return true;
      });
      rename.setOnFocusChangeListener((v, has) -> {
        if (!has && renamingIndex >= 0) {
          send("renamecancel");
          endRename();
        }
      });
      root.addView(rename);
      window = new PopupWindow(root, 1, 1, false);
      window.setTouchable(true);
      window.setClippingEnabled(false);
      window.setInputMethodMode(PopupWindow.INPUT_METHOD_NEEDED);
    }

    void send(String rest) {
      sender.send("chan\t" + id + "\t" + rest);
    }

    void focusable(boolean on) {
      if (window.isFocusable() != on) {
        window.setFocusable(on);
        window.update();
      }
    }

    void keyboard(View v, boolean show) {
      InputMethodManager imm =
          (InputMethodManager) activity.getSystemService(Context.INPUT_METHOD_SERVICE);
      if (imm == null) {
        return;
      }
      if (show) {
        imm.showSoftInput(v, InputMethodManager.SHOW_IMPLICIT);
      }
      else {
        imm.hideSoftInputFromWindow(v.getWindowToken(), 0);
      }
    }

    void endRename() {
      int was = renamingIndex;
      renamingIndex = -1;
      renamingName = null;
      if (was >= 0) {
        keyboard(rename, false);
        root.requestFocus();
        rename.setVisibility(View.GONE);
        focusable(false);
        /* (Focus back in Blender's own view, a text input to the system, would keep the keyboard
         * up: closed on that window too once the focus has moved.) */
        View decor = activity.getWindow().getDecorView();
        decor.postDelayed(() -> {
          InputMethodManager imm =
              (InputMethodManager) activity.getSystemService(Context.INPUT_METHOD_SERVICE);
          if (imm != null && renamingIndex < 0 && !filter.hasFocus()) {
            imm.hideSoftInputFromWindow(decor.getWindowToken(), 0);
          }
        }, 150);
      }
    }

    /** The last list Blender said (the rows' places after a drag Blender's view did not follow). */
    String[] lastF, lastLines;

    void set(String[] f, String[] lines) {
      lastF = f;
      lastLines = lines;
      int nx = Integer.parseInt(f[3]), ny = Integer.parseInt(f[4]);
      int nw = Integer.parseInt(f[5]), nh = Integer.parseInt(f[6]);
      bandPx = Integer.parseInt(f[7]);
      scale = Integer.parseInt(f[8]) / 100f;
      if (!filter.hasFocus() && !filter.getText().toString().equals(f[9])) {
        filter.setText(f[9]);
      }
      int pad = Math.round(dp(3));
      int inv = Math.max(bandPx - 2 * pad, 1);
      FrameLayout.LayoutParams fp = new FrameLayout.LayoutParams(
          Math.max(nw - 3 * pad - inv, 1), Math.max(bandPx - 2 * pad, 1));
      fp.leftMargin = pad;
      fp.topMargin = pad;
      filter.setLayoutParams(fp);
      FrameLayout.LayoutParams ip = new FrameLayout.LayoutParams(inv, inv);
      ip.leftMargin = nw - pad - inv;
      ip.topMargin = pad;
      invert.setLayoutParams(ip);
      boolean inverted = f.length > 10 && f[10].equals("1");
      GradientDrawable ig = new GradientDrawable();
      ig.setColor(inverted ? 0x420A84FF : 0xFF1C1C1E);
      ig.setCornerRadius(dp(8));
      invert.setBackground(ig);
      invert.setTextColor(inverted ? 0xFFFFB02B : 0xFFF2F2F2);
      invert.setTextSize(TypedValue.COMPLEX_UNIT_PX, Math.max(bandPx * 0.5f, dp(9)));
      invert.setVisibility(bandPx > 0 ? View.VISIBLE : View.GONE);
      /* (No search field over a list without one: the Movie Clip editor's tracks.) */
      filter.setVisibility(bandPx > 0 ? View.VISIBLE : View.GONE);
      filter.setTextSize(TypedValue.COMPLEX_UNIT_PX, Math.max(bandPx * 0.5f, dp(9)));
      List<Row> rows = new ArrayList<>();
      Row renaming = null;
      for (int i = 1; i < lines.length; i++) {
        String[] p = lines[i].split("\t", -1);
        if (p.length < 10 || !p[0].equals("R")) {
          continue;
        }
        Row r = new Row();
        r.index = Integer.parseInt(p[1]);
        r.top = Integer.parseInt(p[2]);
        r.height = Integer.parseInt(p[3]);
        r.indent = Integer.parseInt(p[4]);
        r.expandable = p[5].contains("e");
        r.expanded = p[5].contains("E");
        r.selected = p[5].contains("s");
        r.renaming = p[5].contains("r");
        r.dim = p[5].contains("d");
        r.name = p[6];
        if (!p[7].equals("-")) {
          r.hasColor = true;
          r.color = 0xFF000000 | Integer.parseInt(p[7], 16);
        }
        if (!p[8].equals("-")) {
          r.hasBand = true;
          r.band = (int) Long.parseLong(p[8], 16);
        }
        if (!p[9].isEmpty()) {
          for (String t : p[9].split(",")) {
            String[] q = t.split(":", 4);
            if (q.length < 4) {
              continue;
            }
            Toggle tg = new Toggle();
            tg.side = q[0].charAt(0);
            tg.setting = Integer.parseInt(q[1]);
            tg.on = q[2].equals("1");
            tg.icon = q[3];
            (tg.side == 'L' ? r.left : r.right).add(tg);
          }
        }
        rows.add(r);
        if (r.renaming) {
          renaming = r;
        }
      }
      list.rows = rows;
      list.invalidate();
      /* Blender's rename of a row (`anim.channels_rename`): a native field over its name. */
      if (renaming != null && renamingIndex != renaming.index) {
        renamingIndex = renaming.index;
        renamingName = renaming.name;
        float nameX = list.nameX(renaming);
        FrameLayout.LayoutParams rp = new FrameLayout.LayoutParams(
            Math.max(Math.round(list.nameEnd(renaming) - nameX), Math.round(dp(80))),
            Math.max(renaming.height, Math.round(dp(28))));
        rp.leftMargin = Math.round(nameX);
        rp.topMargin = renaming.top + (renaming.height - rp.height) / 2;
        rename.setLayoutParams(rp);
        rename.setText(renaming.name);
        rename.setVisibility(View.VISIBLE);
        focusable(true);
        rename.postDelayed(() -> {
          rename.requestFocus();
          rename.selectAll();
          keyboard(rename, true);
        }, 120);
      }
      else if (renaming == null && renamingIndex >= 0) {
        endRename();
      }
      View anchor = activity.getWindow().getDecorView();
      if (!window.isShowing()) {
        if (anchor.getWindowToken() == null) {
          return;
        }
        window.setWidth(nw);
        window.setHeight(nh);
        window.showAtLocation(anchor, Gravity.LEFT | Gravity.TOP, nx, ny);
      }
      else if (nx != x || ny != y || nw != w || nh != h) {
        window.update(nx, ny, nw, nh);
      }
      x = nx;
      y = ny;
      w = nw;
      h = nh;
    }

    void hide() {
      endRename();
      if (window.isShowing()) {
        window.dismiss();
      }
    }
  }

  /** The column: the rows at Blender's places, drawn natively. */
  private final class ListView extends View {
    final Slot slot;
    List<Row> rows = new ArrayList<>();
    final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    final Paint text = new Paint(Paint.ANTI_ALIAS_FLAG);
    final Paint iconPaint = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
    final RectF r = new RectF();
    final Path path = new Path();
    final Handler handler = new Handler(Looper.getMainLooper());
    final int slop;
    float downX, downY, lastY;
    boolean moved, held;
    int tapIndex = -1;
    long tapTime;

    ListView(Context c, Slot slot) {
      super(c);
      this.slot = slot;
      text.setTextSize(dp(13));
      text.setColor(0xFFE5E5EA);
      iconPaint.setColorFilter(new PorterDuffColorFilter(0xFFF2F2F2, PorterDuff.Mode.SRC_IN));
      slop = ViewConfiguration.get(c).getScaledTouchSlop();
    }

    /** A toggle's width: Blender's own (ICON_WIDTH, a UI unit), as its list places them. */
    final float toggleW() {
      return Math.max(20f * slot.scale, dp(16));
    }

    float triangleX(Row row) {
      return dp(6) + row.indent;
    }

    float leftTogglesX(Row row) {
      return triangleX(row) + toggleW() + (row.hasBand ? dp(5) : 0);
    }

    float nameX(Row row) {
      return leftTogglesX(row) + row.left.size() * toggleW() + dp(2);
    }

    float nameEnd(Row row) {
      return getWidth() - row.right.size() * toggleW() - dp(4);
    }

    Row rowAt(float y) {
      for (Row row : rows) {
        if (y >= row.top && y < row.top + row.height) {
          return row;
        }
      }
      return null;
    }

    @Override
    protected void onDraw(Canvas c) {
      int band = slot.bandPx;
      c.save();
      c.clipRect(0, band, getWidth(), getHeight());
      for (Row row : rows) {
        float top = row.top, bottom = row.top + row.height;
        if (row.selected) {
          paint.setColor(0x594772B3);
          c.drawRect(0, top, getWidth(), bottom, paint);
        }
        else if (row.expandable) {
          paint.setColor(0x14FFFFFF);
          c.drawRect(0, top, getWidth(), bottom, paint);
        }
        if (row.hasColor) {
          paint.setColor(row.color);
          c.drawRect(0, top + dp(1), dp(4), bottom - dp(1), paint);
        }
        float mid = (top + bottom) / 2;
        if (row.expandable) {
          /* The triangle: right (folded) or down (open). */
          float tx = triangleX(row) + toggleW() / 2, s = dp(4.5f);
          path.reset();
          if (row.expanded) {
            path.moveTo(tx - s, mid - s * 0.6f);
            path.lineTo(tx + s, mid - s * 0.6f);
            path.lineTo(tx, mid + s * 0.8f);
          }
          else {
            path.moveTo(tx - s * 0.6f, mid - s);
            path.lineTo(tx - s * 0.6f, mid + s);
            path.lineTo(tx + s * 0.8f, mid);
          }
          path.close();
          paint.setColor(0xFFD1D1D6);
          c.drawPath(path, paint);
        }
        if (row.hasBand) {
          paint.setColor(row.band);
          float bx = triangleX(row) + toggleW();
          c.drawRect(bx, top + dp(2), bx + dp(4), bottom - dp(2), paint);
        }
        float lx = leftTogglesX(row);
        for (Toggle t : row.left) {
          drawToggle(c, t, lx, top, bottom);
          lx += toggleW();
        }
        float rx = getWidth();
        for (Toggle t : row.right) {
          rx -= toggleW();
          if (t.side == 'R') {
            drawToggle(c, t, rx, top, bottom);
          }
        }
        if (!row.renaming) {
          text.setTypeface(row.selected ? Typeface.DEFAULT_BOLD : Typeface.DEFAULT);
          text.setColor(row.selected ? 0xFFFFFFFF : row.dim ? 0xFF8E8E93 : 0xFFD1D1D6);
          float nx = nameX(row), avail = nameEnd(row) - nx;
          if (avail > dp(8)) {
            CharSequence s = TextUtils.ellipsize(row.name, new android.text.TextPaint(text),
                                                 avail, TextUtils.TruncateAt.END);
            Paint.FontMetrics fm = text.getFontMetrics();
            c.drawText(s.toString(), nx, mid - (fm.ascent + fm.descent) / 2, text);
          }
        }
      }
      c.restore();
    }

    void drawToggle(Canvas c, Toggle t, float x, float top, float bottom) {
      Bitmap b = bitmap(t.icon);
      if (b == null) {
        return;
      }
      float size = Math.min(dp(18), bottom - top - dp(2));
      float cx = x + toggleW() / 2, cy = (top + bottom) / 2;
      r.set(cx - size / 2, cy - size / 2, cx + size / 2, cy + size / 2);
      iconPaint.setAlpha(t.on ? 255 : 200);
      c.drawBitmap(b, null, r, iconPaint);
    }

    final Runnable hold = new Runnable() {
      @Override
      public void run() {
        if (moved) {
          return;
        }
        held = true;
        Row row = rowAt(downY);
        if (row != null) {
          slot.send("menu\t" + Math.round(downX) + "\t" + Math.round(downY));
        }
      }
    };

    /** A tap on a row: its toggle, its triangle, or Blender's click (a second tap: rename). */
    void tap(float x, float y) {
      Row row = rowAt(y);
      if (row == null) {
        slot.send("click\t" + Math.round(x) + "\t" + Math.round(y) + "\t0");
        return;
      }
      float rx = getWidth();
      for (Toggle t : row.right) {
        if (x >= rx - toggleW() && x < rx) {
          if (t.side == 'R') {
            slot.send("set\t" + row.index + "\t" + t.setting);
          }
          return;
        }
        rx -= toggleW();
      }
      float lx = leftTogglesX(row);
      for (Toggle t : row.left) {
        if (x >= lx && x < lx + toggleW()) {
          slot.send("set\t" + row.index + "\t" + t.setting);
          return;
        }
        lx += toggleW();
      }
      if (row.expandable && x >= triangleX(row) && x < triangleX(row) + toggleW()) {
        slot.send("set\t" + row.index + "\t" + SETTING_EXPAND);
        return;
      }
      long now = System.currentTimeMillis();
      if (row.index == tapIndex && now - tapTime < 350) {
        tapIndex = -1;
        slot.send("name\t" + Math.round(x) + "\t" + Math.round(y));
        return;
      }
      tapIndex = row.index;
      tapTime = now;
      slot.send("click\t" + Math.round(x) + "\t" + Math.round(y) + "\t0");
    }

    @Override
    public boolean onTouchEvent(MotionEvent e) {
      float x = e.getX(), y = e.getY();
      switch (e.getActionMasked()) {
        case MotionEvent.ACTION_DOWN:
          if (y < slot.bandPx) {
            return false;
          }
          downX = x;
          downY = y;
          lastY = y;
          moved = false;
          held = false;
          handler.postDelayed(hold, ViewConfiguration.getLongPressTimeout());
          return true;
        case MotionEvent.ACTION_MOVE:
          if (held) {
            return true;
          }
          if (!moved && Math.abs(y - downY) < slop && Math.abs(x - downX) < slop) {
            return true;
          }
          if (!moved) {
            moved = true;
            handler.removeCallbacks(hold);
          }
          int dy = Math.round(y - lastY);
          if (dy != 0) {
            lastY += dy;
            /* (The list follows Blender's view when it answers.) */
            for (Row row : rows) {
              row.top += dy;
            }
            invalidate();
            slot.send("scroll\t" + dy);
          }
          return true;
        case MotionEvent.ACTION_UP:
          handler.removeCallbacks(hold);
          if (!held && !moved) {
            tap(x, y);
          }
          else if (moved && slot.lastF != null) {
            /* The rows where Blender has them (a list that fits does not scroll); its next word,
             * if it scrolled, places them again. */
            slot.set(slot.lastF, slot.lastLines);
          }
          return true;
        case MotionEvent.ACTION_CANCEL:
          handler.removeCallbacks(hold);
          return true;
        default:
          return true;
      }
    }
  }
}
