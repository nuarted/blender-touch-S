"""Pixels of the app's pictures, and the contrast of a label on what is under it (no library
but zlib: the bench's Python has none for images)."""

import struct
import zlib
from collections import Counter


def load(path):
    """A PNG of 8 or 16 bits a channel (the app writes 16), not interlaced: (width, height, rows
    of bytes, bytes a pixel, bytes a channel)."""
    data = open(path, "rb").read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG: %s" % path
    at, packed, width, height, kind = 8, b"", 0, 0, 0
    while at < len(data):
        length, name = struct.unpack(">I4s", data[at:at + 8])
        body = data[at + 8:at + 8 + length]
        if name == b"IHDR":
            width, height, depth, kind, _, _, interlace = struct.unpack(">IIBBBBB", body)
            assert depth in (8, 16) and interlace == 0, "PNG depth %d, interlace %d" % (depth, interlace)
        elif name == b"IDAT":
            packed += body
        at += 12 + length
    bpc = depth // 8
    bpp = {0: 1, 2: 3, 4: 2, 6: 4}[kind] * bpc
    raw = zlib.decompress(packed)
    stride = width * bpp
    rows, before, at = [], bytearray(stride), 0
    for _ in range(height):
        how = raw[at]
        line = bytearray(raw[at + 1:at + 1 + stride])
        at += 1 + stride
        if how == 1:
            for x in range(bpp, stride):
                line[x] = (line[x] + line[x - bpp]) & 255
        elif how == 2:
            for x in range(stride):
                line[x] = (line[x] + before[x]) & 255
        elif how == 3:
            for x in range(stride):
                left = line[x - bpp] if x >= bpp else 0
                line[x] = (line[x] + ((left + before[x]) >> 1)) & 255
        elif how == 4:
            for x in range(stride):
                a = line[x - bpp] if x >= bpp else 0
                b = before[x]
                c = before[x - bpp] if x >= bpp else 0
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                line[x] = (line[x] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(line)
        before = line
    return width, height, rows, bpp, bpc


def luminance(colour):
    """Relative luminance (WCAG 2) of an sRGB colour, 0 to 255 a channel."""
    def linear(v):
        v /= 255.0
        return v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4
    return 0.2126 * linear(colour[0]) + 0.7152 * linear(colour[1]) + 0.0722 * linear(colour[2])


def contrast(a, b):
    """The contrast ratio (WCAG 2) of two colours."""
    la, lb = luminance(a), luminance(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)


def label_contrast(path, frame, ink, scale=None):
    """In `frame` (screen points) of the picture at `path`: the ground is the commonest colour,
    the label the pixels nearest `ink` (the colour the label is drawn in; its edges are
    blended, so the nearest are taken, not an exact match). Returns (ground, label, ratio)."""
    image = load(path)
    width, height, rows, bpp, bpc = image
    if scale is None:
        scale = 2.0 if width > 2000 else 1.0
    x0, y0, w, h = [int(round(v * scale)) for v in frame]
    pixels = []
    for y in range(max(0, y0), min(height, y0 + h)):
        row = rows[y]
        for x in range(max(0, x0), min(width, x0 + w)):
            # (16 bits: the high byte comes first.)
            pixels.append((row[x * bpp], row[x * bpp + bpc], row[x * bpp + 2 * bpc]))
    assert pixels, "the frame %r is outside the picture" % (frame,)
    buckets = Counter((p[0] // 8, p[1] // 8, p[2] // 8) for p in pixels)
    key = buckets.most_common(1)[0][0]
    ground = [p for p in pixels if (p[0] // 8, p[1] // 8, p[2] // 8) == key]
    ground = tuple(sum(p[i] for p in ground) // len(ground) for i in range(3))
    pixels.sort(key=lambda p: sum((p[i] - ink[i]) ** 2 for i in range(3)))
    nearest = pixels[:max(20, len(pixels) // 400)]
    label = tuple(sorted(p[i] for p in nearest)[len(nearest) // 2] for i in range(3))
    return ground, label, contrast(ground, label)
