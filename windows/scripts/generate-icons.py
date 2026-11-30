#!/usr/bin/env python3
"""
Deterministic pure-stdlib icon generator for CaseReaderCN Windows/Cross-Platform client.
Produces:
  - assets/icon.png (512x512 RGBA crisp classical courthouse columns icon)
  - assets/icon.ico (Multi-resolution Windows ICO: 16, 24, 32, 48, 64, 128, 256 PNG frames)
  - assets/tray-icon.png (32x32 crisp tray icon)
Zero third-party dependencies (uses struct, zlib, math only).
"""

import math
import os
import struct
import zlib


def make_png(width: int, height: int, rgba_bytes: bytes) -> bytes:
    assert len(rgba_bytes) == width * height * 4
    raw_rows = bytearray()
    stride = width * 4
    for y in range(height):
        raw_rows.append(0)  # Filter type 0 (None)
        raw_rows.extend(rgba_bytes[y * stride : (y + 1) * stride])

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    idat = zlib.compress(bytes(raw_rows), level=9)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")


def make_ico(png_entries: list[tuple[int, bytes]]) -> bytes:
    count = len(png_entries)
    header = struct.pack("<HHH", 0, 1, count)
    dir_entries = bytearray()
    offset = 6 + count * 16
    payload = bytearray()

    for size, png_data in png_entries:
        w_byte = 0 if size >= 256 else size
        h_byte = 0 if size >= 256 else size
        entry = struct.pack(
            "<BBBBHHII",
            w_byte,
            h_byte,
            0,      # palette count
            0,      # reserved
            1,      # color planes
            32,     # bits per pixel
            len(png_data),
            offset,
        )
        dir_entries.extend(entry)
        payload.extend(png_data)
        offset += len(png_data)

    return header + bytes(dir_entries) + bytes(payload)


def sd_rounded_box(px: float, py: float, cx: float, cy: float, hw: float, hh: float, r: float) -> float:
    qx = abs(px - cx) - (hw - r)
    qy = abs(py - cy) - (hh - r)
    out_dist = math.hypot(max(qx, 0.0), max(qy, 0.0))
    in_dist = min(max(qx, qy), 0.0)
    return out_dist + in_dist - r


def sd_triangle_pediment(px: float, py: float, cx: float, top_y: float, base_y: float, half_w: float) -> float:
    # Symmetric triangle with apex (cx, top_y) and base [cx-half_w, cx+half_w] at base_y
    ax = abs(px - cx)
    if py < top_y:
        return math.hypot(ax, top_y - py)
    if py > base_y:
        return math.hypot(max(ax - half_w, 0.0), py - base_y)
    height = max(base_y - top_y, 1e-6)
    max_x_at_y = half_w * (py - top_y) / height
    # Signed approximate distance to triangle edges
    slope_len = math.hypot(half_w, height)
    edge_dist = (ax - max_x_at_y) * (height / slope_len)
    base_dist = py - base_y
    return max(edge_dist, base_dist)


def render_app_icon(size: int) -> bytes:
    buf = bytearray(size * size * 4)
    inv = 1.0 / size
    aa = 1.35 * inv

    def smooth(d: float) -> float:
        if d <= -aa:
            return 1.0
        if d >= aa:
            return 0.0
        t = (aa - d) / (2.0 * aa)
        return t * t * (3.0 - 2.0 * t)

    col_xs = [0.305, 0.435, 0.565, 0.695]

    for y in range(size):
        ny = (y + 0.5) * inv
        for x in range(size):
            nx = (x + 0.5) * inv

            # 1. Outer rounded-square badge
            d_bg = sd_rounded_box(nx, ny, 0.5, 0.5, 0.455, 0.455, 0.105)
            a_bg = smooth(d_bg)
            if a_bg <= 0.001:
                continue

            # Rich legal navy-indigo vertical gradient + subtle radial glow
            grad_t = min(max((ny - 0.05) / 0.9, 0.0), 1.0)
            radial = max(0.0, 1.0 - math.hypot(nx - 0.5, ny - 0.28) * 1.35)
            r = 24.0 * (1.0 - grad_t) + 13.0 * grad_t + 26.0 * radial
            g = 62.0 * (1.0 - grad_t) + 34.0 * grad_t + 44.0 * radial
            b = 122.0 * (1.0 - grad_t) + 74.0 * grad_t + 58.0 * radial

            # Subtle inner gold hairline frame
            d_inner_outer = sd_rounded_box(nx, ny, 0.5, 0.5, 0.415, 0.415, 0.082)
            d_inner_cut = sd_rounded_box(nx, ny, 0.5, 0.5, 0.404, 0.404, 0.075)
            border_mask = smooth(d_inner_outer) * (1.0 - smooth(d_inner_cut)) * 0.28
            r = r * (1.0 - border_mask) + 236.0 * border_mask
            g = g * (1.0 - border_mask) + 205.0 * border_mask
            b = b * (1.0 - border_mask) + 148.0 * border_mask

            # 2. Courthouse glyph mask (pediment + entablature + 4 columns + 2 base steps)
            d_glyph = 10.0

            # Pediment roof triangle
            d_ped = sd_triangle_pediment(nx, ny, 0.5, 0.195, 0.335, 0.305)
            d_glyph = min(d_glyph, d_ped)

            # Entablature beam below pediment
            d_beam = sd_rounded_box(nx, ny, 0.5, 0.362, 0.285, 0.022, 0.008)
            d_glyph = min(d_glyph, d_beam)

            # 4 classical columns with capitals & bases
            for cx in col_xs:
                d_shaft = sd_rounded_box(nx, ny, cx, 0.535, 0.031, 0.142, 0.008)
                d_cap = sd_rounded_box(nx, ny, cx, 0.400, 0.041, 0.015, 0.005)
                d_cbase = sd_rounded_box(nx, ny, cx, 0.672, 0.041, 0.015, 0.005)
                d_glyph = min(d_glyph, d_shaft, d_cap, d_cbase)

            # Upper & lower steps
            d_step1 = sd_rounded_box(nx, ny, 0.5, 0.715, 0.288, 0.021, 0.008)
            d_step2 = sd_rounded_box(nx, ny, 0.5, 0.766, 0.322, 0.024, 0.009)
            d_glyph = min(d_glyph, d_step1, d_step2)

            # Cutout tympanum emblem inside pediment for crisp architectural detail
            d_tymp = sd_triangle_pediment(nx, ny, 0.5, 0.236, 0.312, 0.185)
            m_glyph = smooth(d_glyph)
            if size >= 32:
                m_tymp = smooth(d_tymp) * 0.45
                m_glyph = max(0.0, m_glyph - m_tymp)

            # Drop shadow behind courthouse glyph
            d_shadow = sd_rounded_box(nx, ny - 0.012, 0.5, 0.52, 0.28, 0.26, 0.04)
            sh = smooth(d_shadow) * 0.16 * (1.0 - m_glyph)
            r *= 1.0 - sh
            g *= 1.0 - sh
            b *= 1.0 - sh

            # Ivory-gold gradient on courthouse glyph
            ivory_t = min(max((ny - 0.19) / 0.60, 0.0), 1.0)
            gr = 252.0 * (1.0 - ivory_t) + 236.0 * ivory_t
            gg = 247.0 * (1.0 - ivory_t) + 221.0 * ivory_t
            gb = 235.0 * (1.0 - ivory_t) + 190.0 * ivory_t

            # Warm gold accent bar along step2 bottom
            d_gold_bar = sd_rounded_box(nx, ny, 0.5, 0.766, 0.322, 0.024, 0.009)
            gold_m = smooth(d_gold_bar)
            if gold_m > 0.01:
                gr = gr * (1.0 - gold_m * 0.35) + 224.0 * (gold_m * 0.35)
                gg = gg * (1.0 - gold_m * 0.35) + 172.0 * (gold_m * 0.35)
                gb = gb * (1.0 - gold_m * 0.35) + 84.0 * (gold_m * 0.35)

            r = r * (1.0 - m_glyph) + gr * m_glyph
            g = g * (1.0 - m_glyph) + gg * m_glyph
            b = b * (1.0 - m_glyph) + gb * m_glyph

            idx = (y * size + x) * 4
            buf[idx] = max(0, min(255, int(round(r))))
            buf[idx + 1] = max(0, min(255, int(round(g))))
            buf[idx + 2] = max(0, min(255, int(round(b))))
            buf[idx + 3] = max(0, min(255, int(round(a_bg * 255.0))))

    return bytes(buf)


def main() -> None:
    win_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    assets_dir = os.path.join(win_root, "assets")
    os.makedirs(assets_dir, exist_ok=True)

    # 512x512 master PNG
    png_512 = make_png(512, 512, render_app_icon(512))
    icon_png_path = os.path.join(assets_dir, "icon.png")
    with open(icon_png_path, "wb") as f:
        f.write(png_512)

    # Multi-resolution Windows ICO (16, 24, 32, 48, 64, 128, 256)
    ico_sizes = [16, 24, 32, 48, 64, 128, 256]
    ico_entries = [(sz, make_png(sz, sz, render_app_icon(sz))) for sz in ico_sizes]
    ico_bytes = make_ico(ico_entries)
    icon_ico_path = os.path.join(assets_dir, "icon.ico")
    with open(icon_ico_path, "wb") as f:
        f.write(ico_bytes)

    # 32x32 tray icon
    tray_32 = dict(ico_entries)[32]
    tray_png_path = os.path.join(assets_dir, "tray-icon.png")
    with open(tray_png_path, "wb") as f:
        f.write(tray_32)

    print(
        f"[generate-icons] Wrote icon.png ({len(png_512)} B), "
        f"icon.ico ({len(ico_bytes)} B, sizes={ico_sizes}), "
        f"tray-icon.png ({len(tray_32)} B)"
    )


if __name__ == "__main__":
    main()
