#!/usr/bin/env python3
"""Generates icon-180.png / icon-512.png (rounded square, pulse line, green dot). Stdlib only."""
import math, struct, sys, zlib

def seg_dist(px, py, ax, ay, bx, by):
    dx, dy = bx - ax, by - ay
    t = max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy or 1)))
    return math.hypot(px - ax - t * dx, py - ay - t * dy)

def render(n):
    pts = [(.14, .54), (.34, .54), (.43, .30), (.54, .72), (.62, .44), (.68, .54), (.86, .54)]
    pts = [(x * n, y * n) for x, y in pts]
    r, w = (0 if n == 180 else n * .22), n * .045
    rows = []
    for y in range(n):
        row = bytearray()
        for x in range(n):
            # rounded square alpha
            qx, qy = abs(x + .5 - n / 2) - (n / 2 - r), abs(y + .5 - n / 2) - (n / 2 - r)
            d = math.hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - r
            a = max(0, min(1, .5 - d))
            t = (x + y) / (2 * n)
            col = (int(15 + 14 * t), int(23 + 70 * t), int(42 + 170 * t))          # dark navy -> blue
            dist = min(seg_dist(x + .5, y + .5, *pts[i], *pts[i + 1]) for i in range(len(pts) - 1))
            k = max(0, min(1, w - dist + .5))
            col = tuple(int(c * (1 - k) + 255 * k) for c in col)
            dd = math.hypot(x + .5 - .86 * n, y + .5 - .30 * n)
            k2 = max(0, min(1, n * .045 - dd + .5))
            col = tuple(int(c * (1 - k2) + g * k2) for c, g in zip(col, (74, 222, 128)))
            row += bytes((*col, int(255 * a)))
        rows.append(b"\x00" + bytes(row))
    raw = b"".join(rows)
    def chunk(t, d):
        c = struct.pack(">I", len(d)) + t + d
        return c + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", n, n, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")

for n in (180, 512):
    open("icon-%d.png" % n, "wb").write(render(n))
print("ok")
