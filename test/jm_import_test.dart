// Focused mock & widget flow tests for the Android-only jmcomic-next import
// bridge (`lib/lab/recommend/jm_import.dart`) and RecommendScreen integration
// (`lib/lab/recommend/recommend_screen.dart`).
//
// Covers:
// - Unit: platform guard, channel protocol (name/method/null args), success
//   with negative-wins, cancel (null), malformed payloads, every native
//   PlatformException code mapping (without echoing native message/details),
//   and MissingPluginException.
// - Widget flows: visibility/disabled guard, mocked successful native payload
//   -> safe preview -> cancel before confirmation, apply merge & replace
//   (negative-wins, preserves feedback/folder/history, zero automatic network),
//   native cancel/error/malformed/disabled-mid-flight handling, and preserved
//   paste-text import alongside the JM entry.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/lab/recommend/jm_import.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

import 'support/reveal_recommend_action.dart';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}

class _MemoryRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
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

class _SpyOfficialFolderSource implements OfficialFolderSource {
  int listCalls = 0;
  final List<(int, int)> fetchCalls = <(int, int)>[];

  @override
  bool get isLoggedIn => true;

  @override
  String get sessionScopeKey => 'https://example.invalid|success|test';

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async {
    listCalls++;
    throw StateError('Unexpected automatic folder list network call');
  }

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async {
    fetchCalls.add((folderId, page));
    throw StateError('Unexpected automatic folder page network call');
  }
}

ShelfItem _makeShelfItem({
  required int id,
  required String title,
  required List<String> tags,
  int? viewedAt,
  int lastPage = 0,
}) {
  final history = viewedAt != null
      ? ShelfHistoryRecord(
          comicId: id,
          title: title,
          cover: '',
          lastPage: lastPage,
          viewedAt: viewedAt,
        )
      : null;
  final download = ShelfDownloadRecord(
    id: id,
    host: 'https://example.invalid',
    cover: '',
    title: title,
    status: downloads.downloadStatusSuccess,
    coverDownload: false,
    fetchedInfo: true,
    fetchPage: true,
    pageCount: 20,
    pageDown: 20,
    deleting: false,
    coverPath: '',
    tags: tags,
  );
  final cls = classifyShelfSignals(history: history, download: download);
  return ShelfItem(
    comicId: id,
    title: title,
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: history,
    download: download,
    marker: ShelfMarker.empty,
    readingState: cls.readingState,
    downloadState: cls.downloadState,
    classificationBasis: cls.basis,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<MethodCall> calls;
  HttpOverrides? previousHttpOverrides;

  void install(Future<Object?>? Function(MethodCall call) h) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel(jmPreferencesChannelName),
      h,
    );
  }

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
    calls = <MethodCall>[];
    install((call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    HttpOverrides.global = previousHttpOverrides;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel(jmPreferencesChannelName),
      null,
    );
  });

  JmPreferenceImporter androidImporter() =>
      JmPreferenceImporter(isAndroid: () => true);

  JmPreferenceImporter nonAndroidImporter() =>
      JmPreferenceImporter(isAndroid: () => false);

  group('jm preference import (Android only)', () {
    test('non-Android platforms reject with unsupported message', () async {
      final importer = nonAndroidImporter();
      expect(importer.isAvailable, isFalse);
      await expectLater(
        importer.pickPreferences(),
        throwsA(
          isA<JmPreferenceImportException>().having(
            (e) => e.userMessage,
            'userMessage',
            '当前设备不支持从 jmcomic-next 导入',
          ),
        ),
      );
      expect(calls, isEmpty);
    });

    test('success returns validated tags and invokes channel once', () async {
      install((call) async {
        calls.add(call);
        return <String, Object>{
          'orderedTags': <String>['大小姐', '纯爱'],
          'excludedTags': <String>['NTR'],
        };
      });
      final importer = androidImporter();
      expect(importer.isAvailable, isTrue);
      final result = await importer.pickPreferences();
      expect(result, isNotNull);
      expect(result!.orderedTags, <String>['大小姐', '纯爱']);
      expect(result.excludedTags, <String>['NTR']);
      expect(calls, hasLength(1));
      expect(calls.single.method, jmPreferencesPickMethod);
      expect(calls.single.arguments, isNull);
    });

    test('success applies negative-wins via tag_import validation', () async {
      install((call) async {
        calls.add(call);
        return <String, Object?>{
          'orderedTags': <String>['纯爱', ' 纯爱 ', 'NTR'],
          'excludedTags': <String>['NTR'],
        };
      });
      final result = await androidImporter().pickPreferences();
      expect(result, isNotNull);
      // 'NTR' excluded wins over ordered; duplicate '纯爱' deduped (trim).
      expect(result!.orderedTags, <String>['纯爱']);
      expect(result.excludedTags, <String>['NTR']);
    });

    test('cancel (native returns null) resolves to null', () async {
      final result = await androidImporter().pickPreferences();
      expect(result, isNull);
      expect(calls, hasLength(1));
    });

    test('missing keys are treated as empty lists', () async {
      install((call) async => <String, Object>{});
      final result = await androidImporter().pickPreferences();
      expect(result, isNotNull);
      expect(result!.orderedTags, isEmpty);
      expect(result.excludedTags, isEmpty);
    });

    for (final key in <String>['orderedTags', 'excludedTags']) {
      test('only $key present defaults the other list to empty', () async {
        install((call) async => <String, Object>{key: <String>['纯爱']});
        final result = await androidImporter().pickPreferences();
        expect(result, isNotNull);
        expect(result!.orderedTags,
            key == 'orderedTags' ? <String>['纯爱'] : <String>[]);
        expect(result.excludedTags,
            key == 'excludedTags' ? <String>['纯爱'] : <String>[]);
      });
    }

    test('explicit empty lists are accepted', () async {
      install((call) async => <String, Object>{
            'orderedTags': <String>[],
            'excludedTags': <String>[],
          });
      final result = await androidImporter().pickPreferences();
      expect(result, isNotNull);
      expect(result!.orderedTags, isEmpty);
      expect(result.excludedTags, isEmpty);
    });

    group('malformed native payloads', () {
      for (final payload in <Map<String, Object?>>[
        {'orderedTags': null, 'excludedTags': <String>['纯爱']},
        {'orderedTags': <String>['纯爱'], 'excludedTags': null},
        {'orderedTags': null, 'excludedTags': null},
      ]) {
        test('explicit null lists are rejected: $payload', () async {
          install((call) async => payload);
          await expectLater(
            androidImporter().pickPreferences(),
            throwsA(
              isA<JmPreferenceImportException>().having(
                (e) => e.userMessage,
                'userMessage',
                '导入内容格式不正确，无法导入',
              ),
            ),
          );
        });
      }

      test('non-map result is rejected', () async {
        install((call) async => <String>['oops']);
        await expectLater(
          androidImporter().pickPreferences(),
          throwsA(isA<JmPreferenceImportException>()),
        );
      });

      test('unknown key is rejected without echoing secret value', () async {
        install((call) async => <String, Object>{
              'orderedTags': <String>['a'],
              'salt': 'SECRET_SALT_LEAK_CHECK',
            });
        await expectLater(
          androidImporter().pickPreferences(),
          throwsA(
            isA<JmPreferenceImportException>().having(
              (e) => e.userMessage,
              'userMessage',
              allOf(
                equals('导入内容格式不正确，无法导入'),
                isNot(contains('SECRET_SALT_LEAK_CHECK')),
              ),
            ),
          ),
        );
      });

      test('non-list field value is rejected', () async {
        install((call) async => <String, Object>{'orderedTags': 'a,b'});
        await expectLater(
          androidImporter().pickPreferences(),
          throwsA(isA<JmPreferenceImportException>()),
        );
      });

      test('non-string list element is rejected', () async {
        install((call) async => <String, Object>{
              'orderedTags': <Object>['a', 3],
            });
        await expectLater(
          androidImporter().pickPreferences(),
          throwsA(isA<JmPreferenceImportException>()),
        );
      });

      test('oversized / invalid tag content is rejected by tag_import',
          () async {
        install((call) async => <String, Object>{
              'orderedTags': <String>['https://example.com/tag'],
            });
        await expectLater(
          androidImporter().pickPreferences(),
          throwsA(
            isA<JmPreferenceImportException>().having(
              (e) => e.userMessage,
              'userMessage',
              '标签不能是链接地址',
            ),
          ),
        );
      });

      test('over-count tags exceed parser bound and are rejected', () async {
        install((call) async => <String, Object>{
              'orderedTags':
                  List<String>.generate(501, (i) => '标签$i').toList(),
            });
        await expectLater(
          androidImporter().pickPreferences(),
          throwsA(
            isA<JmPreferenceImportException>().having(
              (e) => e.userMessage,
              'userMessage',
              '标签数量超过限制',
            ),
          ),
        );
      });
    });

    group('PlatformException code mapping', () {
      const cases = <String, String>{
        'busy': '导入正在进行中，请稍后再试',
        'invalid': '导入内容格式不正确，无法导入',
        'unsupported': '暂不支持该备份版本或当前设备无法打开文件选择器',
        'too_large': '导入内容过大，请精简后再试',
        'auth_failed': '密码错误或文件校验失败，请重试',
        'empty': '备份中未找到可导入的标签偏好',
        'io': '读取文件失败，请重试',
      };

      for (final entry in cases.entries) {
        test('code ${entry.key} maps to fixed friendly message without echo',
            () async {
          install(
            (call) async => throw PlatformException(
              code: entry.key,
              message: 'NATIVE_SECRET_MSG_${entry.key}',
              details: 'NATIVE_SECRET_DETAILS',
            ),
          );
          await expectLater(
            androidImporter().pickPreferences(),
            throwsA(
              isA<JmPreferenceImportException>().having(
                (e) => e.userMessage,
                'userMessage',
                allOf(
                  equals(entry.value),
                  isNot(contains('NATIVE_SECRET')),
                ),
              ),
            ),
          );
        });
      }

      test('unknown code maps to generic message without echo', () async {
        install(
          (call) async => throw PlatformException(
            code: 'weird',
            message: 'RAW_ERROR_SECRET',
          ),
        );
        await expectLater(
          androidImporter().pickPreferences(),
          throwsA(
            isA<JmPreferenceImportException>().having(
              (e) => e.userMessage,
              'userMessage',
              allOf(
                equals('导入失败，请重试'),
                isNot(contains('RAW_ERROR_SECRET')),
              ),
            ),
          ),
        );
      });

      test('MissingPluginException maps to generic message', () async {
        install(
          (call) async => throw MissingPluginException('missing_channel'),
        );
        await expectLater(
          androidImporter().pickPreferences(),
          throwsA(
            isA<JmPreferenceImportException>().having(
              (e) => e.userMessage,
              'userMessage',
              '导入失败，请重试',
            ),
          ),
        );
      });
    });
  });

  group('RecommendScreen jmcomic-next widget flows', () {
    Future<
        ({
          _MemoryRecommendKv kv,
          _SpyLocalDataSource localSource,
          _SpyOfficialFolderSource folderSource,
          RecommendStore store,
          TagRecommendController controller,
          RecommendLocalDataset dataset,
        })> buildHarness({
      bool enabled = true,
      bool seedExistingState = false,
    }) async {
      final kv = _MemoryRecommendKv();
      final dataset = buildRecommendLocalDataset(<ShelfItem>[
        _makeShelfItem(
          id: 101,
          title: '历史纯爱本',
          tags: const <String>['纯爱'],
          viewedAt: 1700000100000,
          lastPage: 12,
        ),
        _makeShelfItem(
          id: 102,
          title: '奇幻本',
          tags: const <String>['奇幻'],
        ),
        _makeShelfItem(
          id: 103,
          title: '含待排除标签本',
          tags: const <String>['奇幻', '待排除'],
        ),
        _makeShelfItem(
          id: 104,
          title: '含旧排除标签本',
          tags: const <String>['奇幻', '已有排除'],
        ),
        _makeShelfItem(
          id: 105,
          title: '机甲本',
          tags: const <String>['机甲'],
        ),
        _makeShelfItem(
          id: 106,
          title: '含重口本',
          tags: const <String>['机甲', '重口'],
        ),
      ]);
      final localSource = _SpyLocalDataSource(dataset);
      final folderSource = _SpyOfficialFolderSource();
      final store = RecommendStore(kv: kv, nowMs: () => 1700000500000);
      final controller = TagRecommendController(
        store: store,
        localDataSource: localSource,
        folderSource: folderSource,
        now: () => DateTime.fromMillisecondsSinceEpoch(1700000500000),
      );
      if (enabled) {
        await controller.setEnabled(true);
      }
      if (seedExistingState) {
        await controller.setFeedback(
          workId: 101,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        await store.saveFolderSnapshot(
          const RecommendFolderSnapshot(
            folderId: 42,
            folderName: '收藏目录',
            taggedWorkIds: <int>[101],
            missingTagCount: 1,
            fetchedPages: 1,
            maxPage: 2,
            capturedAtMs: 1700000400000,
          ),
        );
        await controller.loadView(forceReloadStore: true);
        await controller.applyImportedTags(
          orderedTags: const <String>['纯爱', '待排除'],
          excludedTags: const <String>['已有排除'],
        );
      }
      return (
        kv: kv,
        localSource: localSource,
        folderSource: folderSource,
        store: store,
        controller: controller,
        dataset: dataset,
      );
    }

    testWidgets(
      'hides JM entry when disabled or non-Android; shows alongside paste import when enabled on Android',
      (tester) async {
        // 1. Android + disabled (default OFF): hidden, zero local/channel/network calls.
        final offHarness = await buildHarness(enabled: false);
        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(
              controllerForTest: offHarness.controller,
              jmImporterForTest: androidImporter(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(recommendOptInCardKey), findsOneWidget);
        expect(find.byKey(recommendJmImportButtonKey), findsNothing);
        expect(offHarness.localSource.loadCalls, 0);
        expect(calls, isEmpty);
        expect(offHarness.folderSource.listCalls, 0);

        // 2. Non-Android + enabled: JM entry hidden, paste import preserved.
        final nonAndroidHarness = await buildHarness(enabled: true);
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            theme: lightTheme,
            home: RecommendScreen(
              controllerForTest: nonAndroidHarness.controller,
              jmImporterForTest: nonAndroidImporter(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        // Reveal the lazily built action section before checking both entries.
        await revealRecommendAction(
          tester,
          find.byKey(recommendPasteImportButtonKey),
        );
        expect(find.byKey(recommendPasteImportButtonKey), findsOneWidget);
        expect(find.byKey(recommendJmImportButtonKey), findsNothing);

        // 3. Android + enabled: both paste import and JM entry visible.
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            theme: lightTheme,
            home: RecommendScreen(
              controllerForTest: nonAndroidHarness.controller,
              jmImporterForTest: androidImporter(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        // Reveal before asserting presence; ListView.builder may not have built
        // this lower action row yet on a narrow/short viewport.
        await revealRecommendAction(
          tester,
          find.byKey(recommendJmImportButtonKey),
        );
        expect(find.byKey(recommendPasteImportButtonKey), findsOneWidget);
        expect(find.byKey(recommendJmImportButtonKey), findsOneWidget);
      },
    );

    testWidgets(
      'mocked successful native payload shows safe preview and cancel before confirmation leaves state & history unchanged',
      (tester) async {
        final h = await buildHarness(enabled: true, seedExistingState: true);
        final kvBefore = h.kv.values[labTagRecommendPropertyKey];
        final historyBefore = h.dataset.taggedById[101]!.shelfItem.history;
        final feedbackBefore = h.controller.storedState.feedback;
        final folderBefore = h.controller.storedState.folderSnapshot;

        install((call) async {
          calls.add(call);
          return <String, Object>{
            'orderedTags': <String>['奇幻', '重口', '奇幻'],
            'excludedTags': <String>['重口'],
          };
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(
              controllerForTest: h.controller,
              jmImporterForTest: androidImporter(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await revealRecommendAction(
          tester,
          find.byKey(recommendJmImportButtonKey),
        );
        await tester.tap(find.byKey(recommendJmImportButtonKey));
        await tester.pumpAndSettle();

        // Channel protocol verified: single call, exact method, null args.
        expect(calls, hasLength(1));
        expect(calls.single.method, jmPreferencesPickMethod);
        expect(calls.single.arguments, isNull);

        // Safe preview dialog displays effective merged tags (negative-wins +
        // cap counts) without mutating stored state, and switches read-only to
        // replace preview when toggled before cancel.
        expect(find.byKey(recommendJmImportDialogKey), findsOneWidget);
        expect(
          find.text('优先标签（3/$maxRecommendOrderedTags）：奇幻、纯爱、待排除'),
          findsOneWidget,
        );
        expect(
          find.text('排除标签（2/$maxRecommendExcludedTags）：已有排除、重口'),
          findsOneWidget,
        );
        expect(h.kv.values[labTagRecommendPropertyKey], equals(kvBefore));

        await tester.tap(find.byKey(recommendJmImportReplaceOptionKey));
        await tester.pumpAndSettle();
        expect(
          find.text('优先标签（1/$maxRecommendOrderedTags）：奇幻'),
          findsOneWidget,
        );
        expect(
          find.text('排除标签（1/$maxRecommendExcludedTags）：重口'),
          findsOneWidget,
        );
        expect(h.kv.values[labTagRecommendPropertyKey], equals(kvBefore));

        // Cancel BEFORE confirmation.
        await tester.tap(find.byKey(recommendJmImportCancelKey));
        await tester.pumpAndSettle();

        expect(find.byKey(recommendJmImportDialogKey), findsNothing);
        expect(
          h.controller.storedState.importedTags.orderedTags,
          equals(const <String>['纯爱', '待排除']),
        );
        expect(
          h.controller.storedState.importedTags.excludedTags,
          equals(const <String>['已有排除']),
        );
        expect(h.controller.storedState.feedback, equals(feedbackBefore));
        expect(h.controller.storedState.folderSnapshot, equals(folderBefore));
        expect(h.dataset.taggedById[101]!.shelfItem.history, equals(historyBefore));
        expect(h.kv.values[labTagRecommendPropertyKey], equals(kvBefore));
        expect(h.folderSource.listCalls, 0);
        expect(h.folderSource.fetchCalls, isEmpty);
      },
    );

    testWidgets(
      'apply merge enforces negative-wins across old & new tags and preserves feedback, folder snapshot, and history',
      (tester) async {
        final h = await buildHarness(enabled: true, seedExistingState: true);
        final historyBefore = h.dataset.taggedById[101]!.shelfItem.history;
        final feedbackBefore = h.controller.storedState.feedback;
        final folderBefore = h.controller.storedState.folderSnapshot;

        install((call) async {
          calls.add(call);
          return <String, Object>{
            // '已有排除' conflicts with existing excluded; '纯爱' duplicates existing;
            // '待排除' in excluded must evict existing ordered '待排除'.
            'orderedTags': <String>['奇幻', '已有排除', '纯爱'],
            'excludedTags': <String>['待排除'],
          };
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(
              controllerForTest: h.controller,
              jmImporterForTest: androidImporter(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await revealRecommendAction(
          tester,
          find.byKey(recommendJmImportButtonKey),
        );
        await tester.tap(find.byKey(recommendJmImportButtonKey));
        await tester.pumpAndSettle();

        expect(find.byKey(recommendJmImportDialogKey), findsOneWidget);
        expect(
          find.text('优先标签（2/$maxRecommendOrderedTags）：奇幻、纯爱'),
          findsOneWidget,
        );
        expect(
          find.text('排除标签（2/$maxRecommendExcludedTags）：已有排除、待排除'),
          findsOneWidget,
        );
        // Default option is merge; explicitly confirm merge.
        await tester.tap(find.byKey(recommendJmImportConfirmKey));
        await tester.pumpAndSettle();

        expect(find.byKey(recommendJmImportDialogKey), findsNothing);
        // Negative-wins across both old & new + canonical dedup; saved
        // exclusions remain ahead of newly merged exclusions (L13 contract).
        expect(
          h.controller.storedState.importedTags.orderedTags,
          equals(const <String>['奇幻', '纯爱']),
        );
        expect(
          h.controller.storedState.importedTags.excludedTags,
          equals(const <String>['已有排除', '待排除']),
        );
        // Accurate post-normalization counts in SnackBar.
        expect(find.text('已导入 2 个优先标签、2 个排除标签'), findsOneWidget);

        // Works carrying either excluded tag are hard-excluded from ranking.
        final rankedIds =
            h.controller.snapshot.rankedItems.map((e) => e.workId).toList();
        expect(rankedIds, isNot(contains(103)));
        expect(rankedIds, isNot(contains(104)));
        expect(rankedIds, containsAll(<int>[101, 102]));

        // Feedback, official folder snapshot, and local history are untouched.
        expect(h.controller.storedState.feedback, equals(feedbackBefore));
        expect(h.controller.storedState.folderSnapshot, equals(folderBefore));
        expect(h.dataset.taggedHistoryCount, 1);
        expect(h.dataset.taggedById[101]!.shelfItem.history, equals(historyBefore));
        expect(h.folderSource.listCalls, 0);
        expect(h.folderSource.fetchCalls, isEmpty);
      },
    );

    testWidgets(
      'merge at exclusion cap warns in preview and preserves all saved exclusions without dropping negative preferences',
      (tester) async {
        final h = await buildHarness(enabled: true);
        final savedExclusions = List<String>.generate(
          maxRecommendExcludedTags,
          (i) => '已有排除$i',
        );
        await h.controller.applyImportedTags(
          orderedTags: const <String>['纯爱'],
          excludedTags: savedExclusions,
        );
        final kvBefore = h.kv.values[labTagRecommendPropertyKey];

        install((call) async {
          calls.add(call);
          return <String, Object>{
            'orderedTags': <String>['奇幻', '已有排除0'],
            'excludedTags': <String>['超限排除'],
          };
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(
              controllerForTest: h.controller,
              jmImporterForTest: androidImporter(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await revealRecommendAction(
          tester,
          find.byKey(recommendJmImportButtonKey),
        );
        await tester.tap(find.byKey(recommendJmImportButtonKey));
        await tester.pumpAndSettle();

        expect(find.byKey(recommendJmImportDialogKey), findsOneWidget);
        expect(
          find.text('优先标签（2/$maxRecommendOrderedTags）：奇幻、纯爱'),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            '排除标签（$maxRecommendExcludedTags/$maxRecommendExcludedTags）：',
          ),
          findsOneWidget,
        );
        expect(find.text('本次有 1 个新增排除标签因上限未合并。'), findsOneWidget);
        expect(find.text('已按排除优先忽略 1 个冲突优先标签。'), findsOneWidget);
        expect(h.kv.values[labTagRecommendPropertyKey], equals(kvBefore));

        await tester.tap(find.byKey(recommendJmImportConfirmKey));
        await tester.pumpAndSettle();

        expect(find.byKey(recommendJmImportDialogKey), findsNothing);
        expect(
          h.controller.storedState.importedTags.orderedTags,
          equals(const <String>['奇幻', '纯爱']),
        );
        expect(
          h.controller.storedState.importedTags.excludedTags,
          equals(savedExclusions),
        );
        expect(
          find.text('已导入 2 个优先标签、$maxRecommendExcludedTags 个排除标签'),
          findsOneWidget,
        );
        expect(h.folderSource.listCalls, 0);
      },
    );

    testWidgets(
      'over-limit native backup (>100 exclusions) enforces case-insensitive conflict priority, reports exact merge/replace cap counts, preserves saved exclusions, and does not mutate on cancel',
      (tester) async {
        final h = await buildHarness(enabled: true);
        final savedExclusions = List<String>.generate(10, (i) => '旧排除$i');
        await h.controller.applyImportedTags(
          orderedTags: const <String>['纯爱'],
          excludedTags: savedExclusions,
        );
        final kvBefore = h.kv.values[labTagRecommendPropertyKey];

        final incomingExcluded = <String>[
          for (var i = 0; i < maxRecommendExcludedTags + 4; i++) '新排除$i',
          'GURO',
        ];
        final incomingOrdered = <String>[
          '  guro ',
          for (var i = 0; i < maxRecommendOrderedTags + 2; i++) '新优先$i',
        ];

        install((call) async {
          calls.add(call);
          return <String, Object>{
            'orderedTags': incomingOrdered,
            'excludedTags': incomingExcluded,
          };
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(
              controllerForTest: h.controller,
              jmImporterForTest: androidImporter(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Open preview: default merge reports 15 omitted exclusions (10 + 105 - 100),
        //    3 omitted ordered tags (52 + 1 - 50), and 1 case/whitespace conflict.
        await revealRecommendAction(
          tester,
          find.byKey(recommendJmImportButtonKey),
        );
        await tester.tap(find.byKey(recommendJmImportButtonKey));
        await tester.pumpAndSettle();

        expect(find.byKey(recommendJmImportDialogKey), findsOneWidget);
        expect(find.text('本次有 15 个新增排除标签因上限未合并。'), findsOneWidget);
        expect(find.text('本次有 3 个优先标签因上限未合并。'), findsOneWidget);
        expect(find.text('已按排除优先忽略 1 个冲突优先标签。'), findsOneWidget);
        expect(find.textContaining('guro'), findsNothing);
        expect(h.kv.values[labTagRecommendPropertyKey], equals(kvBefore));

        // 2. Toggle read-only to replace: reports 5 omitted exclusions (105 - 100),
        //    2 omitted ordered tags (52 - 50), and still drops 'guro'.
        await tester.ensureVisible(
          find.byKey(recommendJmImportReplaceOptionKey),
        );
        await tester.tap(find.byKey(recommendJmImportReplaceOptionKey));
        await tester.pumpAndSettle();
        expect(find.text('本次有 5 个排除标签因上限未导入。'), findsOneWidget);
        expect(find.text('本次有 2 个优先标签因上限未导入。'), findsOneWidget);
        expect(find.text('已按排除优先忽略 1 个冲突优先标签。'), findsOneWidget);
        expect(find.textContaining('guro'), findsNothing);
        expect(h.kv.values[labTagRecommendPropertyKey], equals(kvBefore));

        // 3. Cancel leaves stored state and KV untouched.
        await tester.tap(find.byKey(recommendJmImportCancelKey));
        await tester.pumpAndSettle();
        expect(find.byKey(recommendJmImportDialogKey), findsNothing);
        expect(h.kv.values[labTagRecommendPropertyKey], equals(kvBefore));
        expect(
          h.controller.storedState.importedTags.excludedTags,
          equals(savedExclusions),
        );
        expect(
          h.controller.storedState.importedTags.orderedTags,
          equals(const <String>['纯爱']),
        );

        // 4. Re-open and confirm merge: preserves all 10 saved exclusions first,
        //    caps strictly at 50/100, and excludes 'guro'.
        await revealRecommendAction(
          tester,
          find.byKey(recommendJmImportButtonKey),
        );
        await tester.tap(find.byKey(recommendJmImportButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendJmImportConfirmKey));
        await tester.pumpAndSettle();

        expect(
          h.controller.storedState.importedTags.excludedTags.length,
          maxRecommendExcludedTags,
        );
        expect(
          h.controller.storedState.importedTags.excludedTags.take(10).toList(),
          equals(savedExclusions),
        );
        expect(
          h.controller.storedState.importedTags.orderedTags.length,
          maxRecommendOrderedTags,
        );
        expect(
          h.controller.storedState.importedTags.orderedTags,
          isNot(contains('guro')),
        );
        expect(
          h.controller.storedState.importedTags.orderedTags.first,
          '新优先0',
        );
        expect(h.folderSource.listCalls, 0);

        // 5. Re-open and confirm replace: replaces with first 100 incoming
        //    exclusions, still drops 'guro', and caps strictly at 50/100.
        await revealRecommendAction(
          tester,
          find.byKey(recommendJmImportButtonKey),
        );
        await tester.tap(find.byKey(recommendJmImportButtonKey));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(recommendJmImportReplaceOptionKey),
        );
        await tester.tap(find.byKey(recommendJmImportReplaceOptionKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendJmImportConfirmKey));
        await tester.pumpAndSettle();

        expect(
          h.controller.storedState.importedTags.excludedTags,
          equals(incomingExcluded.sublist(0, maxRecommendExcludedTags)),
        );
        expect(
          h.controller.storedState.importedTags.orderedTags.length,
          maxRecommendOrderedTags,
        );
        expect(
          h.controller.storedState.importedTags.orderedTags,
          isNot(contains('guro')),
        );
        expect(h.folderSource.listCalls, 0);
      },
    );

    testWidgets(
      'apply replace replaces imported tags with negative-wins and preserves feedback, folder snapshot, and history',
      (tester) async {
        final h = await buildHarness(enabled: true, seedExistingState: true);
        final historyBefore = h.dataset.taggedById[101]!.shelfItem.history;
        final feedbackBefore = h.controller.storedState.feedback;
        final folderBefore = h.controller.storedState.folderSnapshot;

        install((call) async {
          calls.add(call);
          return <String, Object>{
            'orderedTags': <String>['机甲', '重口'],
            'excludedTags': <String>['重口'],
          };
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: darkTheme,
            home: RecommendScreen(
              controllerForTest: h.controller,
              jmImporterForTest: androidImporter(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await revealRecommendAction(
          tester,
          find.byKey(recommendJmImportButtonKey),
        );
        await tester.tap(find.byKey(recommendJmImportButtonKey));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(recommendJmImportReplaceOptionKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendJmImportConfirmKey));
        await tester.pumpAndSettle();

        expect(
          h.controller.storedState.importedTags.orderedTags,
          equals(const <String>['机甲']),
        );
        expect(
          h.controller.storedState.importedTags.excludedTags,
          equals(const <String>['重口']),
        );
        expect(find.text('已导入 1 个优先标签、1 个排除标签'), findsOneWidget);

        // Work 106 (重口) hard-excluded; work 104 (旧排除 '已有排除') is back since replaced.
        final rankedIds =
            h.controller.snapshot.rankedItems.map((e) => e.workId).toList();
        expect(rankedIds, isNot(contains(106)));
        expect(rankedIds, containsAll(<int>[104, 105]));

        // Feedback, folder snapshot, and history remain intact.
        expect(h.controller.storedState.feedback, equals(feedbackBefore));
        expect(h.controller.storedState.folderSnapshot, equals(folderBefore));
        expect(h.dataset.taggedById[101]!.shelfItem.history, equals(historyBefore));
        expect(h.folderSource.listCalls, 0);
        expect(h.folderSource.fetchCalls, isEmpty);
      },
    );

    testWidgets(
      'handles native cancel, native error without secret echo, malformed payload, and disabled-mid-flight cleanly',
      (tester) async {
        final h = await buildHarness(enabled: true, seedExistingState: true);

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(
              controllerForTest: h.controller,
              jmImporterForTest: androidImporter(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Native cancel (null) -> silent, no dialog, state unchanged.
        install((call) async {
          calls.add(call);
          return null;
        });
        await revealRecommendAction(
          tester,
          find.byKey(recommendJmImportButtonKey),
        );
        await tester.tap(find.byKey(recommendJmImportButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(recommendJmImportDialogKey), findsNothing);
        expect(
          h.controller.storedState.importedTags.orderedTags,
          equals(const <String>['纯爱', '待排除']),
        );

        // 2. Native PlatformException -> fixed Chinese message, never echoes secrets.
        install((call) async {
          calls.add(call);
          throw PlatformException(
            code: 'auth_failed',
            message: 'TOP_SECRET_PASSWORD_123',
            details: 'RAW_CIPHERTEXT_456',
          );
        });
        await revealRecommendAction(
          tester,
          find.byKey(recommendJmImportButtonKey),
        );
        await tester.tap(find.byKey(recommendJmImportButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(recommendJmImportDialogKey), findsNothing);
        expect(find.text('密码错误或文件校验失败，请重试'), findsOneWidget);
        expect(find.textContaining('TOP_SECRET_PASSWORD_123'), findsNothing);
        expect(find.textContaining('RAW_CIPHERTEXT_456'), findsNothing);

        // 3. Malformed native payload -> fixed message, no echo, no dialog.
        install((call) async {
          calls.add(call);
          return <String, Object>{
            'orderedTags': <String>['奇幻'],
            'salt': 'LEAK_SALT_999',
          };
        });
        await revealRecommendAction(
          tester,
          find.byKey(recommendJmImportButtonKey),
        );
        await tester.tap(find.byKey(recommendJmImportButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(recommendJmImportDialogKey), findsNothing);
        expect(find.text('导入内容格式不正确，无法导入'), findsOneWidget);
        expect(find.textContaining('LEAK_SALT_999'), findsNothing);

        // 4. Disabled mid-flight while pickPreferences is awaiting -> aborts cleanly.
        final pendingPick = Completer<Object?>();
        install((call) {
          calls.add(call);
          return pendingPick.future;
        });
        await revealRecommendAction(
          tester,
          find.byKey(recommendJmImportButtonKey),
        );
        await tester.tap(find.byKey(recommendJmImportButtonKey));
        await tester.pump();
        expect(find.text('导入中…'), findsOneWidget);

        await h.controller.setEnabled(false);
        await tester.pump();
        pendingPick.complete(<String, Object>{
          'orderedTags': <String>['机甲'],
          'excludedTags': <String>[],
        });
        await tester.pumpAndSettle();

        expect(find.byKey(recommendJmImportDialogKey), findsNothing);
        expect(h.controller.isEnabled, isFalse);
        expect(
          h.controller.storedState.importedTags.orderedTags,
          equals(const <String>['纯爱', '待排除']),
        );
      },
    );

    testWidgets(
      'preserves existing paste-text import alongside Android JM import entry with zero channel calls',
      (tester) async {
        final h = await buildHarness(enabled: true);

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(
              controllerForTest: h.controller,
              jmImporterForTest: androidImporter(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await revealRecommendAction(
          tester,
          find.byKey(recommendJmImportButtonKey),
        );
        expect(find.byKey(recommendJmImportButtonKey), findsOneWidget);
        await revealRecommendAction(
          tester,
          find.byKey(recommendPasteImportButtonKey),
        );
        await tester.tap(find.byKey(recommendPasteImportButtonKey));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(recommendImportTextFieldKey),
          '{"orderedTags":["奇幻","重口"],"excludedTags":["重口"]}',
        );
        await tester.tap(find.byKey(recommendImportPreviewButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendImportConfirmButtonKey));
        await tester.pumpAndSettle();

        expect(calls, isEmpty);
        expect(
          h.controller.storedState.importedTags.orderedTags,
          equals(const <String>['奇幻']),
        );
        expect(
          h.controller.storedState.importedTags.excludedTags,
          equals(const <String>['重口']),
        );
        expect(h.folderSource.listCalls, 0);
      },
    );
  });
}
