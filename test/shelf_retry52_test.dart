import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';

class _RetryShelfRepository implements ShelfRepository {
  final List<int> requestedLimits = <int>[];
  int _pageAttempts = 0;

  static const ShelfHistoryRecord _first = ShelfHistoryRecord(
    comicId: 1,
    title: '保留的历史',
    cover: '',
    lastPage: 2,
    viewedAt: 1734150000000,
  );

  @override
  Future<ShelfSnapshot> load({int historyLimit = defaultShelfHistoryLimit}) async {
    requestedLimits.add(historyLimit);
    if (historyLimit > defaultShelfHistoryLimit && _pageAttempts++ == 0) {
      throw StateError('temporary local read failure');
    }
    final hasPage = historyLimit > defaultShelfHistoryLimit;
    final histories = <ShelfHistoryRecord>[
      _first,
      if (hasPage)
        const ShelfHistoryRecord(
          comicId: 2,
          title: '重试后载入',
          cover: '',
          lastPage: 1,
          viewedAt: 1734140000000,
        ),
    ];
    return ShelfSnapshot(
      histories: histories,
      downloads: const <ShelfDownloadRecord>[],
      markers: const <int, ShelfMarker>{},
      items: mergeShelfItems(
        histories: histories,
        downloads: const <ShelfDownloadRecord>[],
        markers: const <int, ShelfMarker>{},
      ),
      hasMoreHistory: !hasPage,
      loadedHistoryLimit: historyLimit,
    );
  }

  @override
  Future<ShelfLaterMutationResult> setReadLater(
    int comicId,
    bool readLater, {
    String? titleSnapshot,
  }) => throw UnimplementedError();

  @override
  Future<Map<int, ShelfMarker>> undoLaterMutation(
    ShelfLaterMutationResult mutation,
  ) => throw UnimplementedError();

  @override
  Future<Map<int, ShelfMarker>> setTags(
    int comicId,
    Iterable<String> tags,
  ) => throw UnimplementedError();

  @override
  Future<Map<int, ShelfMarker>> removeMarker(int comicId) =>
      throw UnimplementedError();

  @override
  Future<Map<int, ShelfMarker>> clearAllReadLater() =>
      throw UnimplementedError();

  @override
  Future<Map<int, ShelfMarker>> clearAllMarkers() =>
      throw UnimplementedError();

  @override
  Future<ShelfBatchLaterMutationResult> setReadLaterBatch(
    Iterable<int> comicIds,
    bool readLater, {
    Map<int, String> titleSnapshots = const <int, String>{},
  }) => throw UnimplementedError();

  @override
  Future<Map<int, ShelfMarker>> undoBatchLaterMutation(
    ShelfBatchLaterMutationResult mutation,
  ) => throw UnimplementedError();

  @override
  Future<Map<int, ShelfMarker>> updateTagsBatch(
    Iterable<int> comicIds, {
    Iterable<String> addTags = const <String>[],
    Iterable<String> removeTags = const <String>[],
  }) => throw UnimplementedError();

  @override
  Future<Map<int, ShelfMarker>> removeMarkersBatch(Iterable<int> comicIds) =>
      throw UnimplementedError();
}

void main() {
  testWidgets('failed history page retains results and retries the same limit', (
    tester,
  ) async {
    final repository = _RetryShelfRepository();
    await tester.pumpWidget(
      MaterialApp(
        home: ShelfScreen(
          historyOnly: true,
          repositoryForTest: repository,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('保留的历史'), findsOneWidget);
    await tester.tap(find.byKey(shelfLoadMoreHistoryButtonKey));
    await tester.pumpAndSettle();

    expect(find.text('保留的历史'), findsOneWidget);
    expect(find.text('加载失败，已有历史仍保留'), findsOneWidget);
    expect(find.byKey(shelfRetryHistoryButtonKey), findsOneWidget);

    await tester.tap(find.byKey(shelfRetryHistoryButtonKey));
    await tester.pumpAndSettle();

    expect(repository.requestedLimits, <int>[300, 600, 600]);
    expect(find.text('保留的历史'), findsOneWidget);
    expect(find.text('重试后载入'), findsOneWidget);
    expect(find.byKey(shelfRetryHistoryButtonKey), findsNothing);
  });
}
