import 'dart:typed_data';

/// Conservative detector input: row-major grayscale thumbnail, already reduced
/// by the caller (recommended <= 64x128). It never loads or copies source pixels.
class ReaderTrimEdges {
  final double left;
  final double right;
  final double top;
  final double bottom;

  const ReaderTrimEdges({
    required this.left,
    required this.right,
    this.top = 0.0,
    this.bottom = 0.0,
  });

  bool get hasTrim => left > 0 || right > 0 || top > 0 || bottom > 0;

  @override
  bool operator ==(Object other) =>
      other is ReaderTrimEdges &&
      other.left == left &&
      other.right == right &&
      other.top == top &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, right, top, bottom);

  @override
  String toString() =>
      'ReaderTrimEdges(left: $left, right: $right, top: $top, bottom: $bottom)';
}

/// Finds paired, near-white or near-black vertical borders. Ambiguous samples,
/// asymmetric borders, and crops above the safety limit are rejected.
ReaderTrimEdges? detectPairedWhiteMargins({
  required List<int> grayscale,
  required int width,
  required int height,
}) {
  if (width < 8 || height < 12 || width > 64 || height > 128 ||
      grayscale.length != width * height) {
    return null;
  }
  final white = _detectPairedMargins(
    grayscale: grayscale, width: width, height: height, brightBorder: true,
  );
  final black = _detectPairedMargins(
    grayscale: grayscale, width: width, height: height, brightBorder: false,
  );
  // If both polarities appear plausible, this is not a safe automatic crop.
  if (white != null && black != null) return null;
  return white ?? black;
}

ReaderTrimEdges? _detectPairedMargins({
  required List<int> grayscale,
  required int width,
  required int height,
  required bool brightBorder,
}) {
  final threshold = brightBorder ? 245 : 10;
  final maxColumns = (width * 0.15).floor();
  if (maxColumns < 1) return null;
  int nonBorderCount(int column) {
    var count = 0;
    for (var y = 0; y < height; y++) {
      final value = grayscale[y * width + column];
      if (brightBorder ? value < threshold : value > threshold) count++;
    }
    return count;
  }
  var left = 0;
  while (left < maxColumns && nonBorderCount(left) <= height * 0.04) {
    left++;
  }
  var right = 0;
  while (right < maxColumns && nonBorderCount(width - 1 - right) <= height * 0.04) {
    right++;
  }
  if (left < (width * 0.04).ceil() || right < (width * 0.04).ceil() ||
      (left - right).abs() > 1) {
    return null;
  }
  var contentSamples = 0;
  var contentPixels = 0;
  for (var y = 0; y < height; y++) {
    for (var x = left; x < width - right; x++) {
      contentSamples++;
      final value = grayscale[y * width + x];
      if (brightBorder ? value < threshold : value > threshold) contentPixels++;
    }
  }
  if (contentSamples == 0 || contentPixels / contentSamples < 0.08) return null;
  return ReaderTrimEdges(left: left / width, right: right / width);
}

/// Detects near-white or near-black scanner borders independently across all
/// four edges (`left`, `right`, `top`, `bottom`) within safe per-edge limits.
/// Rejects ambiguous pages where both bright and dark borders pass, or where
/// remaining interior content density falls below the safety threshold.
ReaderTrimEdges? detectReaderTrimMargins({
  required List<int> grayscale,
  required int width,
  required int height,
}) {
  if (width < 8 ||
      height < 12 ||
      width > 64 ||
      height > 128 ||
      grayscale.length != width * height) {
    return null;
  }
  final white = _detectFourEdgeMargins(
    grayscale: grayscale,
    width: width,
    height: height,
    brightBorder: true,
  );
  final black = _detectFourEdgeMargins(
    grayscale: grayscale,
    width: width,
    height: height,
    brightBorder: false,
  );
  if (white != null && black != null) return null;
  return white ?? black;
}

ReaderTrimEdges? _detectFourEdgeMargins({
  required List<int> grayscale,
  required int width,
  required int height,
  required bool brightBorder,
}) {
  final threshold = brightBorder ? 245 : 10;
  final maxCols = (width * 0.15).floor();
  final maxRows = (height * 0.15).floor();
  if (maxCols < 1 && maxRows < 1) return null;

  int columnNonBorderCount(int column) {
    var count = 0;
    for (var y = 0; y < height; y++) {
      final value = grayscale[y * width + column];
      if (brightBorder ? value < threshold : value > threshold) count++;
    }
    return count;
  }

  int rowNonBorderCount(int row) {
    var count = 0;
    final rowOffset = row * width;
    for (var x = 0; x < width; x++) {
      final value = grayscale[rowOffset + x];
      if (brightBorder ? value < threshold : value > threshold) count++;
    }
    return count;
  }

  final minCols = (width * 0.04).ceil();
  final minRows = (height * 0.04).ceil();

  var left = 0;
  while (left < maxCols && columnNonBorderCount(left) <= height * 0.04) {
    left++;
  }
  var right = 0;
  while (right < maxCols &&
      columnNonBorderCount(width - 1 - right) <= height * 0.04) {
    right++;
  }
  var top = 0;
  while (top < maxRows && rowNonBorderCount(top) <= width * 0.04) {
    top++;
  }
  var bottom = 0;
  while (bottom < maxRows &&
      rowNonBorderCount(height - 1 - bottom) <= width * 0.04) {
    bottom++;
  }

  if (left < minCols) left = 0;
  if (right < minCols) right = 0;
  if (top < minRows) top = 0;
  if (bottom < minRows) bottom = 0;

  if (left == 0 && right == 0 && top == 0 && bottom == 0) {
    return null;
  }
  if (left + right >= width || top + bottom >= height) {
    return null;
  }

  var contentSamples = 0;
  var contentPixels = 0;
  for (var y = top; y < height - bottom; y++) {
    final rowOffset = y * width;
    for (var x = left; x < width - right; x++) {
      contentSamples++;
      final value = grayscale[rowOffset + x];
      if (brightBorder ? value < threshold : value > threshold) {
        contentPixels++;
      }
    }
  }
  if (contentSamples == 0 || contentPixels / contentSamples < 0.08) {
    return null;
  }

  return ReaderTrimEdges(
    left: left / width,
    right: right / width,
    top: top / height,
    bottom: bottom / height,
  );
}

/// Top-level isolate-safe entry point that converts raw RGBA bytes to grayscale
/// and runs [detectReaderTrimMargins] off the UI thread.
ReaderTrimEdges? detectReaderTrimFromRgba(Map<String, Object> args) {
  final rgba = args['rgba'];
  final width = args['width'];
  final height = args['height'];
  if (rgba is! Uint8List || width is! int || height is! int) {
    return null;
  }
  if (width < 8 || height < 12 || width > 64 || height > 128) {
    return null;
  }
  final pixelCount = width * height;
  if (rgba.length < pixelCount * 4) {
    return null;
  }
  final gray = List<int>.generate(pixelCount, (i) {
    final offset = i * 4;
    return ((rgba[offset] * 299 +
                rgba[offset + 1] * 587 +
                rgba[offset + 2] * 114) /
            1000)
        .round();
  }, growable: false);
  return detectReaderTrimMargins(
    grayscale: gray,
    width: width,
    height: height,
  );
}
