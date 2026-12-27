import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/lab_screen.dart';
import 'package:wnacg/lab/stats/reading_stats_access.dart';
import 'package:wnacg/lab/stats/reading_stats_repository.dart';
import 'package:wnacg/lab/stats/reading_stats_screen.dart';

class _OfflineHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Reading stats tests must remain offline');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? originalOverrides;
  final tempDirs = <Directory>[];

  Future<Directory> createTempRoot(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_stats_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  Future<void> cleanupTempDirs() async {
    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  }

  setUpAll(() {
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _OfflineHttpOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = originalOverrides;
  });

  tearDown(() async {
    resetReadingStatsAccessForTest();
    resetDiscoverAccessForTest();
    await closeStorage();
    await cleanupTempDirs();
  });

  group('ReadingStatsAccess opt-in toggle', () {
    test(
      'defaults to off, persists opt-in, and bumps session epoch on disable',
      () async {
        final store = <String, String>{};
        configureReadingStatsAccessForTest(
          readProperty: (key) async => store[key] ?? '',
          writeProperty: (key, value) async {
            store[key] = value;
          },
        );

        await loadReadingStatsEnabled();
        expect(readingStatsEnabled.value, isFalse);

        final epochBefore = readingStatsSessionEpoch;
        expect(await setReadingStatsEnabled(true), isTrue);
        expect(readingStatsEnabled.value, isTrue);
        expect(store[readingStatsEnabledPropertyKey], 'true');

        expect(await setReadingStatsEnabled(false), isTrue);
        expect(readingStatsEnabled.value, isFalse);
        expect(store[readingStatsEnabledPropertyKey], 'false');
        expect(readingStatsSessionEpoch, greaterThan(epochBefore));
      },
    );
  });

  group('computeLocalReadingStats SQLite aggregation', () {
    test('handles completely empty tables without errors', () async {
      final root = await createTempRoot('empty_');
      await initStorage(root: root.path);

      final now = DateTime(2026, 12, 15, 10, 0);
      final stats = await computeLocalReadingStats(nowProvider: () => now);

      expect(stats.isEmpty, isTrue);
      expect(stats.totalComicsRead, 0);
      expect(stats.completedCount, 0);
      expect(stats.inProgressCount, 0);
      expect(stats.unknownCompletionCount, 0);
      expect(stats.estimatedPagesRead, 0);
      expect(stats.completedDownloadsCount, 0);
      expect(stats.cachedDownloadSizeBytes, 0);
      expect(stats.uncachedDownloadSizeCount, 0);
      expect(stats.bookmarkCount, 0);
      expect(stats.topTags, isEmpty);
      expect(stats.monthlyCounts, hasLength(12));
      expect(
        stats.monthlyCounts.first,
        const MonthlyReadingCount(year: 2026, month: 1, count: 0),
      );
      expect(
        stats.monthlyCounts.last,
        const MonthlyReadingCount(year: 2026, month: 12, count: 0),
      );
    });

    test(
      'accurately aggregates history, completion, pages, downloads, bookmarks, deduplicated tags, and 12-month buckets',
      () async {
        final root = await createTempRoot('full_');
        await initStorage(root: root.path);

        final now = DateTime(2026, 12, 20, 12, 0);
        final dec2026 = DateTime(2026, 12, 5).millisecondsSinceEpoch;
        final nov2026 = DateTime(2026, 11, 10).millisecondsSinceEpoch;
        final jan2026 = DateTime(2026, 1, 2).millisecondsSinceEpoch;
        final old2025 = DateTime(2025, 6, 1).millisecondsSinceEpoch;

        // 1. Real history entries in view_log:
        // Comic 101: completed (last_page 19 of 20 pages from downloads), viewed Dec 2026.
        await db.insert('view_log', <String, Object?>{
          'comic_id': 101,
          'title': 'Comic 101',
          'cover': 'https://example.invalid/101.jpg',
          'last_page': 19,
          'viewed_at': dec2026,
        });
        // Comic 102: in progress (last_page 4 of 10 pages from recommend_tag_cache), viewed Dec 2026.
        await db.insert('view_log', <String, Object?>{
          'comic_id': 102,
          'title': 'Comic 102',
          'cover': '',
          'last_page': 4,
          'viewed_at': dec2026,
        });
        // Comic 103: unknown page count, last_page 2 -> 3 estimated pages, viewed Nov 2026.
        await db.insert('view_log', <String, Object?>{
          'comic_id': 103,
          'title': 'Comic 103',
          'cover': '',
          'last_page': 2,
          'viewed_at': nov2026,
        });
        // Comic 104: viewed Jan 2026, last_page 0 -> 1 estimated page.
        await db.insert('view_log', <String, Object?>{
          'comic_id': 104,
          'title': 'Comic 104',
          'cover': '',
          'last_page': 0,
          'viewed_at': jan2026,
        });
        // Comic 105: viewed outside 12-month window (June 2025), still counts in totalComicsRead.
        await db.insert('view_log', <String, Object?>{
          'comic_id': 105,
          'title': 'Comic 105',
          'cover': '',
          'last_page': 9,
          'viewed_at': old2025,
        });
        // Non-history row (metadata-less chapter progress) -> must be excluded.
        await db.insert('view_log', <String, Object?>{
          'comic_id': 999,
          'title': '',
          'cover': '',
          'last_page': 50,
          'viewed_at': dec2026,
        });

        // 2. Downloads:
        // Comic 101: completed, 20 pages, cached size 2 MiB, tags ["汉化", "纯爱"]
        await db.insert('downloads', <String, Object?>{
          'id': 101,
          'status': 1,
          'deleting': 0,
          'page_count': 20,
          'size_bytes': 2 * 1024 * 1024,
          'tags_json': '["汉化", "纯爱"]',
        });
        // Comic 201: completed, uncached size (-1), tags ["汉化", "单行本"]
        await db.insert('downloads', <String, Object?>{
          'id': 201,
          'status': 1,
          'deleting': 0,
          'page_count': 30,
          'size_bytes': -1,
          'tags_json': '["汉化", "单行本"]',
        });
        // Comic 202: deleting = 1 -> must be ignored.
        await db.insert('downloads', <String, Object?>{
          'id': 202,
          'status': 1,
          'deleting': 1,
          'page_count': 10,
          'size_bytes': 1024,
          'tags_json': '["已删除标签"]',
        });

        // 3. recommend_tag_cache:
        // Comic 101 again with duplicate tag "汉化" -> must NOT double-count for comic 101.
        await db.insert(recommendTagCacheTable, <String, Object?>{
          'origin': 'https://a.invalid',
          'work_id': 101,
          'tags_json': '["汉化", "全彩"]',
          'page_count': 20,
          'fetched_at': dec2026,
          'last_access_at': dec2026,
          'byte_size': 100,
        });
        // Comic 102: 10 pages, tags ["纯爱", "短篇"]
        await db.insert(recommendTagCacheTable, <String, Object?>{
          'origin': 'https://a.invalid',
          'work_id': 102,
          'tags_json': '["纯爱", "短篇"]',
          'page_count': 10,
          'fetched_at': dec2026,
          'last_access_at': dec2026,
          'byte_size': 100,
        });
        // Malformed tags_json -> tolerated safely.
        await db.insert(recommendTagCacheTable, <String, Object?>{
          'origin': 'https://a.invalid',
          'work_id': 103,
          'tags_json': '{not-a-list',
          'page_count': null,
          'fetched_at': nov2026,
          'last_access_at': nov2026,
          'byte_size': 10,
        });

        // 4. reader_bookmarks: 2 saved bookmarks.
        await db.insert(readerBookmarksTable, <String, Object?>{
          'comic_id': 101,
          'page_index': 3,
          'created_at': dec2026,
          'note': '',
        });
        await db.insert(readerBookmarksTable, <String, Object?>{
          'comic_id': 102,
          'page_index': 1,
          'created_at': dec2026,
          'note': 'fav',
        });

        final stats = await computeLocalReadingStats(nowProvider: () => now);

        expect(stats.totalComicsRead, 5);
        expect(stats.completedCount, 1); // 101
        expect(stats.inProgressCount, 1); // 102
        expect(stats.unknownCompletionCount, 3); // 103, 104, 105
        // 20 (101) + 5 (102) + 3 (103) + 1 (104) + 10 (105) = 39
        expect(stats.estimatedPagesRead, 39);
        expect(stats.completedDownloadsCount, 2);
        expect(stats.cachedDownloadSizeBytes, 2 * 1024 * 1024);
        expect(stats.uncachedDownloadSizeCount, 1);
        expect(stats.bookmarkCount, 2);

        // Tag counts: 汉化 (101, 201 => 2), 纯爱 (101, 102 => 2), 全彩 (1), 单行本 (1), 短篇 (1).
        expect(stats.topTags, hasLength(5));
        expect(stats.topTags.map((t) => t.tag), isNot(contains('已删除标签')));
        final tagMap = <String, int>{
          for (final t in stats.topTags) t.tag: t.count,
        };
        expect(tagMap['汉化'], 2);
        expect(tagMap['纯爱'], 2);

        // Monthly counts: Jan=1, Nov=1, Dec=2, all other months=0.
        expect(stats.monthlyCounts, hasLength(12));
        final byMonth = <int, int>{
          for (final m in stats.monthlyCounts) m.month: m.count,
        };
        expect(byMonth[1], 1);
        expect(byMonth[11], 1);
        expect(byMonth[12], 2);
        expect(byMonth[6], 0);
      },
    );
  });

  group('ReadingStatsScreen & LabScreen widget flows', () {
    testWidgets(
      'default-off gating executes zero queries, enabling loads stats, and Reset & Hide disables without deleting history',
      (WidgetTester tester) async {
        final store = <String, String>{};
        configureReadingStatsAccessForTest(
          readProperty: (key) async => store[key] ?? '',
          writeProperty: (key, value) async {
            store[key] = value;
          },
        );
        configureDiscoverAccessForTest(
          readProperty: (_) async => '',
          writeProperty: (_, _) async {},
          markLoaded: true,
        );

        var queryCount = 0;
        final sampleSnapshot = ReadingStatsSnapshot(
          totalComicsRead: 12,
          completedCount: 5,
          inProgressCount: 4,
          unknownCompletionCount: 3,
          estimatedPagesRead: 420,
          completedDownloadsCount: 3,
          cachedDownloadSizeBytes: 0,
          uncachedDownloadSizeCount: 3,
          bookmarkCount: 7,
          topTags: const <TagFrequency>[
            TagFrequency(tag: '纯爱', count: 6),
            TagFrequency(tag: '汉化', count: 4),
          ],
          monthlyCounts: <MonthlyReadingCount>[
            for (var m = 1; m <= 12; m++)
              MonthlyReadingCount(year: 2026, month: m, count: m == 12 ? 5 : 0),
          ],
          computedAt: DateTime(2026, 12, 20),
        );

        // 1. Opening ReadingStatsScreen directly while disabled runs zero queries.
        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: ReadingStatsScreen(
              loadStats: () async {
                queryCount++;
                return sampleSnapshot;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(queryCount, 0);
        expect(find.text('阅读统计已关闭'), findsOneWidget);
        expect(find.byKey(readingStatsOverviewGridKey), findsNothing);

        // 2. Enable via button -> computes stats on demand and renders cards + unknown size.
        await tester.tap(find.byKey(readingStatsEnableButtonKey));
        await tester.pumpAndSettle();

        expect(queryCount, 1);
        expect(readingStatsEnabled.value, isTrue);
        expect(find.byKey(readingStatsOverviewGridKey), findsOneWidget);
        expect(find.text('12'), findsOneWidget);
        expect(find.text('420'), findsOneWidget);
        expect(find.text('未知'), findsOneWidget);
        final listScrollable = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text('纯爱'),
          200,
          scrollable: listScrollable,
        );
        expect(find.text('纯爱'), findsOneWidget);

        // 3. Manual Refresh triggers another on-demand computation.
        await tester.tap(find.byKey(readingStatsRefreshButtonKey));
        await tester.pumpAndSettle();
        expect(queryCount, 2);

        // 4. Reset and Hide disables opt-in and hides summary cards immediately.
        await tester.scrollUntilVisible(
          find.byKey(readingStatsResetAndHideButtonKey),
          200,
          scrollable: listScrollable,
        );
        await tester.tap(find.byKey(readingStatsResetAndHideButtonKey));
        await tester.pumpAndSettle();

        expect(readingStatsEnabled.value, isFalse);
        expect(store[readingStatsEnabledPropertyKey], 'false');
        expect(find.text('阅读统计已关闭'), findsOneWidget);
        expect(find.byKey(readingStatsOverviewGridKey), findsNothing);
      },
    );

    testWidgets(
      'LabScreen toggles Reading Statistics on and navigates into ReadingStatsScreen',
      (WidgetTester tester) async {
        final store = <String, String>{};
        configureReadingStatsAccessForTest(
          readProperty: (key) async => store[key] ?? '',
          writeProperty: (key, value) async {
            store[key] = value;
          },
        );
        configureDiscoverAccessForTest(
          readProperty: (_) async => '',
          writeProperty: (_, _) async {},
          markLoaded: true,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: LabScreen(
              readingStatsBuilderForTest: (_) =>
                  const Scaffold(body: Text('STATS_ROUTE_OPENED')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('阅读统计'), findsOneWidget);
        expect(find.byKey(labReadingStatsSwitchKey), findsOneWidget);
        expect(find.byKey(labReadingStatsEntryKey), findsNothing);

        // Turn on Reading Statistics toggle in LabScreen.
        await tester.tap(find.byKey(labReadingStatsSwitchKey));
        await tester.pumpAndSettle();

        expect(readingStatsEnabled.value, isTrue);
        expect(find.byKey(labReadingStatsEntryKey), findsOneWidget);

        // Tap entry to open ReadingStatsScreen.
        await tester.tap(find.byKey(labReadingStatsEntryKey));
        await tester.pumpAndSettle();

        expect(find.text('STATS_ROUTE_OPENED'), findsOneWidget);
      },
    );
  });
}
