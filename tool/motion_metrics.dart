import 'dart:convert' show ascii, jsonEncode, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data';
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/storage.dart';

/// Canonical ordered list of offline synthetic scenarios executed by the
/// Android Profile motion harness (`integration_test/android_motion_profile_test.dart`).
const List<String> kAndroidMotionScenarioNames = <String>[
  'route_transition',
  'list_scroll',
  'reader_page_turn_gallery',
  'reader_toolbar_toggle',
  'reader_press_zoom',
  'reader_zoom_webtoon',
  'idle_stability',
];

/// Returns canonical scenario names missing from [observedNames].
List<String> missingAndroidMotionScenarios(Iterable<String> observedNames) {
  final seen = observedNames.toSet();
  return <String>[
    for (final name in kAndroidMotionScenarioNames)
      if (!seen.contains(name)) name,
  ];
}

/// Frame timing sample captured from the engine (microseconds) paired with the
/// active display refresh rate observed when the frame was recorded.
class FrameSample {
  final int buildUs;
  final int rasterUs;
  final int totalSpanUs;
  final int vsyncOverheadUs;
  final int vsyncStartUs;
  final double refreshRateHz;

  const FrameSample({
    required this.buildUs,
    required this.rasterUs,
    required this.totalSpanUs,
    required this.vsyncOverheadUs,
    this.vsyncStartUs = 0,
    required this.refreshRateHz,
  });

  factory FrameSample.fromTiming(
    FrameTiming timing, {
    required double refreshRateHz,
  }) {
    return FrameSample(
      buildUs: timing.buildDuration.inMicroseconds,
      rasterUs: timing.rasterDuration.inMicroseconds,
      totalSpanUs: timing.totalSpan.inMicroseconds,
      vsyncOverheadUs: timing.vsyncOverhead.inMicroseconds,
      vsyncStartUs: timing.timestampInMicroseconds(FramePhase.vsyncStart),
      refreshRateHz: normalizeRefreshRateHz(refreshRateHz),
    );
  }

  double get frameBudgetUs => 1e6 / normalizeRefreshRateHz(refreshRateHz);
  bool get uiOverBudget => buildUs > frameBudgetUs;
  bool get rasterOverBudget => rasterUs > frameBudgetUs;
  bool get eitherOverBudget => uiOverBudget || rasterOverBudget;
}

/// Normalizes reported display refresh rate, falling back to 60 Hz only when
/// the platform reports a non-finite or non-positive value.
double normalizeRefreshRateHz(double rawHz) {
  if (!rawHz.isFinite || rawHz <= 0) {
    return 60.0;
  }
  return rawHz;
}

/// Frame budget in milliseconds for [refreshRateHz] (e.g. 60 -> 16.67 ms,
/// 90 -> 11.11 ms, 120 -> 8.33 ms, 144 -> 6.94 ms).
double frameBudgetMsForRefreshRate(double refreshRateHz) {
  return 1000.0 / normalizeRefreshRateHz(refreshRateHz);
}

/// Nearest-rank percentile in milliseconds from a sorted list of microsecond
/// durations. Returns 0.0 when [sortedUs] is empty.
double percentileMs(List<int> sortedUs, double percentile) {
  if (sortedUs.isEmpty) {
    return 0.0;
  }
  final rank = ((percentile / 100.0) * sortedUs.length).ceil();
  final index = (rank - 1).clamp(0, sortedUs.length - 1);
  return sortedUs[index] / 1000.0;
}

double _round2(double value) => (value * 100).roundToDouble() / 100.0;
double _round4(double value) => (value * 10000).roundToDouble() / 10000.0;

class ScenarioMotionSummary {
  final String name;
  final int frameCount;
  final double refreshRateHz;
  final double minRefreshRateHz;
  final double maxRefreshRateHz;
  final double budgetMs;
  final double uiP50Ms;
  final double uiP95Ms;
  final double uiP99Ms;
  final double uiMaxMs;
  final double rasterP50Ms;
  final double rasterP95Ms;
  final double rasterP99Ms;
  final double rasterMaxMs;
  final double totalP50Ms;
  final double totalP95Ms;
  final double totalP99Ms;
  final int uiOverBudgetCount;
  final double uiOverBudgetRate;
  final int rasterOverBudgetCount;
  final double rasterOverBudgetRate;
  final int eitherOverBudgetCount;
  final double eitherOverBudgetRate;
  final int activeVsyncDeltaCount;
  final double vsyncIntervalP50Ms;
  final double vsyncIntervalP95Ms;
  final double measuredVsyncHz;
  final double vsyncOverheadP50Ms;
  final double vsyncOverheadP95Ms;
  final Map<String, Object?> details;

  const ScenarioMotionSummary({
    required this.name,
    required this.frameCount,
    required this.refreshRateHz,
    required this.minRefreshRateHz,
    required this.maxRefreshRateHz,
    required this.budgetMs,
    required this.uiP50Ms,
    required this.uiP95Ms,
    required this.uiP99Ms,
    required this.uiMaxMs,
    required this.rasterP50Ms,
    required this.rasterP95Ms,
    required this.rasterP99Ms,
    required this.rasterMaxMs,
    required this.totalP50Ms,
    required this.totalP95Ms,
    required this.totalP99Ms,
    required this.uiOverBudgetCount,
    required this.uiOverBudgetRate,
    required this.rasterOverBudgetCount,
    required this.rasterOverBudgetRate,
    required this.eitherOverBudgetCount,
    required this.eitherOverBudgetRate,
    this.activeVsyncDeltaCount = 0,
    this.vsyncIntervalP50Ms = 0,
    this.vsyncIntervalP95Ms = 0,
    this.measuredVsyncHz = 0,
    this.vsyncOverheadP50Ms = 0,
    this.vsyncOverheadP95Ms = 0,
    this.details = const <String, Object?>{},
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'name': name,
        'frameCount': frameCount,
        'refreshRateHz': _round2(refreshRateHz),
        'minRefreshRateHz': _round2(minRefreshRateHz),
        'maxRefreshRateHz': _round2(maxRefreshRateHz),
        'budgetMs': _round2(budgetMs),
        'uiMs': <String, double>{
          'p50': _round2(uiP50Ms),
          'p95': _round2(uiP95Ms),
          'p99': _round2(uiP99Ms),
          'max': _round2(uiMaxMs),
        },
        'rasterMs': <String, double>{
          'p50': _round2(rasterP50Ms),
          'p95': _round2(rasterP95Ms),
          'p99': _round2(rasterP99Ms),
          'max': _round2(rasterMaxMs),
        },
        'totalSpanMs': <String, double>{
          'p50': _round2(totalP50Ms),
          'p95': _round2(totalP95Ms),
          'p99': _round2(totalP99Ms),
        },
        'vsync': <String, Object>{
          'activeDeltaCount': activeVsyncDeltaCount,
          'intervalP50Ms': _round2(vsyncIntervalP50Ms),
          'intervalP95Ms': _round2(vsyncIntervalP95Ms),
          'measuredHz': _round2(measuredVsyncHz),
          'overheadP50Ms': _round2(vsyncOverheadP50Ms),
          'overheadP95Ms': _round2(vsyncOverheadP95Ms),
        },
        'overBudget': <String, Object>{
          'uiCount': uiOverBudgetCount,
          'uiRate': _round4(uiOverBudgetRate),
          'rasterCount': rasterOverBudgetCount,
          'rasterRate': _round4(rasterOverBudgetRate),
          'eitherCount': eitherOverBudgetCount,
          'eitherRate': _round4(eitherOverBudgetRate),
        },
        if (details.isNotEmpty) 'details': details,
      };
}

/// Summarizes UI/raster/total frame timings against each frame's actual
/// refresh-rate budget.
ScenarioMotionSummary summarizeMotionScenario({
  required String name,
  required List<FrameSample> samples,
  required double fallbackRefreshRateHz,
  Map<String, Object?> details = const <String, Object?>{},
}) {
  final fallbackHz = normalizeRefreshRateHz(fallbackRefreshRateHz);
  if (samples.isEmpty) {
    return ScenarioMotionSummary(
      name: name,
      frameCount: 0,
      refreshRateHz: fallbackHz,
      minRefreshRateHz: fallbackHz,
      maxRefreshRateHz: fallbackHz,
      budgetMs: frameBudgetMsForRefreshRate(fallbackHz),
      uiP50Ms: 0,
      uiP95Ms: 0,
      uiP99Ms: 0,
      uiMaxMs: 0,
      rasterP50Ms: 0,
      rasterP95Ms: 0,
      rasterP99Ms: 0,
      rasterMaxMs: 0,
      totalP50Ms: 0,
      totalP95Ms: 0,
      totalP99Ms: 0,
      uiOverBudgetCount: 0,
      uiOverBudgetRate: 0,
      rasterOverBudgetCount: 0,
      rasterOverBudgetRate: 0,
      eitherOverBudgetCount: 0,
      eitherOverBudgetRate: 0,
      details: details,
    );
  }

  final uiUs = samples.map((s) => s.buildUs).toList()..sort();
  final rasterUs = samples.map((s) => s.rasterUs).toList()..sort();
  final totalUs = samples.map((s) => s.totalSpanUs).toList()..sort();
  final overheadUs = samples.map((s) => s.vsyncOverheadUs).toList()..sort();
  final vsyncDeltasUs = <int>[];
  for (var i = 1; i < samples.length; i++) {
    final prev = samples[i - 1].vsyncStartUs;
    final curr = samples[i].vsyncStartUs;
    if (prev > 0 && curr > prev) {
      final delta = curr - prev;
      // Only include active animation cadence intervals (<= 100ms).
      if (delta <= 100000) {
        vsyncDeltasUs.add(delta);
      }
    }
  }
  vsyncDeltasUs.sort();
  final vsyncP50Ms = percentileMs(vsyncDeltasUs, 50);
  final vsyncP95Ms = percentileMs(vsyncDeltasUs, 95);
  final measuredHz = vsyncP50Ms > 0 ? (1000.0 / vsyncP50Ms) : 0.0;
  final rates = samples
      .map((s) => normalizeRefreshRateHz(s.refreshRateHz))
      .toList()
    ..sort();
  final medianHz = rates[rates.length ~/ 2];

  var uiOver = 0;
  var rasterOver = 0;
  var eitherOver = 0;
  for (final sample in samples) {
    if (sample.uiOverBudget) uiOver++;
    if (sample.rasterOverBudget) rasterOver++;
    if (sample.eitherOverBudget) eitherOver++;
  }

  final n = samples.length;
  return ScenarioMotionSummary(
    name: name,
    frameCount: n,
    refreshRateHz: medianHz,
    minRefreshRateHz: rates.first,
    maxRefreshRateHz: rates.last,
    budgetMs: frameBudgetMsForRefreshRate(medianHz),
    uiP50Ms: percentileMs(uiUs, 50),
    uiP95Ms: percentileMs(uiUs, 95),
    uiP99Ms: percentileMs(uiUs, 99),
    uiMaxMs: uiUs.last / 1000.0,
    rasterP50Ms: percentileMs(rasterUs, 50),
    rasterP95Ms: percentileMs(rasterUs, 95),
    rasterP99Ms: percentileMs(rasterUs, 99),
    rasterMaxMs: rasterUs.last / 1000.0,
    totalP50Ms: percentileMs(totalUs, 50),
    totalP95Ms: percentileMs(totalUs, 95),
    totalP99Ms: percentileMs(totalUs, 99),
    uiOverBudgetCount: uiOver,
    uiOverBudgetRate: uiOver / n,
    rasterOverBudgetCount: rasterOver,
    rasterOverBudgetRate: rasterOver / n,
    eitherOverBudgetCount: eitherOver,
    eitherOverBudgetRate: eitherOver / n,
    activeVsyncDeltaCount: vsyncDeltasUs.length,
    vsyncIntervalP50Ms: vsyncP50Ms,
    vsyncIntervalP95Ms: vsyncP95Ms,
    measuredVsyncHz: measuredHz,
    vsyncOverheadP50Ms: percentileMs(overheadUs, 50),
    vsyncOverheadP95Ms: percentileMs(overheadUs, 95),
    details: details,
  );
}

/// Deterministic textured 8-bit RGB PNG generator for offline synthetic tests.
Uint8List generateSyntheticPng(int seed, int width, int height) {
  final rowStride = 1 + width * 3;
  final raw = Uint8List(height * rowStride);
  var state = (0x9E3779B9 ^ ((seed + 1) * 0x85EBCA6B)) & 0xFFFFFFFF;
  for (var y = 0; y < height; y++) {
    final rowBase = y * rowStride;
    raw[rowBase] = 0;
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
  final compressed = ZLibCodec(level: 1).encode(raw);
  final out = BytesBuilder(copy: false);
  out.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ihdr = Uint8List(13);
  final bd = ByteData.sublistView(ihdr);
  bd.setUint32(0, width, Endian.big);
  bd.setUint32(4, height, Endian.big);
  ihdr[8] = 8;
  ihdr[9] = 2;
  _writePngChunk(out, 'IHDR', ihdr);
  _writePngChunk(out, 'IDAT', compressed);
  _writePngChunk(out, 'IEND', const <int>[]);
  return out.takeBytes();
}

/// Seeds a valid offline disk cache image entry under `dataDir/image_cache/`
/// so `methods.cacheImage(url)` resolves locally without any network call.
Future<String> seedOfflineDiskCacheImage({
  required String url,
  required Uint8List pngBytes,
  required int width,
  required int height,
}) async {
  final uri = Uri.parse(url);
  final canonical = 'https://${uri.host.toLowerCase()}${uri.path}';
  final cacheKey = sha256.convert(utf8.encode(canonical)).toString();
  final cacheDir = Directory(
    p.normalize(p.join(dataDir.path, cache.imageCacheDirName)),
  );
  if (!await cacheDir.exists()) {
    await cacheDir.create(recursive: true);
  }
  final fileName = '$cacheKey.png';
  final dataFile = File(p.join(cacheDir.path, fileName));
  await dataFile.writeAsBytes(pngBytes, flush: true);
  final stat = await dataFile.stat();
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final metaFile = File(p.join(cacheDir.path, '$cacheKey.meta.json'));
  await metaFile.writeAsString(
    jsonEncode(<String, Object>{
      'file': fileName,
      'width': width,
      'height': height,
      'size': pngBytes.length,
      'updatedAt': nowMs,
      'accessedAt': nowMs,
      'fileMtime': stat.modified.millisecondsSinceEpoch,
    }),
    flush: true,
  );
  return p.normalize(dataFile.path);
}

void _writePngChunk(BytesBuilder out, String type, List<int> data) {
  final header = Uint8List(8);
  ByteData.sublistView(header).setUint32(0, data.length, Endian.big);
  final typeBytes = ascii.encode(type);
  header.setRange(4, 8, typeBytes);
  out.add(header);
  out.add(data);
  final crc = _crc32(typeBytes, data);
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

int _crc32(List<int> typeBytes, List<int> data) {
  var c = 0xFFFFFFFF;
  for (var i = 0; i < typeBytes.length; i++) {
    c = _crcTable[(c ^ typeBytes[i]) & 0xFF] ^ (c >>> 8);
  }
  for (var i = 0; i < data.length; i++) {
    c = _crcTable[(c ^ data[i]) & 0xFF] ^ (c >>> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
