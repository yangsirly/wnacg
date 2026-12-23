import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/folder_analysis_task.dart';
import 'package:wnacg/lab/recommend/folder_tag_checkpoint.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_request_governor.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  int writeCount = 0;

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    writeCount++;
    values[key] = value;
  }
}

class _EmptyLocalSource implements RecommendLocalDataSource {
  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async => RecommendLocalDataset(
    taggedWorks: const <RecommendLocalWork>[],
    untaggedLocalCount: 0,
    taggedHistoryCount: 0,
    untaggedHistoryCount: 0,
  );
}

class _FakeScopedFolderSource
    implements OfficialFolderSource, FolderTagCheckpointScopeSource {
  String? scope;
  bool loggedIn = true;
  final List<FavoritesPartitionDto> folders;
  final Map<int, List<ComicSimple>> worksByFolder;

  _FakeScopedFolderSource({
    this.scope,
    this.folders = const <FavoritesPartitionDto>[],
    this.worksByFolder = const <int, List<ComicSimple>>{},
  });

  @override
  bool get isLoggedIn => loggedIn;

  @override
  String get sessionScopeKey =>
      loggedIn ? 'session:${scope ?? 'guest'}' : 'guest';

  @override
  String? get verifiedFolderTagCheckpointScope => loggedIn ? scope : null;

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async => folders;

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async {
    final works = worksByFolder[folderId] ?? const <ComicSimple>[];
    if (page > 1) {
      return FetchComicResult(
        comics: const <ComicSimple>[],
        currentPage: page,
        maxPage: 1,
      );
    }
    return FetchComicResult(comics: works, currentPage: 1, maxPage: 1);
  }
}

ComicSimple _comic(int id) =>
    ComicSimple(id: id, cover: '', title: 'Work $id', favouriteId: 0);

TagPreferenceProfile _profile(Map<String, double> scores) {
  final affinities = <String, TagAffinity>{};
  final ordered = <String>[];
  for (final e in scores.entries) {
    final canon = defaultCanonicalizeTag(e.key);
    affinities[canon] = TagAffinity(
      canonicalTag: canon,
      displayTag: e.key,
      score: e.value,
      explicitContribution: e.value,
      folderContribution: 0,
      importedContribution: 0,
      implicitContribution: 0,
    );
    ordered.add(canon);
  }
  return TagPreferenceProfile(
    tagAffinities: affinities,
    orderedTags: ordered,
    excludedTags: const <String>{},
    resolvedWorkSources: const <int, TagSignalSource>{},
    channelStats: const TagChannelStats(
      explicitWorkCount: 1,
      folderWorkCount: 2,
      implicitWorkCount: 0,
      importedTagCount: 0,
      ignoredUntaggedWorkCount: 0,
      ignoredInvalidWorkCount: 0,
      ignoredFutureEventCount: 0,
      supersededFolderWorkCount: 0,
      supersededImplicitWorkCount: 0,
      explicitReliability: 1.0,
      folderReliability: 1.0,
      implicitReliability: 0.0,
    ),
    referenceTime: DateTime.utc(2026, 12, 22),
  );
}

FolderAnalysisTaskState _makeTaskState({
  required String styleId,
  required int folderId,
  String folderName = 'Folder',
}) {
  return FolderAnalysisTaskState(
    taskId: 'task_${styleId}_$folderId',
    styleId: styleId,
    folderId: folderId,
    folderName: folderName,
    mode: FolderAnalysisScopeMode.wholeFolder,
    fetchMissingTags: false,
    startPage: 1,
    appendToExisting: false,
    stage: FolderAnalysisStage.scanningPages,
    completedCount: 1,
    totalCount: 3,
    pagesDone: 1,
    maxPage: 3,
    tagsDone: 0,
    tagsTotal: 0,
    matchedTaggedCount: 0,
    fetchedTagCount: 0,
    missingTagCount: 0,
    cancelled: false,
    failureKind: FolderAnalysisFailureKind.none,
    failureReason: '',
    startedAtMs: 900,
    updatedAtMs: 1000,
  );
}

void main() {
  final tempDirs = <Directory>[];

  Future<Directory> createTempRoot(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_rec_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  tearDown(() async {
    await closeStorage();
    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  group('Account-scoped storage isolation', () {
    test(
      'RecommendStore isolates guest, account A, and account B without migrating legacy data',
      () async {
        final kv = _MemoryKv();
        String? currentScope;
        final store = RecommendStore(kv: kv, scopeProvider: () => currentScope);

        // Seed guest/legacy unscoped data.
        await store.setEnabled(true);
        await store.setFeedback(
          workId: 101,
          vote: TagFeedbackVote.like,
          tags: const <String>['TagA'],
        );
        expect(kv.values.containsKey(labTagRecommendPropertyKey), isTrue);

        // Switch to account A: must start clean (no legacy auto-migration).
        currentScope = 'nonce_account_alpha_secret';
        final stateA = await store.loadState();
        expect(stateA.enabled, isFalse);
        expect(stateA.feedback, isEmpty);
        expect(
          store.currentStorageKey,
          isNot(equals(labTagRecommendPropertyKey)),
        );
        expect(store.currentStorageKey.contains('alpha'), isFalse);
        expect(store.currentStorageKey.contains('nonce'), isFalse);

        await store.setEnabled(true);
        await store.setFeedback(
          workId: 202,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['TagB'],
        );

        // Switch to account B: must be isolated from both guest and account A.
        currentScope = 'nonce_account_beta_secret';
        final stateB = await store.loadState();
        expect(stateB.enabled, isFalse);
        expect(stateB.feedback, isEmpty);
        expect(store.currentStorageKey.contains('beta'), isFalse);

        await store.setEnabled(true);
        await store.setFeedback(
          workId: 303,
          vote: TagFeedbackVote.like,
          tags: const <String>['TagC'],
        );

        // Verify returning to account A and guest restores their exact state.
        currentScope = 'nonce_account_alpha_secret';
        final reloadedA = await store.loadState();
        expect(reloadedA.feedback.keys, contains(202));
        expect(reloadedA.feedback.keys, isNot(contains(101)));
        expect(reloadedA.feedback.keys, isNot(contains(303)));

        currentScope = null;
        final reloadedGuest = await store.loadState();
        expect(reloadedGuest.feedback.keys, contains(101));
        expect(reloadedGuest.feedback.keys, isNot(contains(202)));
      },
    );

    test(
      'FolderAnalysisTaskStore scopes tasks by hashed account scope and never leaks raw scope',
      () async {
        final kv = _MemoryKv();
        String? currentScope;
        final store = FolderAnalysisTaskStore(
          kv: kv,
          scopeProvider: () => currentScope,
        );

        currentScope = 'secret_scope_user_1';
        await store.save(_makeTaskState(styleId: 'default', folderId: 11));
        expect(
          kv.values.keys.any((k) => k.contains('secret_scope_user_1')),
          isFalse,
        );

        currentScope = 'secret_scope_user_2';
        expect(await store.load(), isNull);
        await store.save(_makeTaskState(styleId: 'default', folderId: 22));

        currentScope = 'secret_scope_user_1';
        expect((await store.load())?.folderId, 11);

        currentScope = null;
        expect(await store.load(), isNull);
      },
    );
  });

  group('Multi-invalidator account hooks & controller session reset', () {
    test(
      'multiple session checkpoint invalidators execute independently and isolate errors',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        const secureStorageChannel = MethodChannel(
          'plugins.it_nomads.com/flutter_secure_storage',
        );
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(secureStorageChannel, (call) async {
              if (call.method == 'readAll') return <String, String>{};
              return null;
            });
        final calls = <String>[];
        account.registerSessionCheckpointInvalidator(() async {
          calls.add('primary');
        });
        account.addSessionCheckpointInvalidator(() async {
          calls.add('throws');
          throw StateError('simulated invalidator failure');
        }, key: 'test_throwing');
        account.addSessionCheckpointInvalidator(() async {
          calls.add('secondary');
        }, key: 'test_secondary');

        addTearDown(() {
          account.registerSessionCheckpointInvalidator(() async {});
          account.removeSessionCheckpointInvalidator('test_throwing');
          account.removeSessionCheckpointInvalidator('test_secondary');
          account.resetAccountServiceForTest();
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(secureStorageChannel, null);
        });

        await account.clearSession(host: 'https://www.wnacg.buzz');
        expect(
          calls,
          containsAllInOrder(<String>['primary', 'throws', 'secondary']),
        );
      },
    );

    test(
      'TagRecommendController resets memory state on account switch and logout',
      () async {
        final kv = _MemoryKv();
        final folderSource = _FakeScopedFolderSource(scope: 'acct_one');
        final store = RecommendStore(
          kv: kv,
          scopeProvider: () => folderSource.verifiedFolderTagCheckpointScope,
        );
        final controller = TagRecommendController(
          store: store,
          localDataSource: _EmptyLocalSource(),
          folderSource: folderSource,
        );

        await controller.setEnabled(true);
        await controller.setFeedback(
          workId: 42,
          vote: TagFeedbackVote.like,
          tags: const <String>['TagX'],
        );
        expect(controller.isEnabled, isTrue);
        expect(controller.storedState.feedback.containsKey(42), isTrue);

        // Simulate account logout hook.
        folderSource.loggedIn = false;
        folderSource.scope = null;
        await controller.handleAccountSessionChanged();
        expect(controller.isEnabled, isFalse);
        expect(controller.storedState.feedback, isEmpty);

        // Re-init as guest sees clean state, not acct_one's feedback.
        await controller.ensureOptInLoaded();
        expect(controller.storedState.feedback, isEmpty);
      },
    );
  });

  group('ComicTagCache recovery & clear', () {
    test(
      'recovers from single-entry and top-level corruption without locking future writes',
      () async {
        final kv = _MemoryKv();
        const origin = 'https://www.wnacg.buzz';
        // Mix one valid entry and one corrupt entry.
        kv.values[labComicTagsCachePropertyKey] = jsonEncode(<String, dynamic>{
          'v': 1,
          'origins': <String, dynamic>{
            origin: <String, dynamic>{
              '10': <String, dynamic>{
                't': <String>['TagA'],
                'a': 1000,
              },
              'bad_id': 'corrupt_value',
            },
            'https://corrupt.origin': 'not_a_map',
          },
        });

        final cache = ComicTagCache(kv: kv);
        await cache.load();
        expect(
          cache.lookup(origin, 10, nowMs: 1500),
          equals(const <String>['TagA']),
        );

        // Future writes must NOT be blocked after recovery.
        await cache.putBatch(origin, const <int, List<String>>{
          20: <String>['TagB'],
        }, nowMs: 2000);
        final cacheReloaded = ComicTagCache(kv: kv);
        await cacheReloaded.load();
        expect(
          cacheReloaded.lookup(origin, 10, nowMs: 2500),
          equals(const <String>['TagA']),
        );
        expect(
          cacheReloaded.lookup(origin, 20, nowMs: 2500),
          equals(const <String>['TagB']),
        );

        // Top-level corruption also recovers cleanly.
        kv.values[labComicTagsCachePropertyKey] = '{not valid json!!!';
        final cacheAfterTopCorrupt = ComicTagCache(kv: kv);
        await cacheAfterTopCorrupt.load();
        expect(cacheAfterTopCorrupt.lookup(origin, 10, nowMs: 3000), isNull);
        await cacheAfterTopCorrupt.putBatch(origin, const <int, List<String>>{
          30: <String>['TagC'],
        }, nowMs: 3500);
        expect(
          cacheAfterTopCorrupt.lookup(origin, 30, nowMs: 3600),
          equals(const <String>['TagC']),
        );

        // clear() wipes memory and KV.
        await cacheAfterTopCorrupt.clear();
        expect(kv.values[labComicTagsCachePropertyKey], '');
        expect(cacheAfterTopCorrupt.lookup(origin, 30, nowMs: 3700), isNull);
      },
    );
  });

  group('styleId binding enforcement', () {
    test(
      'RecommendStore.saveFolderSnapshot rejects cross-style commits via expectedStyleId',
      () async {
        final kv = _MemoryKv();
        final store = RecommendStore(kv: kv);
        await store.setEnabled(true);
        final style2 = await store.createStyle('Style B');
        expect(style2.activeStyleId, isNot('default'));

        const snapshot = RecommendFolderSnapshot(
          folderId: 1,
          folderName: 'My Folder',
          taggedWorkIds: <int>[1],
          missingTagCount: 0,
          fetchedPages: 1,
          maxPage: 1,
          capturedAtMs: 1000,
        );

        await expectLater(
          store.saveFolderSnapshot(snapshot, expectedStyleId: 'default'),
          throwsStateError,
        );
        // Matching styleId succeeds.
        final saved = await store.saveFolderSnapshot(
          snapshot,
          expectedStyleId: style2.activeStyleId,
        );
        expect(saved.folderSnapshot?.folderId, 1);
      },
    );

    test(
      'resumeFolderAnalysisTask clears task and throws when task styleId was deleted',
      () async {
        final kv = _MemoryKv();
        final taskStore = FolderAnalysisTaskStore(kv: kv);
        final folderSource = _FakeScopedFolderSource(
          scope: 'acct_style_test',
          folders: <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 1, name: 'Folder 1'),
          ],
          worksByFolder: <int, List<ComicSimple>>{
            1: <ComicSimple>[_comic(1)],
          },
        );
        final store = RecommendStore(
          kv: kv,
          scopeProvider: () => folderSource.verifiedFolderTagCheckpointScope,
        );
        final controller = TagRecommendController(
          store: store,
          localDataSource: _EmptyLocalSource(),
          folderSource: folderSource,
          folderTaskStore: taskStore,
        );
        await controller.setEnabled(true);
        final deletedStyleState = await store.createStyle('Temp Style');
        final deletedStyleId = deletedStyleState.activeStyleId;
        await store.deleteStyle(deletedStyleId);
        await controller.ensureOptInLoaded(forceReload: true);

        await taskStore.save(
          _makeTaskState(
            styleId: deletedStyleId,
            folderId: 1,
            folderName: 'Folder 1',
          ),
        );

        await expectLater(
          controller.resumeFolderAnalysisTask(),
          throwsStateError,
        );
        expect(await taskStore.load(), isNull);
      },
    );
  });

  group('SQLite schema v2 migration, LRU cap, single-row feedback & shared cache', () {
    test(
      'upgrades v1 SQLite database to v2 idempotently without losing v1 properties',
      () async {
        sqfliteFfiInit();
        final root = await createTempRoot('v1_upgrade_');
        await initStorage(root: root.path);
        final dbPath = p.join(dataDir.path, storageDbFileName);
        await closeStorage();
        final existingFile = File(dbPath);
        if (await existingFile.exists()) {
          await existingFile.delete();
        }

        // Create a real schema v1 database manually.
        final v1Db = await databaseFactoryFfi.openDatabase(
          dbPath,
          options: OpenDatabaseOptions(
            version: 1,
            onCreate: (d, _) async {
              await d.execute(
                'CREATE TABLE properties (k TEXT PRIMARY KEY, v TEXT NOT NULL)',
              );
              await d.execute(
                'CREATE TABLE view_log (id INTEGER PRIMARY KEY, cover TEXT NOT NULL, title TEXT NOT NULL, view_time INTEGER NOT NULL)',
              );
              await d.execute(
                'CREATE TABLE downloads (id INTEGER PRIMARY KEY, cover TEXT NOT NULL, title TEXT NOT NULL, status INTEGER NOT NULL, page_count INTEGER NOT NULL, downloaded_count INTEGER NOT NULL, created_at INTEGER NOT NULL)',
              );
              await d.execute(
                'CREATE TABLE download_pages (comic_id INTEGER NOT NULL, page_index INTEGER NOT NULL, url TEXT NOT NULL, local_path TEXT NOT NULL, downloaded INTEGER NOT NULL, PRIMARY KEY (comic_id, page_index))',
              );
            },
          ),
        );
        await v1Db.insert('properties', <String, Object?>{
          'k': 'host',
          'v': 'https://www.wnacg.buzz',
        });
        await v1Db.close();

        // Open with initStorage -> must upgrade v1 -> v2 cleanly.
        await initStorage(root: root.path);
        expect(await readProperty('host'), 'https://www.wnacg.buzz');

        final tables = (await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table'",
        )).map((r) => r['name']).whereType<String>().toSet();
        expect(
          tables,
          containsAll(<String>[
            'recommend_tag_cache',
            'recommend_feedback',
            'recommend_folder_snapshots',
          ]),
        );

        // Reopen to confirm idempotency.
        await closeStorage();
        await initStorage(root: root.path);
        expect(await readProperty('host'), 'https://www.wnacg.buzz');
      },
    );

    test('recommend_tag_cache enforces LRU entry and byte caps', () async {
      final root = await createTempRoot('lru_cap_');
      await initStorage(root: root.path);

      final rows = <RecommendTagCacheRow>[
        for (var i = 1; i <= 5; i++)
          RecommendTagCacheRow(
            origin: 'https://www.wnacg.buzz',
            workId: i,
            tagsJson: jsonEncode(<String>['Tag$i', 'CommonTag']),
            fetchedAt: i * 1000,
            lastAccessAt: i * 1000,
            byteSize: 40,
          ),
      ];
      await upsertRecommendTagCacheRows(rows, maxEntries: 3, maxBytes: 100);
      final remaining = await readAllRecommendTagCacheRows();
      // Byte cap 100 with 40 bytes each leaves at most 2 newest entries (4 and 5).
      expect(remaining.map((r) => r.workId).toList(), equals(<int>[4, 5]));
    });

    test(
      'RecommendStore.setFeedback writes single SQLite row without rewriting lab_tag_recommend_v1 blob and preserves backup parity',
      () async {
        final root = await createTempRoot('single_row_fb_');
        await initStorage(root: root.path);

        final store = RecommendStore();
        await store.setEnabled(true);
        final rawBefore = await readProperty(labTagRecommendPropertyKey);
        expect(rawBefore, isNotEmpty);

        // Feedback mutation in SQLite mode must update recommend_feedback row
        // without rewriting the monolithic JSON property.
        await store.setFeedback(
          workId: 777,
          vote: TagFeedbackVote.like,
          tags: const <String>['TagZ'],
        );
        final rawAfter = await readProperty(labTagRecommendPropertyKey);
        expect(rawAfter, equals(rawBefore));

        final rows = await readRecommendFeedbackRows(store.currentAccountScope);
        expect(rows.length, 1);
        expect(rows.first.workId, 777);
        expect(rows.first.vote, 1);

        // Reloading after memory cache invalidation merges SQLite feedback cleanly.
        store.invalidateMemoryCache();
        final reloaded = await store.loadState();
        expect(reloaded.feedback[777]?.vote, TagFeedbackVote.like);

        // Backup export embeds SQLite feedback into lab_tag_recommend_v1, and
        // restore round-trips it into a fresh DB.
        final backupProps = await readBackupProperties(const <String>{
          labTagRecommendPropertyKey,
        });
        expect(backupProps[labTagRecommendPropertyKey], contains('777'));

        await closeStorage();
        final root2 = await createTempRoot('backup_restore_');
        await initStorage(root: root2.path);
        await applyBackup(
          history: const <StorageBackupHistoryEntry>[],
          properties: backupProps,
        );
        final restoredStore = RecommendStore();
        final restored = await restoredStore.loadState();
        expect(restored.feedback[777]?.vote, TagFeedbackVote.like);
      },
    );

    test(
      'whole-folder scan populates shared recommend_tag_cache so wide discovery enrichment needs zero duplicate fetches',
      () async {
        final root = await createTempRoot('shared_cache_');
        await initStorage(root: root.path);
        host_config.host = 'https://www.wnacg.buzz';
        await sharedComicTagCache.clear();

        final folderSource = _FakeScopedFolderSource(
          scope: 'acct_shared_cache',
          folders: <FavoritesPartitionDto>[
            FavoritesPartitionDto(id: 1, name: 'Folder 1'),
          ],
          worksByFolder: <int, List<ComicSimple>>{
            1: <ComicSimple>[_comic(501), _comic(502)],
          },
        );
        final store = RecommendStore(
          scopeProvider: () => folderSource.verifiedFolderTagCheckpointScope,
        );
        final controller = TagRecommendController(
          store: store,
          localDataSource: _EmptyLocalSource(),
          folderSource: folderSource,
          tagCache: sharedComicTagCache,
          folderTagLoader: (workId) async => switch (workId) {
            501 => const <String>['Fantasy', 'Short'],
            502 => const <String>['SciFi', 'Color'],
            _ => const <String>[],
          },
          requestGovernor: RecommendRequestGovernor(
            minInterval: Duration.zero,
            sleep: (_) async {},
          ),
        );
        await controller.setEnabled(true);
        await controller.captureEntireOfficialFolder(
          folderId: 1,
          folderName: 'Folder 1',
          fetchMissingTags: true,
        );

        // Now run wide discovery enrichment for works 501 and 502 using the
        // same sharedComicTagCache — tagLoader must NOT be called at all!
        var networkCalls = 0;
        final profile = _profile(const <String, double>{
          'Fantasy': 1.0,
          'SciFi': 1.0,
        });

        final res = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: <DiscoveryPick>[
            DiscoveryPick(
              comic: _comic(501),
              matchedTags: const <String>['fantasy'],
              score: 1.0,
            ),
            DiscoveryPick(
              comic: _comic(502),
              matchedTags: const <String>['scifi'],
              score: 1.0,
            ),
          ],
          siteOrigin: normalizeComicTagCacheOrigin(
            await readProperty(
              'host',
            ).then((v) => v.isEmpty ? 'https://www.wnacg.buzz' : v),
          ),
          cache: sharedComicTagCache,
          tagLoader: (id) async {
            networkCalls++;
            return const <String>['ShouldNotFetch'];
          },
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
        );

        expect(networkCalls, 0);
        expect(res.cacheHits, 2);
        expect(res.resolvedTagsById[501], contains('Fantasy'));
        expect(res.resolvedTagsById[502], contains('SciFi'));
      },
    );
  });

  group('Central RecommendRequestGovernor & scan pacing', () {
    test(
      'executes requests strictly sequentially with >=300ms default pacing and enforces tap budget',
      () async {
        var virtualNow = DateTime.utc(2026, 12, 22, 12, 0, 0);
        final recordedDelays = <Duration>[];
        var active = 0;
        var maxConcurrent = 0;

        final governor = RecommendRequestGovernor(
          now: () => virtualNow,
          sleep: (d) async {
            recordedDelays.add(d);
            virtualNow = virtualNow.add(d);
          },
        );
        expect(
          governor.minInterval,
          greaterThanOrEqualTo(const Duration(milliseconds: 300)),
        );

        final budget = RecommendTapBudget(limit: 3);
        final results = await Future.wait<int>(<Future<int>>[
          for (var i = 1; i <= 3; i++)
            governor.run<int>(
              origin: 'https://www.wnacg.buzz',
              tapBudget: budget,
              action: () async {
                active++;
                if (active > maxConcurrent) maxConcurrent = active;
                await Future<void>.delayed(const Duration(milliseconds: 5));
                active--;
                return i;
              },
            ),
        ]);

        expect(results, equals(<int>[1, 2, 3]));
        expect(maxConcurrent, 1);
        expect(recordedDelays.length, 2);
        for (final d in recordedDelays) {
          expect(d, greaterThanOrEqualTo(const Duration(milliseconds: 300)));
        }

        // 4th request exceeds tap budget.
        await expectLater(
          governor.run<int>(
            origin: 'https://www.wnacg.buzz',
            tapBudget: budget,
            action: () async => 4,
          ),
          throwsA(isA<RecommendGovernorBudgetExhaustedException>()),
        );
      },
    );

    test(
      'shared origin-scoped circuit breaker trips on HTTP 429 and Retry-After',
      () async {
        var virtualNow = DateTime.utc(2026, 12, 22, 12, 0, 0);
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          now: () => virtualNow,
          sleep: (_) async {},
        );
        const originA = 'https://www.wnacg.buzz';
        const originB = 'https://www.wnacg.org';

        await expectLater(
          governor.run<void>(
            origin: originA,
            action: () async {
              throw const site.SiteHttpException(
                'HTTP 429 Too Many Requests',
                statusCode: 429,
                retryAfter: Duration(seconds: 75),
              );
            },
          ),
          throwsA(isA<site.SiteHttpException>()),
        );

        expect(governor.isCircuitOpen(originA), isTrue);
        expect(
          governor.remainingCooldown(originA),
          const Duration(seconds: 75),
        );
        expect(governor.isCircuitOpen(originB), isFalse);

        // Subsequent call on originA is rejected immediately without invoking action.
        var invokedA = false;
        await expectLater(
          governor.run<void>(
            origin: originA,
            action: () async {
              invokedA = true;
            },
          ),
          throwsA(isA<RecommendGovernorCircuitOpenException>()),
        );
        expect(invokedA, isFalse);

        // Origin B remains unaffected.
        var invokedB = false;
        await governor.run<void>(
          origin: originB,
          action: () async {
            invokedB = true;
          },
        );
        expect(invokedB, isTrue);

        // Still open before Retry-After elapses, closes right after.
        virtualNow = virtualNow.add(const Duration(seconds: 65));
        expect(governor.isCircuitOpen(originA), isTrue);
        virtualNow = virtualNow.add(const Duration(seconds: 11));
        expect(governor.isCircuitOpen(originA), isFalse);
      },
    );

    test(
      'WideDiscoverySession.runBudgetedScan defaults to 300ms pacing constant',
      () {
        expect(
          defaultWideQualityScanRequestDelay,
          greaterThanOrEqualTo(const Duration(milliseconds: 300)),
        );
      },
    );
  });
}
