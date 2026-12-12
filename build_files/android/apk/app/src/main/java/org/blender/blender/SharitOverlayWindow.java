/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

package org.blender.blender;

import android.annotation.SuppressLint;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.widget.PopupWindow;

/**
 * The puck's window, with the part of PopupWindow's API the puck uses. A popup that changes size
 * and place at once is moved by the system with an animation of its own (the puck jumped aside
 * and slid back while it grew or folded): this one keeps one size (#side, the largest the puck
 * draws) and one place while it opens and folds, the asked box only placing its middle. Folded,
 * that window lets every touch through to Blender, and a small clear window over the dot takes
 * the dot's touches and hands them to the puck (Blender's own view gets no touch a popup took).
 */
final class SharitOverlayWindow {
  private final View content;
  private final PopupWindow big;
  private final PopupWindow dot;
  private final int side, dotSide;
  private int width, height, x, y;
  private boolean showing = false, open = false;
  private View anchor;

  @SuppressLint("ClickableViewAccessibility")
  SharitOverlayWindow(View content, int width, int height, int side, int dotSide) {
    this.content = content;
    this.width = width;
    this.height = height;
    this.side = side;
    this.dotSide = dotSide;
    big = new PopupWindow(content, side, side, false);
    big.setClippingEnabled(false);
    big.setTouchable(false);
    big.setAnimationStyle(0);
    View catcher = new View(content.getContext());
    catcher.setOnTouchListener((v, e) -> {
      final float off = (side - dotSide) / 2f;
      MotionEvent m = MotionEvent.obtain(e);
      m.offsetLocation(off, off);
      content.dispatchTouchEvent(m);
      m.recycle();
      return true;
    });
    dot = new PopupWindow(catcher, dotSide, dotSide, false);
    dot.setClippingEnabled(false);
    dot.setTouchable(true);
    dot.setAnimationStyle(0);
  }

  boolean isShowing() {
    return showing;
  }

  void setWidth(int w) {
    width = w;
  }

  void setHeight(int h) {
    height = h;
  }

  private int bigX() {
    return Math.round(x + width / 2f - side / 2f);
  }

  private int bigY() {
    return Math.round(y + height / 2f - side / 2f);
  }

  private int dotX() {
    return Math.round(x + width / 2f - dotSide / 2f);
  }

  private int dotY() {
    return Math.round(y + height / 2f - dotSide / 2f);
  }

  void showAtLocation(View anchor, int gravity, int px, int py) {
    if (showing) {
      return;
    }
    this.anchor = anchor;
    x = px;
    y = py;
    big.setTouchable(open);
    big.showAtLocation(anchor, Gravity.NO_GRAVITY, bigX(), bigY());
    if (!open) {
      dot.showAtLocation(anchor, Gravity.NO_GRAVITY, dotX(), dotY());
    }
    showing = true;
  }

  /** Open: the disc's window takes its touches; folded: only the dot's window does. */
  void setOpen(boolean value) {
    if (value == open) {
      return;
    }
    open = value;
    if (!showing) {
      return;
    }
    big.setTouchable(open);
    big.update(bigX(), bigY(), -1, -1);
    if (open) {
      dot.dismiss();
    }
    else if (!dot.isShowing()) {
      dot.showAtLocation(anchor, Gravity.NO_GRAVITY, dotX(), dotY());
    }
  }

  void update(int px, int py, int w, int h) {
    x = px;
    y = py;
    width = w >= 0 ? w : width;
    height = h >= 0 ? h : height;
    if (!showing) {
      return;
    }
    big.update(bigX(), bigY(), -1, -1);
    if (dot.isShowing()) {
      dot.update(dotX(), dotY(), -1, -1);
    }
  }

  void dismiss() {
    big.dismiss();
    dot.dismiss();
    showing = false;
  }
}
