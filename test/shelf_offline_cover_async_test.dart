import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' show downloadStatusSuccess;
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';

import 'support/shelf_fakes.dart';

const List<int> _valid1x1PngBytes = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG signature
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, // 1x1
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, // RGBA
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, // IDAT
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, // IEND
  0x42, 0x60, 0x82,
];

class _SyncStatCounter {
  int existsSyncCalls = 0;
  int statSyncCalls = 0;

  void reset() {
    existsSyncCalls = 0;
    statSyncCalls = 0;
  }
}

final class _SyncStatTrackingIOOverrides extends IOOverrides {
  final _SyncStatCounter counter;

  _SyncStatTrackingIOOverrides(this.counter);

  @override
  File createFile(String path) =>
      _CountingFile(super.createFile(path), counter);
}

class _CountingFile implements File {
  final File _delegate;
  final _SyncStatCounter _counter;

  _CountingFile(this._delegate, this._counter);

  @override
  bool existsSync() {
    _counter.existsSyncCalls++;
    return _delegate.existsSync();
  }

  @override
  FileStat statSync() {
    _counter.statSyncCalls++;
    return _delegate.statSync();
  }

  @override
  File get absolute => _CountingFile(_delegate.absolute, _counter);

  @override
  Future<File> copy(String newPath) => _delegate.copy(newPath);

  @override
  File copySync(String newPath) => _delegate.copySync(newPath);

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) =>
      _delegate.create(recursive: recursive, exclusive: exclusive);

  @override
  void createSync({bool recursive = false, bool exclusive = false}) =>
      _delegate.createSync(recursive: recursive, exclusive: exclusive);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _delegate.delete(recursive: recursive);

  @override
  void deleteSync({bool recursive = false}) =>
      _delegate.deleteSync(recursive: recursive);

  @override
  Future<bool> exists() => _delegate.exists();

  @override
  bool get isAbsolute => _delegate.isAbsolute;

  @override
  Future<DateTime> lastAccessed() => _delegate.lastAccessed();

  @override
  DateTime lastAccessedSync() => _delegate.lastAccessedSync();

  @override
  Future<DateTime> lastModified() => _delegate.lastModified();

  @override
  DateTime lastModifiedSync() => _delegate.lastModifiedSync();

  @override
  Future<int> length() => _delegate.length();

  @override
  int lengthSync() => _delegate.lengthSync();

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      _delegate.open(mode: mode);

  @override
  Stream<List<int>> openRead([int? start, int? end]) =>
      _delegate.openRead(start, end);

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) =>
      _delegate.openSync(mode: mode);

  @override
  IOSink openWrite({
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
  }) => _delegate.openWrite(mode: mode, encoding: encoding);

  @override
  Directory get parent => _delegate.parent;

  @override
  String get path => _delegate.path;

  @override
  Future<Uint8List> readAsBytes() => _delegate.readAsBytes();

  @override
  Uint8List readAsBytesSync() => _delegate.readAsBytesSync();

  @override
  Future<List<String>> readAsLines({Encoding encoding = utf8}) =>
      _delegate.readAsLines(encoding: encoding);

  @override
  List<String> readAsLinesSync({Encoding encoding = utf8}) =>
      _delegate.readAsLinesSync(encoding: encoding);

  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _delegate.readAsString(encoding: encoding);

  @override
  String readAsStringSync({Encoding encoding = utf8}) =>
      _delegate.readAsStringSync(encoding: encoding);

  @override
  Future<File> rename(String newPath) => _delegate.rename(newPath);

  @override
  File renameSync(String newPath) => _delegate.renameSync(newPath);

  @override
  Future<String> resolveSymbolicLinks() => _delegate.resolveSymbolicLinks();

  @override
  String resolveSymbolicLinksSync() => _delegate.resolveSymbolicLinksSync();

  @override
  Future<dynamic> setLastAccessed(DateTime time) =>
      _delegate.setLastAccessed(time);

  @override
  void setLastAccessedSync(DateTime time) =>
      _delegate.setLastAccessedSync(time);

  @override
  Future<dynamic> setLastModified(DateTime time) =>
      _delegate.setLastModified(time);

  @override
  void setLastModifiedSync(DateTime time) =>
      _delegate.setLastModifiedSync(time);

  @override
  Future<FileStat> stat() => _delegate.stat();

  @override
  Uri get uri => _delegate.uri;

  @override
  Stream<FileSystemEvent> watch({
    int events = FileSystemEvent.all,
    bool recursive = false,
  }) => _delegate.watch(events: events, recursive: recursive);

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) => _delegate.writeAsBytes(bytes, mode: mode, flush: flush);

  @override
  void writeAsBytesSync(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) => _delegate.writeAsBytesSync(bytes, mode: mode, flush: flush);

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => _delegate.writeAsString(
    contents,
    mode: mode,
    encoding: encoding,
    flush: flush,
  );

  @override
  void writeAsStringSync(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => _delegate.writeAsStringSync(
    contents,
    mode: mode,
    encoding: encoding,
    flush: flush,
  );
}

class _InMemoryShelfKvStore implements ShelfKvStore {
  final Map<String, String> _data = <String, String>{};

  @override
  Future<String> read(String key) async => _data[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    _data[key] = value;
  }
}

class _FakeShelfRepository extends FakeShelfRepository {
  final List<ShelfHistoryRecord> histories;
  final List<ShelfDownloadRecord> downloads;
  final bool hasMoreHistory;
  final _InMemoryShelfKvStore _kv = _InMemoryShelfKvStore();
  late final ShelfMarkerStore _store;
  final Map<int, ShelfMarker>? _initialMarkers;

  int loadCalls = 0;
  final List<int> requestedHistoryLimits = <int>[];
  bool _seeded = false;

  _FakeShelfRepository({
    this.histories = const <ShelfHistoryRecord>[],
    this.downloads = const <ShelfDownloadRecord>[],
    Map<int, ShelfMarker>? initialMarkers,
    this.hasMoreHistory = false,
  }) : _initialMarkers = initialMarkers == null
           ? null
           : Map<int, ShelfMarker>.of(initialMarkers) {
    _store = ShelfMarkerStore(kv: _kv, nowMs: () => 1734160000000);
  }

  Future<void> _ensureSeeded() async {
    if (_seeded) return;
    _seeded = true;
    final seed = _initialMarkers;
    if (seed != null && seed.isNotEmpty) {
      await seedShelfMarkers(_kv, seed);
    }
  }

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) async {
    loadCalls++;
    requestedHistoryLimits.add(historyLimit);
    await _ensureSeeded();
    final markers = (await _store.inspectMarkers()).markers;
    return ShelfSnapshot(
      histories: histories,
      downloads: downloads,
      markers: Map<int, ShelfMarker>.unmodifiable(markers),
      items: mergeShelfItems(
        histories: histories,
        downloads: downloads,
        markers: markers,
      ),
      hasMoreHistory: hasMoreHistory,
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

ShelfDownloadRecord _downloadWithCover({
  required int id,
  required String title,
  required String coverPath,
  bool coverDownload = true,
  int updatedAt = 1734160000000,
}) {
  return ShelfDownloadRecord(
    id: id,
    host: 'https://example.invalid',
    cover: 'https://example.invalid/cover/$id.png',
    title: title,
    status: downloadStatusSuccess,
    coverDownload: coverDownload,
    fetchedInfo: true,
    fetchPage: true,
    pageCount: 20,
    pageDown: 20,
    deleting: false,
    coverPath: coverPath,
    tags: const <String>[],
    createdAt: updatedAt,
    updatedAt: updatedAt,
  );
}

void main() {
  late Directory tempDir;
  late File validCoverFile;
  late File corruptCoverFile;
  late String missingCoverPath;

  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('shelf_offline_cover_test_');
    validCoverFile = File('${tempDir.path}/valid_cover.png')
      ..writeAsBytesSync(_valid1x1PngBytes, flush: true);
    corruptCoverFile = File('${tempDir.path}/corrupt_cover.png')
      ..writeAsBytesSync(const <int>[1, 2, 3, 4, 5, 6], flush: true);
    missingCoverPath = '${tempDir.path}/does_not_exist.png';
  });

  tearDownAll(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  setUp(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  testWidgets(
    'ShelfScreen performs zero synchronous File.existsSync calls across load, scroll, didPopNext, and loadMoreHistory',
    (tester) async {
      final counter = _SyncStatCounter();

      final downloads = List<ShelfDownloadRecord>.generate(400, (index) {
        final id = 1000 + index;
        final path = index.isEven
            ? validCoverFile.path
            : '${tempDir.path}/missing_$id.png';
        return _downloadWithCover(
          id: id,
          title: 'Local Shelf Comic #$id',
          coverPath: path,
          updatedAt: 1734160000000 - index * 1000,
        );
      });
      final repo = _FakeShelfRepository(
        downloads: downloads,
        hasMoreHistory: true,
      );

      await IOOverrides.runWithIOOverrides(() async {
        // Guard sanity check: verify IOOverrides captures direct existsSync().
        File(missingCoverPath).existsSync();
        expect(counter.existsSyncCalls, 1);
        counter.reset();

        // Phase 1: Initial load.
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: ShelfScreen(repositoryForTest: repo),
          ),
        );
        await tester.pumpAndSettle();

        expect(repo.loadCalls, 1);
        expect(counter.existsSyncCalls, 0);
        expect(counter.statSyncCalls, 0);

        // Phase 2: 2,000 px drag scroll.
        final verticalList = find.byWidgetPredicate(
          (widget) =>
              widget is ListView && widget.scrollDirection == Axis.vertical,
        );
        expect(verticalList, findsOneWidget);
        await tester.drag(verticalList, const Offset(0, -2000));
        await tester.pumpAndSettle();

        expect(counter.existsSyncCalls, 0);
        expect(counter.statSyncCalls, 0);

        // Phase 3: Push a route and pop back to trigger RouteAware.didPopNext().
        final navigator = Navigator.of(
          tester.element(find.byType(ShelfScreen)),
        );
        navigator.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Detail Route')),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Detail Route'), findsOneWidget);

        navigator.pop();
        await tester.pumpAndSettle();

        expect(repo.loadCalls, 2);
        expect(counter.existsSyncCalls, 0);
        expect(counter.statSyncCalls, 0);

        // Phase 4: Scroll to load-more button and tap it (_loadMoreHistory()).
        final listScrollable = find
            .descendant(of: verticalList, matching: find.byType(Scrollable))
            .first;
        await tester.scrollUntilVisible(
          find.byKey(shelfLoadMoreHistoryButtonKey),
          2000,
          scrollable: listScrollable,
          maxScrolls: 60,
        );
        await tester.tap(find.byKey(shelfLoadMoreHistoryButtonKey));
        await tester.pumpAndSettle();

        expect(repo.loadCalls, 3);
        expect(
          repo.requestedHistoryLimits.last,
          greaterThan(defaultShelfHistoryLimit),
        );
        expect(counter.existsSyncCalls, 0);
        expect(counter.statSyncCalls, 0);
        expect(tester.takeException(), isNull);
      }, _SyncStatTrackingIOOverrides(counter));
    },
  );

  group(
    'All four ShelfScreen modes render offline covers with zero network calls',
    () {
      final modes =
          <({String name, ShelfScreen Function(ShelfRepository repo) build})>[
            (
              name: 'all',
              build: (repo) => ShelfScreen(repositoryForTest: repo),
            ),
            (
              name: 'historyOnly',
              build: (repo) =>
                  ShelfScreen(historyOnly: true, repositoryForTest: repo),
            ),
            (
              name: 'laterOnly',
              build: (repo) =>
                  ShelfScreen(laterOnly: true, repositoryForTest: repo),
            ),
            (
              name: 'collectionOnly',
              build: (repo) =>
                  ShelfScreen(collectionOnly: true, repositoryForTest: repo),
            ),
          ];

      for (final mode in modes) {
        testWidgets(
          'mode=${mode.name}: valid PNG renders Image.file and missing/corrupt fall back offline',
          (tester) async {
            var httpClientCreations = 0;

            final repo = _FakeShelfRepository(
              histories: const <ShelfHistoryRecord>[
                ShelfHistoryRecord(
                  comicId: 101,
                  title: 'Valid Local Cover',
                  cover: 'https://example.invalid/101.png',
                  lastPage: 5,
                  viewedAt: 1734160003000,
                ),
                ShelfHistoryRecord(
                  comicId: 102,
                  title: 'Missing Local Cover',
                  cover: 'https://example.invalid/102.png',
                  lastPage: 5,
                  viewedAt: 1734160002000,
                ),
                ShelfHistoryRecord(
                  comicId: 103,
                  title: 'Corrupt Local Cover',
                  cover: 'https://example.invalid/103.png',
                  lastPage: 5,
                  viewedAt: 1734160001000,
                ),
              ],
              downloads: <ShelfDownloadRecord>[
                _downloadWithCover(
                  id: 101,
                  title: 'Valid Local Cover',
                  coverPath: validCoverFile.path,
                  updatedAt: 1734160003000,
                ),
                _downloadWithCover(
                  id: 102,
                  title: 'Missing Local Cover',
                  coverPath: missingCoverPath,
                  updatedAt: 1734160002000,
                ),
                _downloadWithCover(
                  id: 103,
                  title: 'Corrupt Local Cover',
                  coverPath: corruptCoverFile.path,
                  updatedAt: 1734160001000,
                ),
              ],
              initialMarkers: const <int, ShelfMarker>{
                101: ShelfMarker(readLater: true, updatedAt: 1734160003000),
                102: ShelfMarker(readLater: true, updatedAt: 1734160002000),
                103: ShelfMarker(readLater: true, updatedAt: 1734160001000),
              },
            );

            await HttpOverrides.runZoned(
              () async {
                await tester.pumpWidget(MaterialApp(home: mode.build(repo)));
                await tester.pump();
                await tester.pump();

                final validCard = find.byKey(const ValueKey<int>(101));
                final missingCard = find.byKey(const ValueKey<int>(102));
                final corruptCard = find.byKey(const ValueKey<int>(103));

                expect(validCard, findsOneWidget);
                expect(missingCard, findsOneWidget);
                expect(corruptCard, findsOneWidget);

                // Before async decode completes, frameBuilder shows placeholder
                // instead of a blank frame.
                expect(
                  find.descendant(
                    of: validCard,
                    matching: find.byIcon(Icons.download_done_outlined),
                  ),
                  findsOneWidget,
                );

                // Flush real async FileImage I/O and codec steps interleaved
                // with FakeAsync microtasks until decoding/fallback settles.
                for (var step = 0; step < 10; step++) {
                  await tester.runAsync(
                    () =>
                        Future<void>.delayed(const Duration(milliseconds: 20)),
                  );
                  await tester.pump();
                }

                final validImageFinder = find.descendant(
                  of: validCard,
                  matching: find.byType(Image),
                );
                expect(validImageFinder, findsOneWidget);
                final validImage = tester.widget<Image>(validImageFinder);

                // Valid PNG card renders decoded Image.file (RawImage) without
                // the placeholder icon.
                expect(validImage.image, isA<ResizeImage>());
                expect(
                  (validImage.image as ResizeImage).imageProvider,
                  isA<FileImage>(),
                );
                expect(
                  find.descendant(
                    of: validCard,
                    matching: find.byType(RawImage),
                  ),
                  findsOneWidget,
                );
                expect(
                  find.descendant(
                    of: validCard,
                    matching: find.byIcon(Icons.download_done_outlined),
                  ),
                  findsNothing,
                );

                // Missing local cover falls back silently to placeholder icon.
                expect(
                  find.descendant(
                    of: missingCard,
                    matching: find.byIcon(Icons.download_done_outlined),
                  ),
                  findsOneWidget,
                );
                expect(
                  find.descendant(
                    of: missingCard,
                    matching: find.byType(RawImage),
                  ),
                  findsNothing,
                );

                // Corrupt local cover falls back silently to placeholder icon.
                expect(
                  find.descendant(
                    of: corruptCard,
                    matching: find.byIcon(Icons.download_done_outlined),
                  ),
                  findsOneWidget,
                );
                expect(
                  find.descendant(
                    of: corruptCard,
                    matching: find.byType(RawImage),
                  ),
                  findsNothing,
                );

                expect(httpClientCreations, 0);
                expect(tester.takeException(), isNull);
              },
              createHttpClient: (_) {
                httpClientCreations++;
                throw StateError(
                  'Unexpected network call in offline shelf mode',
                );
              },
            );
          },
        );
      }
    },
  );

  testWidgets('Non-download items preserve exact placeholder icon selection', (
    tester,
  ) async {
    final repo = _FakeShelfRepository(
      histories: const <ShelfHistoryRecord>[
        ShelfHistoryRecord(
          comicId: 201,
          title: 'History Only Item',
          cover: 'https://example.invalid/201.png',
          lastPage: 3,
          viewedAt: 1734160002000,
        ),
      ],
      initialMarkers: const <int, ShelfMarker>{
        202: ShelfMarker(
          readLater: true,
          titleSnapshot: 'Marker Only Item',
          updatedAt: 1734160001000,
        ),
      },
    );

    await tester.pumpWidget(
      MaterialApp(home: ShelfScreen(repositoryForTest: repo)),
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(const ValueKey<int>(201)),
        matching: find.byIcon(Icons.menu_book_outlined),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<int>(202)),
        matching: find.byIcon(Icons.bookmark_border),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
