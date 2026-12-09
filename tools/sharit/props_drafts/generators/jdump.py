"""Compact JSON writer in the style of the shipped panel sets: section keys on a few lines, one row per line."""
import json

SEC_HEAD = ("id", "title", "data", "closed", "hide_header", "header_prop", "header_active",
            "header_enabled", "each", "each_context", "when")


def _row(r):
    return json.dumps(r, ensure_ascii=False, separators=(", ", ": "))


def _section(s, ind):
    pad = " " * ind
    out = [pad + "{"]
    head = []
    for k in SEC_HEAD:
        if k in s:
            head.append(json.dumps(k) + ": " + json.dumps(s[k], ensure_ascii=False))
    for k in s:
        if k not in SEC_HEAD and k not in ("rows", "children"):
            head.append(json.dumps(k) + ": " + json.dumps(s[k], ensure_ascii=False))
    tail = []
    rows = s.get("rows", [])
    rlines = [pad + "    " + _row(r) for r in rows]
    rtext = pad + '  "rows": [' + ("\n" + ",\n".join(rlines) + "\n" + pad + "  ]" if rlines else "]")
    tail.append(rtext)
    if s.get("children"):
        ch = ",\n".join(_section(c, ind + 4) for c in s["children"])
        tail.append(pad + '  "children": [\n' + ch + "\n" + pad + "  ]")
    out.append(pad + "  " + ", ".join(head) + ",")
    out.append(",\n".join(tail))
    out.append(pad + "}")
    return "\n".join(out)


def dump(doc):
    secs = ",\n".join(_section(s, 4) for s in doc["sections"])
    return '{\n  "root": %s,\n  "sections": [\n%s\n  ]\n}\n' % (json.dumps(doc["root"]), secs)
