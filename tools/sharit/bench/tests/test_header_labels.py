# SPDX-FileCopyrightText: 2026 SHARiT
#
# SPDX-License-Identifier: GPL-2.0-or-later

"""Every described native header says what its controls are (master 05:45): VoiceOver reads a
control's label, and none may be an internal name (a panel's id such as TIME_PT_keyframing, a
property path such as scene.frame_current). Each editor with a described header is opened in a
workspace's drawer; its header groups there and the top row's are read, scrolled-off ones too."""

import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import test_drawer_headers as dh  # noqa: E402
import workspace_steps as steps  # noqa: E402

INTERNAL = re.compile(r"^[A-Z]+_[A-Z]{2}_|^[a-z_]+\.[a-z_.]+$")


def _labels(b):
    """(group, class, label, text) of every control in every native header group on screen."""
    out = []
    for group in b.find(cls="SK*", shown=False):
        ident = group.get("id") or ""
        if not ident.startswith("header:"):
            continue
        for v in b.find(cls="SK*", inside=group, shown=False, refresh=False):
            if v.get("ctl") or v.cls in ("SKButton", "SKToggleButton", "SKNumberField",
                                         "SKPullDownButton"):
                # (The text a button shows is its title label's; the bench lists a view's
                # label only where it differs from its own text.)
                shown = v.get("t") or ""
                if not shown and v.cls == "SKButton":
                    titles = [t.get("t") for t in b.find(cls="UILabel", inside=v, shown=False,
                                                         refresh=False) if t.get("t")]
                    shown = titles[0] if titles else ""
                out.append((ident, v.cls, v.get("l") or v.get("t") or "", shown))
    return out


def _make(name, label):
    def test(b):
        steps.switch_workspace(b, name)
        dh._pick_for_drawer(b, label)
        found = _labels(b)
        assert found, "%s in %s: no header control found" % (label, name)
        internal = ["%s %s %r" % f[:3] for f in found if INTERNAL.search(f[2])]
        unnamed = ["%s %s" % f[:2] for f in found if not f[2].strip()]
        # A data-block picker is read as what it shows: the data-block's name, or with none
        # "New <type>" ("New Node Tree"), never a bare "New".
        stale = ["%s %s shows %r" % (f[0], f[1], f[3]) for f in found
                 if f[2] == "New" and f[3] not in ("", "New")]
        # An empty picker shows Blender's own text, "New" (`template_ID`); only its label names
        # the kind.
        not_blenders = ["%s %s %r shows %r" % (f[0], f[1], f[2], f[3]) for f in found
                        if f[2].startswith("New ") and f[3] and f[3] != "New"]
        assert not internal, "internal names as labels: %s" % "; ".join(internal)
        assert not unnamed, "controls with no label: %s" % "; ".join(unnamed)
        assert not stale, "labelled New while showing something else: %s" % "; ".join(stale)
        assert not not_blenders, "an empty picker not showing Blender's New: %s" % \
            "; ".join(not_blenders)
    test.__name__ = "test_%s_%s_header_controls_say_what_they_are" % (
        name.lower().replace(" ", "_"), label.lower().replace(" ", "_"))
    return test


for _name, _labels_of in dh.NATIVE.items():
    for _label in _labels_of:
        _t = _make(_name, _label)
        globals()[_t.__name__] = _t
