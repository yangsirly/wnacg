#!/usr/bin/env python3
"""Rebuild wnacg's open-book launcher artwork using only Python 3's stdlib.

Run scripts/build_launcher_icons.py --write (with python3) to regenerate;
use --check to compare the checked-in artwork without touching the tree.
"""

import argparse
from functools import lru_cache
from math import ceil, cos, pi, sin
from pathlib import Path
from struct import pack, unpack
from zlib import compress, crc32, decompress, error as zlib_error


# Original open-book geometry on a 1024-unit square. The short center gutter,
# offset cover, and notched bookmark keep the shape legible at 16 px.
INK = (39, 56, 66, 255)
COVER = (120, 161, 146, 255)
LEFT = (249, 246, 233, 255)
RIGHT = (238, 238, 221, 255)
DETAIL = (145, 169, 154, 255)
TRANSPARENT = (0, 0, 0, 0)
PALETTE = (TRANSPARENT, INK, COVER, LEFT, RIGHT, DETAIL)
COVER_SHAPE = (
    (203, 332), (250, 321), (319, 336), (512, 403), (705, 336),
    (774, 321), (821, 332), (821, 676), (807, 704), (779, 718),
    (658, 715), (602, 721), (558, 735), (512, 758), (466, 735),
    (422, 721), (366, 715), (245, 718), (217, 704), (203, 676),
)
LEFT_PAGE = (
    (237, 301), (277, 290), (322, 286), (366, 289), (414, 299),
    (457, 315), (500, 341), (500, 718), (460, 697), (418, 682),
    (375, 673), (330, 669), (284, 671), (237, 680),
)
RIGHT_PAGE = tuple((1024 - x, y) for x, y in LEFT_PAGE)
BOOK = (
    (2, COVER_SHAPE),
    (3, LEFT_PAGE),
    (4, RIGHT_PAGE),
    (5, ((285, 403), (348, 400), (399, 407), (448, 422),
         (448, 443), (396, 428), (348, 422), (285, 425))),
    (5, ((285, 472), (346, 470), (398, 477), (448, 492),
         (448, 514), (396, 498), (346, 492), (285, 494))),
    (2, ((674, 287), (724, 287), (724, 433), (699, 417), (674, 431))),
)

ANDROID = Path("android/app/src/main/res")
IOS = Path("ios/Runner/Assets.xcassets/AppIcon.appiconset")
MACOS = Path("macos/Runner/Assets.xcassets/AppIcon.appiconset")
WINDOWS = Path("windows/runner/resources/app_icon.ico")
DENSITIES = (("mdpi", 48), ("hdpi", 72), ("xhdpi", 96),
             ("xxhdpi", 144), ("xxxhdpi", 192))
IOS_SLOTS = ((20, (1, 2, 3)), (29, (1, 2, 3)), (40, (1, 2, 3)),
             (60, (2, 3)), (76, (1, 2)), (83.5, (2,)), (1024, (1,)))
MACOS_SIZES = (16, 32, 64, 128, 256, 512, 1024)
WINDOWS_SIZES = (32, 64, 128, 256)
SAMPLES = 4


def rounded_tile():
    """Rounded launcher tile; iOS applies its own mask to a full-bleed tile."""
    radius = 220
    low, high = 12 + radius, 1012 - radius
    corners = ((high, low), (high, high), (low, high), (low, low))
    return tuple(
        (round(cx + radius * cos(angle)), round(cy + radius * sin(angle)))
        for quarter, (cx, cy) in enumerate(corners)
        for step in range(17)
        for angle in ((quarter - 1) * pi / 2 + step * pi / 32,)
    )


def intersections(edges, y):
    """Even/odd rule at a subpixel center, omitting upper edge endpoints."""
    values = []
    for (ax, ay), (bx, by) in edges:
        if min(ay, by) <= y < max(ay, by):
            values.append(ax + (y - ay) * (bx - ax) / (by - ay))
    return sorted(values)


@lru_cache(maxsize=None)
def render(side, opaque):
    """Straight RGBA pixels after 4x4 area supersampling in premultiplied form."""
    tile = ((0, 0), (1024, 0), (1024, 1024), (0, 1024)) if opaque else rounded_tile()
    shapes = tuple(
        (color, tuple(zip(points, points[1:] + points[:1])))
        for color, points in ((1, tile),) + BOOK
    )
    width = side * SAMPLES
    scale = width / 1024
    solid = {bytes((i,)) * SAMPLES: bytes(rgba) for i, rgba in enumerate(PALETTE)}
    output = bytearray()
    square = SAMPLES * SAMPLES
    for row in range(side):
        samples = []
        for sy in range(row * SAMPLES, (row + 1) * SAMPLES):
            line = bytearray(width)
            y = (sy + 0.5) / scale
            for color, edges in shapes:
                xs = intersections(edges, y)
                for low, high in zip(xs[::2], xs[1::2]):
                    start = max(0, ceil(low * scale - 0.5))
                    end = min(width, ceil(high * scale - 0.5))
                    line[start:end] = bytes((color,)) * (end - start)
            samples.append(bytes(line))
        for x in range(0, width, SAMPLES):
            group = [line[x:x + SAMPLES] for line in samples]
            if group[0] in solid and all(part == group[0] for part in group[1:]):
                output.extend(solid[group[0]])
                continue
            pixels = [PALETTE[i] for part in group for i in part]
            alpha = sum(px[3] for px in pixels)
            if alpha:
                output.extend((sum(px[channel] * px[3] for px in pixels) + alpha // 2) // alpha
                              for channel in range(3))
                output.append((alpha + square // 2) // square)
            else:
                output.extend(TRANSPARENT)
    return bytes(output)


def png_chunk(kind, data):
    return pack(">I", len(data)) + kind + data + pack(">I", crc32(kind + data))


def png(side, opaque=False):
    pixels = render(side, opaque)
    channels = 3 if opaque else 4
    stride = side * 4
    raw = bytearray()
    for y in range(side):
        rgba = pixels[y * stride:(y + 1) * stride]
        raw.append(0)  # PNG filter type None
        if opaque:
            rgb = bytearray(side * 3)
            rgb[0::3], rgb[1::3], rgb[2::3] = rgba[0::4], rgba[1::4], rgba[2::4]
            raw.extend(rgb)
        else:
            raw.extend(rgba)
    return (b"\x89PNG\r\n\x1a\n"
            + png_chunk(b"IHDR", pack(">IIBBBBB", side, side, 8, 2 if channels == 3 else 6, 0, 0, 0))
            + png_chunk(b"IDAT", compress(raw, level=9))
            + png_chunk(b"IEND", b""))


def dib(side):
    """Uncompressed bottom-up BGRA and a DWORD-aligned 1-bit AND mask."""
    rgba = render(side, False)
    stride = side * 4
    mask_stride = (side + 31) // 32 * 4
    color = bytearray()
    mask = bytearray(side * mask_stride)
    for row in range(side):
        y = side - 1 - row
        source = rgba[y * stride:(y + 1) * stride]
        bgra = bytearray(source)
        bgra[0::4], bgra[2::4] = source[2::4], source[0::4]
        color.extend(bgra)
        for x, alpha in enumerate(source[3::4]):
            if alpha == 0:
                mask[row * mask_stride + x // 8] |= 1 << (7 - x % 8)
    header = pack("<IiiHHIIiiII", 40, side, side * 2, 1, 32, 0, len(color), 0, 0, 0, 0)
    return header + color + mask


def ico():
    entries = bytearray()
    data = bytearray()
    offset = 6 + len(WINDOWS_SIZES) * 16
    for side in WINDOWS_SIZES:
        pixels = dib(side)
        dim = side if side < 256 else 0  # zero is the ICO encoding of 256 px
        entries.extend(pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(pixels), offset + len(data)))
        data.extend(pixels)
    return pack("<HHH", 0, 1, len(WINDOWS_SIZES)) + entries + data


def assets():
    for density, side in DENSITIES:
        yield ANDROID / f"mipmap-{density}/ic_launcher.png", png(side)
    for points, scales in IOS_SLOTS:
        for scale in scales:
            yield IOS / f"Icon-App-{points}x{points}@{scale}x.png", png(int(points * scale), opaque=True)
    for side in MACOS_SIZES:
        yield MACOS / f"app_icon_{side}.png", png(side)
    yield WINDOWS, ico()
    # Linux build and release both consume this path for the AppImage.
    yield Path("lib/assets/icon.png"), png(144)


def png_payload(data):
    """Return (IHDR, decompressed IDAT) after validating PNG framing and CRCs."""
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        return None
    pos = 8
    ihdr = None
    idat = bytearray()
    saw_iend = False
    while pos + 12 <= len(data):
        length, kind = unpack(">I4s", data[pos:pos + 8])
        end = pos + 8 + length
        if end + 4 > len(data):
            return None
        chunk = data[pos + 8:end]
        (checksum,) = unpack(">I", data[end:end + 4])
        if (crc32(kind + chunk) & 0xFFFFFFFF) != checksum:
            return None
        pos = end + 4
        if kind == b"IHDR":
            if ihdr is not None or length != 13:
                return None
            ihdr = chunk
        elif kind == b"IDAT":
            if ihdr is None:
                return None
            idat.extend(chunk)
        elif kind == b"IEND":
            if length != 0 or pos != len(data):
                return None
            saw_iend = True
        else:
            return None
    if ihdr is None or not idat or not saw_iend:
        return None
    try:
        return ihdr, decompress(bytes(idat))
    except zlib_error:
        return None


def asset_matches(relative, actual, expected):
    """Compare PNGs by IHDR and decoded scanlines to ignore zlib version drift."""
    if relative.suffix == ".png":
        actual_payload = png_payload(actual)
        return actual_payload is not None and actual_payload == png_payload(expected)
    return actual == expected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", action="store_true", help="fail on missing or different assets")
    mode.add_argument("--write", action="store_true", help="regenerate launcher assets")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args()
    count = 0
    differences = []
    for relative, expected in assets():
        path = args.root / relative
        count += 1
        if args.check:
            if not path.is_file() or not asset_matches(relative, path.read_bytes(), expected):
                differences.append(relative)
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(expected)
    if differences:
        for path in differences:
            print(f"Differs: {path.as_posix()}")
        return 1
    print(f"{'Verified' if args.check else 'Generated'} {count} launcher assets.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
