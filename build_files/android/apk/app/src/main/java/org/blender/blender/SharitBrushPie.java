/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.app.Activity;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.os.Handler;
import android.os.Looper;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.PopupWindow;

import java.util.ArrayList;
import java.util.List;

/**
 * -=S=- beta 1.04 on Android: the brush pie, the iPad's Sculpt Pie (`GHOST_NativeUIIOS.mm`) with
 * its palettes: Sculpt Mode's, Edit Mesh's and Grease Pencil Draw Mode's (12-09). A ring of slots
 * around the pen; each slot a main entry and up to three alternates, fanned out on a long press.
 * The center steps through the palettes. Opened by the pen's side button (the iPad's squeeze) or
 * a long press on the puck. Blender's half: `sharit_android_brushpie.cc`.
 */
final class SharitBrushPie {

  /** One entry: kind (brush, tool, op), what (relative path or idname), props, name. */
  static final class Entry {
    final String kind, what, props, name;
    Entry(String kind, String what, String props, String name) {
      this.kind = kind;
      this.what = what;
      this.props = props;
      this.name = name;
    }
  }

  static final class Palette {
    final String name;
    final List<List<Entry>> slots = new ArrayList<>();
    Palette(String name) {
      this.name = name;
    }
    Palette slot(Entry... entries) {
      List<Entry> s = new ArrayList<>();
      for (Entry e : entries) {
        s.add(e);
      }
      slots.add(s);
      return this;
    }
  }

  private static final String SCULPT_LIB = "brushes/essentials_brushes-mesh_sculpt.blend/Brush/";

  private static Entry b(String name) {
    return new Entry("brush", SCULPT_LIB + name, "", name.trim());
  }

  private static Entry[] bs(String... names) {
    Entry[] out = new Entry[names.length];
    for (int i = 0; i < names.length; i++) {
      out[i] = b(names[i]);
    }
    return out;
  }

  private static Entry gp(String name) {
    return new Entry("brush", "brushes/essentials_brushes-gp_draw.blend/Brush/" + name, "", name);
  }

  private static Entry t(String name, String idname) {
    return new Entry("tool", idname, "", name);
  }

  private static Entry op(String name, String idname, String props) {
    return new Entry("op", idname, props, name);
  }

  private static Entry op(String name, String idname) {
    return op(name, idname, "");
  }

  /** The palettes of `context`, Blender's own brushes and tools (as the iPad's defaults). */
  static List<Palette> palettes(String context) {
    List<Palette> p = new ArrayList<>();
    if (context.equals("sculpt")) {
      p.add(new Palette("Sculpt")
                .slot(bs("Draw", "Draw Sharp", "Blob", "Layer"))
                .slot(bs("Clay Strips", "Clay", "Clay Thumb", "Scene Project"))
                .slot(bs("Inflate/Deflate", "Pinch/Magnify", "Crease Sharp", "Crease Polish"))
                .slot(bs("Flatten/Contrast", "Fill/Deepen", "Scrape/Fill", "Plateau"))
                .slot(bs("Trim", "Scrape Multiplane", "Sharpen", "Density"))
                .slot(bs("Smooth", "Relax Slide", "Relax Pinch", "Erase Multires Displacement")));
      p.add(new Palette("Move")
                .slot(bs("Grab", "Grab 2D", "Grab Silhouette", "Elastic Grab"))
                .slot(bs("Snake Hook", "Elastic Snake Hook", "Pull", "Nudge"))
                .slot(bs("Thumb", "Twist"))
                .slot(bs("Pose", "Boundary"))
                .slot(bs("Smear Multires Displacement")));
      p.add(new Palette("Select")
                .slot(b("Mask"), t("Box Mask", "builtin.box_mask"), t("Lasso Mask", "builtin.lasso_mask"),
                      t("Polyline Mask", "builtin.polyline_mask"))
                .slot(t("Line Mask", "builtin.line_mask"))
                .slot(b("Face Set Paint"), t("Box Face Set", "builtin.box_face_set"),
                      t("Lasso Face Set", "builtin.lasso_face_set"), t("Edit Face Set", "builtin.face_set_edit"))
                .slot(t("Polyline Face Set", "builtin.polyline_face_set"), t("Line Face Set", "builtin.line_face_set"))
                .slot(t("Box Hide", "builtin.box_hide"), t("Lasso Hide", "builtin.lasso_hide"),
                      t("Polyline Hide", "builtin.polyline_hide"), t("Line Hide", "builtin.line_hide")));
      p.add(new Palette("Edit")
                .slot(t("Box Trim", "builtin.box_trim"), t("Lasso Trim", "builtin.lasso_trim"),
                      t("Polyline Trim", "builtin.polyline_trim"), t("Line Trim", "builtin.line_trim"))
                .slot(t("Line Project", "builtin.line_project"))
                .slot(t("Mesh Filter", "builtin.mesh_filter"), t("Cloth Filter", "builtin.cloth_filter"),
                      t("Color Filter", "builtin.color_filter"))
                .slot(t("Move", "builtin.move"), t("Rotate", "builtin.rotate"), t("Scale", "builtin.scale"),
                      t("Transform", "builtin.transform")));
      p.add(new Palette("Cloth")
                .slot(bs("Grab Cloth", "Grab Planar Cloth ", "Grab Random Cloth", "Drag Cloth"))
                .slot(bs("Push Cloth", "Inflate Cloth", "Expand/Contract Cloth"))
                .slot(bs("Pinch Folds Cloth", "Pinch Point Cloth"))
                .slot(bs("Stretch/Move Cloth", "Bend/Twist Cloth"))
                .slot(bs("Bend Boundary Cloth", "Twist Boundary Cloth")));
      p.add(new Palette("Paint")
                .slot(bs("Paint Hard", "Paint Soft", "Paint Square", "Airbrush"))
                .slot(bs("Paint Hard Pressure", "Paint Soft Pressure"))
                .slot(bs("Paint Blend", "Blend Hard", "Blend Soft", "Blend Square"))
                .slot(bs("Blur"))
                .slot(bs("Smear")));
    }
    else if (context.equals("gpencil_draw")) {
      p.add(new Palette("Draw")
                .slot(gp("Pencil"), gp("Pencil Soft"))
                .slot(gp("Pen"))
                .slot(gp("Ink Pen"), gp("Ink Pen Rough"))
                .slot(gp("Marker Bold"), gp("Marker Chisel"))
                .slot(gp("Airbrush"))
                .slot(gp("Eraser Soft"), gp("Eraser Hard"), gp("Eraser Stroke")));
      p.add(new Palette("Fill")
                .slot(gp("Fill"))
                .slot(gp("Tint"))
                .slot(t("Eyedropper", "builtin.eyedropper")));
      p.add(new Palette("Shapes")
                .slot(t("Line", "builtin.line"), t("Polyline", "builtin.polyline"))
                .slot(t("Box", "builtin.box"))
                .slot(t("Circle", "builtin.circle"))
                .slot(t("Arc", "builtin.arc"), t("Curve", "builtin.curve")));
      p.add(new Palette("Edit")
                .slot(t("Trim", "builtin.trim"), t("Carver", "builtin.carver"))
                .slot(t("Interpolate", "builtin.interpolate"))
                .slot(t("Tweak", "builtin.select"), t("Select Box", "builtin.select_box"),
                      t("Select Lasso", "builtin.select_lasso"), t("Select Circle", "builtin.select_circle")));
    }
    else if (context.equals("edit_mesh")) {
      p.add(new Palette("Vertex")
                .slot(t("Vertex Slide", "builtin.vertex_slide"), op("Smooth Vertices", "mesh.vertices_smooth"),
                      t("Rip Region", "builtin.rip_region"))
                .slot(op("Merge at Center", "mesh.merge", "type=CENTER"),
                      op("Merge at Cursor", "mesh.merge", "type=CURSOR"),
                      op("Collapse", "mesh.merge", "type=COLLAPSE"), op("Merge by Distance", "mesh.remove_doubles"))
                .slot(op("Connect Vertex Path", "mesh.vert_connect_path"), op("Connect Vertices", "mesh.vert_connect"))
                .slot(op("Extrude Vertices", "mesh.extrude_vertices_move"),
                      t("Extrude to Cursor", "builtin.extrude_to_cursor"))
                .slot(op("Dissolve Vertices", "mesh.dissolve_verts"), op("Delete Vertices", "mesh.delete", "type=VERT"))
                .slot(op("Bevel Vertices", "mesh.bevel", "affect=VERTICES")));
      p.add(new Palette("Edge")
                .slot(t("Bevel", "builtin.bevel"), op("Bevel Edges", "mesh.bevel", "affect=EDGES"))
                .slot(t("Loop Cut", "builtin.loop_cut"), t("Offset Edge Loop Cut", "builtin.offset_edge_loop_cut"))
                .slot(op("Bridge Edge Loops", "mesh.bridge_edge_loops"), op("Grid Fill", "mesh.fill_grid"),
                      op("Fill Faces", "mesh.fill"))
                .slot(t("Edge Slide", "builtin.edge_slide"), op("Rotate Edge", "mesh.edge_rotate"))
                .slot(op("Subdivide", "mesh.subdivide"), op("Un-Subdivide", "mesh.unsubdivide"))
                .slot(op("Dissolve Edges", "mesh.dissolve_edges"), op("Delete Edges", "mesh.delete", "type=EDGE"),
                      op("Mark Seam", "mesh.mark_seam"), op("Mark Sharp", "mesh.mark_sharp")));
      p.add(new Palette("Face")
                .slot(t("Extrude Region", "builtin.extrude_region"),
                      t("Extrude Along Normals", "builtin.extrude_along_normals"),
                      t("Extrude Individual", "builtin.extrude_individual"),
                      t("Extrude Manifold", "builtin.extrude_manifold"))
                .slot(t("Inset Faces", "builtin.inset_faces"))
                .slot(op("Poke Faces", "mesh.poke"), op("Triangulate", "mesh.quads_convert_to_tris"),
                      op("Tris to Quads", "mesh.tris_convert_to_quads"))
                .slot(op("Solidify", "mesh.solidify"), op("Wireframe", "mesh.wireframe"))
                .slot(op("Dissolve Faces", "mesh.dissolve_faces"), op("Delete Faces", "mesh.delete", "type=FACE"))
                .slot(op("Flip Normals", "mesh.flip_normals"),
                      op("Recalculate Normals", "mesh.normals_make_consistent", "inside=0"),
                      op("Shade Smooth", "mesh.faces_shade_smooth"), op("Shade Flat", "mesh.faces_shade_flat")));
      p.add(new Palette("Mesh")
                .slot(t("Knife", "builtin.knife"), t("Bisect", "builtin.bisect"))
                .slot(op("Duplicate", "mesh.duplicate_move"), op("Separate Selection", "mesh.separate", "type=SELECTED"),
                      op("Split", "mesh.split"))
                .slot(t("Spin", "builtin.spin"), op("Screw", "mesh.screw"))
                .slot(op("Symmetrize", "mesh.symmetrize"), op("Snap to Symmetry", "mesh.symmetry_snap"))
                .slot(op("Merge by Distance", "mesh.remove_doubles"), op("Delete Loose", "mesh.delete_loose"))
                .slot(t("Poly Build", "builtin.poly_build"), t("Smooth", "builtin.smooth"),
                      t("Randomize", "builtin.randomize"), t("Shrink/Fatten", "builtin.shrink_fatten")));
      p.add(new Palette("Transform")
                .slot(t("Select Box", "builtin.select_box"), t("Select Circle", "builtin.select_circle"),
                      t("Select Lasso", "builtin.select_lasso"), t("Tweak", "builtin.select"))
                .slot(t("Move", "builtin.move"))
                .slot(t("Rotate", "builtin.rotate"))
                .slot(t("Scale", "builtin.scale"), t("Scale Cage", "builtin.scale_cage"))
                .slot(t("Transform", "builtin.transform"))
                .slot(t("Push/Pull", "builtin.push_pull"), t("Shear", "builtin.shear"),
                      t("To Sphere", "builtin.to_sphere")));
    }
    return p;
  }

  private static final int COLOR_ACCENT = 0xFFF7A01E; /* The iPad's `sbrush_orange`. */
  private static final int COLOR_DISC = 0xE62C2C2E;
  private static final int COLOR_LIT = 0xFF0A84FF;

  private final Activity activity;
  private final SharitTouchUi.Sender sender;
  private final Handler handler = new Handler(Looper.getMainLooper());

  private String context = "";
  private String current = "";
  private String selectMode = "VERT";
  private final java.util.HashMap<String, Integer> active = new java.util.HashMap<>();

  private PopupWindow window;
  private PieView view;

  SharitBrushPie(Activity activity, SharitTouchUi.Sender sender) {
    this.activity = activity;
    this.sender = sender;
  }

  private float dp(float v) {
    return TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP, v, activity.getResources().getDisplayMetrics());
  }

  /** `brushpie\t<context>\t<current>\t<select mode>`. */
  void state(String message) {
    String[] f = message.split("\t", -1);
    context = f.length > 1 ? f[1] : "";
    current = f.length > 2 ? f[2] : "";
    selectMode = f.length > 3 ? f[3] : "VERT";
    if (context.isEmpty()) {
      close();
    }
    else if (view != null) {
      view.invalidate();
    }
  }

  boolean available() {
    return !context.isEmpty();
  }

  boolean isOpen() {
    return window != null && window.isShowing();
  }

  private boolean isCurrent(Entry e) {
    return current.equals(e.kind + ":" + e.what);
  }

  /** The palette a pie opens on: the one holding the current entry, else the last one shown
   * (Edit Mesh: its select mode's). */
  private int openingPalette(List<Palette> ps) {
    if (context.equals("edit_mesh")) {
      String want = selectMode.equals("EDGE") ? "Edge" : selectMode.equals("FACE") ? "Face" : "Vertex";
      Integer last = active.get(context);
      if (last != null && last >= 3) {
        return last;
      }
      for (int i = 0; i < ps.size(); i++) {
        if (ps.get(i).name.equals(want)) {
          return i;
        }
      }
    }
    for (int i = 0; i < ps.size(); i++) {
      for (List<Entry> s : ps.get(i).slots) {
        for (Entry e : s) {
          if (isCurrent(e)) {
            return i;
          }
        }
      }
    }
    Integer last = active.get(context);
    return last != null && last < ps.size() ? last : 0;
  }

  /** Opens the pie centred at (x, y) in the activity's window. */
  void open(float x, float y) {
    if (!available()) {
      return;
    }
    close();
    final List<Palette> ps = palettes(context);
    if (ps.isEmpty()) {
      return;
    }
    View root = activity.getWindow().getDecorView();
    view = new PieView(ps, openingPalette(ps), x, y);
    window = new PopupWindow(view, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
    window.setClippingEnabled(false);
    window.setFocusable(false);
    window.setTouchable(true);
    window.setBackgroundDrawable(null);
    window.showAtLocation(root, Gravity.NO_GRAVITY, 0, 0);
  }

  void close() {
    if (window != null) {
      window.dismiss();
    }
    window = null;
    view = null;
  }

  void previous() {
    if (available()) {
      sender.send("brushpie\tprevious");
    }
  }

  private void pick(Entry e) {
    StringBuilder out = new StringBuilder("brushpie\t").append(e.kind).append('\t').append(e.what);
    if (e.kind.equals("op")) {
      out.append('\t').append(e.props);
    }
    sender.send(out.toString());
    current = e.kind.equals("op") ? current : e.kind + ":" + e.what;
    close();
  }

  private final class PieView extends View {
    final List<Palette> palettes;
    int palette;
    final float cx, cy;
    final float radius = dp(118), slotD = dp(62), altD = dp(48), centerD = dp(66);
    int lit = -1, litAlt = -1;
    int fanned = -1;
    boolean dragged = false;
    float downX, downY;
    final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG);
    final Paint text = new Paint(Paint.ANTI_ALIAS_FLAG);
    Runnable longPress;

    PieView(List<Palette> palettes, int palette, float x, float y) {
      super(activity);
      this.palettes = palettes;
      this.palette = palette;
      int[] loc = new int[2];
      activity.getWindow().getDecorView().getLocationOnScreen(loc);
      float m = radius + slotD + altD * 2;
      View d = activity.getWindow().getDecorView();
      cx = Math.max(m, Math.min(d.getWidth() - m, x));
      cy = Math.max(m, Math.min(d.getHeight() - m, y));
      text.setColor(0xFFF2F2F2);
      text.setTextAlign(Paint.Align.CENTER);
      text.setTypeface(Typeface.create(Typeface.DEFAULT, Typeface.BOLD));
    }

    List<List<Entry>> slots() {
      return palettes.get(palette).slots;
    }

    double slotAngle(int i) {
      int n = slots().size();
      return -Math.PI / 2 + 2 * Math.PI * i / n; /* First slot at the top, clockwise. */
    }

    float[] slotCenter(int i) {
      double a = slotAngle(i);
      return new float[] {cx + (float) (Math.cos(a) * radius), cy + (float) (Math.sin(a) * radius)};
    }

    float[] altCenter(int slot, int alt, int count) {
      double a = slotAngle(slot) + (alt - (count - 1) / 2.0) * 0.36;
      float r = radius + slotD * 0.5f + altD * 0.9f;
      return new float[] {cx + (float) (Math.cos(a) * r), cy + (float) (Math.sin(a) * r)};
    }

    void disc(Canvas c, float x, float y, float d, Entry e, boolean hi) {
      fill.setStyle(Paint.Style.FILL);
      fill.setColor(isCurrent(e) ? 0xE6603A08 : COLOR_DISC);
      c.drawCircle(x, y, d / 2, fill);
      fill.setStyle(Paint.Style.STROKE);
      fill.setStrokeWidth(dp(hi ? 3 : 1.5f));
      fill.setColor(hi ? COLOR_LIT : isCurrent(e) ? COLOR_ACCENT : 0x40FFFFFF);
      c.drawCircle(x, y, d / 2, fill);
      String initials = initials(e.name);
      text.setTextSize(d * 0.3f);
      text.setColor(isCurrent(e) ? COLOR_ACCENT : 0xFFF2F2F2);
      c.drawText(initials, x, y + d * 0.11f, text);
      text.setTextSize(dp(11));
      text.setColor(0xFFF2F2F2);
      String label = e.name.length() > 16 ? e.name.substring(0, 15) + "…" : e.name;
      float w = text.measureText(label) + dp(10);
      fill.setStyle(Paint.Style.FILL);
      fill.setColor(0xB0000000);
      c.drawRoundRect(new RectF(x - w / 2, y + d / 2 + dp(2), x + w / 2, y + d / 2 + dp(18)), dp(8), dp(8), fill);
      c.drawText(label, x, y + d / 2 + dp(14), text);
    }

    String initials(String name) {
      String[] words = name.replace('/', ' ').split(" ");
      StringBuilder s = new StringBuilder();
      for (String w : words) {
        if (!w.isEmpty() && s.length() < 2) {
          s.append(Character.toUpperCase(w.charAt(0)));
        }
      }
      return s.toString();
    }

    @Override
    protected void onDraw(Canvas c) {
      fill.setStyle(Paint.Style.FILL);
      fill.setColor(0x33000000);
      c.drawCircle(cx, cy, radius + slotD, fill);
      List<List<Entry>> s = slots();
      for (int i = 0; i < s.size(); i++) {
        float[] p = slotCenter(i);
        disc(c, p[0], p[1], slotD, s.get(i).get(0), i == lit && litAlt < 0);
        if (s.get(i).size() > 1 && fanned != i) {
          fill.setColor(0xFFF2F2F2);
          double a = slotAngle(i);
          c.drawCircle(p[0] + (float) Math.cos(a) * (slotD / 2 + dp(6)),
                       p[1] + (float) Math.sin(a) * (slotD / 2 + dp(6)), dp(2.5f), fill);
        }
      }
      if (fanned >= 0) {
        List<Entry> alts = s.get(fanned);
        for (int j = 1; j < alts.size(); j++) {
          float[] p = altCenter(fanned, j - 1, alts.size() - 1);
          disc(c, p[0], p[1], altD, alts.get(j), fanned == lit && litAlt == j);
        }
      }
      fill.setStyle(Paint.Style.FILL);
      fill.setColor(COLOR_DISC);
      c.drawCircle(cx, cy, centerD / 2, fill);
      fill.setStyle(Paint.Style.STROKE);
      fill.setStrokeWidth(dp(1.5f));
      fill.setColor(COLOR_ACCENT);
      c.drawCircle(cx, cy, centerD / 2, fill);
      text.setTextSize(dp(12));
      text.setColor(COLOR_ACCENT);
      c.drawText(palettes.get(palette).name, cx, cy + dp(4), text);
      /* The palettes as dots under the name. */
      float w = dp(7) * (palettes.size() - 1);
      for (int i = 0; i < palettes.size(); i++) {
        fill.setStyle(Paint.Style.FILL);
        fill.setColor(i == palette ? COLOR_ACCENT : 0x60FFFFFF);
        c.drawCircle(cx - w / 2 + dp(7) * i, cy + dp(16), dp(2), fill);
      }
    }

    /** The slot (and alternate) under (x, y): {slot, alt} with alt -1 for the main entry. */
    int[] hit(float x, float y) {
      List<List<Entry>> s = slots();
      if (fanned >= 0) {
        List<Entry> alts = s.get(fanned);
        for (int j = 1; j < alts.size(); j++) {
          float[] p = altCenter(fanned, j - 1, alts.size() - 1);
          if (Math.hypot(x - p[0], y - p[1]) < altD * 0.6f) {
            return new int[] {fanned, j};
          }
        }
      }
      for (int i = 0; i < s.size(); i++) {
        float[] p = slotCenter(i);
        if (Math.hypot(x - p[0], y - p[1]) < slotD * 0.6f) {
          return new int[] {i, -1};
        }
      }
      /* Pointed at from the center (a drag): the nearest slot's direction. */
      double d = Math.hypot(x - cx, y - cy);
      if (dragged && d > centerD && d < radius + slotD) {
        double a = Math.atan2(y - cy, x - cx);
        int best = -1;
        double bestD = 1e9;
        for (int i = 0; i < s.size(); i++) {
          double diff = Math.abs(Math.atan2(Math.sin(a - slotAngle(i)), Math.cos(a - slotAngle(i))));
          if (diff < bestD) {
            bestD = diff;
            best = i;
          }
        }
        return new int[] {best, -1};
      }
      return null;
    }

    void cancelLong() {
      if (longPress != null) {
        handler.removeCallbacks(longPress);
        longPress = null;
      }
    }

    @Override
    public boolean onTouchEvent(MotionEvent e) {
      float x = e.getX(), y = e.getY();
      switch (e.getActionMasked()) {
        case MotionEvent.ACTION_DOWN: {
          downX = x;
          downY = y;
          dragged = false;
          int[] h = hit(x, y);
          lit = h != null ? h[0] : -1;
          litAlt = h != null ? h[1] : -1;
          if (h != null && h[1] < 0 && slots().get(h[0]).size() > 1) {
            final int slot = h[0];
            longPress = () -> {
              fanned = slot;
              invalidate();
            };
            handler.postDelayed(longPress, 350);
          }
          invalidate();
          return true;
        }
        case MotionEvent.ACTION_MOVE: {
          if (Math.hypot(x - downX, y - downY) > dp(10)) {
            dragged = true;
          }
          int[] h = hit(x, y);
          int nl = h != null ? h[0] : -1, na = h != null ? h[1] : -1;
          if (nl != lit || na != litAlt) {
            cancelLong();
            lit = nl;
            litAlt = na;
            if (h != null && na < 0 && slots().get(nl).size() > 1 && fanned != nl) {
              final int slot = nl;
              longPress = () -> {
                fanned = slot;
                invalidate();
              };
              handler.postDelayed(longPress, 350);
            }
            invalidate();
          }
          return true;
        }
        case MotionEvent.ACTION_UP: {
          cancelLong();
          int[] h = hit(x, y);
          if (h != null) {
            List<Entry> slot = slots().get(h[0]);
            if (h[1] >= 1) {
              pick(slot.get(h[1]));
            }
            else if (fanned == h[0] && !dragged) {
              pick(slot.get(0));
            }
            else if (fanned == h[0]) {
              invalidate(); /* Held open: pick an alternate next. */
            }
            else {
              pick(slot.get(0));
            }
            return true;
          }
          if (Math.hypot(x - cx, y - cy) < centerD / 2 && !dragged) {
            palette = (palette + 1) % palettes.size();
            active.put(context, palette);
            fanned = -1;
            lit = -1;
            if (context.equals("edit_mesh") && palette < 3) {
              sender.send("brushpie\tselect\t" + (palette == 0 ? "VERT" : palette == 1 ? "EDGE" : "FACE"));
            }
            invalidate();
            return true;
          }
          close();
          return true;
        }
        case MotionEvent.ACTION_CANCEL:
          cancelLong();
          close();
          return true;
      }
      return true;
    }
  }
}
