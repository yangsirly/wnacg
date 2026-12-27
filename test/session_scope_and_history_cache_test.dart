import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/history.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/folder_analysis_task.dart';
import 'package:wnacg/lab/recommend/folder_tag_checkpoint.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';

const String _origin = 'https://scope-cache.example';
const MethodChannel _secureStorageChannel = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);

class _MockSecureStorage {
  final Map<String, String> values = <String, String>{};

  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments as Map;
    final key = args['key'] as String;
    switch (call.method) {
      case 'read':
        return values[key];
      case 'write':
        values[key] = args['value'] as String;
        return null;
      case 'delete':
        values.remove(key);
        return null;
      default:
        throw StateError('Unexpected secure storage method: ${call.method}');
    }
  }
}

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

FolderAnalysisTaskState _sampleTask(String taskId, {int folderId = 10}) {
  return FolderAnalysisTaskState(
    taskId: taskId,
    styleId: 'default',
    folderId: folderId,
    folderName: 'Folder $folderId',
    mode: FolderAnalysisScopeMode.wholeFolder,
    maxBooks: null,
    fetchMissingTags: true,
    startPage: 1,
    pagesDone: 1,
    maxPage: 5,
    stage: FolderAnalysisStage.fetchingTags,
    startedAtMs: 1700000000000,
    updatedAtMs: 1700000000000,
  );
}

String _userPageHtml(String username) =>
    '''
<html><body>
<div class="user_name">$username</div>
<a href="/users-users_fav.html">我的收藏</a>
<a href="/users-logout.html">退出</a>
</body></html>''';

ComicSimple _comic(int id) {
  return ComicSimple(
    id: id,
    cover: 'https://example.invalid/$id.jpg',
    title: 'Comic $id',
    favouriteId: 0,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('explicit session scopes and FolderAnalysisTaskStore.clearScope', () {
    late _MockSecureStorage secureStorage;
    late String activeUsername;
    late http.Client client;
    late account.AccountService service;
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('wnacg_scope_test_');
      await initStorage(root: tempRoot.path);
      secureStorage = _MockSecureStorage();
      activeUsername = 'AccountA';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            _secureStorageChannel,
            secureStorage.handle,
          );
      host_config.host = _origin;
      client = MockClient((request) async {
        return http.Response.bytes(
          utf8.encode(_userPageHtml(activeUsername)),
          200,
        );
      });
      service = account.AccountService(
        store: const account.SecureSessionStore(),
        client: client,
      );
      account.configureAccountServiceForTest(service);
    });

    tearDown(() async {
      account.removeSessionCheckpointInvalidator('folder_analysis_task');
      account.removeSessionCheckpointInvalidator('recommend_controller');
      account.removeSessionCheckpointInvalidator('discover_feed_rule_cache');
      account.removeSessionCheckpointInvalidator('test_scoped_recorder');
      account.removeSessionCheckpointInvalidator('test_legacy_zero_arg');
      account.removeSessionCheckpointInvalidator('test_throwing');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_secureStorageChannel, null);
      await closeStorage();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      'FolderAnalysisTaskStore.clearScope clears only the requested scope key regardless of ambient scope',
      () async {
        final kv = _MemoryKv();
        String? ambientScope = 'scope_a';
        final taskStore = FolderAnalysisTaskStore(
          kv: kv,
          scopeProvider: () => ambientScope,
        );

        // Save guest task.
        ambientScope = null;
        await taskStore.save(_sampleTask('guest_task'));
        // Save Account A task.
        ambientScope = 'scope_a';
        await taskStore.save(_sampleTask('task_a'));
        // Save Account B task.
        ambientScope = 'scope_b';
        await taskStore.save(_sampleTask('task_b'));

        // Ambient scope is currently Account B, yet clearScope('scope_a')
        // clears only Account A.
        await taskStore.clearScope('scope_a');

        expect(kv.values[folderAnalysisTaskStorageKeyForScope('scope_a')], '');
        expect(
          kv.values[folderAnalysisTaskStorageKeyForScope('scope_b')],
          isNotEmpty,
        );
        expect(
          kv.values[folderAnalysisTaskStorageKeyForScope(null)],
          isNotEmpty,
        );
      },
    );

    test(
      'logout clears only outgoing account task and preserves guest task; A->B switch preserves B task and rebinds controller',
      () async {
        registerFolderTagCheckpointAccountHooks();

        final transitions = <(String?, String?)>[];
        account.addScopedSessionCheckpointInvalidator((
          previousScope,
          nextScope,
        ) async {
          transitions.add((previousScope, nextScope));
        }, key: 'test_scoped_recorder');
        var legacyCalls = 0;
        account.addSessionCheckpointInvalidator(() async {
          legacyCalls++;
        }, key: 'test_legacy_zero_arg');
        account.addScopedSessionCheckpointInvalidator((
          previousScope,
          nextScope,
        ) async {
          throw StateError('disposable cleanup failure must not block');
        }, key: 'test_throwing');

        // Seed a guest folder analysis task while logged out.
        expect(account.activeAccountScope(), isNull);
        await folderAnalysisTaskStore.save(_sampleTask('guest_task'));
        expect(
          await readProperty(labFolderAnalysisTaskPropertyKey),
          isNotEmpty,
        );

        // 1. Login as Account A (guest -> scopeA).
        activeUsername = 'AccountA';
        await account.setCookies(host: _origin, cookie: 'sid=cookie_a');
        final scopeA = account.activeAccountScope();
        expect(scopeA, isNotNull);
        expect(transitions.last, (null, scopeA));
        expect(legacyCalls, 1);

        // Guest task stays intact after login.
        expect(
          await readProperty(labFolderAnalysisTaskPropertyKey),
          isNotEmpty,
        );

        // Save paused tasks for Account A and pre-seed a paused task for Account B.
        await folderAnalysisTaskStore.save(_sampleTask('task_a'));
        final keyA = folderAnalysisTaskStorageKeyForScope(scopeA);
        expect(await readProperty(keyA), isNotEmpty);

        // 2. Switch Account A -> Account B.
        activeUsername = 'AccountB';
        await account.setCookies(host: _origin, cookie: 'sid=cookie_b');
        final scopeB = account.activeAccountScope();
        expect(scopeB, isNotNull);
        expect(scopeB, isNot(scopeA));
        expect(transitions.last, (scopeA, scopeB));
        expect(legacyCalls, 2);

        // Save Account B task, then switch back to A and back to B to verify
        // switching into B never erases B's persisted task.
        await folderAnalysisTaskStore.save(_sampleTask('task_b'));
        final keyB = folderAnalysisTaskStorageKeyForScope(scopeB);
        expect(await readProperty(keyB), isNotEmpty);

        activeUsername = 'AccountA';
        await account.setCookies(host: _origin, cookie: 'sid=cookie_a2');
        expect(account.activeAccountScope(), scopeA);
        expect(transitions.last, (scopeB, scopeA));
        // Account B's saved task is still preserved on disk!
        expect(await readProperty(keyB), isNotEmpty);

        activeUsername = 'AccountB';
        await account.setCookies(host: _origin, cookie: 'sid=cookie_b2');
        expect(account.activeAccountScope(), scopeB);
        expect(transitions.last, (scopeA, scopeB));
        // Account B's saved task is STILL intact after switching into B!
        expect(await readProperty(keyB), isNotEmpty);
        final loadedB = await folderAnalysisTaskStore.load();
        expect(loadedB?.taskId, 'task_b');
        // Controller was reset and rebound cleanly to Account B (not leaking A).
        expect(labTagRecommendController.folderAnalysisTask, isNull);

        // 3. Logout from Account B (scopeB -> null).
        await account.clearSession(host: _origin);
        expect(account.activeAccountScope(), isNull);
        expect(transitions.last, (scopeB, null));
        expect(legacyCalls, 5);

        // Outgoing Account B's task key is cleared on logout.
        expect(await readProperty(keyB), isEmpty);
        // Guest task key is untouched!
        expect(
          await readProperty(labFolderAnalysisTaskPropertyKey),
          isNotEmpty,
        );
        final guestTask = await folderAnalysisTaskStore.load();
        expect(guestTask?.taskId, 'guest_task');
      },
    );
  });

  group('history clear preserves warm recommend_tag_cache and unpins rows', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('wnacg_history_cache_');
      await initStorage(root: tempRoot.path);
      await sharedComicTagCache.clear();
    });

    tearDown(() async {
      await sharedComicTagCache.clear();
      await closeStorage();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      'clearHistory deletes view_log and reader positions while keeping recommend_tag_cache warm and unpinned for LRU/TTL',
      () async {
        const origin = 'https://cache-origin.example';
        final oldTs = DateTime.utc(2026, 1, 1).millisecondsSinceEpoch;
        final newTs = DateTime.utc(2026, 6, 1).millisecondsSinceEpoch;

        await saveViewInfo(_comic(101));
        await updateViewLog(101, 4);
        await writeProperty('reader_position52:101:0', '4');
        await saveViewInfo(_comic(102));
        await updateViewLog(102, 7);
        await writeProperty('reader_position52:102:0', '7');

        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            RecommendTagCacheRow(
              origin: origin,
              workId: 101,
              tagsJson: jsonEncode(<String>['alpha']),
              fetchedAt: oldTs,
              lastAccessAt: oldTs,
              byteSize: 32,
              pageCount: 24,
            ),
            RecommendTagCacheRow(
              origin: origin,
              workId: 102,
              tagsJson: jsonEncode(<String>['beta']),
              fetchedAt: oldTs,
              lastAccessAt: oldTs,
              byteSize: 32,
              pageCount: 30,
            ),
          ],
          maxEntries: 100,
          maxBytes: 1024 * 1024,
        );

        await clearHistory();

        // History and reader positions are deleted.
        expect(await hasViewLog(101), isFalse);
        expect(await hasViewLog(102), isFalse);
        expect(await readProperty('reader_position52:101:0'), isEmpty);
        expect(await readProperty('reader_position52:102:0'), isEmpty);

        // Warm tag cache rows remain readable for favorites/downloads/recommendations.
        final warmList = await readRecommendTagCacheRowsByOriginAndWorkIds(
          origin,
          const <int>[101, 102],
        );
        final warmRows = <int, RecommendTagCacheRow>{
          for (final row in warmList) row.workId: row,
        };
        expect(warmRows.keys, containsAll(<int>[101, 102]));
        expect(jsonDecode(warmRows[101]!.tagsJson), <String>['alpha']);
        expect(jsonDecode(warmRows[102]!.tagsJson), <String>['beta']);

        // Because 101 and 102 are no longer pinned in view_log, TTL expiration
        // evicts them while keeping a newly pinned work 103.
        await saveViewInfo(_comic(103));
        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            RecommendTagCacheRow(
              origin: origin,
              workId: 103,
              tagsJson: jsonEncode(<String>['gamma']),
              fetchedAt: oldTs,
              lastAccessAt: oldTs,
              byteSize: 32,
              pageCount: 18,
            ),
          ],
          maxEntries: 100,
          maxBytes: 1024 * 1024,
        );
        final deleted = await deleteExpiredRecommendTagCacheRows(
          nonEmptyCutoffMs: newTs,
          emptyCutoffMs: newTs,
        );
        expect(deleted, 2);

        final afterTtl = await readRecommendTagCacheRowsByOriginAndWorkIds(
          origin,
          const <int>[101, 102, 103],
        );
        expect(afterTtl.map((row) => row.workId).toList(), <int>[103]);
      },
    );

    test(
      'clearHistoryById deletes only that comic view_log and unpins only that comic for LRU eviction',
      () async {
        const origin = 'https://cache-origin.example';
        final ts1 = DateTime.utc(2026, 2, 1).millisecondsSinceEpoch;
        final ts2 = DateTime.utc(2026, 2, 2).millisecondsSinceEpoch;
        final ts3 = DateTime.utc(2026, 2, 3).millisecondsSinceEpoch;

        await saveViewInfo(_comic(201));
        await updateViewLog(201, 2);
        await writeProperty('reader_position52:201:0', '2');
        await saveViewInfo(_comic(202));
        await updateViewLog(202, 5);
        await writeProperty('reader_position52:202:0', '5');

        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            RecommendTagCacheRow(
              origin: origin,
              workId: 201,
              tagsJson: jsonEncode(<String>['tag_201']),
              fetchedAt: ts1,
              lastAccessAt: ts1,
              byteSize: 32,
              pageCount: 12,
            ),
            RecommendTagCacheRow(
              origin: origin,
              workId: 202,
              tagsJson: jsonEncode(<String>['tag_202']),
              fetchedAt: ts2,
              lastAccessAt: ts2,
              byteSize: 32,
              pageCount: 16,
            ),
          ],
          maxEntries: 100,
          maxBytes: 1024 * 1024,
        );

        await clearHistoryById(201);

        // Only 201 is removed from view_log and reader positions.
        expect(await hasViewLog(201), isFalse);
        expect(await hasViewLog(202), isTrue);
        expect(await readProperty('reader_position52:201:0'), isEmpty);
        expect(await readProperty('reader_position52:202:0'), '5');

        // Both 201 and 202 remain warm in recommend_tag_cache immediately after clearHistoryById.
        final warmList = await readRecommendTagCacheRowsByOriginAndWorkIds(
          origin,
          const <int>[201, 202],
        );
        final warm = <int, RecommendTagCacheRow>{
          for (final row in warmList) row.workId: row,
        };
        expect(warm.keys, containsAll(<int>[201, 202]));
        expect(jsonDecode(warm[201]!.tagsJson), <String>['tag_201']);

        // Under partitioned eviction budgets, pinned works do not starve
        // unpinned 201; unpinned LRU pressure (maxEntries: 1 with a newer
        // unpinned work 204) evicts unpinned 201 while keeping pinned 202/203
        // and newer unpinned 204.
        await saveViewInfo(_comic(203));
        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            RecommendTagCacheRow(
              origin: origin,
              workId: 203,
              tagsJson: jsonEncode(<String>['tag_203']),
              fetchedAt: ts3,
              lastAccessAt: ts3,
              byteSize: 32,
              pageCount: 20,
            ),
            RecommendTagCacheRow(
              origin: origin,
              workId: 204,
              tagsJson: jsonEncode(<String>['tag_204']),
              fetchedAt: ts3 + 1000,
              lastAccessAt: ts3 + 1000,
              byteSize: 32,
              pageCount: 22,
            ),
          ],
          maxEntries: 1,
          maxBytes: 1024 * 1024,
          forcePrune: true,
        );

        final afterLru = await readRecommendTagCacheRowsByOriginAndWorkIds(
          origin,
          const <int>[201, 202, 203, 204],
        );
        final remainingIds = afterLru.map((row) => row.workId).toSet();
        expect(remainingIds, isNot(contains(201)));
        expect(remainingIds, containsAll(<int>[202, 203, 204]));
      },
    );
  });
}
