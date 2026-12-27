#!/usr/bin/env python3
"""Standalone GOAL M4 real-file readability, cancellation & cleanup acceptance verifier.

It:
  1. Reuses existing unit and screen widget tests (`test/export_test.dart` and
     `test/export_screens_test.dart`).
  2. Generates non-sensitive synthetic multi-format page fixtures with explicit
     spatial color/dimension identifiers in an isolated temporary directory.
  3. Invokes the real application export facade (`methods.exportToDir`) and
     screens (`ExportsScreen` / `ExportingScreen`) via
     `flutter test --no-pub tool/export_acceptance_runner_test.dart` (offline).
  4. Independently extracts/verifies `.jpegs.zip` and `.cbz` with Python
     `zipfile` + `Pillow` (CRC32, byte SHA-256, dimensions, 5-zone colors).
  5. Independently parses and renders `.pdf` with `pypdf (strict=True)`,
     Poppler `pdfinfo`, and Poppler `pdftoppm -png -r 72` + `Pillow` pixel
     verification (page order, orientation, dimensions, color & alpha fidelity),
     and independently verifies books preserved across mid-batch cancellation.
  6. Verifies cooperative mid-export cancellation (UI button & Back navigation),
     completed-only selection filtering, and safe on-demand orphan temp-file
     recovery after abrupt process termination without touching user files.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import warnings
import zipfile
from pathlib import Path
from typing import Any

from PIL import Image
from pypdf import PdfReader


REPO_ROOT = Path(__file__).resolve().parent.parent


def default_flutter_bin() -> str:
    temp_dir = os.environ.get("TEMP") or tempfile.gettempdir()
    candidate = Path(temp_dir) / "wnacg-tools" / "flutter" / "bin" / (
        "flutter.bat" if os.name == "nt" else "flutter"
    )
    if candidate.exists():
        return str(candidate)
    found = shutil.which("flutter")
    if found:
        return found
    raise FileNotFoundError(f"Flutter SDK not found at {candidate} or PATH")


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def draw_5zone_image(
    mode: str,
    width: int,
    height: int,
    zones: dict[str, Any],
) -> Image.Image:
    """Create a synthetic page with 4 distinct quadrants + center marker."""
    img = Image.new(mode, (width, height))
    px = img.load()
    mid_x = width // 2
    mid_y = height // 2
    cx0, cx1 = width // 3, (2 * width) // 3
    cy0, cy1 = height // 3, (2 * height) // 3

    tl = zones["tl"]
    tr = zones["tr"]
    bl = zones["bl"]
    br = zones["br"]
    center = zones["center"]

    for y in range(height):
        for x in range(width):
            if cx0 <= x < cx1 and cy0 <= y < cy1:
                px[x, y] = center
            elif y < mid_y and x < mid_x:
                px[x, y] = tl
            elif y < mid_y and x >= mid_x:
                px[x, y] = tr
            elif y >= mid_y and x < mid_x:
                px[x, y] = bl
            else:
                px[x, y] = br
    return img


def draw_3band_banner(
    width: int,
    height: int,
    left_rgb: tuple[int, int, int],
    mid_rgb: tuple[int, int, int],
    right_rgb: tuple[int, int, int],
) -> Image.Image:
    img = Image.new("RGB", (width, height), mid_rgb)
    third = width // 3
    left_block = Image.new("RGB", (third, height), left_rgb)
    right_block = Image.new("RGB", (width - 2 * third, height), right_rgb)
    img.paste(left_block, (0, 0))
    img.paste(right_block, (2 * third, 0))
    return img


def sample_zone_avg(
    img: Image.Image,
    zone: str,
    patch_radius: int = 3,
) -> tuple[float, ...]:
    """Sample average pixel value well inside a zone to avoid edge bleed."""
    w, h = img.size
    points = {
        "tl": (w // 6, h // 6),
        "tr": (w - w // 6 - 1, h // 6),
        "bl": (w // 6, h - h // 6 - 1),
        "br": (w - w // 6 - 1, h - h // 6 - 1),
        "center": (w // 2, h // 2),
        "left": (w // 6, h // 2),
        "mid": (w // 2, h // 2),
        "right": (w - w // 6 - 1, h // 2),
    }
    cx, cy = points[zone]
    px = img.load()
    x0 = max(0, cx - patch_radius)
    x1 = min(w - 1, cx + patch_radius)
    y0 = max(0, cy - patch_radius)
    y1 = min(h - 1, cy + patch_radius)

    channels = len(img.getbands())
    totals = [0.0] * channels
    count = 0
    for y in range(y0, y1 + 1):
        for x in range(x0, x1 + 1):
            val = px[x, y]
            if channels == 1:
                totals[0] += float(val)
            else:
                for c in range(channels):
                    totals[c] += float(val[c])
            count += 1
    return tuple(t / count for t in totals)


def assert_color_close(
    actual: tuple[float, ...],
    expected: tuple[int, ...],
    tolerance: float,
    context: str,
) -> None:
    if len(actual) != len(expected):
        raise AssertionError(
            f"{context}: channel mismatch actual={actual} expected={expected}"
        )
    diffs = [abs(a - e) for a, e in zip(actual, expected)]
    if max(diffs) > tolerance:
        raise AssertionError(
            f"{context}: color mismatch actual={tuple(round(x, 2) for x in actual)} "
            f"expected={expected} max_diff={max(diffs):.2f} tol={tolerance}"
        )


def build_fixtures(workspace: Path) -> dict[str, Any]:
    fixtures_dir = workspace / "fixtures"
    fixtures_dir.mkdir(parents=True, exist_ok=True)

    # 9 distinct pages covering all formats sniffed/decoded by export.dart.
    # Logical order is ascending by pageIndex; manifest will scramble insertion.
    page_specs: list[dict[str, Any]] = [
        {
            "logicalOrder": 1,
            "pageIndex": 0,
            "kind": "baseline_jpeg",
            "expectedExt": "jpg",
            "width": 160,
            "height": 120,
            "mode": "RGB",
            "zones": {
                "tl": (220, 30, 30),
                "tr": (30, 200, 40),
                "bl": (30, 60, 220),
                "br": (235, 215, 30),
                "center": (245, 245, 245),
            },
            "pdfExpectedRgb": {
                "tl": (220, 30, 30),
                "tr": (30, 200, 40),
                "bl": (30, 60, 220),
                "br": (235, 215, 30),
                "center": (245, 245, 245),
            },
            "pdfFilter": "/DCTDecode",
            "pdfColorSpace": "/DeviceRGB",
            "zipTolerance": 8.0,
            "pdfTolerance": 10.0,
            "storageRelPath": "downloads/9001/slot_a_noext",
            "useRelativePath": False,
        },
        {
            "logicalOrder": 2,
            "pageIndex": 1,
            "kind": "grayscale_jpeg",
            "expectedExt": "jpg",
            "width": 120,
            "height": 180,
            "mode": "L",
            "zones": {
                "tl": 32,
                "tr": 96,
                "bl": 160,
                "br": 224,
                "center": 128,
            },
            "pdfExpectedRgb": {
                "tl": (32, 32, 32),
                "tr": (96, 96, 96),
                "bl": (160, 160, 160),
                "br": (224, 224, 224),
                "center": (128, 128, 128),
            },
            "pdfFilter": "/DCTDecode",
            "pdfColorSpace": "/DeviceGray",
            "zipTolerance": 6.0,
            "pdfTolerance": 8.0,
            "storageRelPath": "downloads/9001/slot_b.bin",
            "useRelativePath": True,
        },
        {
            "logicalOrder": 3,
            "pageIndex": 2,
            "kind": "progressive_jpeg",
            "expectedExt": "jpg",
            "width": 140,
            "height": 140,
            "mode": "RGB",
            "zones": {
                "tl": (210, 30, 190),
                "tr": (30, 200, 210),
                "bl": (235, 120, 25),
                "br": (25, 40, 140),
                "center": (200, 200, 200),
            },
            "pdfExpectedRgb": {
                "tl": (210, 30, 190),
                "tr": (30, 200, 210),
                "bl": (235, 120, 25),
                "br": (25, 40, 140),
                "center": (200, 200, 200),
            },
            "pdfFilter": "/DCTDecode",
            "pdfColorSpace": "/DeviceRGB",
            "zipTolerance": 8.0,
            "pdfTolerance": 10.0,
            "storageRelPath": "downloads/9001/slot_c_prog",
            "useRelativePath": False,
        },
        {
            "logicalOrder": 4,
            "pageIndex": 5,
            "kind": "opaque_png",
            "expectedExt": "png",
            "width": 180,
            "height": 100,
            "mode": "RGB",
            "zones": {
                "tl": (20, 160, 150),
                "tr": (240, 95, 80),
                "bl": (130, 45, 190),
                "br": (150, 220, 40),
                "center": (40, 40, 40),
            },
            "pdfExpectedRgb": {
                "tl": (20, 160, 150),
                "tr": (240, 95, 80),
                "bl": (130, 45, 190),
                "br": (150, 220, 40),
                "center": (40, 40, 40),
            },
            "pdfFilter": "/FlateDecode",
            "pdfColorSpace": "/DeviceRGB",
            "zipTolerance": 0.0,
            "pdfTolerance": 1.0,
            "storageRelPath": "downloads/9001/slot_d.raw",
            "useRelativePath": True,
        },
        {
            "logicalOrder": 5,
            "pageIndex": 7,
            "kind": "alpha_png",
            "expectedExt": "png",
            "width": 100,
            "height": 160,
            "mode": "RGBA",
            "zones": {
                "tl": (200, 20, 20, 255),
                "tr": (20, 20, 220, 0),      # fully transparent -> white in PDF
                "bl": (0, 128, 0, 128),      # 50% green over white -> ~(127, 191, 127)
                "br": (20, 20, 20, 255),
                "center": (255, 0, 0, 64),   # 25% red over white -> ~(255, 191, 191)
            },
            "pdfExpectedRgb": {
                "tl": (200, 20, 20),
                "tr": (255, 255, 255),
                "bl": (127, 191, 127),
                "br": (20, 20, 20),
                "center": (255, 191, 191),
            },
            "pdfFilter": "/FlateDecode",
            "pdfColorSpace": "/DeviceRGB",
            "zipTolerance": 0.0,
            "pdfTolerance": 2.0,
            "storageRelPath": "downloads/9001/slot_e.png",
            "useRelativePath": False,
        },
        {
            "logicalOrder": 6,
            "pageIndex": 10,
            "kind": "lossless_webp",
            "expectedExt": "webp",
            "width": 150,
            "height": 110,
            "mode": "RGB",
            "zones": {
                "tl": (230, 180, 30),
                "tr": (180, 25, 55),
                "bl": (70, 175, 240),
                "br": (35, 125, 55),
                "center": (110, 110, 110),
            },
            "pdfExpectedRgb": {
                "tl": (230, 180, 30),
                "tr": (180, 25, 55),
                "bl": (70, 175, 240),
                "br": (35, 125, 55),
                "center": (110, 110, 110),
            },
            "pdfFilter": "/FlateDecode",
            "pdfColorSpace": "/DeviceRGB",
            "zipTolerance": 0.0,
            "pdfTolerance": 1.0,
            "storageRelPath": "downloads/9001/slot_f_webp",
            "useRelativePath": True,
        },
        {
            "logicalOrder": 7,
            "pageIndex": 12,
            "kind": "lossy_webp",
            "expectedExt": "webp",
            "width": 110,
            "height": 150,
            "mode": "RGB",
            "zones": {
                "tl": (65, 50, 185),
                "tr": (90, 225, 165),
                "bl": (240, 160, 40),
                "br": (225, 85, 145),
                "center": (240, 235, 210),
            },
            "pdfExpectedRgb": {
                "tl": (65, 50, 185),
                "tr": (90, 225, 165),
                "bl": (240, 160, 40),
                "br": (225, 85, 145),
                "center": (240, 235, 210),
            },
            "pdfFilter": "/FlateDecode",
            "pdfColorSpace": "/DeviceRGB",
            "zipTolerance": 10.0,
            "pdfTolerance": 10.0,
            "storageRelPath": "downloads/9001/slot_g.webp",
            "useRelativePath": False,
        },
        {
            "logicalOrder": 8,
            "pageIndex": 15,
            "kind": "bmp",
            "expectedExt": "bmp",
            "width": 130,
            "height": 130,
            "mode": "RGB",
            "zones": {
                "tl": (15, 95, 175),
                "tr": (195, 130, 15),
                "bl": (145, 20, 95),
                "br": (45, 185, 115),
                "center": (230, 230, 230),
            },
            "pdfExpectedRgb": {
                "tl": (15, 95, 175),
                "tr": (195, 130, 15),
                "bl": (145, 20, 95),
                "br": (45, 185, 115),
                "center": (230, 230, 230),
            },
            "pdfFilter": "/FlateDecode",
            "pdfColorSpace": "/DeviceRGB",
            "zipTolerance": 0.0,
            "pdfTolerance": 1.0,
            "storageRelPath": "downloads/9001/slot_h_bmp",
            "useRelativePath": True,
        },
        {
            "logicalOrder": 9,
            "pageIndex": 20,
            "kind": "gif",
            "expectedExt": "gif",
            "width": 124,
            "height": 96,
            "mode": "RGB",
            "zones": {
                "tl": (255, 0, 128),
                "tr": (0, 255, 128),
                "bl": (128, 0, 255),
                "br": (255, 128, 0),
                "center": (0, 128, 255),
            },
            "pdfExpectedRgb": {
                "tl": (255, 0, 128),
                "tr": (0, 255, 128),
                "bl": (128, 0, 255),
                "br": (255, 128, 0),
                "center": (0, 128, 255),
            },
            "pdfFilter": "/FlateDecode",
            "pdfColorSpace": "/DeviceRGB",
            "zipTolerance": 2.0,
            "pdfTolerance": 2.0,
            "storageRelPath": "downloads/9001/slot_i.gif",
            "useRelativePath": False,
        },
    ]

    for spec in page_specs:
        filename = f"p{spec['logicalOrder']:02d}_{spec['kind']}.{spec['expectedExt']}"
        out_path = fixtures_dir / filename
        img = draw_5zone_image(
            spec["mode"], spec["width"], spec["height"], spec["zones"]
        )
        kind = spec["kind"]
        if kind == "baseline_jpeg":
            img.save(out_path, format="JPEG", quality=95, subsampling=0)
        elif kind == "grayscale_jpeg":
            img.save(out_path, format="JPEG", quality=95)
        elif kind == "progressive_jpeg":
            img.save(
                out_path, format="JPEG", quality=95, subsampling=0, progressive=True
            )
        elif kind in ("opaque_png", "alpha_png"):
            img.save(out_path, format="PNG")
        elif kind == "lossless_webp":
            img.save(out_path, format="WEBP", lossless=True)
        elif kind == "lossy_webp":
            img.save(out_path, format="WEBP", lossless=False, quality=92)
        elif kind == "bmp":
            img.save(out_path, format="BMP")
        elif kind == "gif":
            img.convert("P", palette=Image.ADAPTIVE, colors=16).save(
                out_path, format="GIF"
            )
        else:
            raise ValueError(f"Unknown kind: {kind}")

        spec["fixtureFile"] = filename
        spec["sha256"] = sha256_file(out_path)
        spec["sizeBytes"] = out_path.stat().st_size

    # Oversized comic (15000 x 30 JPEG -> tests _maxPdfPagePoints = 14400.0 scaling).
    oversized_path = fixtures_dir / "oversized_banner.jpg"
    oversized_img = draw_3band_banner(
        15000, 30, (220, 35, 35), (35, 200, 45), (35, 70, 225)
    )
    oversized_img.save(oversized_path, format="JPEG", quality=92, subsampling=0)
    oversized_spec = {
        "pageIndex": 0,
        "fixtureFile": "oversized_banner.jpg",
        "storageRelPath": "downloads/9002/banner.jpg",
        "width": 15000,
        "height": 30,
        "useRelativePath": False,
    }

    # Mid-batch failure pair: 9003 valid, 9004 corrupt 2nd page.
    corrupt_path = fixtures_dir / "corrupt.bin"
    corrupt_path.write_bytes(b"NOT_A_VALID_IMAGE_PAYLOAD_FOR_CLEANUP_TEST")

    # Scramble insertion order for comic 9001 to verify DB page_index ASC sorting.
    scrambled_indices = [6, 2, 8, 0, 4, 1, 5, 3, 7]
    scrambled_pages = [
        {
            "pageIndex": page_specs[i]["pageIndex"],
            "fixtureFile": page_specs[i]["fixtureFile"],
            "storageRelPath": page_specs[i]["storageRelPath"],
            "width": page_specs[i]["width"],
            "height": page_specs[i]["height"],
            "useRelativePath": page_specs[i]["useRelativePath"],
        }
        for i in scrambled_indices
    ]

    manifest = {
        "mainComicId": 9001,
        "oversizedComicId": 9002,
        "batchOkComicId": 9003,
        "batchCorruptComicId": 9004,
        "comics": [
            {
                "id": 9001,
                "title": "Acceptance Sample Comic",
                "pages": scrambled_pages,
            },
            {
                "id": 9002,
                "title": "Oversized Page Comic",
                "pages": [oversized_spec],
            },
            {
                "id": 9003,
                "title": "Batch Valid Comic",
                "pages": [
                    {
                        "pageIndex": 0,
                        "fixtureFile": page_specs[3]["fixtureFile"],
                        "storageRelPath": "downloads/9003/p0.png",
                        "width": page_specs[3]["width"],
                        "height": page_specs[3]["height"],
                        "useRelativePath": False,
                    }
                ],
            },
            {
                "id": 9004,
                "title": "Batch Corrupt Comic",
                "pages": [
                    {
                        "pageIndex": 0,
                        "fixtureFile": page_specs[3]["fixtureFile"],
                        "storageRelPath": "downloads/9004/p0.png",
                        "width": page_specs[3]["width"],
                        "height": page_specs[3]["height"],
                        "useRelativePath": False,
                    },
                    {
                        "pageIndex": 1,
                        "fixtureFile": "corrupt.bin",
                        "storageRelPath": "downloads/9004/p1.bin",
                        "width": 0,
                        "height": 0,
                        "useRelativePath": False,
                    },
                ],
            },
        ],
    }

    (workspace / "manifest.json").write_text(
        json.dumps(manifest, indent=2), encoding="utf-8"
    )
    return {"pageSpecs": page_specs, "manifest": manifest}


def verify_zip_archive(
    archive_path: Path,
    page_specs: list[dict[str, Any]],
    extract_dir: Path,
) -> dict[str, Any]:
    extract_dir.mkdir(parents=True, exist_ok=True)
    if not archive_path.exists():
        raise AssertionError(f"Expected archive not found: {archive_path}")

    with zipfile.ZipFile(archive_path, "r") as zf:
        bad_entry = zf.testzip()
        if bad_entry is not None:
            raise AssertionError(f"{archive_path.name}: CRC failure at {bad_entry}")

        infos = [info for info in zf.infolist() if not info.is_dir()]
        expected_names = [
            f"{spec['logicalOrder']:04d}.{spec['expectedExt']}"
            for spec in page_specs
        ]
        actual_names = [info.filename for info in infos]
        if actual_names != expected_names:
            raise AssertionError(
                f"{archive_path.name}: entry order/names mismatch "
                f"actual={actual_names} expected={expected_names}"
            )

        page_results = []
        for info, spec in zip(infos, page_specs):
            if "/" in info.filename or "\\" in info.filename or ".." in info.filename:
                raise AssertionError(f"Unsafe zip entry name: {info.filename}")
            if info.compress_type != zipfile.ZIP_STORED:
                raise AssertionError(
                    f"{archive_path.name}/{info.filename}: expected ZIP_STORED(0), "
                    f"got {info.compress_type}"
                )

            extracted = extract_dir / info.filename
            data = zf.read(info.filename)
            extracted.write_bytes(data)

            actual_sha = hashlib.sha256(data).hexdigest()
            if actual_sha != spec["sha256"]:
                raise AssertionError(
                    f"{archive_path.name}/{info.filename}: byte SHA-256 mismatch"
                )

            with Image.open(extracted) as img:
                img.load()
                if img.size != (spec["width"], spec["height"]):
                    raise AssertionError(
                        f"{archive_path.name}/{info.filename}: size mismatch "
                        f"actual={img.size} expected={(spec['width'], spec['height'])}"
                    )

                check_img = img
                if spec["kind"] == "gif":
                    check_img = img.convert("RGB")
                elif spec["mode"] == "L":
                    check_img = img.convert("L")
                elif spec["mode"] == "RGBA":
                    check_img = img.convert("RGBA")
                else:
                    check_img = img.convert("RGB")

                for zone_name, expected_val in spec["zones"].items():
                    expected_tuple = (
                        (expected_val,)
                        if isinstance(expected_val, int)
                        else tuple(expected_val)
                    )
                    actual_avg = sample_zone_avg(check_img, zone_name)
                    assert_color_close(
                        actual_avg,
                        expected_tuple,
                        spec["zipTolerance"],
                        f"{archive_path.name}/{info.filename}[{zone_name}]",
                    )

            page_results.append(
                {
                    "entry": info.filename,
                    "kind": spec["kind"],
                    "size": [spec["width"], spec["height"]],
                    "bytes": len(data),
                    "sha256Match": True,
                    "zonesVerified": True,
                }
            )

    return {
        "file": archive_path.name,
        "sizeBytes": archive_path.stat().st_size,
        "sha256": sha256_file(archive_path),
        "testzip": "OK",
        "entryCount": len(page_results),
        "pages": page_results,
    }


def run_cmd(
    args: list[str],
    *,
    cwd: Path | None = None,
    env: dict[str, str] | None = None,
    timeout: int = 180,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        args,
        cwd=str(cwd) if cwd else None,
        env=env,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
        check=False,
    )


def verify_pdf_main(
    pdf_path: Path,
    page_specs: list[dict[str, Any]],
    render_dir: Path,
) -> dict[str, Any]:
    render_dir.mkdir(parents=True, exist_ok=True)
    if not pdf_path.exists():
        raise AssertionError(f"Expected PDF not found: {pdf_path}")

    # 1. Independent strict parse with pypdf.
    with warnings.catch_warnings(record=True) as caught_warnings:
        warnings.simplefilter("always")
        reader = PdfReader(str(pdf_path), strict=True)
        if len(reader.pages) != len(page_specs):
            raise AssertionError(
                f"pypdf page count mismatch: {len(reader.pages)} != {len(page_specs)}"
            )

        pypdf_pages = []
        for idx, (page, spec) in enumerate(zip(reader.pages, page_specs), start=1):
            mb = page.mediabox
            mb_w = float(mb.width)
            mb_h = float(mb.height)
            if abs(mb_w - spec["width"]) > 0.01 or abs(mb_h - spec["height"]) > 0.01:
                raise AssertionError(
                    f"pypdf page {idx} MediaBox mismatch: ({mb_w}, {mb_h}) "
                    f"!= ({spec['width']}, {spec['height']})"
                )

            xobjects = page["/Resources"]["/XObject"].get_object()
            im0 = xobjects["/Im0"].get_object()
            im_w = int(im0["/Width"])
            im_h = int(im0["/Height"])
            im_filter = str(im0["/Filter"])
            im_cs = str(im0["/ColorSpace"])
            if (im_w, im_h) != (spec["width"], spec["height"]):
                raise AssertionError(
                    f"pypdf page {idx} XObject size mismatch: {(im_w, im_h)}"
                )
            if im_filter != spec["pdfFilter"]:
                raise AssertionError(
                    f"pypdf page {idx} filter mismatch: {im_filter} != {spec['pdfFilter']}"
                )
            if im_cs != spec["pdfColorSpace"]:
                raise AssertionError(
                    f"pypdf page {idx} ColorSpace mismatch: {im_cs} != {spec['pdfColorSpace']}"
                )
            pypdf_pages.append(
                {
                    "page": idx,
                    "mediaBox": [mb_w, mb_h],
                    "xobject": [im_w, im_h],
                    "filter": im_filter,
                    "colorSpace": im_cs,
                }
            )

    pypdf_warning_texts = [str(w.message) for w in caught_warnings]

    # 2. Independent Poppler pdfinfo inspection.
    info_proc = run_cmd(
        ["pdfinfo", "-f", "1", "-l", str(len(page_specs)), str(pdf_path)]
    )
    if info_proc.returncode != 0:
        raise AssertionError(f"pdfinfo failed: {info_proc.stderr}")
    if info_proc.stderr.strip():
        raise AssertionError(f"pdfinfo emitted stderr: {info_proc.stderr.strip()}")

    pages_match = re.search(r"^Pages:\s+(\d+)$", info_proc.stdout, re.MULTILINE)
    if not pages_match or int(pages_match.group(1)) != len(page_specs):
        raise AssertionError(f"pdfinfo page count unexpected:\n{info_proc.stdout}")

    for idx, spec in enumerate(page_specs, start=1):
        size_re = re.search(
            rf"^Page\s+{idx}\s+size:\s+([0-9.]+)\s+x\s+([0-9.]+)\s+pts",
            info_proc.stdout,
            re.MULTILINE,
        )
        if not size_re:
            raise AssertionError(f"pdfinfo missing Page {idx} size:\n{info_proc.stdout}")
        pw, ph = float(size_re.group(1)), float(size_re.group(2))
        if abs(pw - spec["width"]) > 0.01 or abs(ph - spec["height"]) > 0.01:
            raise AssertionError(
                f"pdfinfo page {idx} size mismatch: ({pw}, {ph}) != "
                f"({spec['width']}, {spec['height']})"
            )

    # 3. Independent Poppler pdftoppm rendering at 72 DPI (1 pt == 1 px).
    prefix = render_dir / "page"
    ppm_proc = run_cmd(["pdftoppm", "-png", "-r", "72", str(pdf_path), str(prefix)])
    if ppm_proc.returncode != 0:
        raise AssertionError(f"pdftoppm failed: {ppm_proc.stderr}")
    if ppm_proc.stderr.strip():
        raise AssertionError(f"pdftoppm emitted stderr: {ppm_proc.stderr.strip()}")

    rendered_files = sorted(
        render_dir.glob("page-*.png"),
        key=lambda p: int(p.stem.split("-")[-1]),
    )
    if len(rendered_files) != len(page_specs):
        raise AssertionError(
            f"pdftoppm rendered {len(rendered_files)} files, expected {len(page_specs)}"
        )

    rendered_results = []
    for idx, (png_path, spec) in enumerate(zip(rendered_files, page_specs), start=1):
        with Image.open(png_path) as img:
            rgb_img = img.convert("RGB")
            if rgb_img.size != (spec["width"], spec["height"]):
                raise AssertionError(
                    f"Rendered PDF page {idx} ({spec['kind']}) size mismatch: "
                    f"{rgb_img.size} != {(spec['width'], spec['height'])}"
                )
            sampled = {}
            for zone_name, expected_rgb in spec["pdfExpectedRgb"].items():
                actual_avg = sample_zone_avg(rgb_img, zone_name)
                assert_color_close(
                    actual_avg,
                    tuple(expected_rgb),
                    spec["pdfTolerance"],
                    f"PDF rendered page {idx} ({spec['kind']})[{zone_name}]",
                )
                sampled[zone_name] = [round(v, 1) for v in actual_avg]

            rendered_results.append(
                {
                    "page": idx,
                    "kind": spec["kind"],
                    "renderedSize": list(rgb_img.size),
                    "sampledZonesRgb": sampled,
                }
            )

    return {
        "file": pdf_path.name,
        "sizeBytes": pdf_path.stat().st_size,
        "sha256": sha256_file(pdf_path),
        "pypdfStrictOk": True,
        "pypdfWarnings": pypdf_warning_texts,
        "pdfinfoOk": True,
        "pdftoppmOk": True,
        "pageCount": len(rendered_results),
        "pypdfPages": pypdf_pages,
        "renderedPages": rendered_results,
    }


def verify_pdf_oversized(pdf_path: Path, render_dir: Path) -> dict[str, Any]:
    render_dir.mkdir(parents=True, exist_ok=True)
    if not pdf_path.exists():
        raise AssertionError(f"Expected oversized PDF not found: {pdf_path}")

    reader = PdfReader(str(pdf_path), strict=True)
    if len(reader.pages) != 1:
        raise AssertionError(f"Oversized PDF page count {len(reader.pages)} != 1")

    page = reader.pages[0]
    mb_w = float(page.mediabox.width)
    mb_h = float(page.mediabox.height)
    # 15000x30 scaled to max 14400 => 14400 x 28.8
    if abs(mb_w - 14400.0) > 0.05 or abs(mb_h - 28.8) > 0.05:
        raise AssertionError(
            f"Oversized MediaBox mismatch: ({mb_w}, {mb_h}) != (14400.0, 28.8)"
        )

    im0 = page["/Resources"]["/XObject"].get_object()["/Im0"].get_object()
    if (int(im0["/Width"]), int(im0["/Height"])) != (15000, 30):
        raise AssertionError(
            f"Oversized XObject dims mismatch: {(int(im0['/Width']), int(im0['/Height']))}"
        )

    info_proc = run_cmd(["pdfinfo", "-f", "1", "-l", "1", str(pdf_path)])
    if info_proc.returncode != 0 or info_proc.stderr.strip():
        raise AssertionError(f"pdfinfo oversized failed: {info_proc.stderr}")

    prefix = render_dir / "oversized"
    ppm_proc = run_cmd(["pdftoppm", "-png", "-r", "72", str(pdf_path), str(prefix)])
    if ppm_proc.returncode != 0 or ppm_proc.stderr.strip():
        raise AssertionError(f"pdftoppm oversized failed: {ppm_proc.stderr}")

    rendered_files = list(render_dir.glob("oversized-*.png"))
    if len(rendered_files) != 1:
        raise AssertionError(f"Expected 1 rendered oversized PNG, got {len(rendered_files)}")

    with Image.open(rendered_files[0]) as img:
        rgb = img.convert("RGB")
        rw, rh = rgb.size
        if abs(rw - 14400) > 1 or abs(rh - 29) > 1:
            raise AssertionError(f"Oversized rendered size unexpected: {rgb.size}")
        assert_color_close(
            sample_zone_avg(rgb, "left", patch_radius=2),
            (220, 35, 35),
            12.0,
            "Oversized PDF left band",
        )
        assert_color_close(
            sample_zone_avg(rgb, "mid", patch_radius=2),
            (35, 200, 45),
            12.0,
            "Oversized PDF mid band",
        )
        assert_color_close(
            sample_zone_avg(rgb, "right", patch_radius=2),
            (35, 70, 225),
            12.0,
            "Oversized PDF right band",
        )

    return {
        "file": pdf_path.name,
        "sizeBytes": pdf_path.stat().st_size,
        "mediaBoxPts": [round(mb_w, 4), round(mb_h, 4)],
        "embeddedImageSize": [15000, 30],
        "renderedSizePx": [rw, rh],
        "bandsVerified": True,
    }


def verify_preserved_single_page_artifact(path: Path) -> dict[str, Any]:
    """Independently verify a 1-page preserved ZIP/CBZ/PDF artifact."""
    if not path.exists():
        raise AssertionError(f"Expected preserved artifact not found: {path}")
    if path.suffix.lower() in (".zip", ".cbz"):
        with zipfile.ZipFile(path, "r") as zf:
            bad = zf.testzip()
            if bad is not None:
                raise AssertionError(f"{path.name}: CRC failure at {bad}")
            entries = [i.filename for i in zf.infolist() if not i.is_dir()]
            if len(entries) != 1:
                raise AssertionError(f"{path.name}: expected 1 entry, got {entries}")
            data = zf.read(entries[0])
            with Image.open(io.BytesIO(data)) as img:
                img.load()
                size = list(img.size)
        return {
            "file": path.name,
            "sizeBytes": path.stat().st_size,
            "testzip": "OK",
            "entry": entries[0],
            "imageSize": size,
        }
    elif path.suffix.lower() == ".pdf":
        reader = PdfReader(str(path), strict=True)
        if len(reader.pages) != 1:
            raise AssertionError(f"{path.name}: expected 1 PDF page, got {len(reader.pages)}")
        info_proc = run_cmd(["pdfinfo", "-f", "1", "-l", "1", str(path)])
        if info_proc.returncode != 0 or info_proc.stderr.strip():
            raise AssertionError(f"pdfinfo failed for {path.name}: {info_proc.stderr}")
        return {
            "file": path.name,
            "sizeBytes": path.stat().st_size,
            "pypdfStrictOk": True,
            "pdfinfoOk": True,
            "pageCount": 1,
        }
    raise AssertionError(f"Unexpected preserved artifact extension: {path.name}")


def run_abrupt_kill_probe(flutter_bin: str, workspace: Path) -> dict[str, Any]:
    """Empirical probe: force-kill a real PDF export mid-write, then verify
    on-demand recovery cleans the app-owned orphan .tmp without touching user files.
    """
    kill_fixtures = workspace / "kill_fixtures"
    kill_fixtures.mkdir(parents=True, exist_ok=True)
    kill_out = workspace / "kill_out"
    kill_out.mkdir(parents=True, exist_ok=True)

    # Build 120 PNGs with 2D-varying pixel data so dart:ui decode + zlib encode
    # takes ~2-4s and reliably allows observing & killing `.wnacg_export_*.tmp`
    # mid-write before the export commits.
    w, h = 640, 640
    # Deterministic pseudo-random 2D noise (low compressibility -> steady CPU work).
    base_pixels = bytearray(w * h * 3)
    state = 0x12345678
    for i in range(0, len(base_pixels), 4):
        state = (state * 1664525 + 1013904223) & 0xFFFFFFFF
        chunk = state.to_bytes(4, "little")
        end = min(i + 4, len(base_pixels))
        base_pixels[i:end] = chunk[: end - i]
    raw_img = Image.frombytes("RGB", (w, h), bytes(base_pixels))
    pages = []
    # Reuse 6 distinct noisy PNG files across 120 page slots (fast fixture build,
    # while Flutter still decodes & zlib-encodes all 120 pages sequentially).
    base_files = []
    for variant in range(6):
        page_img = raw_img.copy()
        strip = Image.new("RGB", (w, 40), ((variant * 41) % 256, (variant * 73) % 256, 180))
        page_img.paste(strip, (0, 0))
        fname = f"kp_var_{variant}.png"
        page_img.save(kill_fixtures / fname, format="PNG")
        base_files.append(fname)
    for idx in range(120):
        fname = base_files[idx % len(base_files)]
        pages.append(
            {
                "pageIndex": idx,
                "fixtureFile": fname,
                "storageRelPath": f"downloads/9099/kp_{idx:03d}.png",
                "width": w,
                "height": h,
                "useRelativePath": False,
            }
        )

    # Small valid comic used by the post-kill recovery run.
    recover_img = Image.new("RGB", (64, 64), (40, 140, 220))
    recover_img.save(kill_fixtures / "recover_p0.png", format="PNG")

    (workspace / "kill_manifest.json").write_text(
        json.dumps(
            {
                "exportType": 3,
                "comic": {
                    "id": 9099,
                    "title": "Kill Probe Comic",
                    "pages": pages,
                },
                "recoveryComic": {
                    "id": 9098,
                    "title": "Recovery Valid Comic",
                    "pages": [
                        {
                            "pageIndex": 0,
                            "fixtureFile": "recover_p0.png",
                            "storageRelPath": "downloads/9098/recover_p0.png",
                            "width": 64,
                            "height": 64,
                            "useRelativePath": False,
                        }
                    ],
                },
            },
            indent=2,
        ),
        encoding="utf-8",
    )

    env = os.environ.copy()
    env["WNACG_EXPORT_ACCEPTANCE_DIR"] = str(workspace)
    env["WNACG_EXPORT_ACCEPTANCE_MODE"] = "kill_probe"

    proc = subprocess.Popen(
        [
            flutter_bin,
            "test",
            "--no-pub",
            "tool/export_acceptance_runner_test.dart",
        ],
        cwd=str(REPO_ROOT),
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
    )

    saw_tmp = False
    tmp_sizes_observed: list[int] = []
    killed_mid_write = False
    deadline = time.monotonic() + 60.0

    try:
        while time.monotonic() < deadline:
            tmp_files = list(kill_out.glob("*.tmp"))
            if tmp_files:
                saw_tmp = True
                try:
                    tmp_sizes_observed.append(tmp_files[0].stat().st_size)
                except OSError:
                    pass
                # Wait briefly for incremental write growth if still empty.
                if tmp_sizes_observed[-1] > 0 or len(tmp_sizes_observed) >= 5:
                    # Force-kill the whole process tree on Windows so flutter.bat
                    # child dart/flutter_tester processes terminate immediately.
                    if os.name == "nt":
                        subprocess.run(
                            ["taskkill", "/F", "/T", "/PID", str(proc.pid)],
                            capture_output=True,
                            text=True,
                            check=False,
                        )
                    else:
                        proc.kill()
                    killed_mid_write = True
                    break
            if proc.poll() is not None:
                break
            time.sleep(0.05)
    finally:
        if proc.poll() is None:
            if os.name == "nt":
                subprocess.run(
                    ["taskkill", "/F", "/T", "/PID", str(proc.pid)],
                    capture_output=True,
                    text=True,
                    check=False,
                )
            else:
                proc.kill()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            pass

    time.sleep(0.2)
    remaining_after_kill = sorted(p.name for p in kill_out.iterdir())
    orphan_after_kill = [n for n in remaining_after_kill if n.endswith(".tmp")]
    committed_final = [n for n in remaining_after_kill if n.endswith(".pdf")]

    if not saw_tmp or not killed_mid_write or not orphan_after_kill:
        raise AssertionError(
            "Abrupt kill probe did not capture a mid-write orphan .tmp: "
            f"saw_tmp={saw_tmp}, killed={killed_mid_write}, remaining={remaining_after_kill}"
        )
    if committed_final:
        raise AssertionError(
            f"Abrupt kill unexpectedly committed partial PDF: {committed_final}"
        )

    # Plant unrelated user files (including .tmp and lookalike prefix) to prove
    # recovery cleanup NEVER touches user files.
    user_tmp_path = kill_out / "user_keep.tmp"
    user_lookalike_path = kill_out / ".wnacg_export_user_file.tmp"
    user_pdf_path = kill_out / "User Book.pdf"
    user_tmp_path.write_text("KEEP_USER_TMP", encoding="utf-8")
    user_lookalike_path.write_text("KEEP_USER_LOOKALIKE", encoding="utf-8")
    user_pdf_path.write_text("KEEP_USER_PDF", encoding="utf-8")

    # Run a subsequent normal export against the same storage & output directory.
    recover_env = os.environ.copy()
    recover_env["WNACG_EXPORT_ACCEPTANCE_DIR"] = str(workspace)
    recover_env["WNACG_EXPORT_ACCEPTANCE_MODE"] = "kill_recover"
    recover_proc = run_cmd(
        [
            flutter_bin,
            "test",
            "--no-pub",
            "tool/export_acceptance_runner_test.dart",
        ],
        cwd=REPO_ROOT,
        env=recover_env,
        timeout=180,
    )
    if recover_proc.returncode != 0:
        print(recover_proc.stdout, flush=True)
        print(recover_proc.stderr, file=sys.stderr, flush=True)
        raise RuntimeError("kill_recover runner failed")

    remaining_after_recover = sorted(p.name for p in kill_out.iterdir())
    orphan_remaining_after_recover = [
        n for n in orphan_after_kill if (kill_out / n).exists()
    ]
    if orphan_remaining_after_recover:
        raise AssertionError(
            f"Orphan app temp file was not cleaned on recovery: {orphan_remaining_after_recover}"
        )

    # Verify unrelated user files are completely intact.
    if user_tmp_path.read_text(encoding="utf-8") != "KEEP_USER_TMP":
        raise AssertionError("user_keep.tmp was modified or deleted!")
    if user_lookalike_path.read_text(encoding="utf-8") != "KEEP_USER_LOOKALIKE":
        raise AssertionError(".wnacg_export_user_file.tmp was modified or deleted!")
    if user_pdf_path.read_text(encoding="utf-8") != "KEEP_USER_PDF":
        raise AssertionError("User Book.pdf was modified or deleted!")

    recovered_cbz = verify_preserved_single_page_artifact(
        kill_out / "Recovery Valid Comic.cbz"
    )

    return {
        "observedTempFileDuringExport": saw_tmp,
        "observedTempSizesBytes": tmp_sizes_observed[:5],
        "killedMidWrite": killed_mid_write,
        "remainingFilesAfterKill": remaining_after_kill,
        "orphanTmpFilesAfterKill": orphan_after_kill,
        "partialFinalPdfCommitted": len(committed_final) > 0,
        "orphanTmpFilesAfterRecovery": orphan_remaining_after_recover,
        "remainingFilesAfterRecovery": remaining_after_recover,
        "userFilesPreserved": True,
        "recoveredExportVerified": recovered_cbz,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--flutter",
        default=default_flutter_bin(),
        help="Path to flutter executable (defaults to %%TEMP%%\\wnacg-tools\\flutter\\bin\\flutter.bat)",
    )
    parser.add_argument(
        "--json-out",
        default=None,
        help="Optional path to write detailed JSON results",
    )
    parser.add_argument(
        "--keep-temp",
        action="store_true",
        help="Do not delete isolated temporary workspace on exit",
    )
    args = parser.parse_args()

    summary: dict[str, Any] = {
        "flutterBin": args.flutter,
        "tools": {},
        "existingExportTest": {},
        "runner": {},
        "verification": {},
        "abruptKillProbe": {},
        "issuesDiscovered": [],
        "ok": False,
    }

    # Record independent tool versions.
    pdfinfo_v = run_cmd(["pdfinfo", "-v"])
    pdftoppm_v = run_cmd(["pdftoppm", "-v"])
    summary["tools"] = {
        "python": sys.version.split()[0],
        "pillow": Image.__version__,
        "pypdf": __import__("pypdf").__version__,
        "pdfinfo": (pdfinfo_v.stderr or pdfinfo_v.stdout).splitlines()[0].strip(),
        "pdftoppm": (pdftoppm_v.stderr or pdftoppm_v.stdout).splitlines()[0].strip(),
    }

    # Step 1: Reuse existing export unit & widget tests.
    print("[1/5] Running test/export_test.dart and test/export_screens_test.dart ...", flush=True)
    t0 = time.monotonic()
    existing_proc = run_cmd(
        [
            args.flutter,
            "test",
            "--no-pub",
            "test/export_test.dart",
            "test/export_screens_test.dart",
        ],
        cwd=REPO_ROOT,
        timeout=180,
    )
    summary["existingExportTest"] = {
        "exitCode": existing_proc.returncode,
        "elapsedSec": round(time.monotonic() - t0, 2),
        "tail": "\n".join(existing_proc.stdout.strip().splitlines()[-5:]),
    }
    if existing_proc.returncode != 0:
        print(existing_proc.stdout, flush=True)
        print(existing_proc.stderr, file=sys.stderr, flush=True)
        raise RuntimeError("Export unit/widget tests failed")

    workspace = Path(tempfile.mkdtemp(prefix="wnacg_export_acceptance_"))
    try:
        # Step 2: Generate non-sensitive synthetic fixtures.
        print(f"[2/5] Generating synthetic fixtures in {workspace} ...", flush=True)
        fixture_info = build_fixtures(workspace)
        page_specs = fixture_info["pageSpecs"]

        # Step 3: Execute real app export via Flutter test harness (offline).
        print("[3/5] Invoking app methods.exportToDir & ExportingScreen probes ...", flush=True)
        env = os.environ.copy()
        env["WNACG_EXPORT_ACCEPTANCE_DIR"] = str(workspace)
        env["WNACG_EXPORT_ACCEPTANCE_MODE"] = "full"
        t1 = time.monotonic()
        runner_proc = run_cmd(
            [
                args.flutter,
                "test",
                "--no-pub",
                "tool/export_acceptance_runner_test.dart",
            ],
            cwd=REPO_ROOT,
            env=env,
            timeout=180,
        )
        if runner_proc.returncode != 0:
            print(runner_proc.stdout, flush=True)
            print(runner_proc.stderr, file=sys.stderr, flush=True)
            raise RuntimeError("export_acceptance_runner_test.dart failed")

        runner_report = json.loads(
            (workspace / "runner_report.json").read_text(encoding="utf-8")
        )
        runner_report["elapsedSec"] = round(time.monotonic() - t1, 2)
        summary["runner"] = runner_report

        # Step 4: Independently extract, parse, and render ZIP / CBZ / PDF.
        print("[4/5] Independently verifying ZIP, CBZ, and rendering PDF ...", flush=True)
        out_dir = workspace / "out"
        verify_dir = workspace / "verify"

        zip_result = verify_zip_archive(
            out_dir / "Acceptance Sample Comic.jpegs.zip",
            page_specs,
            verify_dir / "zip_extracted",
        )
        cbz_result = verify_zip_archive(
            out_dir / "Acceptance Sample Comic.cbz",
            page_specs,
            verify_dir / "cbz_extracted",
        )
        pdf_result = verify_pdf_main(
            out_dir / "Acceptance Sample Comic.pdf",
            page_specs,
            verify_dir / "pdf_rendered",
        )
        oversized_result = verify_pdf_oversized(
            out_dir / "Oversized Page Comic.pdf",
            verify_dir / "oversized_rendered",
        )

        # Also verify the CBZ generated through ExportingScreen UI!
        ui_cbz_result = verify_zip_archive(
            workspace / "ui_out" / "Acceptance Sample Comic.cbz",
            page_specs,
            verify_dir / "ui_cbz_extracted",
        )

        # Independently verify preserved books from cooperative mid-batch cancel
        # (ZIP, CBZ, PDF backend + PDF via UI cancel button).
        cancel_batch_out = workspace / "cancel_batch_out"
        preserved_cancel_results = {
            "zip": verify_preserved_single_page_artifact(
                cancel_batch_out / "zip" / "Batch Valid Comic.jpegs.zip"
            ),
            "cbz": verify_preserved_single_page_artifact(
                cancel_batch_out / "cbz" / "Batch Valid Comic.cbz"
            ),
            "pdf": verify_preserved_single_page_artifact(
                cancel_batch_out / "pdf" / "Batch Valid Comic.pdf"
            ),
            "uiCancelPdf": verify_preserved_single_page_artifact(
                workspace / "ui_cancel_btn_out" / "Batch Valid Comic.pdf"
            ),
        }

        summary["verification"] = {
            "zip": zip_result,
            "cbz": cbz_result,
            "pdf": pdf_result,
            "oversizedPdf": oversized_result,
            "uiExportedCbz": {
                "file": ui_cbz_result["file"],
                "sizeBytes": ui_cbz_result["sizeBytes"],
                "testzip": ui_cbz_result["testzip"],
                "entryCount": ui_cbz_result["entryCount"],
            },
            "preservedOnMidBatchCancel": preserved_cancel_results,
        }

        # Step 5: Empirical abrupt process kill + safe on-demand recovery probe.
        print("[5/5] Running abrupt-kill + safe orphan-recovery probe ...", flush=True)
        kill_probe = run_abrupt_kill_probe(args.flutter, workspace)
        summary["abruptKillProbe"] = kill_probe

        # Assert all M4 cancellation, filtering, and recovery invariants hold.
        ui_cancel = runner_report.get("uiCancellation", {})
        if not (
            ui_cancel.get("midExportCancelButtonVisible") is True
            and ui_cancel.get("midExportCancelStateVisible") is True
            and ui_cancel.get("midExportCancelLeftoverTmp") == []
            and ui_cancel.get("poppedCleanlyAfterCancelButton") is True
            and ui_cancel.get("backStayedMountedWhileCancelling") is True
            and ui_cancel.get("backAutoPoppedAfterCleanup") is True
            and ui_cancel.get("backCancelRemainingFiles") == []
        ):
            summary["issuesDiscovered"].append(
                {
                    "severity": "P1",
                    "code": "MID_EXPORT_CANCELLATION_VERIFICATION_FAILED",
                    "detail": f"UI cancellation invariants failed: {ui_cancel}",
                }
            )

        exports_filter = runner_report.get("exportsScreenFilter", {})
        if not (
            exports_filter.get("completedComicShown") is True
            and exports_filter.get("downloadingHidden") is True
            and exports_filter.get("failedHidden") is True
            and exports_filter.get("deletingHidden") is True
        ):
            summary["issuesDiscovered"].append(
                {
                    "severity": "P3",
                    "code": "EXPORTS_FILTER_VERIFICATION_FAILED",
                    "detail": f"ExportsScreen completed-only filter failed: {exports_filter}",
                }
            )

        if kill_probe.get("orphanTmpFilesAfterRecovery") or not kill_probe.get(
            "userFilesPreserved"
        ):
            summary["issuesDiscovered"].append(
                {
                    "severity": "P2",
                    "code": "ORPHAN_RECOVERY_VERIFICATION_FAILED",
                    "detail": f"Abrupt kill recovery failed: {kill_probe}",
                }
            )

        if summary["issuesDiscovered"]:
            print(f"ACCEPTANCE VERIFICATION FAILED ({len(summary['issuesDiscovered'])} issues):")
            for issue in summary["issuesDiscovered"]:
                print(f"  - [{issue['severity']}] {issue['code']}: {issue['detail']}")
            return 1

        summary["ok"] = True
        print(
            "ACCEPTANCE VERIFICATION COMPLETE: readability, cancellation, "
            "completed-only filter, and safe orphan recovery ALL PASSED."
        )
        return 0
    finally:
        if args.json_out:
            out_json = Path(args.json_out)
            out_json.parent.mkdir(parents=True, exist_ok=True)
            out_json.write_text(json.dumps(summary, indent=2), encoding="utf-8")
        if not args.keep_temp and workspace.exists():
            shutil.rmtree(workspace, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
