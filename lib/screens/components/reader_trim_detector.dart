/// Conservative detector input: row-major grayscale thumbnail, already reduced
/// by the caller (recommended <= 32x64). It never loads or copies source pixels.
class ReaderTrimEdges {
  final double left;
  final double right;

  const ReaderTrimEdges({required this.left, required this.right});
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
