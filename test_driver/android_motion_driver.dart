import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver(
      timeout: const Duration(minutes: 5),
      writeResponseOnFailure: true,
      responseDataCallback: (Map<String, dynamic>? data) async {
        if (data == null) return;
        final outPath = Platform.environment['WNACG_MOTION_REPORT'] ??
            'build/android-motion-profile.json';
        final file = File(outPath);
        await file.parent.create(recursive: true);
        await file.writeAsString(
          '${const JsonEncoder.withIndent('  ').convert(data)}\n',
        );
        stdout.writeln('Android motion profile report written to $outPath');
        final report = data['androidMotionProfile'];
        if (report is Map<String, dynamic>) {
          _printSummary(report);
        }
      },
    );

void _printSummary(Map<String, dynamic> report) {
  final mode = report['buildMode'];
  final platform = report['platform'];
  final hz = report['displayRefreshRateHz'];
  final budget = report['frameBudgetMs'];
  final framePolicy = report['framePolicy'];
  final realEngine = report['measuredOnRealEngine'];
  final validAndroid = report['validForAndroidAcceptance'];
  final offlineVerified = report['offlineVerified'];
  final scenarios = report['scenarios'];
  final scenarioCount = scenarios is List ? scenarios.length : 0;
  stdout.writeln(
    'Platform=$platform mode=$mode policy=$framePolicy refreshRate=${hz}Hz '
    'budget=${budget}ms scenarios=$scenarioCount offline=$offlineVerified '
    'measuredOnRealEngine=$realEngine '
    'validForAndroidAcceptance=$validAndroid',
  );
  if (scenarios is! List) return;
  for (final item in scenarios) {
    if (item is! Map<String, dynamic>) continue;
    final ui = item['uiMs'] as Map<String, dynamic>?;
    final raster = item['rasterMs'] as Map<String, dynamic>?;
    final vsync = item['vsync'] as Map<String, dynamic>?;
    final over = item['overBudget'] as Map<String, dynamic>?;
    final details = item['details'] as Map<String, dynamic>?;
    final detailSuffix = _formatDetailsSuffix(details);
    stdout.writeln(
      '  [${item['name']}] frames=${item['frameCount']} '
      'hz=${item['refreshRateHz']} vsyncHz=${vsync?['measuredHz']} '
      'budget=${item['budgetMs']}ms '
      'UI(p50/p95/p99)=${ui?['p50']}/${ui?['p95']}/${ui?['p99']}ms '
      'Raster(p50/p95/p99)=${raster?['p50']}/${raster?['p95']}/${raster?['p99']}ms '
      'over(ui/raster/either)=${over?['uiCount']}/${over?['rasterCount']}/${over?['eitherCount']}'
      '$detailSuffix',
    );
  }
}

String _formatDetailsSuffix(Map<String, dynamic>? details) {
  if (details == null || details.isEmpty) return '';
  final parts = <String>[];
  for (final key in const <String>[
    'sourceScreen',
    'tab',
    'readerType',
    'cycles',
    'peakScale',
    'maxDragDistancePx',
    'restoredToIdentity',
  ]) {
    if (details.containsKey(key)) {
      parts.add('$key=${details[key]}');
    }
  }
  return parts.isEmpty ? '' : ' (${parts.join(', ')})';
}
