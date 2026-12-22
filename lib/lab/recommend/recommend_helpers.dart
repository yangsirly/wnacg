// Pure deterministic helpers shared within wnacg Lab recommend modules.

/// Fixed 1e9 scaling factor for deterministic score quantization.
const double recommendScoreScale = 1000000000.0;

/// Quantizes [value] to 9 decimal places with deterministic zero handling.
///
/// Non-finite values and both `+0.0` / `-0.0` (including values that round to
/// zero) normalize to `+0.0`.
double quantizeRecommendScore(double value) {
  if (!value.isFinite || value == 0.0) {
    return 0.0;
  }
  final rounded =
      (value * recommendScoreScale).roundToDouble() / recommendScoreScale;
  return rounded == 0.0 ? 0.0 : rounded;
}

/// Clamps an optional server `Retry-After` [value] into `[Duration.zero, cap]`.
Duration? clampRetryAfter(Duration? value, Duration cap) {
  if (value == null) {
    return null;
  }
  if (value.isNegative) {
    return Duration.zero;
  }
  return value > cap ? cap : value;
}

/// Formats a clamped `Retry-After` [duration] into a concise Chinese label.
String formatRetryAfterLabel(Duration duration) {
  final ms = duration.inMilliseconds;
  if (ms < 1000) {
    return '不足 1 秒';
  }
  if (ms % 1000 == 0) {
    return '${duration.inSeconds} 秒';
  }
  return '约 ${(ms / 1000).toStringAsFixed(1)} 秒';
}

/// Trims [rawTags], skips empty entries, deduplicates by first occurrence, and
/// stops once [maxCount] tags have been collected.
List<String> sanitizeRecommendTags(
  Iterable<String> rawTags, {
  required int maxCount,
}) {
  if (maxCount <= 0) {
    return const <String>[];
  }
  final result = <String>[];
  final seen = <String>{};
  for (final raw in rawTags) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty || !seen.add(cleaned)) {
      continue;
    }
    result.add(cleaned);
    if (result.length >= maxCount) {
      break;
    }
  }
  return result;
}
