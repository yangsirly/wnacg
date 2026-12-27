import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io'
    show
        Directory,
        File,
        HttpClient,
        HttpOverrides,
        SecurityContext,
        SocketException;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' show downloadStatusSuccess;
import 'package:wnacg/backend/history.dart' as history_backend;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/drag_region_lock.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/gesture_speed.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_scroll_by_screen_percentage.dart';
import 'package:wnacg/configs/reader_side_inset.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';

const String _testHost = 'https://mirror.example.test';

// Minimal valid 1x1 transparent PNG bytes for offline download fixtures.
final Uint8List _tinyPng = Uint8List.fromList(<int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

class _RejectingHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Network disabled in widget test');
  }
}

class _InMemoryShelfKvStore implements ShelfKvStore {
  final Map<String, String> data = <String, String>{};

  @override
  Future<String> read(String key) async => data[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }
}

class _PagedFakeShelfRepository implements ShelfRepository {
  final List<ShelfHistoryRecord> allHistories;
  final List<ShelfDownloadRecord> downloads;
  final ShelfMarkerStore _store;
  Map<int, ShelfMarker>? _initialMarkers;
  bool _seeded = false;

  /// When set, overrides the effective page size for testing pagination.
  final int? pageSize;

  _PagedFakeShelfRepository({
    List<ShelfHistoryRecord>? histories,
    List<ShelfDownloadRecord>? downloads,
    Map<int, ShelfMarker>? initialMarkers,
    this.pageSize,
  }) : allHistories = List<ShelfHistoryRecord>.of(
         histories ?? const <ShelfHistoryRecord>[],
       ),
       downloads = List<ShelfDownloadRecord>.of(
         downloads ?? const <ShelfDownloadRecord>[],
       ),
       _store = ShelfMarkerStore(
         kv: _InMemoryShelfKvStore(),
         nowMs: () => 1766570000000,
       ) {
    if (initialMarkers != null && initialMarkers.isNotEmpty) {
      _initialMarkers = Map<int, ShelfMarker>.of(initialMarkers);
    }
  }

  Future<void> _ensureSeeded() async {
    if (_seeded) return;
    _seeded = true;
    final seed = _initialMarkers;
    if (seed != null) {
      await _store.saveMarkers(seed);
    }
  }

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
  }) async {
    await _ensureSeeded();
    final markers = await _store.loadMarkers();
    final int visibleCount;
    if (pageSize != null) {
      final pages =
          1 +
          ((historyLimit - defaultShelfHistoryLimit) ~/
              shelfHistoryPageIncrement);
      visibleCount = (pages * pageSize!).clamp(0, allHistories.length);
    } else {
      visibleCount = allHistories.length;
    }
    final slice = List<ShelfHistoryRecord>.unmodifiable(
      allHistories.take(visibleCount),
    );
    final currentDownloads = List<ShelfDownloadRecord>.unmodifiable(downloads);
    return ShelfSnapshot(
      histories: slice,
      downloads: currentDownloads,
      markers: Map<int, ShelfMarker>.unmodifiable(markers),
      items: mergeShelfItems(
        histories: slice,
        downloads: currentDownloads,
        markers: markers,
      ),
      hasMoreHistory: visibleCount < allHistories.length,
      loadedHistoryLimit: historyLimit,
    );
  }

  @override
  Future<ShelfLaterMutationResult> setReadLater(
    int comicId,
    bool readLater, {
    String? titleSnapshot,
  }) async {
    await _ensureSeeded();
    return _store.setReadLaterDetailed(
      comicId,
      readLater,
      titleSnapshot: titleSnapshot,
    );
  }

  @override
  Future<Map<int, ShelfMarker>> undoLaterMutation(
    ShelfLaterMutationResult mutation,
  ) async {
    await _ensureSeeded();
    return _store.undoLaterMutation(mutation);
  }

  @override
  Future<Map<int, ShelfMarker>> setTags(
    int comicId,
    Iterable<String> tags,
  ) async {
    await _ensureSeeded();
    return _store.setTags(comicId, tags);
  }

  @override
  Future<Map<int, ShelfMarker>> removeMarker(int comicId) async {
    await _ensureSeeded();
    return _store.removeMarker(comicId);
  }

  @override
  Future<Map<int, ShelfMarker>> clearAllReadLater() async {
    await _ensureSeeded();
    return _store.clearAllReadLater();
  }

  @override
  Future<Map<int, ShelfMarker>> clearAllMarkers() async {
    await _ensureSeeded();
    return _store.clearAllMarkers();
  }

  @override
  Future<ShelfBatchLaterMutationResult> setReadLaterBatch(
    Iterable<int> comicIds,
    bool readLater, {
    Map<int, String> titleSnapshots = const <int, String>{},
  }) async {
    await _ensureSeeded();
    return _store.setReadLaterBatch(
      comicIds,
      readLater,
      titleSnapshots: titleSnapshots,
    );
  }

  @override
  Future<Map<int, ShelfMarker>> undoBatchLaterMutation(
    ShelfBatchLaterMutationResult mutation,
  ) async {
    await _ensureSeeded();
    return _store.undoBatchLaterMutation(mutation);
  }

  @override
  Future<Map<int, ShelfMarker>> updateTagsBatch(
    Iterable<int> comicIds, {
    Iterable<String> addTags = const <String>[],
    Iterable<String> removeTags = const <String>[],
  }) async {
    await _ensureSeeded();
    return _store.updateTagsBatch(
      comicIds,
      addTags: addTags,
      removeTags: removeTags,
    );
  }

  @override
  Future<Map<int, ShelfMarker>> removeMarkersBatch(
    Iterable<int> comicIds,
  ) async {
    await _ensureSeeded();
    return _store.removeMarkersBatch(comicIds);
  }
}

ShelfDownloadRecord _download({
  required int id,
  required String title,
  int pageCount = 24,
  int pageDown = 24,
  List<String> tags = const <String>[],
}) {
  return ShelfDownloadRecord(
    id: id,
    host: _testHost,
    cover: '$_testHost/c/$id.jpg',
    title: title,
    status: downloadStatusSuccess,
    coverDownload: false,
    fetchedInfo: true,
    fetchPage: true,
    pageCount: pageCount,
    pageDown: pageDown,
    deleting: false,
    coverPath: '',
    tags: tags,
    createdAt: 1766500000000,
    updatedAt: 1766500000000,
  );
}

ShelfItem _historyItem(int comicId, int? viewedAtMs, {String? title}) {
  final history = viewedAtMs != null && viewedAtMs > 0
      ? ShelfHistoryRecord(
          comicId: comicId,
          title: title ?? '漫画 $comicId',
          cover: '',
          lastPage: 3,
          viewedAt: viewedAtMs,
        )
      : null;
  final classification = classifyShelfSignals(history: history, download: null);
  return ShelfItem(
    comicId: comicId,
    title: title ?? '漫画 $comicId',
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: history,
    download: null,
    marker: ShelfMarker.empty,
    readingState: classification.readingState,
    downloadState: classification.downloadState,
    classificationBasis: classification.basis,
  );
}

Future<void> _initReaderConfigs() async {
  await methods.saveProperty(k: 'host', v: _testHost);
  await methods.saveProperty(k: 'readerType', v: ReaderType.webtoon.toString());
  await methods.saveProperty(
    k: 'pager_controller_mode',
    v: PagerControllerMode.stream.toString(),
  );
  await initHost();
  await initPagerControllerMode();
  await initPagerViewMode();
  await initPagerColumnCount();
  await initShowViewedMark();
  await initReaderControllerType();
  await initReaderDirection();
  await initReaderSliderPosition();
  await initReaderType();
  await initWebToonScrollMode();
  await initReaderScrollByScreenPercentage();
  await initReaderZoomScale();
  await initReaderSideInset();
  await initReaderWheel();
  await initDragRegionLock();
  await initGestureSpeed();
  await initFullScreenPageNumber();
  await setFullScreenShowPageNumber(true);
  await initTwoPageDirection();
  await initReaderTwoPageDirection();
  await initVolumeController();
  await initNoReaderAnime();
  await setNoReaderAnime(true);
  await initContentConvert();
}

http.Response _utf8Html(String html) {
  return http.Response.bytes(
    utf8.encode(html),
    200,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

String _galleryHtmlForPages(int aid, int count) {
  final captions = List<String>.generate(
    count,
    (i) => '${(i + 1).toString().padLeft(3, '0')}.png',
  );
  final urls = List<String>.generate(
    count,
    (i) =>
        'https://img5.cdn.example.test/data/$aid/${(i + 1).toString().padLeft(3, '0')}.png',
  );
  final payload = jsonEncode(<String, Object>{
    'aid': aid,
    'page_caption': captions,
    'page_url': urls,
  });
  return '''
<!doctype html>
<html>
<body>
<script>
mReader.initData($payload);
</script>
</body>
</html>
''';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime(2026, 12, 24, 15, 30);
  int msAt(DateTime dt) => dt.millisecondsSinceEpoch;

  group('History relative date bucketing unit tests', () {
    test(
      'buckets today, yesterday, past 7 days, older YYYY-MM-DD, future, and unknown',
      () {
        expect(formatHistoryDateBucket(null, now: now), '时间未知');
        expect(formatHistoryDateBucket(0, now: now), '时间未知');
        expect(formatHistoryDateBucket(-100, now: now), '时间未知');

        // Same local calendar day (morning and late evening).
        expect(
          formatHistoryDateBucket(msAt(DateTime(2026, 12, 24, 0, 1)), now: now),
          '今天',
        );
        expect(
          formatHistoryDateBucket(
            msAt(DateTime(2026, 12, 24, 23, 59)),
            now: now,
          ),
          '今天',
        );

        // Previous local calendar day.
        expect(
          formatHistoryDateBucket(
            msAt(DateTime(2026, 12, 23, 23, 55)),
            now: now,
          ),
          '昨天',
        );
        expect(
          formatHistoryDateBucket(msAt(DateTime(2026, 12, 23, 0, 5)), now: now),
          '昨天',
        );

        // Past 7 local calendar days excluding today and yesterday (2..6 days ago).
        for (var daysAgo = 2; daysAgo <= 6; daysAgo++) {
          final dt = DateTime(2026, 12, 24 - daysAgo, 12, 0);
          expect(formatHistoryDateBucket(msAt(dt), now: now), '本周');
        }

        // 7 days ago and older -> YYYY-MM-DD.
        expect(
          formatHistoryDateBucket(
            msAt(DateTime(2026, 12, 17, 18, 0)),
            now: now,
          ),
          '2026-12-17',
        );
        expect(
          formatHistoryDateBucket(msAt(DateTime(2025, 1, 5, 9, 0)), now: now),
          '2025-01-05',
        );

        // Future timestamp from clock skew -> explicit YYYY-MM-DD (not 今天).
        expect(
          formatHistoryDateBucket(
            msAt(DateTime(2026, 12, 26, 10, 0)),
            now: now,
          ),
          '2026-12-26',
        );
      },
    );

    test(
      'groupHistoryItemsByDate projects sorted items with accurate counts and no duplicate/empty headers',
      () {
        expect(groupHistoryItemsByDate(const <ShelfItem>[], now: now), isEmpty);

        final items = <ShelfItem>[
          _historyItem(1, msAt(DateTime(2026, 12, 24, 14, 0))),
          _historyItem(2, msAt(DateTime(2026, 12, 24, 9, 0))),
          _historyItem(3, msAt(DateTime(2026, 12, 23, 20, 0))),
          _historyItem(4, msAt(DateTime(2026, 12, 21, 11, 0))),
          _historyItem(5, msAt(DateTime(2026, 12, 19, 10, 0))),
          _historyItem(6, msAt(DateTime(2026, 12, 10, 8, 0))),
          _historyItem(7, null),
        ];

        final grouped = groupHistoryItemsByDate(items, now: now);
        expect(grouped.length, 5 + 7);

        final headers = grouped.whereType<ShelfHistoryDateHeader>().toList();
        expect(headers.map((h) => (h.label, h.count)).toList(), <(String, int)>[
          ('今天', 2),
          ('昨天', 1),
          ('本周', 2),
          ('2026-12-10', 1),
          ('时间未知', 1),
        ]);

        final comicIds = grouped
            .whereType<ShelfHistoryComicEntry>()
            .map((e) => e.item.comicId)
            .toList();
        expect(comicIds, <int>[1, 2, 3, 4, 5, 6, 7]);
      },
    );
  });

  group(
    'ShelfScreen history date headers, filtering, pagination, and mode isolation',
    () {
      HttpOverrides? previousHttpOverrides;

      setUp(() {
        previousHttpOverrides = HttpOverrides.current;
        HttpOverrides.global = _RejectingHttpOverrides();
      });

      tearDown(() {
        HttpOverrides.global = previousHttpOverrides;
      });

      testWidgets(
        'groups history under 今天/昨天/本周/YYYY-MM-DD, regroups on filter/search/load-more, and keeps detail tap intact',
        (tester) async {
          tester.view.physicalSize = const Size(412, 1200);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          final openedDetails = <int>[];
          final repo = _PagedFakeShelfRepository(
            pageSize: 3,
            histories: <ShelfHistoryRecord>[
              ShelfHistoryRecord(
                comicId: 11,
                title: '今日阅读中',
                cover: '',
                lastPage: 5,
                viewedAt: msAt(DateTime(2026, 12, 24, 14, 0)),
              ),
              ShelfHistoryRecord(
                comicId: 12,
                title: '今日已读完',
                cover: '',
                lastPage: 23,
                viewedAt: msAt(DateTime(2026, 12, 24, 9, 0)),
              ),
              ShelfHistoryRecord(
                comicId: 13,
                title: '昨日作品甲',
                cover: '',
                lastPage: 8,
                viewedAt: msAt(DateTime(2026, 12, 23, 21, 0)),
              ),
              // Loaded on second page: merges into 昨天 + introduces 本周 and 2026-12-10.
              ShelfHistoryRecord(
                comicId: 14,
                title: '昨日作品乙',
                cover: '',
                lastPage: 4,
                viewedAt: msAt(DateTime(2026, 12, 23, 10, 0)),
              ),
              ShelfHistoryRecord(
                comicId: 15,
                title: '本周作品',
                cover: '',
                lastPage: 2,
                viewedAt: msAt(DateTime(2026, 12, 20, 18, 0)),
              ),
              ShelfHistoryRecord(
                comicId: 16,
                title: '较早作品',
                cover: '',
                lastPage: 6,
                viewedAt: msAt(DateTime(2026, 12, 10, 12, 0)),
              ),
            ],
            downloads: <ShelfDownloadRecord>[
              _download(id: 12, title: '今日已读完', pageCount: 24, pageDown: 24),
            ],
            initialMarkers: const <int, ShelfMarker>{
              11: ShelfMarker(tags: <String>['精选']),
            },
          );

          await tester.pumpWidget(
            MaterialApp(
              home: ShelfScreen(
                historyOnly: true,
                repositoryForTest: repo,
                nowForTest: () => now,
                onOpenItemForTest: (_, item, {bool forceOnline = false}) {
                  openedDetails.add(item.comicId);
                },
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Initial page (3 items): 今天 (2 部), 昨天 (1 部).
          expect(
            find.byKey(const ValueKey<String>('shelf_history_header_今天')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('shelf_history_header_昨天')),
            findsOneWidget,
          );
          expect(find.text('2 部'), findsOneWidget);
          expect(find.text('1 部'), findsOneWidget);
          expect(find.byKey(shelfLoadMoreHistoryButtonKey), findsOneWidget);

          // Non-interactive header tap does not open details.
          await tester.tap(
            find.byKey(const ValueKey<String>('shelf_history_header_今天')),
          );
          await tester.pumpAndSettle();
          expect(openedDetails, isEmpty);

          // Tapping card body opens detail screen (not reader).
          await tester.tap(find.text('今日阅读中'));
          await tester.pumpAndSettle();
          expect(openedDetails, <int>[11]);

          // Load more local history -> merges #14 into 昨天 (now 2 部) without duplicate 昨天 header,
          // and adds 本周 (1 部) and 2026-12-10 (1 部).
          await tester.ensureVisible(find.byKey(shelfLoadMoreHistoryButtonKey));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(shelfLoadMoreHistoryButtonKey));
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey<String>('shelf_history_header_今天')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('shelf_history_header_昨天')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('shelf_history_header_本周')),
            findsOneWidget,
          );
          expect(find.text('昨日作品乙'), findsOneWidget);
          await tester.scrollUntilVisible(
            find.byKey(
              const ValueKey<String>('shelf_history_header_2026-12-10'),
            ),
            200,
            scrollable: find.byType(Scrollable).last,
          );
          expect(
            find.byKey(
              const ValueKey<String>('shelf_history_header_2026-12-10'),
            ),
            findsOneWidget,
          );
          expect(find.byKey(shelfLoadMoreHistoryButtonKey), findsNothing);

          // Filter: 已读完 -> only 今天 (1 部), no 昨天/本周/2026-12-10 headers.
          await tester.tap(
            find.byKey(const ValueKey<String>('shelf_filter_finished')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey<String>('shelf_history_header_今天')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('shelf_history_header_昨天')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey<String>('shelf_history_header_本周')),
            findsNothing,
          );
          expect(
            find.byKey(
              const ValueKey<String>('shelf_history_header_2026-12-10'),
            ),
            findsNothing,
          );
          expect(find.text('今日已读完'), findsOneWidget);

          // Reset to all, filter by tag #精选 -> only 今天 (#11).
          await tester.tap(
            find.byKey(const ValueKey<String>('shelf_filter_all')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey<String>('shelf_tag_精选')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey<String>('shelf_history_header_今天')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('shelf_history_header_昨天')),
            findsNothing,
          );
          expect(find.text('今日阅读中'), findsOneWidget);

          // Clear tag and search for '较早' -> only 2026-12-10 header.
          await tester.tap(find.byKey(const ValueKey<String>('shelf_tag_精选')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(shelfSearchButtonKey));
          await tester.pumpAndSettle();
          await tester.enterText(find.byKey(shelfSearchFieldKey), '较早');
          await tester.pumpAndSettle();
          expect(
            find.byKey(
              const ValueKey<String>('shelf_history_header_2026-12-10'),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('shelf_history_header_今天')),
            findsNothing,
          );
          expect(find.text('较早作品'), findsOneWidget);

          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        'keeps non-history shelf modes (all, laterOnly, collectionOnly) ungrouped without resume buttons',
        (tester) async {
          final repo = _PagedFakeShelfRepository(
            histories: <ShelfHistoryRecord>[
              ShelfHistoryRecord(
                comicId: 21,
                title: '普通书架作品',
                cover: '',
                lastPage: 3,
                viewedAt: msAt(DateTime(2026, 12, 24, 10, 0)),
              ),
            ],
            initialMarkers: const <int, ShelfMarker>{
              21: ShelfMarker(readLater: true, tags: <String>['测试']),
            },
          );

          for (final shelf in <ShelfScreen>[
            ShelfScreen(repositoryForTest: repo, nowForTest: () => now),
            ShelfScreen(
              laterOnly: true,
              repositoryForTest: repo,
              nowForTest: () => now,
            ),
            ShelfScreen(
              collectionOnly: true,
              repositoryForTest: repo,
              nowForTest: () => now,
            ),
          ]) {
            await tester.pumpWidget(MaterialApp(home: shelf));
            await tester.pumpAndSettle();
            expect(find.text('普通书架作品'), findsOneWidget);
            expect(
              find.byKey(const ValueKey<String>('shelf_history_header_今天')),
              findsNothing,
            );
            expect(
              find.byKey(const ValueKey<String>('shelf_history_resume_21')),
              findsNothing,
            );
            expect(find.text('续读'), findsNothing);
          }
        },
      );

      testWidgets(
        'narrow 320px screen with 2.0x text scale renders history date headers and >=48dp resume button without overflow',
        (tester) async {
          tester.view.physicalSize = const Size(320, 640);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          final repo = _PagedFakeShelfRepository(
            histories: <ShelfHistoryRecord>[
              ShelfHistoryRecord(
                comicId: 31,
                title: '窄屏大字历史续读按钮防溢出测试作品标题',
                cover: '',
                lastPage: 4,
                viewedAt: msAt(DateTime(2026, 12, 24, 11, 0)),
              ),
            ],
          );

          await tester.pumpWidget(
            MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(2.0),
                  disableAnimations: true,
                ),
                child: child!,
              ),
              home: ShelfScreen(
                historyOnly: true,
                repositoryForTest: repo,
                nowForTest: () => now,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          final resumeBtn = find.byKey(
            const ValueKey<String>('shelf_history_resume_31'),
          );
          expect(resumeBtn, findsOneWidget);
          expect(tester.getSize(resumeBtn).height, greaterThanOrEqualTo(48));
        },
      );
    },
  );

  group(
    'History direct resume (offline-first, loading/dedupe, online, and retryable error)',
    () {
      final tempDirs = <Directory>[];
      final siteRequests = <Uri>[];
      HttpOverrides? previousHttpOverrides;
      late Zone testZone;

      Future<T> runRealAsync<T>(
        WidgetTester tester,
        Future<T> Function() action,
      ) async {
        var done = false;
        T? result;
        Object? error;
        StackTrace? stackTrace;

        testZone.run(() {
          Future<T>.sync(action).then(
            (value) {
              result = value;
              done = true;
            },
            onError: (Object e, StackTrace st) {
              error = e;
              stackTrace = st;
              done = true;
            },
          );
        });

        while (!done) {
          await tester.pump();
          if (done) break;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          if (done) break;
          await tester.pump(const Duration(milliseconds: 20));
        }

        if (error != null) {
          Error.throwWithStackTrace(error!, stackTrace ?? StackTrace.current);
        }
        return result as T;
      }

      Future<void> drainAsync(WidgetTester tester, {int cycles = 5}) async {
        for (var i = 0; i < cycles; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
      }

      setUp(() {
        testZone = Zone.current;
        siteRequests.clear();
        previousHttpOverrides = HttpOverrides.current;
        HttpOverrides.global = _RejectingHttpOverrides();
        site.setSiteHttpClient(
          MockClient((request) async {
            siteRequests.add(request.url);
            throw const SocketException('Offline test: site HTTP disabled');
          }),
        );
        cache.resetImageCacheForTest();
        cache.configureImageCacheForTest(
          httpClientFactory: () {
            throw const SocketException('Offline test: image HTTP disabled');
          },
        );
        resetContentConvertForTest();
      });

      tearDown(() async {
        cache.resetImageCacheForTest();
        resetContentConvertForTest();
        site.setSiteHttpClient(null);
        site.closeSiteHttpClient();
        await closeStorage();
        HttpOverrides.global = previousHttpOverrides;
        for (final dir in tempDirs) {
          try {
            if (dir.existsSync()) {
              dir.deleteSync(recursive: true);
            }
          } catch (_) {}
        }
        tempDirs.clear();
      });

      testWidgets(
        'tapping 续读 on a completed offline download opens ComicReaderScreen at lastPage with zero network calls',
        (tester) async {
          final root = await runRealAsync<Directory>(
            tester,
            () => Directory('build/coord43').createTemp('hist_resume_off_'),
          );
          tempDirs.add(root);

          const comicId = 88101;
          await runRealAsync<void>(tester, () async {
            await initStorage(root: root.path);
            await _initReaderConfigs();

            final downloadDir = Directory(
              p.join(dataDir.path, 'downloads', '$comicId'),
            );
            await downloadDir.create(recursive: true);
            final coverRel = p.join('downloads', '$comicId', 'cover.png');
            final coverFile = File(p.join(dataDir.path, coverRel));
            await coverFile.writeAsBytes(_tinyPng, flush: true);

            await db.insert('downloads', <String, Object?>{
              'id': comicId,
              'host': _testHost,
              'cover': '$_testHost/cover/$comicId.jpg',
              'title': '离线续读漫画',
              'status': downloadStatusSuccess,
              'cover_download': 1,
              'fetched_info': 1,
              'fetch_page': 1,
              'page_count': 4,
              'page_down': 4,
              'deleting': 0,
              'cover_path': coverRel,
              'labels_json': '[]',
              'tags_json': '[]',
              'description': '',
              'created_at': msAt(DateTime(2026, 12, 24, 8, 0)),
              'updated_at': msAt(DateTime(2026, 12, 24, 8, 0)),
            });

            for (var i = 0; i < 4; i++) {
              final pageRel = p.join('downloads', '$comicId', 'page_$i.png');
              final pageFile = File(p.join(dataDir.path, pageRel));
              await pageFile.writeAsBytes(_tinyPng, flush: true);
              await db.insert('download_pages', <String, Object?>{
                'comic_id': comicId,
                'page_index': i,
                'width': 1,
                'height': 1,
                'format': 'png',
                'path': pageRel,
                'url': '$_testHost/data/$comicId/$i.png',
                'caption': '${(i + 1).toString().padLeft(3, '0')}.png',
                'status': downloadStatusSuccess,
              });
            }

            await history_backend.saveViewInfo(
              const ComicSimple(
                id: comicId,
                cover: '$_testHost/cover/$comicId.jpg',
                title: '离线续读漫画',
                favouriteId: 0,
              ),
              initialRank: 2,
            );
          });

          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: ShelfScreen(historyOnly: true, nowForTest: () => now),
            ),
          );
          await drainAsync(tester, cycles: 8);

          expect(find.text('离线续读漫画'), findsOneWidget);
          expect(siteRequests, isEmpty);

          await tester.tap(
            find.byKey(const ValueKey<String>('shelf_history_resume_88101')),
          );
          await drainAsync(tester, cycles: 10);

          final readerFinder = find.byType(ComicReaderScreen);
          expect(readerFinder, findsOneWidget);
          final reader = tester.widget<ComicReaderScreen>(readerFinder);
          expect(reader.comic.id, comicId);
          expect(reader.initRank, 2);
          expect(siteRequests, isEmpty);

          await tester.pumpWidget(const SizedBox.shrink());
          await drainAsync(tester, cycles: 4);
        },
      );

      testWidgets(
        'online resume shows loading state, prevents duplicate taps, handles error without mutating view_log, and retries cleanly',
        (tester) async {
          final root = await runRealAsync<Directory>(
            tester,
            () => Directory('build/coord43').createTemp('hist_resume_on_'),
          );
          tempDirs.add(root);

          const comicId = 88202;
          await runRealAsync<void>(tester, () async {
            await initStorage(root: root.path);
            await _initReaderConfigs();
            await history_backend.saveViewInfo(
              const ComicSimple(
                id: comicId,
                cover: '$_testHost/cover/$comicId.jpg',
                title: '在线续读漫画',
                favouriteId: 0,
              ),
              initialRank: 3,
            );
          });

          final gate = Completer<http.Response>();
          var requestCount = 0;

          site.setSiteHttpClient(
            MockClient((request) async {
              siteRequests.add(request.url);
              requestCount++;
              return gate.future;
            }),
          );

          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: ShelfScreen(historyOnly: true, nowForTest: () => now),
            ),
          );
          await drainAsync(tester, cycles: 8);

          final resumeFinder = find.byKey(
            const ValueKey<String>('shelf_history_resume_88202'),
          );
          expect(resumeFinder, findsOneWidget);

          // First tap starts online resolution and displays loading spinner.
          await tester.tap(resumeFinder);
          await drainAsync(tester, cycles: 3);
          expect(requestCount, 1);
          expect(
            find.descendant(
              of: resumeFinder,
              matching: find.byType(CircularProgressIndicator),
            ),
            findsOneWidget,
          );

          // Duplicate tap while loading is ignored and does not fall through to card detail tap.
          await tester.tap(resumeFinder, warnIfMissed: false);
          await drainAsync(tester, cycles: 2);
          expect(requestCount, 1);

          // Complete the online request -> opens ComicReaderScreen at lastPage (3).
          await tester.runAsync(() async {
            gate.complete(_utf8Html(_galleryHtmlForPages(comicId, 6)));
            await Future<void>.delayed(const Duration(milliseconds: 50));
          });
          for (var i = 0; i < 40; i++) {
            if (find.byType(ComicReaderScreen).evaluate().isNotEmpty) break;
            await tester.pump();
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump(const Duration(milliseconds: 30));
          }

          final readerFinder = find.byType(ComicReaderScreen);
          expect(readerFinder, findsOneWidget);
          final reader = tester.widget<ComicReaderScreen>(readerFinder);
          expect(reader.comic.id, comicId);
          expect(reader.initRank, 3);
          expect(requestCount, 1);

          await tester.pumpWidget(const SizedBox.shrink());
          await drainAsync(tester, cycles: 4);
        },
      );

      testWidgets(
        'online resume error leaves view_log untouched and SnackBar 重试 launches ComicReaderScreen at lastPage',
        (tester) async {
          final root = await runRealAsync<Directory>(
            tester,
            () => Directory('build/coord43').createTemp('hist_resume_retry_'),
          );
          tempDirs.add(root);

          const comicId = 88303;
          await runRealAsync<void>(tester, () async {
            await initStorage(root: root.path);
            await _initReaderConfigs();
            await history_backend.saveViewInfo(
              const ComicSimple(
                id: comicId,
                cover: '$_testHost/cover/$comicId.jpg',
                title: '重试续读漫画',
                favouriteId: 0,
              ),
              initialRank: 4,
            );
          });

          final initialRow = await runRealAsync<Map<String, Object?>>(
            tester,
            () async => (await db.query(
              'view_log',
              where: 'comic_id = ?',
              whereArgs: <Object?>[comicId],
            )).single,
          );

          var attempts = 0;
          site.setSiteHttpClient(
            MockClient((request) async {
              siteRequests.add(request.url);
              attempts++;
              if (attempts == 1) {
                throw const SocketException('Temporary offline error');
              }
              return _utf8Html(_galleryHtmlForPages(comicId, 10));
            }),
          );

          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: ShelfScreen(historyOnly: true, nowForTest: () => now),
            ),
          );
          await drainAsync(tester, cycles: 8);

          final resumeFinder = find.byKey(
            const ValueKey<String>('shelf_history_resume_88303'),
          );
          await tester.tap(resumeFinder);
          await drainAsync(tester, cycles: 8);

          // Error SnackBar shown, reader not pushed, button restored, view_log unchanged.
          expect(find.byType(ComicReaderScreen), findsNothing);
          expect(find.textContaining('续读「重试续读漫画」失败'), findsOneWidget);
          expect(find.text('重试'), findsOneWidget);
          expect(
            find.descendant(
              of: resumeFinder,
              matching: find.byType(CircularProgressIndicator),
            ),
            findsNothing,
          );

          final afterFailRow = await runRealAsync<Map<String, Object?>>(
            tester,
            () async => (await db.query(
              'view_log',
              where: 'comic_id = ?',
              whereArgs: <Object?>[comicId],
            )).single,
          );
          expect(afterFailRow['last_page'], initialRow['last_page']);
          expect(afterFailRow['viewed_at'], initialRow['viewed_at']);

          // Tap 重试 -> resolves online pages and opens ComicReaderScreen at lastPage (4).
          await tester.tap(find.text('重试'));
          await drainAsync(tester, cycles: 10);

          final readerFinder = find.byType(ComicReaderScreen);
          expect(readerFinder, findsOneWidget);
          final reader = tester.widget<ComicReaderScreen>(readerFinder);
          expect(reader.comic.id, comicId);
          expect(reader.initRank, 4);
          expect(attempts, 2);

          await tester.pumpWidget(const SizedBox.shrink());
          await drainAsync(tester, cycles: 4);
        },
      );
    },
  );
}
