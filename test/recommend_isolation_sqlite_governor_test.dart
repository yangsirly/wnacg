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
        final stateA = (await store.inspectState()).state;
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
        final stateB = (await store.inspectState()).state;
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
        final reloadedA = (await store.inspectState()).state;
        expect(reloadedA.feedback.keys, contains(202));
        expect(reloadedA.feedback.keys, isNot(contains(101)));
        expect(reloadedA.feedback.keys, isNot(contains(303)));

        currentScope = null;
        final reloadedGuest = (await store.inspectState()).state;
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
        await cache.putMetadataBatch(origin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          20: (tags: <String>['TagB'], pageCount: null, favoriteCount: null),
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
        await cacheAfterTopCorrupt.putMetadataBatch(origin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          30: (tags: <String>['TagC'], pageCount: null, favoriteCount: null),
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
        final reloaded = (await store.inspectState()).state;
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
        final restored = (await restoredStore.inspectState()).state;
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

    test(
      'targeted ComicTagCache lookups, passive writes, backfill, and removeWork avoid full-table hydration on 4,000 rows',
      () async {
        final root = await createTempRoot('targeted_4k_');
        await initStorage(root: root.path);
        const originA = 'https://www.wnacg.buzz';
        const originB = 'https://mirror.example.test';
        const nowMs = 1700000000000;

        final seedRows = <RecommendTagCacheRow>[
          for (var i = 1; i <= 3900; i++)
            RecommendTagCacheRow(
              origin: originA,
              workId: i,
              tagsJson: jsonEncode(<String>['Tag$i', 'Common']),
              pageCount: i.isEven ? 24 : null,
              favoriteCount: i % 10,
              fetchedAt: nowMs - 1000 + i,
              lastAccessAt: nowMs - 1000 + i,
              byteSize: 120,
            ),
          for (var i = 3901; i <= 4000; i++)
            RecommendTagCacheRow(
              origin: originB,
              workId: i,
              tagsJson: jsonEncode(<String>['Other$i']),
              pageCount: 16,
              favoriteCount: 3,
              fetchedAt: nowMs - 1000 + i,
              lastAccessAt: nowMs - 1000 + i,
              byteSize: 120,
            ),
        ];
        await upsertRecommendTagCacheRows(
          seedRows,
          maxEntries: maxUnifiedComicTagCacheEntries,
          maxBytes: maxComicTagCacheBytes,
        );

        final coldCache = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        final targetIds = <int>[for (var i = 100; i < 120; i++) i];
        final hits = await coldCache.lookupEntryBatchAsync(
          originA,
          targetIds,
          nowMs: nowMs + 5000,
        );
        expect(hits.length, 20);
        expect(coldCache.length, 20);
        expect(hits[100]?.tags, equals(const <String>['Tag100', 'Common']));
        expect(hits[100]?.pageCount, 24);
        expect(hits[100]?.favoriteCount, 0);
        expect(hits[101]?.pageCount, isNull);

        // Passive putMetadataBatch on a non-hot work preserves existing
        // pageCount/favoriteCount without hydrating all 4,000 rows.
        final writerCache = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        await writerCache.putMetadataBatch(originA, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          200: (
            tags: <String>['UpdatedTag'],
            pageCount: null,
            favoriteCount: null,
          ),
        }, nowMs: nowMs + 6000);
        expect(writerCache.length, 1);
        final updated200 = await coldCache.lookupEntryAsync(
          originA,
          200,
          nowMs: nowMs + 7000,
        );
        expect(updated200?.tags, equals(const <String>['UpdatedTag']));
        expect(updated200?.pageCount, 24);
        expect(updated200?.favoriteCount, 0);

        // Passive backfillPageCount on a non-hot work lacking pageCount preserves
        // existing tags and favoriteCount without hydrating all 4,000 rows.
        final backfillCache = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        await backfillCache.backfillPageCount(
          originA,
          201,
          36,
          nowMs: nowMs + 8000,
        );
        expect(backfillCache.length, 1);
        final backfilled201 = await coldCache.lookupEntryAsync(
          originA,
          201,
          nowMs: nowMs + 9000,
        );
        expect(backfilled201?.tags, equals(const <String>['Tag201', 'Common']));
        expect(backfilled201?.pageCount, 36);
        expect(backfilled201?.favoriteCount, 1);

        // removeWork deletes across all origins without hydrating all 4,000 rows.
        final removerCache = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        await removerCache.removeWork(50);
        expect(removerCache.length, 0);
        expect(
          await coldCache.lookupEntryAsync(originA, 50, nowMs: nowMs + 9000),
          isNull,
        );
        expect(
          await coldCache.lookupEntryAsync(originB, 50, nowMs: nowMs + 9000),
          isNull,
        );
      },
    );

    test(
      'bounded LRU eviction enforces 4,000-entry and 4 MiB byte caps and work_id delete uses idx_recommend_tag_cache_work_id',
      () async {
        final root = await createTempRoot('evict_index_');
        await initStorage(root: root.path);
        const origin = 'https://www.wnacg.buzz';
        const baseTs = 1700000000000;

        // Verify EXPLAIN QUERY PLAN for DELETE WHERE work_id = ? uses the work_id index.
        final planRows = await db.rawQuery(
          'EXPLAIN QUERY PLAN DELETE FROM $recommendTagCacheTable WHERE work_id = ?',
          const <Object?>[12345],
        );
        final planText = planRows
            .map((r) => r.values.map((v) => '$v').join(' '))
            .join('\n')
            .toUpperCase();
        expect(planText, contains('IDX_RECOMMEND_TAG_CACHE_WORK_ID'));
        expect(
          planText,
          isNot(contains('SCAN $recommendTagCacheTable'.toUpperCase())),
        );

        // Drop the index and reopen existing v2 DB to confirm idempotent recreation on open.
        await db.execute('DROP INDEX idx_recommend_tag_cache_work_id');
        await closeStorage();
        await initStorage(root: root.path);
        final planAfterReopen = (await db.rawQuery(
          'EXPLAIN QUERY PLAN DELETE FROM $recommendTagCacheTable WHERE work_id = ?',
          const <Object?>[12345],
        )).map((r) => r.values.map((v) => '$v').join(' ')).join('\n').toUpperCase();
        expect(planAfterReopen, contains('IDX_RECOMMEND_TAG_CACHE_WORK_ID'));

        // Seed 4,000 rows and upsert 100 newer rows at capacity.
        final initialRows = <RecommendTagCacheRow>[
          for (var i = 1; i <= 4000; i++)
            RecommendTagCacheRow(
              origin: origin,
              workId: i,
              tagsJson: jsonEncode(<String>['Tag$i']),
              fetchedAt: baseTs + i,
              lastAccessAt: baseTs + i,
              byteSize: 120,
            ),
        ];
        await upsertRecommendTagCacheRows(
          initialRows,
          maxEntries: maxUnifiedComicTagCacheEntries,
          maxBytes: maxComicTagCacheBytes,
        );

        final overflowRows = <RecommendTagCacheRow>[
          for (var i = 4001; i <= 4100; i++)
            RecommendTagCacheRow(
              origin: origin,
              workId: i,
              tagsJson: jsonEncode(<String>['Tag$i']),
              fetchedAt: baseTs + i,
              lastAccessAt: baseTs + i,
              byteSize: 120,
            ),
        ];
        await upsertRecommendTagCacheRows(
          overflowRows,
          maxEntries: maxUnifiedComicTagCacheEntries,
          maxBytes: maxComicTagCacheBytes,
        );

        final countRows = await db.rawQuery(
          'SELECT COUNT(*) AS cnt, MIN(work_id) AS min_id, MAX(work_id) AS max_id '
          'FROM $recommendTagCacheTable',
        );
        expect(countRows.first['cnt'], 4000);
        expect(countRows.first['min_id'], 101);
        expect(countRows.first['max_id'], 4100);

        // Also verify byte-cap bounded eviction when totalBytes exceeds maxBytes.
        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            RecommendTagCacheRow(
              origin: origin,
              workId: 4101,
              tagsJson: jsonEncode(<String>['Huge']),
              fetchedAt: baseTs + 4101,
              lastAccessAt: baseTs + 4101,
              byteSize: 200000,
            ),
          ],
          maxEntries: maxUnifiedComicTagCacheEntries,
          maxBytes: 250000,
        );
        final byteSummary = await db.rawQuery(
          'SELECT COUNT(*) AS cnt, COALESCE(SUM(byte_size), 0) AS total_bytes '
          'FROM $recommendTagCacheTable',
        );
        expect(
          (byteSummary.first['total_bytes'] as int),
          lessThanOrEqualTo(250000),
        );
        expect(
          await readRecommendTagCacheRowsByOriginAndWorkIds(origin, const <int>[
            4101,
          ]),
          hasLength(1),
        );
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
          throwsA(
            isA<RecommendGovernorCircuitOpenException>()
                .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
                .having(
                  (e) => e.retryAfter,
                  'retryAfter',
                  const Duration(seconds: 75),
                )
                .having((e) => e.cause, 'cause', isA<site.SiteHttpException>()),
          ),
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

  group('SQLite history overlay, tag cache TTL, and folder snapshot hygiene', () {
    test(
      'preserves includeImplicitHistory on both default and named styles across SQLite feedback overlay cold loads',
      () async {
        final root = await createTempRoot('implicit_overlay_');
        await initStorage(root: root.path);

        final store = RecommendStore();
        await store.setEnabled(true);
        // Flip default style from true -> false.
        await store.setIncludeImplicitHistory(false);
        await store.setFeedback(
          workId: 101,
          vote: TagFeedbackVote.like,
          tags: const <String>['TagA'],
        );

        // Create named style and flip from false -> true.
        final created = await store.createStyle('Custom Style');
        final namedStyleId = created.activeStyleId;
        await store.setIncludeImplicitHistory(true);
        await store.setFeedback(
          workId: 202,
          vote: TagFeedbackVote.like,
          tags: const <String>['TagB'],
        );

        // Cold load from a fresh RecommendStore instance (triggers SQLite overlay).
        final reloadedStore = RecommendStore();
        final reloadedNamed = (await reloadedStore.inspectState()).state;
        expect(reloadedNamed.activeStyleId, namedStyleId);
        expect(reloadedNamed.includeImplicitHistory, isTrue);
        expect(
          reloadedNamed
              .otherStyles[recommendDefaultStyleId]
              ?.includeImplicitHistory,
          isFalse,
        );

        // Switch back to default style and reload again.
        await reloadedStore.switchStyle(recommendDefaultStyleId);
        final reloadedDefault = (await RecommendStore().inspectState()).state;
        expect(reloadedDefault.activeStyleId, recommendDefaultStyleId);
        expect(reloadedDefault.includeImplicitHistory, isFalse);
        expect(
          reloadedDefault.otherStyles[namedStyleId]?.includeImplicitHistory,
          isTrue,
        );
      },
    );

    test(
      'deleteExpiredRecommendTagCacheRows expires empty rows at 24h while retaining page-count-only rows until 14d',
      () async {
        final root = await createTempRoot('tag_cache_ttl_');
        await initStorage(root: root.path);

        final nowMs = DateTime.utc(2026, 12, 23, 12).millisecondsSinceEpoch;
        final emptyCutoffMs = nowMs - const Duration(hours: 24).inMilliseconds;
        final nonEmptyCutoffMs =
            nowMs - const Duration(days: 14).inMilliseconds;
        final twoDaysAgoMs = nowMs - const Duration(days: 2).inMilliseconds;
        final fifteenDaysAgoMs =
            nowMs - const Duration(days: 15).inMilliseconds;

        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            // 1: empty tags, null page_count, 2d old -> MUST expire at 24h
            RecommendTagCacheRow(
              origin: 'https://www.wnacg.buzz',
              workId: 1,
              tagsJson: '[]',
              fetchedAt: twoDaysAgoMs,
              lastAccessAt: twoDaysAgoMs,
              byteSize: 16,
            ),
            // 2: empty tags, page_count == 0, 2d old -> MUST expire at 24h
            RecommendTagCacheRow(
              origin: 'https://www.wnacg.buzz',
              workId: 2,
              tagsJson: '[]',
              fetchedAt: twoDaysAgoMs,
              lastAccessAt: twoDaysAgoMs,
              byteSize: 16,
              pageCount: 0,
            ),
            // 3: empty tags, page_count == 28, 2d old -> MUST survive past 24h
            RecommendTagCacheRow(
              origin: 'https://www.wnacg.buzz',
              workId: 3,
              tagsJson: '[]',
              fetchedAt: twoDaysAgoMs,
              lastAccessAt: twoDaysAgoMs,
              byteSize: 16,
              pageCount: 28,
            ),
            // 4: empty tags, page_count == 32, 15d old -> MUST expire at 14d
            RecommendTagCacheRow(
              origin: 'https://www.wnacg.buzz',
              workId: 4,
              tagsJson: '[]',
              fetchedAt: fifteenDaysAgoMs,
              lastAccessAt: fifteenDaysAgoMs,
              byteSize: 16,
              pageCount: 32,
            ),
            // 5: non-empty tags, 2d old -> MUST survive
            RecommendTagCacheRow(
              origin: 'https://www.wnacg.buzz',
              workId: 5,
              tagsJson: '["TagKeep"]',
              fetchedAt: twoDaysAgoMs,
              lastAccessAt: twoDaysAgoMs,
              byteSize: 32,
            ),
          ],
          maxEntries: 100,
          maxBytes: 100000,
        );

        final deleted = await deleteExpiredRecommendTagCacheRows(
          nonEmptyCutoffMs: nonEmptyCutoffMs,
          emptyCutoffMs: emptyCutoffMs,
        );
        expect(deleted, 3);
        final remaining = await readAllRecommendTagCacheRows();
        expect(remaining.map((r) => r.workId).toSet(), equals(<int>{3, 5}));
      },
    );

    test(
      'saveFolderSnapshot persists complete snapshot in properties without writing duplicate rows to recommend_folder_snapshots',
      () async {
        final root = await createTempRoot('folder_snapshot_no_dup_');
        await initStorage(root: root.path);

        final store = RecommendStore();
        await store.setEnabled(true);
        await store.saveFolderSnapshot(
          RecommendFolderSnapshot(
            folderId: 7,
            folderName: 'Favorites',
            taggedWorkIds: const <int>[10, 20],
            untaggedWorkIds: const <int>[30],
            missingTagCount: 1,
            fetchedPages: 1,
            maxPage: 1,
            capturedAtMs: 1000,
          ),
        );

        final rows = await db.query(recommendFolderSnapshotsTable);
        expect(rows, isEmpty);

        final reloaded = (await RecommendStore().inspectState()).state;
        expect(reloaded.folderSnapshot?.folderId, 7);
        expect(reloaded.folderSnapshot?.taggedWorkIds, <int>[10, 20]);
        expect(reloaded.folderSnapshot?.untaggedWorkIds, <int>[30]);
      },
    );
  });
}
