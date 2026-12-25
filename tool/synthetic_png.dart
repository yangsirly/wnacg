import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Standard 8-byte PNG file signature.
const List<int> pngSignature = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
];

/// PNG color type for 8-bit grayscale (1 channel per pixel).
const int pngColorTypeGrayscale = 0;

/// PNG color type for 8-bit truecolor RGB (3 channels per pixel).
const int pngColorTypeRgb = 2;

/// PNG color type for 8-bit truecolor RGBA (4 channels per pixel).
const int pngColorTypeRgba = 6;

/// Per-pixel callback returning 8-bit `(r, g, b, a)` channels for `(x, y)`.
typedef RgbaPixelCallback = (int r, int g, int b, int a) Function(int x, int y);

/// Normalized `[0.0, 1.0]` rectangle overlay for [encodeRgbRectsPng].
class SyntheticPngRectFill {
  const SyntheticPngRectFill({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.r,
    required this.g,
    required this.b,
  });

  final double x;
  final double y;
  final double w;
  final double h;
  final int r;
  final int g;
  final int b;
}

/// Computes an IEEE 802.3 CRC32 checksum (`0xEDB88320`) over [bytes] and an
/// optional second buffer [moreBytes] (such as PNG chunk type + payload).
int pngCrc32(List<int> bytes, [List<int>? moreBytes]) {
  var c = 0xFFFFFFFF;
  for (var i = 0; i < bytes.length; i++) {
    c = _crcTable[(c ^ bytes[i]) & 0xFF] ^ (c >>> 8);
  }
  if (moreBytes != null) {
    for (var i = 0; i < moreBytes.length; i++) {
      c = _crcTable[(c ^ moreBytes[i]) & 0xFF] ^ (c >>> 8);
    }
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

/// Frames pre-filtered 8-bit PNG scanlines (`IHDR`, `IDAT`, `IEND`).
///
/// Supports 8-bit grayscale ([pngColorTypeGrayscale]), RGB ([pngColorTypeRgb]),
/// and RGBA ([pngColorTypeRgba]). When [zlibLevel] is omitted, uses the default
/// `zlib.encode`; otherwise uses `ZLibCodec(level: zlibLevel).encode`.
Uint8List encodeRawPng({
  required int width,
  required int height,
  required int colorType,
  required List<int> rawScanlines,
  int? zlibLevel,
}) {
  if (width <= 0) {
    throw RangeError.value(width, 'width', 'must be positive');
  }
  if (height <= 0) {
    throw RangeError.value(height, 'height', 'must be positive');
  }
  final channels = _channelsForColorType(colorType);
  final expectedLength = height * (1 + width * channels);
  if (rawScanlines.length != expectedLength) {
    throw ArgumentError.value(
      rawScanlines.length,
      'rawScanlines.length',
      'expected $expectedLength bytes for ${width}x$height colorType=$colorType',
    );
  }

  final compressed = zlibLevel == null
      ? zlib.encode(rawScanlines)
      : ZLibCodec(level: zlibLevel).encode(rawScanlines);

  final out = BytesBuilder(copy: false);
  out.add(pngSignature);

  final ihdr = Uint8List(13);
  final ihdrBd = ByteData.sublistView(ihdr);
  ihdrBd.setUint32(0, width, Endian.big);
  ihdrBd.setUint32(4, height, Endian.big);
  ihdr[8] = 8; // bit depth
  ihdr[9] = colorType;
  _writePngChunk(out, 'IHDR', ihdr);
  _writePngChunk(out, 'IDAT', compressed);
  _writePngChunk(out, 'IEND', const <int>[]);
  return out.takeBytes();
}

/// Encodes an 8-bit grayscale PNG filled with [gray] (defaults to `0`).
Uint8List encodeSolidGrayPng({
  required int width,
  required int height,
  int gray = 0,
  int? zlibLevel,
}) {
  final rowStride = 1 + width;
  final raw = Uint8List(height * rowStride);
  final clampedGray = gray & 0xFF;
  if (clampedGray != 0) {
    final row = Uint8List(rowStride);
    row[0] = 0; // filter: None
    row.fillRange(1, rowStride, clampedGray);
    for (var y = 0; y < height; y++) {
      raw.setRange(y * rowStride, (y + 1) * rowStride, row);
    }
  }
  return encodeRawPng(
    width: width,
    height: height,
    colorType: pngColorTypeGrayscale,
    rawScanlines: raw,
    zlibLevel: zlibLevel,
  );
}

/// Encodes an 8-bit RGB PNG filled with a uniform `(r, g, b)` color.
Uint8List encodeSolidRgbPng({
  required int width,
  required int height,
  required int r,
  required int g,
  required int b,
  int? zlibLevel,
}) {
  final rowStride = 1 + width * 3;
  final row = Uint8List(rowStride);
  row[0] = 0; // filter: None
  final rr = r & 0xFF;
  final gg = g & 0xFF;
  final bb = b & 0xFF;
  for (var x = 0; x < width; x++) {
    final offset = 1 + x * 3;
    row[offset] = rr;
    row[offset + 1] = gg;
    row[offset + 2] = bb;
  }
  final raw = Uint8List(height * rowStride);
  for (var y = 0; y < height; y++) {
    raw.setRange(y * rowStride, (y + 1) * rowStride, row);
  }
  return encodeRawPng(
    width: width,
    height: height,
    colorType: pngColorTypeRgb,
    rawScanlines: raw,
    zlibLevel: zlibLevel,
  );
}

/// Encodes an 8-bit RGBA PNG filled with a uniform `(r, g, b, a)` color.
Uint8List encodeSolidRgbaPng({
  required int width,
  required int height,
  required int r,
  required int g,
  required int b,
  int a = 255,
  int? zlibLevel,
}) {
  final rowStride = 1 + width * 4;
  final row = Uint8List(rowStride);
  row[0] = 0; // filter: None
  final rr = r & 0xFF;
  final gg = g & 0xFF;
  final bb = b & 0xFF;
  final aa = a & 0xFF;
  for (var x = 0; x < width; x++) {
    final offset = 1 + x * 4;
    row[offset] = rr;
    row[offset + 1] = gg;
    row[offset + 2] = bb;
    row[offset + 3] = aa;
  }
  final raw = Uint8List(height * rowStride);
  for (var y = 0; y < height; y++) {
    raw.setRange(y * rowStride, (y + 1) * rowStride, row);
  }
  return encodeRawPng(
    width: width,
    height: height,
    colorType: pngColorTypeRgba,
    rawScanlines: raw,
    zlibLevel: zlibLevel,
  );
}

/// Encodes a single-row (`height = 1`) 8-bit RGBA PNG from `[r, g, b, a]` tuples.
Uint8List encodeRgbaRowPng(List<List<int>> pixels, {int? zlibLevel}) {
  final width = pixels.length;
  final raw = Uint8List(1 + width * 4);
  raw[0] = 0; // filter: None
  for (var x = 0; x < width; x++) {
    final px = pixels[x];
    final offset = 1 + x * 4;
    raw[offset] = px[0] & 0xFF;
    raw[offset + 1] = px[1] & 0xFF;
    raw[offset + 2] = px[2] & 0xFF;
    raw[offset + 3] = px[3] & 0xFF;
  }
  return encodeRawPng(
    width: width,
    height: 1,
    colorType: pngColorTypeRgba,
    rawScanlines: raw,
    zlibLevel: zlibLevel,
  );
}

/// Encodes an 8-bit RGBA PNG populated by calling [pixelAt] for every `(x, y)`.
Uint8List encodeRgbaPng({
  required int width,
  required int height,
  required RgbaPixelCallback pixelAt,
  int? zlibLevel,
}) {
  final rowStride = 1 + width * 4;
  final raw = Uint8List(height * rowStride);
  for (var y = 0; y < height; y++) {
    final rowBase = y * rowStride;
    raw[rowBase] = 0; // filter: None
    var pos = rowBase + 1;
    for (var x = 0; x < width; x++) {
      final (r, g, b, a) = pixelAt(x, y);
      raw[pos++] = r & 0xFF;
      raw[pos++] = g & 0xFF;
      raw[pos++] = b & 0xFF;
      raw[pos++] = a & 0xFF;
    }
  }
  return encodeRawPng(
    width: width,
    height: height,
    colorType: pngColorTypeRgba,
    rawScanlines: raw,
    zlibLevel: zlibLevel,
  );
}

/// Encodes an 8-bit RGB PNG with a solid background and normalized rectangle
/// overlays, suitable for large images (e.g. 6000x3000) without GPU allocation.
Uint8List encodeRgbRectsPng({
  required int width,
  required int height,
  int bgR = 255,
  int bgG = 255,
  int bgB = 255,
  List<SyntheticPngRectFill> rects = const <SyntheticPngRectFill>[],
  int? zlibLevel,
}) {
  final rowStride = 1 + width * 3;
  final raw = Uint8List(height * rowStride);

  final baseRow = Uint8List(rowStride);
  baseRow[0] = 0; // filter: None
  final r0 = bgR & 0xFF;
  final g0 = bgG & 0xFF;
  final b0 = bgB & 0xFF;
  for (var x = 0; x < width; x++) {
    final offset = 1 + x * 3;
    baseRow[offset] = r0;
    baseRow[offset + 1] = g0;
    baseRow[offset + 2] = b0;
  }
  for (var y = 0; y < height; y++) {
    raw.setRange(y * rowStride, (y + 1) * rowStride, baseRow);
  }

  for (final rect in rects) {
    final x0 = (rect.x * width).floor().clamp(0, width);
    final x1 = ((rect.x + rect.w) * width).ceil().clamp(0, width);
    final y0 = (rect.y * height).floor().clamp(0, height);
    final y1 = ((rect.y + rect.h) * height).ceil().clamp(0, height);
    final rr = rect.r & 0xFF;
    final gg = rect.g & 0xFF;
    final bb = rect.b & 0xFF;
    for (var y = y0; y < y1; y++) {
      final rowOff = y * rowStride;
      for (var x = x0; x < x1; x++) {
        final offset = rowOff + 1 + x * 3;
        raw[offset] = rr;
        raw[offset + 1] = gg;
        raw[offset + 2] = bb;
      }
    }
  }

  return encodeRawPng(
    width: width,
    height: height,
    colorType: pngColorTypeRgb,
    rawScanlines: raw,
    zlibLevel: zlibLevel,
  );
}

/// Encodes a deterministic LCG-seeded 8-bit RGB PNG for general test fixtures.
Uint8List encodeSeededRgbPng({
  required int width,
  required int height,
  int seed = 0,
  int? zlibLevel,
}) {
  final rowStride = 1 + width * 3;
  final raw = Uint8List(height * rowStride);
  var state = (seed + 1) * 0x9E3779B1;
  for (var y = 0; y < height; y++) {
    final rowBase = y * rowStride;
    raw[rowBase] = 0; // filter: None
    var pos = rowBase + 1;
    for (var x = 0; x < width; x++) {
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      raw[pos++] = (state >>> 16) & 0xFF;
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      raw[pos++] = (state >>> 16) & 0xFF;
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      raw[pos++] = (state >>> 16) & 0xFF;
    }
  }
  return encodeRawPng(
    width: width,
    height: height,
    colorType: pngColorTypeRgb,
    rawScanlines: raw,
    zlibLevel: zlibLevel,
  );
}

/// Deterministic textured 8-bit RGB PNG generator using xorshift32
/// (`0x9E3779B9` and `0x85EBCA6B`) and fast level-1 zlib compression by default.
Uint8List encodeDeterministicTextureRgbPng({
  required int seed,
  required int width,
  required int height,
  int? zlibLevel = 1,
}) {
  final rowStride = 1 + width * 3;
  final raw = Uint8List(height * rowStride);
  var state = (0x9E3779B9 ^ ((seed + 1) * 0x85EBCA6B)) & 0xFFFFFFFF;
  for (var y = 0; y < height; y++) {
    final rowBase = y * rowStride;
    raw[rowBase] = 0; // filter: None
    var pos = rowBase + 1;
    final yBand = (y >> 4) + seed * 11;
    for (var x = 0; x < width; x += 4) {
      state ^= (state << 13) & 0xFFFFFFFF;
      state ^= state >>> 17;
      state ^= (state << 5) & 0xFFFFFFFF;
      final r = (state ^ yBand) & 0xFF;
      final g = ((state >>> 8) ^ (x >> 3)) & 0xFF;
      final b = ((state >>> 16) ^ (seed * 19 + (y & 0x3F))) & 0xFF;
      for (var k = 0; k < 4 && (x + k) < width; k++) {
        raw[pos++] = (r + k * 3) & 0xFF;
        raw[pos++] = (g + k * 5) & 0xFF;
        raw[pos++] = (b + k * 7) & 0xFF;
      }
    }
  }
  return encodeRawPng(
    width: width,
    height: height,
    colorType: pngColorTypeRgb,
    rawScanlines: raw,
    zlibLevel: zlibLevel,
  );
}

int _channelsForColorType(int colorType) {
  switch (colorType) {
    case pngColorTypeGrayscale:
      return 1;
    case pngColorTypeRgb:
      return 3;
    case pngColorTypeRgba:
      return 4;
    default:
      throw ArgumentError.value(
        colorType,
        'colorType',
        'unsupported PNG color type (supported: 0, 2, 6)',
      );
  }
}

void _writePngChunk(BytesBuilder out, String type, List<int> data) {
  final header = Uint8List(8);
  ByteData.sublistView(header).setUint32(0, data.length, Endian.big);
  final typeBytes = ascii.encode(type);
  header.setRange(4, 8, typeBytes);
  out.add(header);
  out.add(data);
  final crc = pngCrc32(typeBytes, data);
  final crcBytes = Uint8List(4);
  ByteData.sublistView(crcBytes).setUint32(0, crc, Endian.big);
  out.add(crcBytes);
}

final Uint32List _crcTable = _buildCrcTable();

Uint32List _buildCrcTable() {
  final table = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table[n] = c;
  }
  return table;
}
