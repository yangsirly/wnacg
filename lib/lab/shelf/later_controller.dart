import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart' show Database;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';

import 'shelf_models.dart';
import 'shelf_store.dart';

/// Shared singleton controller coordinating "稍后再看" state across
/// [LaterButton], [ComicList] long-press, and [ShelfScreen].
///
/// - Lazy single-load with in-flight coalescing (never queries SQLite per card).
/// - Serialized writes via [ShelfMarkerStore] to avoid lost updates.
/// - Automatically invalidates its in-memory cache if the underlying storage
///   database instance changes (e.g. across tests or storage re-init).
final ShelfLaterController labShelfLaterController = ShelfLaterController();

class ShelfLaterController {
  ShelfMarkerStore _store;
  final bool _tracksDefaultStorage;

  final ValueNotifier<Map<int, ShelfMarker>> _markersNotifier =
      ValueNotifier<Map<int, ShelfMarker>>(const <int, ShelfMarker>{});
  ShelfMarkerStorageException? _storageIssue;

  Database? _boundDb;
  bool _loaded = false;
  Future<Map<int, ShelfMarker>>? _inflightLoad;
  int _feedbackEpoch = 0;

  ShelfLaterController({ShelfMarkerStore? store})
    : _store = store ?? ShelfMarkerStore(),
      _tracksDefaultStorage = store == null;

  int _claimFeedbackToken() => ++_feedbackEpoch;

  ShelfMarkerStore get store => _store;

  ValueListenable<Map<int, ShelfMarker>> get markersListenable =>
      _markersNotifier;

  Map<int, ShelfMarker> get markers => _markersNotifier.value;

  ShelfMarkerStorageException? get storageIssue => _storageIssue;

  bool isLaterSync(int comicId) =>
      _markersNotifier.value[comicId]?.readLater == true;

  String noteSync(int comicId) => _markersNotifier.value[comicId]?.note ?? '';

  void _syncStorageBinding() {
    if (!_tracksDefaultStorage) return;
    Database? currentDb;
    try {
      currentDb = storage.db;
    } catch (_) {
      currentDb = null;
    }
    if (!identical(_boundDb, currentDb)) {
      _boundDb = currentDb;
      _loaded = false;
      _inflightLoad = null;
      if (_markersNotifier.value.isNotEmpty) {
        _markersNotifier.value = const <int, ShelfMarker>{};
      }
      _storageIssue = null;
    }
  }

  /// Lazily loads markers once for the active storage binding; concurrent
  /// callers share the same in-flight load.
  Future<Map<int, ShelfMarker>> ensureLoaded({bool forceReload = false}) {
    _syncStorageBinding();
    if (_loaded && !forceReload) {
      return Future<Map<int, ShelfMarker>>.value(_markersNotifier.value);
    }
    final existing = _inflightLoad;
    if (existing != null && !forceReload) {
      return existing;
    }
    final Database? expectedDb = _boundDb;
    // Include cleanup in the shared Future so failures only reach its callers.
    late final Future<Map<int, ShelfMarker>> future;
    future = _store
        .inspectMarkers()
        .then((inspection) {
          if (!_tracksDefaultStorage || identical(_boundDb, expectedDb)) {
            final immutable = Map<int, ShelfMarker>.unmodifiable(
              inspection.markers,
            );
            _markersNotifier.value = immutable;
            _storageIssue = inspection.issue;
            _loaded = true;
          }
          return _markersNotifier.value;
        })
        .whenComplete(() {
          if (identical(_inflightLoad, future)) {
            _inflightLoad = null;
          }
        });
    _inflightLoad = future;
    return future;
  }

  void _publish(Map<int, ShelfMarker> next) {
    _syncStorageBinding();
    _loaded = true;
    _storageIssue = null;
    _markersNotifier.value = Map<int, ShelfMarker>.unmodifiable(next);
  }

  Future<T> _guardedWrite<T>(Future<T> Function() action) async {
    _syncStorageBinding();
    try {
      return await action();
    } on ShelfMarkerStorageException catch (error) {
      _storageIssue = error;
      rethrow;
    }
  }

  Future<ShelfLaterMutationResult> toggleLater(ComicSimple comic) {
    return _guardedWrite(() async {
      final result = await _store.toggleReadLater(
        comic.id,
        titleSnapshot: comic.title,
        coverSnapshot: comic.cover,
      );
      _publish(result.markers);
      return result;
    });
  }

  Future<ShelfLaterMutationResult> setLater(
    int comicId,
    bool readLater, {
    String? titleSnapshot,
    String? coverSnapshot,
  }) {
    _claimFeedbackToken();
    return _guardedWrite(() async {
      final result = await _store.setReadLaterDetailed(
        comicId,
        readLater,
        titleSnapshot: titleSnapshot,
        coverSnapshot: coverSnapshot,
      );
      _publish(result.markers);
      return result;
    });
  }

  Future<Map<int, ShelfMarker>> updateCoverSnapshot(
    int comicId,
    String coverUrl,
  ) {
    return _guardedWrite(() async {
      final saved = await _store.updateCoverSnapshot(comicId, coverUrl);
      _publish(saved);
      return _markersNotifier.value;
    });
  }

  Future<Map<int, ShelfMarker>> undoLaterMutation(
    ShelfLaterMutationResult mutation,
  ) {
    return _guardedWrite(() async {
      final saved = await _store.undoLaterMutation(mutation);
      _publish(saved);
      return _markersNotifier.value;
    });
  }

  Future<Map<int, ShelfMarker>> setTags(int comicId, Iterable<String> tags) {
    return _guardedWrite(() async {
      final saved = await _store.setTags(comicId, tags);
      _publish(saved);
      return _markersNotifier.value;
    });
  }

  Future<ShelfNoteMutationResult> setNote(int comicId, String? note) {
    return _guardedWrite(() async {
      final result = await _store.setNote(comicId, note);
      _publish(result.markers);
      return result;
    });
  }

  Future<Map<int, ShelfMarker>> undoNoteMutation(
    ShelfNoteMutationResult mutation,
  ) {
    return _guardedWrite(() async {
      final saved = await _store.undoNoteMutation(mutation);
      _publish(saved);
      return _markersNotifier.value;
    });
  }

  Future<Map<int, ShelfMarker>> removeMarker(int comicId) {
    _claimFeedbackToken();
    return _guardedWrite(() async {
      final saved = await _store.removeMarker(comicId);
      _publish(saved);
      return _markersNotifier.value;
    });
  }

  Future<Map<int, ShelfMarker>> clearAllLater() {
    _claimFeedbackToken();
    return _guardedWrite(() async {
      final saved = await _store.clearAllReadLater();
      _publish(saved);
      return _markersNotifier.value;
    });
  }

  Future<Map<int, ShelfMarker>> clearAllMarkers() {
    _claimFeedbackToken();
    return _guardedWrite(() async {
      final saved = await _store.clearAllMarkers();
      _publish(saved);
      return _markersNotifier.value;
    });
  }

  Future<ShelfBatchLaterMutationResult> setLaterBatch(
    Iterable<int> comicIds,
    bool readLater, {
    Map<int, String> titleSnapshots = const <int, String>{},
    Map<int, String> coverSnapshots = const <int, String>{},
  }) {
    _claimFeedbackToken();
    return _guardedWrite(() async {
      final result = await _store.setReadLaterBatch(
        comicIds,
        readLater,
        titleSnapshots: titleSnapshots,
        coverSnapshots: coverSnapshots,
      );
      _publish(result.markers);
      return result;
    });
  }

  Future<Map<int, ShelfMarker>> undoBatchLaterMutation(
    ShelfBatchLaterMutationResult mutation,
  ) {
    _claimFeedbackToken();
    return _guardedWrite(() async {
      final saved = await _store.undoBatchLaterMutation(mutation);
      _publish(saved);
      return _markersNotifier.value;
    });
  }

  Future<Map<int, ShelfMarker>> updateTagsBatch(
    Iterable<int> comicIds, {
    Iterable<String> addTags = const <String>[],
    Iterable<String> removeTags = const <String>[],
  }) {
    _claimFeedbackToken();
    return _guardedWrite(() async {
      final saved = await _store.updateTagsBatch(
        comicIds,
        addTags: addTags,
        removeTags: removeTags,
      );
      _publish(saved);
      return _markersNotifier.value;
    });
  }

  Future<Map<int, ShelfMarker>> removeMarkersBatch(Iterable<int> comicIds) {
    _claimFeedbackToken();
    return _guardedWrite(() async {
      final saved = await _store.removeMarkersBatch(comicIds);
      _publish(saved);
      return _markersNotifier.value;
    });
  }

  Future<ShelfGlobalTagMutationResult> renameTagGlobally(
    String oldTag,
    String newTag,
  ) {
    _claimFeedbackToken();
    return _guardedWrite(() async {
      final result = await _store.renameTagGlobally(oldTag, newTag);
      _publish(result.markers);
      return ShelfGlobalTagMutationResult(
        markers: _markersNotifier.value,
        affectedCount: result.affectedCount,
      );
    });
  }

  Future<ShelfGlobalTagMutationResult> mergeTags(
    String sourceTag,
    String targetTag,
  ) {
    _claimFeedbackToken();
    return _guardedWrite(() async {
      final result = await _store.mergeTags(sourceTag, targetTag);
      _publish(result.markers);
      return ShelfGlobalTagMutationResult(
        markers: _markersNotifier.value,
        affectedCount: result.affectedCount,
      );
    });
  }

  Future<ShelfGlobalTagMutationResult> deleteTagGlobally(String tag) {
    _claimFeedbackToken();
    return _guardedWrite(() async {
      final result = await _store.deleteTagGlobally(tag);
      _publish(result.markers);
      return ShelfGlobalTagMutationResult(
        markers: _markersNotifier.value,
        affectedCount: result.affectedCount,
      );
    });
  }

  /// Resets in-memory state (and optionally replaces backing store) for tests.
  @visibleForTesting
  void resetForTest({ShelfMarkerStore? store}) {
    if (store != null) {
      _store = store;
    } else if (_tracksDefaultStorage) {
      _store = ShelfMarkerStore();
    }
    _boundDb = null;
    _loaded = false;
    _inflightLoad = null;
    _feedbackEpoch = 0;
    _markersNotifier.value = const <int, ShelfMarker>{};
    _storageIssue = null;
  }
}

void _replaceSnackBar(ScaffoldMessengerState messenger, SnackBar snackBar) {
  messenger
    ..clearSnackBars()
    ..removeCurrentSnackBar()
    ..showSnackBar(snackBar);
}

/// Toggles "稍后再看" for [comic] and shows a concise SnackBar with an undo
/// action (or an error message on persistence failure).
///
/// Under normal navigation the SnackBar auto-dismisses after 3 seconds even
/// though it contains an undo action (`persist: false` overrides Flutter 3.38's
/// default `persist = action != null`). Under accessible navigation
/// (`MediaQueryData.accessibleNavigation == true`) it stays persistent with an
/// explicit close icon so assistive technology users can reach Undo or dismiss.
Future<void> toggleLaterWithFeedback(
  BuildContext context,
  ComicSimple comic, {
  ShelfLaterController? controller,
}) async {
  final targetController = controller ?? labShelfLaterController;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final feedbackToken = targetController._claimFeedbackToken();
  try {
    final result = await targetController.toggleLater(comic);
    if (!context.mounted || messenger == null || !messenger.mounted) return;
    if (feedbackToken != targetController._feedbackEpoch) return;
    final accessibleNavigation =
        context
            .getInheritedWidgetOfExactType<MediaQuery>()
            ?.data
            .accessibleNavigation ??
        false;
    _replaceSnackBar(
      messenger,
      SnackBar(
        content: Text(result.isLater ? '已加入稍后再看' : '已移出稍后再看'),
        duration: const Duration(seconds: 3),
        persist: accessibleNavigation,
        showCloseIcon: accessibleNavigation,
        action: SnackBarAction(
          label: '撤销',
          onPressed: () {
            if (feedbackToken != targetController._feedbackEpoch) return;
            final undoToken = targetController._claimFeedbackToken();
            unawaited(
              targetController
                  .undoLaterMutation(result)
                  .then((_) {
                    if (!messenger.mounted ||
                        undoToken != targetController._feedbackEpoch) {
                      return;
                    }
                    _replaceSnackBar(
                      messenger,
                      const SnackBar(
                        content: Text('已撤销'),
                        duration: Duration(seconds: 2),
                        persist: false,
                      ),
                    );
                  })
                  .catchError((Object error) {
                    if (!messenger.mounted ||
                        undoToken != targetController._feedbackEpoch) {
                      return;
                    }
                    final message = error is ShelfMarkerStorageException
                        ? error.userMessage
                        : '撤销失败，请重试';
                    _replaceSnackBar(
                      messenger,
                      SnackBar(
                        content: Text(message),
                        duration: const Duration(seconds: 3),
                        persist: false,
                      ),
                    );
                  }),
            );
          },
        ),
      ),
    );
  } on ShelfMarkerStorageException catch (error) {
    if (!context.mounted || messenger == null || !messenger.mounted) return;
    if (feedbackToken != targetController._feedbackEpoch) return;
    _replaceSnackBar(
      messenger,
      SnackBar(
        content: Text(error.userMessage),
        duration: const Duration(seconds: 4),
        persist: false,
      ),
    );
  } catch (_) {
    if (!context.mounted || messenger == null || !messenger.mounted) return;
    if (feedbackToken != targetController._feedbackEpoch) return;
    _replaceSnackBar(
      messenger,
      const SnackBar(
        content: Text('稍后再看操作失败，请重试'),
        duration: Duration(seconds: 2),
        persist: false,
      ),
    );
  }
}
