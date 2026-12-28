import 'dart:convert';

import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';

/// Shared base test fake for [ShelfRepository].
///
/// Provides a default [loadMoreHistory] implementation that delegates to
/// [load] with an incremented `historyLimit`, and throws [UnimplementedError]
/// for unoverridden methods so tests fail loudly on unexpected calls.
abstract class FakeShelfRepository implements ShelfRepository {
  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) => throw UnimplementedError('FakeShelfRepository.load is not implemented');

  @override
  Future<ShelfSnapshot> loadMoreHistory(
    ShelfSnapshot current, {
    int pageSize = shelfHistoryPageIncrement,
  }) {
    final safePageSize = pageSize < 1 ? shelfHistoryPageIncrement : pageSize;
    final baseLimit = current.loadedHistoryLimit < 1
        ? defaultShelfHistoryLimit
        : current.loadedHistoryLimit;
    return load(historyLimit: baseLimit + safePageSize);
  }

  @override
  Future<List<ShelfHistoryRecord>> searchHistory(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const <ShelfHistoryRecord>[];
    }
    final snapshot = await load();
    final matched =
        snapshot.items
            .where((item) => item.hasViewRecord && item.matchesQuery(trimmed))
            .map((item) => item.history!)
            .toList(growable: false)
          ..sort((a, b) {
            final cmp = b.viewedAt.compareTo(a.viewedAt);
            if (cmp != 0) return cmp;
            return b.comicId.compareTo(a.comicId);
          });
    return List<ShelfHistoryRecord>.unmodifiable(matched);
  }

  @override
  Future<ShelfLaterMutationResult> setReadLater(
    int comicId,
    bool readLater, {
    String? titleSnapshot,
  }) => throw UnimplementedError(
    'FakeShelfRepository.setReadLater is not implemented',
  );

  @override
  Future<Map<int, ShelfMarker>> undoLaterMutation(
    ShelfLaterMutationResult mutation,
  ) => throw UnimplementedError(
    'FakeShelfRepository.undoLaterMutation is not implemented',
  );

  @override
  Future<Map<int, ShelfMarker>> setTags(int comicId, Iterable<String> tags) =>
      throw UnimplementedError(
        'FakeShelfRepository.setTags is not implemented',
      );

  @override
  Future<ShelfNoteMutationResult> setNote(int comicId, String? note) =>
      throw UnimplementedError(
        'FakeShelfRepository.setNote is not implemented',
      );

  @override
  Future<Map<int, ShelfMarker>> undoNoteMutation(
    ShelfNoteMutationResult mutation,
  ) => throw UnimplementedError(
    'FakeShelfRepository.undoNoteMutation is not implemented',
  );

  @override
  Future<Map<int, ShelfMarker>> removeMarker(int comicId) =>
      throw UnimplementedError(
        'FakeShelfRepository.removeMarker is not implemented',
      );

  @override
  Future<Map<int, ShelfMarker>> clearAllReadLater() => throw UnimplementedError(
    'FakeShelfRepository.clearAllReadLater is not implemented',
  );

  @override
  Future<Map<int, ShelfMarker>> clearAllMarkers() => throw UnimplementedError(
    'FakeShelfRepository.clearAllMarkers is not implemented',
  );

  @override
  Future<ShelfBatchLaterMutationResult> setReadLaterBatch(
    Iterable<int> comicIds,
    bool readLater, {
    Map<int, String> titleSnapshots = const <int, String>{},
  }) => throw UnimplementedError(
    'FakeShelfRepository.setReadLaterBatch is not implemented',
  );

  @override
  Future<Map<int, ShelfMarker>> undoBatchLaterMutation(
    ShelfBatchLaterMutationResult mutation,
  ) => throw UnimplementedError(
    'FakeShelfRepository.undoBatchLaterMutation is not implemented',
  );

  @override
  Future<Map<int, ShelfMarker>> updateTagsBatch(
    Iterable<int> comicIds, {
    Iterable<String> addTags = const <String>[],
    Iterable<String> removeTags = const <String>[],
  }) => throw UnimplementedError(
    'FakeShelfRepository.updateTagsBatch is not implemented',
  );

  @override
  Future<Map<int, ShelfMarker>> removeMarkersBatch(Iterable<int> comicIds) =>
      throw UnimplementedError(
        'FakeShelfRepository.removeMarkersBatch is not implemented',
      );

  @override
  Future<ShelfGlobalTagMutationResult> renameTagGlobally(
    String oldTag,
    String newTag,
  ) => throw UnimplementedError(
    'FakeShelfRepository.renameTagGlobally is not implemented',
  );

  @override
  Future<ShelfGlobalTagMutationResult> mergeTags(
    String sourceTag,
    String targetTag,
  ) => throw UnimplementedError(
    'FakeShelfRepository.mergeTags is not implemented',
  );

  @override
  Future<ShelfGlobalTagMutationResult> deleteTagGlobally(String tag) =>
      throw UnimplementedError(
        'FakeShelfRepository.deleteTagGlobally is not implemented',
      );
}

/// Seeds versioned shelf marker JSON into [kv] under [labShelfMarkersPropertyKey]
/// for unit and widget tests.
Future<void> seedShelfMarkers(
  ShelfKvStore kv,
  Map<int, ShelfMarker> markers,
) async {
  final serializedItems = <String, Object?>{};
  final sortedIds = markers.keys.toList()..sort();
  for (final comicId in sortedIds) {
    if (comicId < 0) continue;
    final marker = markers[comicId];
    if (marker == null || marker.isEmpty) continue;
    final normalized = ShelfMarker(
      readLater: marker.readLater,
      tags: normalizeShelfTags(marker.tags),
      updatedAt: marker.updatedAt < 0 ? 0 : marker.updatedAt,
      laterAddedAt: !marker.readLater
          ? 0
          : (marker.laterAddedAt < 0 ? 0 : marker.laterAddedAt),
      titleSnapshot: !marker.readLater
          ? ''
          : normalizeShelfTitleSnapshot(marker.titleSnapshot),
      note: normalizeShelfNote(marker.note),
    );
    if (normalized.isEmpty) continue;
    serializedItems['$comicId'] = normalized.toJson();
  }
  if (serializedItems.isEmpty) {
    await kv.write(labShelfMarkersPropertyKey, '');
    return;
  }
  await kv.write(
    labShelfMarkersPropertyKey,
    jsonEncode(<String, Object?>{'v': 1, 'items': serializedItems}),
  );
}
