import 'dart:async';
import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_session.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

class _WriteGate {
  final Completer<void> started = Completer<void>();
  final Completer<void> release = Completer<void>();
}

class _GatedMemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  final ListQueue<_WriteGate> _gates = ListQueue<_WriteGate>();
  int readCalls = 0;
  int writeCalls = 0;

  _WriteGate blockNextWrite() {
    final gate = _WriteGate();
    _gates.addLast(gate);
    return gate;
  }

  @override
  Future<String> read(String key) async {
    readCalls++;
    return values[key] ?? '';
  }

  @override
  Future<void> write(String key, String value) async {
    writeCalls++;
    if (_gates.isNotEmpty) {
      final gate = _gates.removeFirst();
      if (!gate.started.isCompleted) {
        gate.started.complete();
      }
      await gate.release.future;
    }
    values[key] = value;
  }
}

class _SpyLocalDataSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;
  int loadCalls = 0;

  _SpyLocalDataSource(this.dataset);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    loadCalls++;
    return dataset;
  }
}

class _FakeOfficialFolderSource implements OfficialFolderSource {
  @override
  bool isLoggedIn = true;

  @override
  String sessionScopeKey = 'https://example.invalid|success|synthetic_user';

  final Map<String, FetchComicResult> pages =
      const <String, FetchComicResult>{};
  final List<(int folderId, int page)> fetchCalls = <(int, int)>[];

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[];

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async {
    fetchCalls.add((folderId, page));
    return pages['$folderId:$page'] ??
        FetchComicResult(
          comics: const <ComicSimple>[],
          currentPage: page,
          maxPage: page,
        );
  }
}

class _CompleterFolderSource implements OfficialFolderSource {
  @override
  bool isLoggedIn = true;

  @override
  String sessionScopeKey = 'https://example.invalid|success|synthetic_user';

  final Completer<void> fetchStarted = Completer<void>();
  final Completer<FetchComicResult> pageCompleter =
      Completer<FetchComicResult>();

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[];

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) {
    if (!fetchStarted.isCompleted) {
      fetchStarted.complete();
    }
    return pageCompleter.future;
  }
}

ShelfItem _shelfItem({
  required int id,
  List<String> tags = const <String>[],
  List<String> downloadTags = const <String>[],
  bool readLater = false,
  int? viewedAt,
}) {
  final history = viewedAt == null
      ? null
      : ShelfHistoryRecord(
          comicId: id,
          title: '本地作品$id',
          cover: '',
          lastPage: 5,
          viewedAt: viewedAt,
        );
  final download = downloadTags.isEmpty
      ? null
      : ShelfDownloadRecord(
          id: id,
          host: 'https://example.invalid',
          cover: '',
          title: '本地作品$id',
          status: downloads.downloadStatusSuccess,
          coverDownload: false,
          fetchedInfo: true,
          fetchPage: true,
          pageCount: 20,
          pageDown: 20,
          deleting: false,
          coverPath: '',
          tags: downloadTags,
        );
  final cls = classifyShelfSignals(history: history, download: download);
  return ShelfItem(
    comicId: id,
    title: '本地作品$id',
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: history,
    download: download,
    marker: ShelfMarker(
      readLater: readLater,
      tags: tags,
      updatedAt: 1000,
      laterAddedAt: readLater ? 1000 : 0,
    ),
    readingState: cls.readingState,
    downloadState: cls.downloadState,
    classificationBasis: cls.basis,
  );
}

TagRecommendController _controller({
  required _GatedMemoryKv kv,
  required RecommendLocalDataset dataset,
  OfficialFolderSource? folderSource,
  int nowMs = 1700009000000,
}) {
  return TagRecommendController(
    store: RecommendStore(kv: kv, nowMs: () => nowMs),
    localDataSource: _SpyLocalDataSource(dataset),
    folderSource: folderSource ?? _FakeOfficialFolderSource(),
    engine: const TagRecommendationEngine(),
    now: () => DateTime.fromMillisecondsSinceEpoch(nowMs),
  );
}

void _expectSafeChineseError(Object? error, {String reason = ''}) {
  expect(
    error,
    anyOf(isA<StateError>(), isA<ArgumentError>()),
    reason: reason.isEmpty ? 'expected StateError or ArgumentError' : reason,
  );
  final dynamic rawMessage = error is StateError
      ? error.message
      : (error as ArgumentError).message;
  final String message = rawMessage?.toString() ?? error.toString();
  expect(message, isNotEmpty, reason: reason);
  expect(
    RegExp(r'[\u4e00-\u9fff]').hasMatch(message),
    isTrue,
    reason: 'expected short Chinese message, got "$message" ($reason)',
  );
  expect(
    message.runes.length,
    lessThanOrEqualTo(48),
    reason: 'expected short message, got "$message" ($reason)',
  );
}

Future<void> _expectStyleError(
  Future<Object?> Function() action, {
  String reason = '',
}) async {
  Object? caught;
  try {
    await Future<Object?>.sync(action);
  } catch (error) {
    caught = error;
  }
  expect(caught, isNotNull, reason: reason);
  _expectSafeChineseError(caught, reason: reason);
}

void main() {
  group('TagRecommendController style getters and transitions', () {
    test(
      'exposes style getters and advances epoch on create/switch/delete',
      () async {
        final kv = _GatedMemoryKv();
        final controller = _controller(
          kv: kv,
          dataset: RecommendLocalDataset.empty,
        );
        expect(controller.activeStyleId, 'default');
        expect(controller.styleNames['default'], '综合');
        expect(controller.activeStyleName, '综合');
        expect(controller.isSwitchingStyle, isFalse);

        await controller.setEnabled(true);
        final beforeCreate = controller.styleEpoch;
        await controller.createStyle('  奇幻  ');
        final id = controller.activeStyleId;
        expect(id, isNot('default'));
        expect(controller.styleNames.length, 2);
        expect(controller.styleNames[id], '奇幻');
        expect(controller.activeStyleName, '奇幻');
        expect(controller.styleEpoch, isNot(beforeCreate));
        expect(controller.isSwitchingStyle, isFalse);

        await controller.renameStyle(id, '新名字');
        expect(controller.activeStyleId, id);
        expect(controller.styleNames[id], '新名字');
        expect(controller.activeStyleName, '新名字');

        final beforeSwitch = controller.styleEpoch;
        await controller.switchStyle('default');
        expect(controller.activeStyleId, 'default');
        expect(controller.activeStyleName, '综合');
        expect(controller.styleEpoch, isNot(beforeSwitch));

        final beforeSwitchBack = controller.styleEpoch;
        await controller.switchStyle(id);
        expect(controller.activeStyleId, id);
        expect(controller.activeStyleName, '新名字');
        expect(controller.styleEpoch, isNot(beforeSwitchBack));

        final beforeDelete = controller.styleEpoch;
        await controller.deleteStyle(id);
        expect(controller.activeStyleId, 'default');
        expect(controller.activeStyleName, '综合');
        expect(
          controller.styleNames.keys.toList(),
          equals(<String>['default']),
        );
        expect(controller.styleEpoch, isNot(beforeDelete));
      },
    );

    test('rejects invalid style actions with short Chinese errors', () async {
      final kv = _GatedMemoryKv();
      final controller = _controller(
        kv: kv,
        dataset: RecommendLocalDataset.empty,
      );
      await controller.setEnabled(true);
      await controller.createStyle('可用');
      final id = controller.activeStyleId;
      final baseline = controller.snapshot.stored;
      final writesBefore = kv.writeCalls;

      await _expectStyleError(
        () => controller.createStyle('  '),
        reason: 'blank create',
      );
      await _expectStyleError(
        () => controller.createStyle('可用'),
        reason: 'duplicate create',
      );
      await _expectStyleError(
        () => controller.createStyle('综合'),
        reason: 'duplicate default name',
      );
      await _expectStyleError(
        () => controller.createStyle('a\u0000b'),
        reason: 'control char create',
      );
      await _expectStyleError(
        () => controller.renameStyle('default', '改名'),
        reason: 'default rename',
      );
      await _expectStyleError(
        () => controller.deleteStyle('default'),
        reason: 'default delete',
      );
      await _expectStyleError(
        () => controller.renameStyle(id, List<String>.filled(25, '😀').join()),
        reason: 'name too long',
      );
      await _expectStyleError(
        () => controller.switchStyle('missing'),
        reason: 'unknown switch',
      );
      await _expectStyleError(
        () => controller.renameStyle('missing', '新名'),
        reason: 'unknown rename',
      );
      await _expectStyleError(
        () => controller.deleteStyle('missing'),
        reason: 'unknown delete',
      );

      expect(controller.activeStyleId, id);
      expect(controller.activeStyleName, '可用');
      expect(controller.styleNames, equals(baseline.styleNames));
      expect(controller.isSwitchingStyle, isFalse);
      expect(kv.writeCalls, writesBefore);
    });
  });

  group('TagRecommendController style epoch and transition guards', () {
    test(
      'styleEpoch changes before gated create/switch/delete/clear leaves',
      () async {
        final kv = _GatedMemoryKv();
        final controller = _controller(
          kv: kv,
          dataset: RecommendLocalDataset.empty,
        );
        await controller.setEnabled(true);

        final createGate = kv.blockNextWrite();
        final beforeCreate = controller.styleEpoch;
        final createFuture = controller.createStyle('甲');
        await createGate.started.future;
        expect(controller.styleEpoch, isNot(beforeCreate));
        expect(controller.isSwitchingStyle, isTrue);
        createGate.release.complete();
        await createFuture;
        expect(controller.isSwitchingStyle, isFalse);
        final idA = controller.activeStyleId;
        expect(controller.activeStyleName, '甲');

        final switchGate = kv.blockNextWrite();
        final beforeSwitch = controller.styleEpoch;
        final switchFuture = controller.switchStyle('default');
        await switchGate.started.future;
        expect(controller.styleEpoch, isNot(beforeSwitch));
        expect(controller.isSwitchingStyle, isTrue);
        switchGate.release.complete();
        await switchFuture;
        expect(controller.activeStyleId, 'default');

        final deleteGate = kv.blockNextWrite();
        final beforeDelete = controller.styleEpoch;
        final deleteFuture = controller.deleteStyle(idA);
        await deleteGate.started.future;
        expect(controller.styleEpoch, isNot(beforeDelete));
        expect(controller.isSwitchingStyle, isTrue);
        deleteGate.release.complete();
        await deleteFuture;
        expect(controller.styleNames.containsKey(idA), isFalse);

        await controller.createStyle('乙');
        final clearGate = kv.blockNextWrite();
        final beforeClear = controller.styleEpoch;
        final clearFuture = controller.clearAndDisable();
        await clearGate.started.future;
        expect(controller.styleEpoch, isNot(beforeClear));
        expect(controller.isSwitchingStyle, isTrue);
        await _expectStyleError(
          () => controller.createStyle('清除中新增'),
          reason: 'style creation must be blocked during clear',
        );
        await _expectStyleError(
          () => controller.switchStyle('default'),
          reason: 'style switch must be blocked during clear',
        );
        clearGate.release.complete();
        await clearFuture;
        expect(controller.isEnabled, isFalse);
        expect(controller.activeStyleId, 'default');
        expect(
          controller.styleNames.keys.toList(),
          equals(<String>['default']),
        );
        expect(controller.activeStyleName, '综合');
      },
    );

    test(
      'gated disable and clear block style add/switch and stay aligned with storage',
      () async {
        final kv = _GatedMemoryKv();
        final controller = _controller(
          kv: kv,
          dataset: RecommendLocalDataset.empty,
        );
        await controller.setEnabled(true);
        await controller.createStyle('甲');
        final idA = controller.activeStyleId;
        await controller.setFeedback(
          workId: 41,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        final preDisableMutation = await controller.setFeedback(
          workId: 41,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['纯爱'],
        );
        await controller.setFeedback(
          workId: 42,
          vote: TagFeedbackVote.like,
          tags: const <String>['奇幻'],
        );

        final disableGate = kv.blockNextWrite();
        final beforeDisable = controller.styleEpoch;
        final disableFuture = controller.setEnabled(false);
        await disableGate.started.future;
        expect(controller.styleEpoch, isNot(beforeDisable));
        expect(controller.isSwitchingStyle, isTrue);
        await _expectStyleError(
          () => controller.createStyle('禁用中新增'),
          reason: 'style creation must be blocked during disable',
        );
        await _expectStyleError(
          () => controller.switchStyle('default'),
          reason: 'style switch must be blocked during disable',
        );
        await _expectStyleError(
          () => controller.setFeedback(
            workId: 43,
            vote: TagFeedbackVote.like,
            tags: const <String>['机甲'],
          ),
          reason: 'feedback must be blocked during disable',
        );
        disableGate.release.complete();
        await disableFuture;
        expect(controller.isSwitchingStyle, isFalse);
        expect(controller.isEnabled, isFalse);
        expect(controller.activeStyleId, idA);
        expect(controller.styleNames[idA], '甲');
        expect(
          controller.snapshot.stored.feedback[41]?.vote,
          TagFeedbackVote.dislike,
        );
        expect(
          controller.snapshot.stored.feedback[42]?.vote,
          TagFeedbackVote.like,
        );
        final disabledStore = (await RecommendStore(
          kv: kv,
          nowMs: () => 1700009000000,
        ).inspectState()).state;
        expect(disabledStore.enabled, isFalse);
        expect(disabledStore.activeStyleId, idA);
        expect(disabledStore.feedback[41]?.vote, TagFeedbackVote.dislike);
        expect(disabledStore.feedback[42]?.vote, TagFeedbackVote.like);

        await controller.setEnabled(true);
        expect(controller.isEnabled, isTrue);
        expect(controller.activeStyleId, idA);
        final writesBeforeStaleUndo = kv.writeCalls;
        await _expectStyleError(
          () => controller.undoFeedbackMutation(preDisableMutation),
          reason: 'stale undo after disable/re-enable must be rejected',
        );
        expect(kv.writeCalls, writesBeforeStaleUndo);
        expect(
          controller.snapshot.stored.feedback[41]?.vote,
          TagFeedbackVote.dislike,
        );

        final clearMutation = await controller.setFeedback(
          workId: 44,
          vote: TagFeedbackVote.like,
          tags: const <String>['奇幻'],
        );
        final clearGate = kv.blockNextWrite();
        final beforeClear = controller.styleEpoch;
        final clearFuture = controller.clearAndDisable();
        await clearGate.started.future;
        expect(controller.styleEpoch, isNot(beforeClear));
        expect(controller.isSwitchingStyle, isTrue);
        await _expectStyleError(
          () => controller.createStyle('清除中新增'),
          reason: 'style creation must be blocked during clear',
        );
        await _expectStyleError(
          () => controller.switchStyle('default'),
          reason: 'style switch must be blocked during clear',
        );
        await _expectStyleError(
          () => controller.undoFeedbackMutation(clearMutation),
          reason: 'undo must be blocked during clear',
        );
        clearGate.release.complete();
        await clearFuture;
        expect(controller.isSwitchingStyle, isFalse);
        expect(controller.isEnabled, isFalse);
        expect(controller.activeStyleId, 'default');
        expect(
          controller.styleNames.keys.toList(),
          equals(<String>['default']),
        );
        expect(controller.snapshot.stored.feedback, isEmpty);
        expect(kv.values[labTagRecommendPropertyKey] ?? '', isEmpty);
        final clearedStore = (await RecommendStore(
          kv: kv,
          nowMs: () => 1700009000000,
        ).inspectState()).state;
        expect(clearedStore.enabled, isFalse);
        expect(clearedStore.hasAnyData, isFalse);

        final writesAfterClear = kv.writeCalls;
        await _expectStyleError(
          () => controller.undoFeedbackMutation(clearMutation),
          reason: 'stale undo after clear must be rejected',
        );
        expect(kv.writeCalls, writesAfterClear);
        expect(kv.values[labTagRecommendPropertyKey] ?? '', isEmpty);
        expect(controller.snapshot.stored.feedback, isEmpty);
      },
    );

    test(
      'blocks feedback and style mutations while a transition is in flight',
      () async {
        final kv = _GatedMemoryKv();
        final controller = _controller(
          kv: kv,
          dataset: RecommendLocalDataset.empty,
        );
        await controller.setEnabled(true);
        await controller.createStyle('B');
        final idB = controller.activeStyleId;
        await controller.switchStyle('default');

        final gate = kv.blockNextWrite();
        final before = controller.styleEpoch;
        final switchFuture = controller.switchStyle(idB);
        await gate.started.future;
        expect(controller.isSwitchingStyle, isTrue);
        expect(controller.styleEpoch, isNot(before));

        Object? feedbackError;
        var feedbackDone = false;
        final feedbackFuture =
            Future<Object?>.sync(
              () => controller.setFeedback(
                workId: 11,
                vote: TagFeedbackVote.like,
                tags: const <String>['纯爱'],
              ),
            ).then<Object?>(
              (value) {
                feedbackDone = true;
                return value;
              },
              onError: (Object error) {
                feedbackDone = true;
                feedbackError = error;
                return null;
              },
            );

        Object? styleError;
        var styleDone = false;
        final styleFuture =
            Future<void>.sync(() => controller.createStyle('被阻止')).then<void>(
              (_) {
                styleDone = true;
              },
              onError: (Object error) {
                styleDone = true;
                styleError = error;
              },
            );

        await Future<void>.delayed(Duration.zero);
        final feedbackBlockedBeforeRelease = feedbackDone;
        final styleBlockedBeforeRelease = styleDone;
        gate.release.complete();
        await switchFuture;
        await feedbackFuture;
        await styleFuture;

        expect(
          feedbackBlockedBeforeRelease,
          isTrue,
          reason: 'feedback mutation must be rejected while switching',
        );
        expect(
          styleBlockedBeforeRelease,
          isTrue,
          reason: 'style creation must be rejected while switching',
        );
        expect(feedbackError, isNotNull);
        expect(styleError, isNotNull);
        _expectSafeChineseError(feedbackError, reason: 'blocked feedback');
        _expectSafeChineseError(styleError, reason: 'blocked style create');
        expect(controller.isSwitchingStyle, isFalse);
        expect(controller.activeStyleId, idB);
        expect(controller.styleNames.length, 2);
        expect(controller.styleNames.values, isNot(contains('被阻止')));
        expect(controller.snapshot.stored.feedback, isEmpty);
      },
    );
  });

  group('TagRecommendController async stale work guards', () {
    test(
      'delayed folder capture cannot write into newly active style',
      () async {
        final kv = _GatedMemoryKv();
        final folderSource = _CompleterFolderSource();
        final dataset = buildRecommendLocalDataset(<ShelfItem>[
          _shelfItem(
            id: 301,
            tags: const <String>['纯爱'],
            viewedAt: 1700008000000,
          ),
        ]);
        final controller = _controller(
          kv: kv,
          dataset: dataset,
          folderSource: folderSource,
        );
        await controller.setEnabled(true);
        final before = controller.styleEpoch;
        final pending = controller.captureOfficialFolderBatch(
          folderId: 7,
          folderName: '旧目录',
          startPage: 1,
          appendToExisting: false,
          maxPages: 1,
        );
        await folderSource.fetchStarted.future;
        await controller.createStyle('风格B');
        final idB = controller.activeStyleId;
        expect(idB, isNot('default'));
        expect(controller.styleEpoch, isNot(before));

        folderSource.pageCompleter.complete(
          const FetchComicResult(
            comics: <ComicSimple>[
              ComicSimple(id: 301, cover: '', title: '本', favouriteId: 1),
            ],
            currentPage: 1,
            maxPage: 1,
          ),
        );
        await expectLater(
          pending,
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(controller.activeStyleId, idB);
        expect(controller.snapshot.stored.folderSnapshot, isNull);
        expect(controller.snapshot.stored.feedback, isEmpty);
        expect(
          kv.values[labTagRecommendPropertyKey] ?? '',
          isNot(contains('旧目录')),
        );
        await controller.switchStyle('default');
        expect(controller.snapshot.stored.folderSnapshot, isNull);
      },
    );

    test(
      'delayed feedback from default style does not bleed into new style',
      () async {
        final kv = _GatedMemoryKv();
        final controller = _controller(
          kv: kv,
          dataset: RecommendLocalDataset.empty,
        );
        await controller.setEnabled(true);
        await controller.createStyle('留白');
        final idB = controller.activeStyleId;
        await controller.switchStyle('default');

        final gate = kv.blockNextWrite();
        final before = controller.styleEpoch;
        final feedbackFuture = Future<Object?>.sync(
          () => controller.setFeedback(
            workId: 11,
            vote: TagFeedbackVote.like,
            tags: const <String>['纯爱'],
          ),
        );
        await gate.started.future;
        final switchFuture = controller.switchStyle(idB);

        Object? feedbackError;
        var feedbackDone = false;
        final tracked = feedbackFuture.then<Object?>(
          (value) {
            feedbackDone = true;
            return value;
          },
          onError: (Object error) {
            feedbackDone = true;
            feedbackError = error;
            return null;
          },
        );
        await Future<void>.delayed(Duration.zero);
        expect(controller.styleEpoch, isNot(before));
        expect(controller.isSwitchingStyle, isTrue);

        gate.release.complete();
        await switchFuture;
        await tracked;
        expect(feedbackDone, isTrue);
        expect(
          feedbackError,
          isNotNull,
          reason: 'stale feedback must be rejected after style switch',
        );
        _expectSafeChineseError(feedbackError, reason: 'stale feedback result');
        expect(controller.isSwitchingStyle, isFalse);
        expect(controller.activeStyleId, idB);
        expect(controller.snapshot.stored.feedback, isEmpty);

        await controller.switchStyle('default');
        expect(
          controller.snapshot.stored.feedback[11]?.vote,
          TagFeedbackVote.like,
        );
        expect(
          controller.snapshot.stored.feedback[11]?.tags,
          equals(<String>['纯爱']),
        );
      },
    );

    test(
      'rejects stale undo after style switch and leaves both styles intact',
      () async {
        final kv = _GatedMemoryKv();
        final controller = _controller(
          kv: kv,
          dataset: RecommendLocalDataset.empty,
        );
        await controller.setEnabled(true);
        final mutation = await controller.setFeedback(
          workId: 11,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        await controller.createStyle('B');
        final idB = controller.activeStyleId;
        await controller.setFeedback(
          workId: 11,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['奇幻'],
        );

        final writesBefore = kv.writeCalls;
        final rawBefore = kv.values[labTagRecommendPropertyKey];
        await _expectStyleError(
          () => controller.undoFeedbackMutation(mutation),
          reason: 'stale undo must be rejected without reverting another style',
        );
        expect(kv.writeCalls, writesBefore);
        expect(kv.values[labTagRecommendPropertyKey], rawBefore);
        expect(controller.activeStyleId, idB);
        expect(
          controller.snapshot.stored.feedback[11]?.vote,
          TagFeedbackVote.dislike,
        );
        expect(
          controller.snapshot.stored.feedback[11]?.tags,
          equals(<String>['奇幻']),
        );

        await controller.switchStyle('default');
        expect(
          controller.snapshot.stored.feedback[11]?.vote,
          TagFeedbackVote.like,
        );
        expect(
          controller.snapshot.stored.feedback[11]?.tags,
          equals(<String>['纯爱']),
        );
      },
    );
  });

  group('TagRecommendController style-scoped ranking evidence', () {
    test(
      'global history scores only default while known ID filtering stays',
      () async {
        const int nowMs = 1700009000000;
        const int viewedAt = nowMs - 3600 * 1000;
        final kv = _GatedMemoryKv();
        final dataset = buildRecommendLocalDataset(<ShelfItem>[
          _shelfItem(id: 201, tags: const <String>['纯爱'], viewedAt: viewedAt),
          _shelfItem(id: 202, viewedAt: viewedAt),
          _shelfItem(id: 203, readLater: true),
        ]);
        final controller = _controller(kv: kv, dataset: dataset, nowMs: nowMs);
        await controller.setEnabled(true);

        final defaultSnapshot = controller.snapshot;
        expect(defaultSnapshot.ranking, isNotNull);
        final defaultProfile = defaultSnapshot.ranking!.profile;
        expect(defaultProfile.channelStats.implicitWorkCount, 1);
        expect(
          defaultProfile.resolvedWorkSources[201],
          TagSignalSource.implicitReading,
        );
        expect(defaultProfile.tagAffinities['纯爱'], isNotNull);
        expect(
          defaultProfile.tagAffinities['纯爱']!.implicitContribution,
          greaterThan(0),
        );
        expect(
          defaultSnapshot.ranking!.items.any((item) => item.workId == 201),
          isTrue,
        );

        await controller.createStyle('只看幻想');
        final idB = controller.activeStyleId;
        expect(idB, isNot('default'));
        await controller.loadView(forceReloadLocal: true);
        final namedSnapshot = controller.snapshot;
        expect(namedSnapshot.stored.activeStyleId, idB);
        expect(namedSnapshot.ranking, isNotNull);
        final namedProfile = namedSnapshot.ranking!.profile;
        expect(namedProfile.channelStats.implicitWorkCount, 0);
        expect(namedProfile.channelStats.explicitWorkCount, 0);
        expect(namedProfile.channelStats.folderWorkCount, 0);
        expect(namedProfile.resolvedWorkSources, isEmpty);
        expect(namedProfile.tagAffinities, isEmpty);
        expect(namedSnapshot.dataset, isNotNull);
        expect(
          namedSnapshot.dataset!.knownWorkIds,
          containsAll(<int>[201, 202, 203]),
        );
        expect(
          collectKnownExcludedWorkIds(namedSnapshot),
          containsAll(<int>[201, 202, 203]),
        );

        await controller.applyImportedTags(
          orderedTags: const <String>['奇幻'],
          excludedTags: const <String>[],
        );
        final namedImported = controller.snapshot.ranking!.profile;
        expect(namedImported.channelStats.implicitWorkCount, 0);
        expect(namedImported.tagAffinities['奇幻'], isNotNull);
        expect(
          namedImported.tagAffinities['奇幻']!.importedContribution,
          greaterThan(0),
        );
        expect(namedImported.tagAffinities['奇幻']!.implicitContribution, 0);
        expect(namedImported.tagAffinities['纯爱'], isNull);

        await controller.switchStyle('default');
        await controller.loadView(forceReloadLocal: true);
        final restoredProfile = controller.snapshot.ranking!.profile;
        expect(restoredProfile.channelStats.implicitWorkCount, 1);
        expect(
          restoredProfile.resolvedWorkSources[201],
          TagSignalSource.implicitReading,
        );
        expect(restoredProfile.tagAffinities['纯爱'], isNotNull);
        expect(restoredProfile.tagAffinities['奇幻'], isNull);
        expect(controller.snapshot.stored.importedTags.isEmpty, isTrue);
      },
    );

    test(
      'creating and switching styles never leaks implicit or explicit data',
      () async {
        const int nowMs = 1700009000000;
        final viewedAt = nowMs - 3600 * 1000;
        final kv = _GatedMemoryKv();
        final dataset = buildRecommendLocalDataset(<ShelfItem>[
          _shelfItem(id: 211, tags: const <String>['纯爱'], viewedAt: viewedAt),
          _shelfItem(id: 212, tags: const <String>['奇幻']),
          _shelfItem(id: 213, tags: const <String>['机甲'], readLater: true),
        ]);
        final controller = _controller(kv: kv, dataset: dataset, nowMs: nowMs);
        await controller.setEnabled(true);
        await controller.setFeedback(
          workId: 212,
          vote: TagFeedbackVote.like,
          tags: const <String>['奇幻'],
        );
        await controller.applyImportedTags(
          orderedTags: const <String>['机甲'],
          excludedTags: const <String>[],
        );
        final defaultProfile = controller.snapshot.ranking!.profile;
        expect(defaultProfile.channelStats.implicitWorkCount, 1);
        expect(defaultProfile.channelStats.explicitWorkCount, 1);
        expect(
          defaultProfile.tagAffinities['纯爱']?.implicitContribution,
          greaterThan(0),
        );
        expect(
          defaultProfile.tagAffinities['奇幻']?.explicitContribution,
          greaterThan(0),
        );
        expect(
          defaultProfile.tagAffinities['机甲']?.importedContribution,
          greaterThan(0),
        );

        await controller.createStyle('风格一');
        final idOne = controller.activeStyleId;
        await controller.loadView(forceReloadLocal: true);
        final oneEmpty = controller.snapshot.ranking!.profile;
        expect(oneEmpty.channelStats.implicitWorkCount, 0);
        expect(oneEmpty.channelStats.explicitWorkCount, 0);
        expect(oneEmpty.channelStats.folderWorkCount, 0);
        expect(oneEmpty.resolvedWorkSources, isEmpty);
        expect(oneEmpty.tagAffinities, isEmpty);

        await controller.setFeedback(
          workId: 213,
          vote: TagFeedbackVote.like,
          tags: const <String>['机甲'],
        );
        await controller.applyImportedTags(
          orderedTags: const <String>['纯爱'],
          excludedTags: const <String>[],
        );
        final oneProfile = controller.snapshot.ranking!.profile;
        expect(oneProfile.channelStats.implicitWorkCount, 0);
        expect(oneProfile.channelStats.explicitWorkCount, 1);
        expect(
          oneProfile.tagAffinities['机甲']?.explicitContribution,
          greaterThan(0),
        );
        expect(
          oneProfile.tagAffinities['纯爱']?.importedContribution,
          greaterThan(0),
        );
        expect(oneProfile.tagAffinities['纯爱']?.implicitContribution, 0);
        expect(oneProfile.tagAffinities['奇幻'], isNull);

        await controller.createStyle('风格二');
        expect(controller.activeStyleId, isNot(idOne));
        await controller.loadView(forceReloadLocal: true);
        final two = controller.snapshot.ranking!.profile;
        expect(two.channelStats.implicitWorkCount, 0);
        expect(two.channelStats.explicitWorkCount, 0);
        expect(two.channelStats.folderWorkCount, 0);
        expect(two.tagAffinities, isEmpty);

        await controller.switchStyle('default');
        await controller.loadView(forceReloadLocal: true);
        final defaultAgain = controller.snapshot.ranking!.profile;
        expect(defaultAgain.channelStats.implicitWorkCount, 1);
        expect(
          defaultAgain.resolvedWorkSources[211],
          TagSignalSource.implicitReading,
        );
        expect(
          defaultAgain.tagAffinities['纯爱']?.implicitContribution,
          greaterThan(0),
        );
        expect(
          defaultAgain.tagAffinities['奇幻']?.explicitContribution,
          greaterThan(0),
        );
        expect(
          defaultAgain.tagAffinities['机甲']?.importedContribution,
          greaterThan(0),
        );

        await controller.switchStyle(idOne);
        await controller.loadView(forceReloadLocal: true);
        final oneAgain = controller.snapshot.ranking!.profile;
        expect(oneAgain.channelStats.implicitWorkCount, 0);
        expect(oneAgain.channelStats.explicitWorkCount, 1);
        expect(
          oneAgain.tagAffinities['机甲']?.explicitContribution,
          greaterThan(0),
        );
        expect(oneAgain.tagAffinities['纯爱']?.implicitContribution, 0);
        expect(oneAgain.tagAffinities['奇幻'], isNull);
      },
    );
  });
}
