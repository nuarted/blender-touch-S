/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Handler;
import android.os.Looper;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.widget.PopupWindow;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.List;

/**
 * The native frame strip of a canvas in Touch (the iPad's `sharit_frame_strip.mm`), from
 * `sharit_android_strip.cc`: along the bottom of the Image Editor's and the Movie Clip editor's
 * region the scene's range (the cached frames, tracking and mask marks, the current frame); along
 * the bottom of the animation editors' region a time ruler (the view's frames, Blender's markers,
 * the current frame). A touch scrubs; on the ruler a touch on a marker is Blender's on it: a tap
 * selects it, a drag moves it, a second tap names it, a long press opens the marker menu.
 *
 * `strip\t<slot>\t<shown>\t<x>\t<y>\t<w>\t<h>\t<sfra>\t<efra>\t<cfra>\t<from>\t<to>\t<seconds>\t
 * <fps>\t<locked>\t<has menu>\t<ranges>\t<markers>`; the slot is the main editor's ("m") or the
 * drawer's ("d").
 */
final class SharitStrip {

  private final Activity activity;
  private final SharitTouchUi.Sender sender;
  private final Slot[] slots = new Slot[2];

  SharitStrip(Activity activity, SharitTouchUi.Sender sender) {
    this.activity = activity;
    this.sender = sender;
  }

  private float dp(float v) {
    return TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v,
                                     activity.getResources().getDisplayMetrics());
  }

  /** The Clip view's status line (the iPad's `SHCanvasStatus`): one line in a capsule along the
   * canvas's top, the tracking job's message or "Locked".
   * `cstat\t<slot>\t<shown>\t<x>\t<y>\t<w>\t<text>`. */
  private final PopupWindow[] stats = new PopupWindow[2];

  void status(String message) {
    String[] f = message.split("\t", -1);
    if (f.length < 3) {
      return;
    }
    int i = f[1].equals("m") ? 0 : 1;
    if (!f[2].equals("1") || f.length < 7) {
      if (stats[i] != null && stats[i].isShowing()) {
        stats[i].dismiss();
      }
      return;
    }
    if (stats[i] == null) {
      TextView label = new TextView(activity);
      label.setTextColor(0xFFFFFFFF);
      label.setTextSize(TypedValue.COMPLEX_UNIT_DIP, 13);
      label.setTypeface(Typeface.DEFAULT);
      label.setSingleLine(true);
      label.setEllipsize(android.text.TextUtils.TruncateAt.END);
      label.setIncludeFontPadding(false);
      label.setPadding(Math.round(dp(16)), Math.round(dp(8)), Math.round(dp(16)),
                       Math.round(dp(8)));
      GradientDrawable bg = new GradientDrawable();
      bg.setColor(0xD92C2C2E);
      bg.setCornerRadius(dp(100));
      bg.setStroke(Math.max(1, Math.round(dp(0.5f))), 0x33FFFFFF);
      label.setBackground(bg);
      stats[i] = new PopupWindow(label, 1, 1, false);
      stats[i].setTouchable(false);
      stats[i].setClippingEnabled(false);
    }
    PopupWindow win = stats[i];
    TextView label = (TextView) win.getContentView();
    label.setText(f[6]);
    int rx = Integer.parseInt(f[3]), ry = Integer.parseInt(f[4]), rw = Integer.parseInt(f[5]);
    label.measure(View.MeasureSpec.makeMeasureSpec(Math.max(rw - Math.round(dp(32)), 1),
                                                   View.MeasureSpec.AT_MOST),
                  View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED));
    int w = label.getMeasuredWidth(), h = label.getMeasuredHeight();
    int x = rx + (rw - w) / 2, y = ry + Math.round(dp(12));
    View anchor = activity.getWindow().getDecorView();
    if (!win.isShowing()) {
      if (anchor.getWindowToken() == null) {
        return;
      }
      win.setWidth(w);
      win.setHeight(h);
      win.showAtLocation(anchor, Gravity.LEFT | Gravity.TOP, x, y);
    }
    else {
      win.update(x, y, w, h);
    }
  }

  void handle(String message) {
    String[] f = message.split("\t", -1);
    if (f.length < 3) {
      return;
    }
    int i = f[1].equals("m") ? 0 : 1;
    if (!f[2].equals("1") || f.length < 18) {
      if (slots[i] != null) {
        slots[i].hide();
      }
      return;
    }
    if (slots[i] == null) {
      slots[i] = new Slot(f[1]);
    }
    slots[i].set(f);
  }

  /* The iPad's measures (points there, dp here). */
  private static final float TOUCH_HEIGHT = 44, SIDE_INSET = 16, TRACK_INSET = 14,
                             CAPSULE_HEIGHT = 22, CAPSULE_BOTTOM = 8, TRACK_HEIGHT = 5,
                             MARK_HEIGHT = 3, THUMB_HEIGHT = 16;

  private static final int KIND_CACHED = 0, KIND_TRACKED = 1, KIND_TRACKED_HELD = 2,
                           KIND_KEYFRAME = 3, KIND_FAILED = 4, KIND_SOLVE_KEY = 5,
                           KIND_MASK_KEY = 6;

  private final class Slot {
    final String id;
    final PopupWindow window;
    final StripView view;
    int x, y, w;

    Slot(String id) {
      this.id = id;
      view = new StripView(activity, this);
      window = new PopupWindow(view, 1, 1, false);
      window.setTouchable(true);
      window.setClippingEnabled(false);
    }

    void set(String[] f) {
      view.set(f);
      int nx = Integer.parseInt(f[3]);
      int ny = Integer.parseInt(f[4]) + Integer.parseInt(f[6]) - Math.round(dp(TOUCH_HEIGHT));
      int nw = Integer.parseInt(f[5]);
      int nh = Math.round(dp(TOUCH_HEIGHT));
      View anchor = activity.getWindow().getDecorView();
      if (!window.isShowing()) {
        if (anchor.getWindowToken() == null) {
          return;
        }
        window.setWidth(nw);
        window.setHeight(nh);
        window.showAtLocation(anchor, Gravity.LEFT | Gravity.TOP, nx, ny);
      }
      else if (nx != x || ny != y || nw != w) {
        window.update(nx, ny, nw, nh);
      }
      x = nx;
      y = ny;
      w = nw;
    }

    void hide() {
      if (window.isShowing()) {
        window.dismiss();
      }
    }

    void send(String verb, int frame, int index, int frames) {
      sender.send("strip\t" + id + "\t" + verb + "\t" + frame + "\t" + index + "\t" + frames);
    }
  }

  private static final class Marker {
    int frame;
    boolean selected;
  }

  private final class StripView extends View {
    final Slot slot;
    int sfra = 1, efra = 1, cfra = 1;
    double from = 0, to = 0, fps = 24;
    boolean seconds, locked, hasMenu;
    final List<int[]> ranges = new ArrayList<>();
    final List<Marker> markers = new ArrayList<>();

    final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    final Paint text = new Paint(Paint.ANTI_ALIAS_FLAG);
    final Paint number = new Paint(Paint.ANTI_ALIAS_FLAG);
    final RectF r = new RectF();
    final Path path = new Path();
    final Handler handler = new Handler(Looper.getMainLooper());

    /* A touch: where it went down, whether it moved, the mark it began on. */
    float downX;
    boolean moved, held;
    int dragMarker = -1;
    int movingFrames = 0;
    boolean[] moving = new boolean[0];
    int lastScrubbed = Integer.MIN_VALUE;
    /* The last tap on a mark, for a second tap on it. */
    int tapMarker = -1;
    long tapTime;
    float tapX;
    final int slop;

    StripView(Context context, Slot slot) {
      super(context);
      this.slot = slot;
      text.setTextSize(dp(11));
      text.setTypeface(Typeface.create(Typeface.MONOSPACE, Typeface.NORMAL));
      text.setColor(0x99EBEBF5);
      number.setTextSize(dp(12));
      number.setTypeface(Typeface.create(Typeface.DEFAULT, Typeface.BOLD));
      number.setColor(0xFFFFFFFF);
      number.setTextAlign(Paint.Align.CENTER);
      slop = ViewConfiguration.get(context).getScaledTouchSlop();
    }

    boolean ruler() {
      return to > from;
    }

    void set(String[] f) {
      sfra = Integer.parseInt(f[7]);
      efra = Integer.parseInt(f[8]);
      cfra = Integer.parseInt(f[9]);
      from = Double.parseDouble(f[10]);
      to = Double.parseDouble(f[11]);
      seconds = f[12].equals("1");
      fps = Double.parseDouble(f[13]);
      locked = f[14].equals("1");
      hasMenu = f[15].equals("1");
      ranges.clear();
      if (!f[16].isEmpty()) {
        for (String s : f[16].split(";")) {
          String[] p = s.split(",");
          if (p.length == 3) {
            ranges.add(new int[] {Integer.parseInt(p[0]), Integer.parseInt(p[1]),
                                  Integer.parseInt(p[2])});
          }
        }
      }
      List<Marker> next = new ArrayList<>();
      if (!f[17].isEmpty()) {
        for (String s : f[17].split("\u001e")) {
          String[] p = s.split(",", 3);
          if (p.length >= 2) {
            Marker m = new Marker();
            m.frame = Integer.parseInt(p[0]);
            m.selected = p[1].equals("1");
            next.add(m);
          }
        }
      }
      boolean same = next.size() == markers.size();
      for (int i = 0; same && i < next.size(); i++) {
        same = next.get(i).frame == markers.get(i).frame &&
               next.get(i).selected == markers.get(i).selected;
      }
      if (!same && dragMarker < 0) {
        /* (Blender has the move, or the marks changed: they are drawn where it says.) */
        moving = new boolean[0];
        movingFrames = 0;
      }
      markers.clear();
      markers.addAll(next);
      if (dragMarker >= markers.size()) {
        dragMarker = -1;
        moving = new boolean[0];
        movingFrames = 0;
      }
      invalidate();
    }

    /* The capsule and the track, in the view. */
    float capsuleLeft() {
      return dp(SIDE_INSET);
    }

    float capsuleRight() {
      return Math.max(getWidth() - dp(SIDE_INSET), capsuleLeft() + 2 * dp(TRACK_INSET) + 1);
    }

    float capsuleTop() {
      return getHeight() - dp(CAPSULE_BOTTOM) - dp(CAPSULE_HEIGHT);
    }

    float trackWidth() {
      return Math.max(capsuleRight() - capsuleLeft() - 2 * dp(TRACK_INSET), 1);
    }

    int frameCount() {
      return Math.max(efra - sfra + 1, 1);
    }

    /** The ruler form: where a time lies (the editor's view across the region, which the view
     * spans). */
    float xOfTime(double time) {
      return (float) ((time - from) / (to - from) * getWidth());
    }

    double timeAtX(float x) {
      return from + x / Math.max(getWidth(), 1) * (to - from);
    }

    /** The left edge of a frame's cell. */
    float xOfFrame(int frame) {
      if (ruler()) {
        return xOfTime(frame - 0.5);
      }
      return capsuleLeft() + dp(TRACK_INSET) + (float) (frame - sfra) / frameCount() * trackWidth();
    }

    double markerTime(int i) {
      boolean mv = i < moving.length && moving[i];
      return markers.get(i).frame + (mv ? movingFrames : 0);
    }

    int frameAtX(float x) {
      if (ruler()) {
        return (int) Math.max(Math.round(timeAtX(x)), 0);
      }
      float in = x - capsuleLeft() - dp(TRACK_INSET);
      int count = frameCount();
      int index = (int) Math.floor(in / trackWidth() * count);
      return sfra + Math.min(Math.max(index, 0), count - 1);
    }

    int markerAtX(float x) {
      if (!ruler()) {
        return -1;
      }
      float best = dp(22);
      int found = -1;
      for (int i = 0; i < markers.size(); i++) {
        float d = Math.abs(xOfTime(markerTime(i)) - x);
        if (d < best || (d == best && found >= 0 && markers.get(i).selected &&
                         !markers.get(found).selected)) {
          best = d;
          found = i;
        }
      }
      return found;
    }

    @Override
    protected void onDraw(Canvas c) {
      final float top = capsuleTop(), bottom = top + dp(CAPSULE_HEIGHT);
      final float left = capsuleLeft(), right = capsuleRight();
      final float mid = (top + bottom) / 2;
      final boolean ruler = ruler();
      /* The capsule: dimmed clear glass. */
      paint.setStyle(Paint.Style.FILL);
      paint.setColor(0xA0141416);
      r.set(left, top, right, bottom);
      c.drawRoundRect(r, dp(CAPSULE_HEIGHT) / 2, dp(CAPSULE_HEIGHT) / 2, paint);
      c.save();
      c.clipRect(left, top, right, bottom);

      RectF track;
      if (ruler) {
        track = new RectF(left, top + dp(2), right, top + dp(5));
        drawTicks(c, top, bottom, left, right);
      }
      else {
        track = new RectF(left + dp(TRACK_INSET), mid - dp(TRACK_HEIGHT) / 2 - dp(1),
                          right - dp(TRACK_INSET), mid + dp(TRACK_HEIGHT) / 2 - dp(1));
        paint.setColor(0x2EFFFFFF);
        c.drawRoundRect(track, dp(TRACK_HEIGHT) / 2, dp(TRACK_HEIGHT) / 2, paint);
      }
      /* The cached frames, in the track. */
      c.save();
      c.clipRect(track);
      for (int[] range : ranges) {
        if (range[2] != KIND_CACHED) {
          continue;
        }
        float x0 = xOfFrame(range[0]), x1 = xOfFrame(range[1] + 1);
        paint.setColor(0xBF0A84FF);
        c.drawRect(x0, track.top, x0 + Math.max(x1 - x0, 1), track.bottom, paint);
      }
      c.restore();
      /* The marks under it. */
      float marksY = ruler ? bottom - dp(5) : track.bottom + dp(1.5f);
      for (int[] range : ranges) {
        int color;
        switch (range[2]) {
          case KIND_TRACKED_HELD:
            color = 0x59FFD60A;
            break;
          case KIND_TRACKED:
            color = 0xB3FFD60A;
            break;
          case KIND_KEYFRAME:
            color = 0xFFFFD60A;
            break;
          case KIND_FAILED:
            color = 0xCCFF453A;
            break;
          case KIND_SOLVE_KEY:
            color = 0xFF30D158;
            break;
          case KIND_MASK_KEY:
            color = 0xFFFF9F0A;
            break;
          default:
            continue;
        }
        float x0 = xOfFrame(range[0]), x1 = xOfFrame(range[1] + 1);
        paint.setColor(color);
        c.drawRect(x0, marksY, x0 + Math.max(x1 - x0, dp(1.5f)), marksY + dp(MARK_HEIGHT), paint);
      }
      if (ruler) {
        drawMarkers(c, top, left, right);
      }
      /* The current frame: a thumb across the track. */
      float x0 = xOfFrame(cfra), x1 = xOfFrame(cfra + 1);
      float width = ruler ? dp(2.5f) : Math.max(x1 - x0, dp(3));
      float th = ruler ? dp(CAPSULE_HEIGHT) : dp(THUMB_HEIGHT);
      paint.setColor(0xFFFFFFFF);
      r.set((x0 + x1) / 2 - width / 2, mid - th / 2, (x0 + x1) / 2 + width / 2, mid + th / 2);
      c.drawRoundRect(r, Math.min(width, dp(3)) / 2, Math.min(width, dp(3)) / 2, paint);
      c.restore();

      /* The number's capsule over the thumb, kept inside the view. */
      float cx = (x0 + x1) / 2;
      if (ruler && (cx < left || cx > right)) {
        return;
      }
      String s = Integer.toString(cfra);
      float nw = Math.max(number.measureText(s) + dp(16), dp(34));
      float nx = Math.min(Math.max(cx - nw / 2, dp(4)), Math.max(getWidth() - nw - dp(4), dp(4)));
      float nh = dp(18);
      float ny = Math.max(top - nh + dp(4), 0);
      paint.setColor(0xF0303034);
      r.set(nx, ny, nx + nw, ny + nh);
      c.drawRoundRect(r, nh / 2, nh / 2, paint);
      Paint.FontMetrics fm = number.getFontMetrics();
      c.drawText(s, nx + nw / 2, ny + nh / 2 - (fm.ascent + fm.descent) / 2, number);
    }

    /** The ruler's numbers, at least 56 dp apart, in steps of 1, 2 or 5 times a power of ten. */
    void drawTicks(Canvas c, float top, float bottom, float left, float right) {
      double perPt = (to - from) / Math.max(getWidth(), 1) * dp(1);
      double unit = (seconds && fps > 0) ? fps : 1.0;
      double least = Math.max(56.0 * perPt / unit, seconds ? 1e-6 : 1.0);
      double base = Math.pow(10.0, Math.floor(Math.log10(least)));
      double step = base * 10.0;
      for (double mult : new double[] {1.0, 2.0, 5.0}) {
        if (base * mult >= least) {
          step = base * mult;
          break;
        }
      }
      double first = timeAtX(left) / unit, last = timeAtX(right) / unit;
      Paint.FontMetrics fm = text.getFontMetrics();
      paint.setColor(0x59FFFFFF);
      for (double tick = Math.ceil(first / step) * step; tick <= last; tick += step) {
        float x = xOfTime(tick * unit);
        String s = seconds ? (trim(tick) + "s") : String.valueOf(Math.round(tick));
        float tw = text.measureText(s);
        if (x - tw / 2 < left + dp(6) || x + tw / 2 > right - dp(6)) {
          continue;
        }
        c.drawRect(x - dp(0.5f), top, x + dp(0.5f), top + dp(3), paint);
        c.drawRect(x - dp(0.5f), bottom - dp(3), x + dp(0.5f), bottom, paint);
        c.drawText(s, x - tw / 2, (top + bottom) / 2 - (fm.ascent + fm.descent) / 2, text);
      }
    }

    String trim(double v) {
      String s = String.format(java.util.Locale.ROOT, "%.4f", v);
      s = s.replaceAll("0+$", "");
      return s.endsWith(".") ? s.substring(0, s.length() - 1) : s;
    }

    /** Blender's markers: a small triangle pointing down from the capsule's top, the selected
     * ones larger and brighter, over the others. */
    void drawMarkers(Canvas c, float top, float left, float right) {
      for (int pass = 0; pass < 2; pass++) {
        for (int i = 0; i < markers.size(); i++) {
          Marker m = markers.get(i);
          if (m.selected != (pass == 1)) {
            continue;
          }
          float x = xOfTime(markerTime(i));
          if (x < left + dp(2) || x > right - dp(2)) {
            continue;
          }
          float half = dp(m.selected ? 5 : 4);
          path.reset();
          path.moveTo(x - half, top);
          path.lineTo(x + half, top);
          path.lineTo(x, top + half * 1.4f);
          path.close();
          paint.setColor(m.selected ? 0xFFFFFFFF : 0x99EBEBF5);
          c.drawPath(path, paint);
        }
      }
    }

    final Runnable hold = new Runnable() {
      @Override
      public void run() {
        int marker = markerAtX(downX);
        if (marker >= 0 && hasMenu && !moved) {
          held = true;
          slot.send("mmenu", markers.get(marker).frame, marker, 0);
        }
      }
    };

    void scrubTo(float x) {
      int frame = frameAtX(x);
      if (frame == lastScrubbed) {
        return;
      }
      lastScrubbed = frame;
      cfra = frame;
      invalidate();
      slot.send("frame", frame, -1, 0);
    }

    @Override
    public boolean onTouchEvent(MotionEvent e) {
      float x = e.getX();
      switch (e.getActionMasked()) {
        case MotionEvent.ACTION_DOWN: {
          downX = x;
          moved = false;
          held = false;
          lastScrubbed = Integer.MIN_VALUE;
          dragMarker = -1;
          if (markerAtX(x) >= 0) {
            handler.postDelayed(hold, ViewConfiguration.getLongPressTimeout());
          }
          return true;
        }
        case MotionEvent.ACTION_MOVE: {
          if (held) {
            return true;
          }
          if (!moved) {
            if (Math.abs(x - downX) < slop) {
              return true;
            }
            moved = true;
            handler.removeCallbacks(hold);
            dragMarker = locked ? -1 : markerAtX(downX);
            if (dragMarker >= 0) {
              /* Blender's left drag from a marker: the selected ones go along when it is
               * selected, else it alone. */
              boolean sel = markers.get(dragMarker).selected;
              moving = new boolean[markers.size()];
              for (int i = 0; i < markers.size(); i++) {
                moving[i] = sel ? markers.get(i).selected : (i == dragMarker);
              }
              movingFrames = 0;
            }
          }
          if (dragMarker >= 0) {
            int frames = (int) Math.round(timeAtX(x) - timeAtX(downX));
            if (frames != movingFrames) {
              movingFrames = frames;
              invalidate();
            }
          }
          else {
            scrubTo(x);
          }
          return true;
        }
        case MotionEvent.ACTION_UP: {
          handler.removeCallbacks(hold);
          if (held) {
            return true;
          }
          if (moved) {
            if (dragMarker >= 0) {
              int index = dragMarker;
              dragMarker = -1;
              if (movingFrames != 0 && index < markers.size()) {
                /* (The marks stay where the finger left them until Blender's list says.) */
                slot.send("mmove", markers.get(index).frame, index, movingFrames);
              }
              else {
                moving = new boolean[0];
                movingFrames = 0;
                invalidate();
              }
            }
            return true;
          }
          int marker = markerAtX(x);
          if (marker >= 0) {
            long now = System.currentTimeMillis();
            boolean second = marker == tapMarker && now - tapTime < 350 &&
                             Math.abs(x - tapX) < dp(40);
            tapMarker = second ? -1 : marker;
            tapTime = now;
            tapX = x;
            slot.send(second ? "mname" : "msel", markers.get(marker).frame, marker, 0);
            return true;
          }
          tapMarker = -1;
          lastScrubbed = Integer.MIN_VALUE;
          scrubTo(x);
          return true;
        }
        case MotionEvent.ACTION_CANCEL:
          handler.removeCallbacks(hold);
          if (dragMarker >= 0) {
            dragMarker = -1;
            moving = new boolean[0];
            movingFrames = 0;
            invalidate();
          }
          return true;
        default:
          return true;
      }
    }
  }
}
