import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/convert.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/recommend/jm_import.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';

import 'support/reveal_recommend_action.dart';

final DateTime _fixedTime = DateTime.utc(2026, 12, 17);

TagCanonicalizer _foldingKey() => DiscoverTextMatcher(
  t2sConverter: ZhConverter.fromDictionaries(
    phrasesText: '獵奇\t猎奇\n純愛\t纯爱\n',
    charactersText: '獵\t猎\n純\t纯\n愛\t爱\n',
  ),
).normalizeFolded;

class _NoHttpOverrides extends HttpOverrides {
  int attempts = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw const SocketException('Network calls disabled in alias import tests');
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

class _EmptyLocalDataSource implements RecommendLocalDataSource {
  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async => RecommendLocalDataset.empty;
}

class _NoFolderSource implements OfficialFolderSource {
  int listCalls = 0;
  int fetchCalls = 0;

  @override
  bool get isLoggedIn => false;

  @override
  String get sessionScopeKey => 'synthetic-offline';

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async {
    listCalls++;
    throw StateError('Unexpected folder list call');
  }

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async {
    fetchCalls++;
    throw StateError('Unexpected folder page call');
  }
}

List<String> _savedExclusionsWithAlias() => <String>[
  for (var i = 0; i < maxRecommendExcludedTags - 2; i++) 'saved-$i',
  '獵奇',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? previousHttp;
  late _NoHttpOverrides noHttp;

  void mockJmChannel(Future<Object?>? Function(MethodCall call)? handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(jmPreferencesChannelName),
          handler,
        );
  }

  setUp(() {
    previousHttp = HttpOverrides.current;
    noHttp = _NoHttpOverrides();
    HttpOverrides.global = noHttp;
    mockJmChannel(null);
  });

  tearDown(() {
    mockJmChannel(null);
    HttpOverrides.global = previousHttp;
    expect(noHttp.attempts, 0);
  });

  group('planImport alias equivalence, caps, and schema preservation', () {
    test(
      'deduplicates script aliases before the 100-exclusion cap and keeps saved spelling',
      () {
        final keyOf = _foldingKey();
        final savedExcluded = _savedExclusionsWithAlias();
        expect(savedExcluded.length, maxRecommendExcludedTags - 1);
        final current = RecommendImportedTags.normalized(
          orderedTags: const <String>['純愛'],
          excludedTags: savedExcluded,
        );

        final merged = current.planImport(
          newOrderedTags: const <String>[],
          newExcludedTags: const <String>['猎奇', '血腥'],
          replace: false,
          canonicalizer: keyOf,
        );
        expect(merged.tags.excludedTags.length, maxRecommendExcludedTags);
        expect(merged.skippedExcludedCount, 0);
        expect(
          merged.tags.excludedTags,
          equals(<String>[...savedExcluded, '血腥']),
        );
        expect(merged.tags.excludedTags, isNot(contains('猎奇')));
        expect(current.excludedTags, equals(savedExcluded));

        final overflow = current.planImport(
          newOrderedTags: const <String>['重口', '奇幻'],
          newExcludedTags: const <String>['猎奇', '血腥', '重口'],
          replace: false,
          canonicalizer: keyOf,
        );
        expect(
          overflow.tags.excludedTags,
          equals(<String>[...savedExcluded, '血腥']),
        );
        expect(overflow.skippedExcludedCount, 1);
        expect(overflow.tags.orderedTags, equals(const <String>['奇幻', '純愛']));
        expect(overflow.conflictDroppedOrderedCount, 1);

        // Default canonicalizer fallback stays script-sensitive when omitted.
        final fallback = current.planImport(
          newOrderedTags: const <String>[],
          newExcludedTags: const <String>['猎奇', '血腥'],
          replace: false,
        );
        expect(
          fallback.tags.excludedTags,
          equals(<String>[...savedExcluded, '猎奇']),
        );
        expect(fallback.skippedExcludedCount, 1);
      },
    );

    test(
      'enforces exclusion-wins across aliases, deduplicates before caps in replace, and preserves JSON schema',
      () {
        final keyOf = _foldingKey();
        final current = RecommendImportedTags.normalized(
          orderedTags: const <String>['純愛', '奇幻'],
          excludedTags: const <String>[],
        );

        final merged = current.planImport(
          newOrderedTags: const <String>['純愛', '纯爱', '旅行'],
          newExcludedTags: const <String>['纯爱'],
          replace: false,
          canonicalizer: keyOf,
        );
        expect(merged.tags.excludedTags, equals(const <String>['纯爱']));
        expect(merged.tags.orderedTags, equals(const <String>['旅行', '奇幻']));
        expect(merged.conflictDroppedOrderedCount, 1);

        final replaced = current.planImport(
          newOrderedTags: <String>[
            '純愛',
            '纯爱',
            for (var i = 1; i < maxRecommendOrderedTags; i++) 'ord-$i',
          ],
          newExcludedTags: <String>[
            '獵奇',
            '猎奇',
            for (var i = 1; i < maxRecommendExcludedTags; i++) 'exc-$i',
          ],
          replace: true,
          canonicalizer: keyOf,
        );
        expect(replaced.tags.excludedTags.length, maxRecommendExcludedTags);
        expect(replaced.tags.excludedTags.first, '獵奇');
        expect(replaced.tags.excludedTags.last, 'exc-99');
        expect(replaced.skippedExcludedCount, 0);
        expect(replaced.tags.orderedTags.length, maxRecommendOrderedTags);
        expect(replaced.tags.orderedTags.first, '純愛');
        expect(replaced.tags.orderedTags.last, 'ord-49');
        expect(replaced.skippedOrderedCount, 0);

        final json = merged.tags.toJson();
        expect(json.keys.toSet(), equals(const <String>{'ord', 'exc'}));
        expect(RecommendImportedTags.fromJson(json), equals(merged.tags));

        // Existing stored payloads are read verbatim without unconfirmed rewrite.
        final legacy = RecommendImportedTags.fromJson(const <String, Object?>{
          'ord': <String>['純愛'],
          'exc': <String>['纯爱'],
        });
        expect(legacy.orderedTags, equals(const <String>['純愛']));
        expect(legacy.excludedTags, equals(const <String>['纯爱']));
      },
    );
  });

  group('RecommendScreen paste and JM confirmation alias equivalence', () {
    Future<
      ({
        _MemoryKv kv,
        _NoFolderSource folders,
        TagRecommendController controller,
      })
    >
    buildSeededController({
      Future<TagCanonicalizer> Function()? loader,
      List<String> ordered = const <String>['純愛', '奇幻'],
      List<String>? excluded,
    }) async {
      final kv = _MemoryKv();
      final folders = _NoFolderSource();
      final controller = TagRecommendController(
        store: RecommendStore(
          kv: kv,
          nowMs: () => _fixedTime.millisecondsSinceEpoch,
        ),
        localDataSource: _EmptyLocalDataSource(),
        folderSource: folders,
        tagCanonicalizerLoader: loader ?? () async => _foldingKey(),
        now: () => _fixedTime,
      );
      await controller.setEnabled(true);
      await controller.applyImportedTags(
        orderedTags: ordered,
        excludedTags: excluded ?? _savedExclusionsWithAlias(),
      );
      return (kv: kv, folders: folders, controller: controller);
    }

    testWidgets(
      'paste import previews alias conflict & near-100 cap via loaded profile tagKey and applies exact preview on confirm',
      (tester) async {
        final h = await buildSeededController();
        final savedExcluded = _savedExclusionsWithAlias();
        final kvBefore = h.kv.values[labTagRecommendPropertyKey];

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: h.controller),
          ),
        );
        await tester.pumpAndSettle();

        // Opening the screen never rewrites existing stored data.
        expect(h.kv.values[labTagRecommendPropertyKey], equals(kvBefore));

        final pastePayload = jsonEncode(<String, List<String>>{
          'orderedTags': const <String>['猎奇', '旅行'],
          'excludedTags': const <String>['猎奇', '纯爱'],
        });

        await revealRecommendAction(
          tester,
          find.byKey(recommendPasteImportButtonKey),
        );
        await tester.tap(find.byKey(recommendPasteImportButtonKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(recommendImportTextFieldKey),
          pastePayload,
        );
        await tester.tap(find.byKey(recommendImportPreviewButtonKey));
        await tester.pumpAndSettle();

        expect(find.byKey(recommendImportPreviewSectionKey), findsOneWidget);
        expect(find.text('优先标签（2）：旅行、奇幻'), findsOneWidget);
        expect(
          find.textContaining('排除标签（$maxRecommendExcludedTags）：'),
          findsOneWidget,
        );
        expect(find.text('已按排除优先忽略 2 个冲突优先标签。'), findsOneWidget);
        expect(find.textContaining('因上限未合并'), findsNothing);
        expect(h.kv.values[labTagRecommendPropertyKey], equals(kvBefore));

        // Cancel leaves stored data untouched.
        await tester.tap(
          find.descendant(
            of: find.byKey(recommendImportDialogKey),
            matching: find.text('取消'),
          ),
        );
        await tester.pumpAndSettle();
        expect(h.kv.values[labTagRecommendPropertyKey], equals(kvBefore));

        // Re-open and confirm -> applied payload matches preview exactly.
        await revealRecommendAction(
          tester,
          find.byKey(recommendPasteImportButtonKey),
        );
        await tester.tap(find.byKey(recommendPasteImportButtonKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(recommendImportTextFieldKey),
          pastePayload,
        );
        await tester.tap(find.byKey(recommendImportPreviewButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendImportConfirmButtonKey));
        await tester.pumpAndSettle();

        final applied = h.controller.storedState.importedTags;
        expect(applied.orderedTags, equals(const <String>['旅行', '奇幻']));
        expect(applied.excludedTags, equals(<String>[...savedExcluded, '纯爱']));
        expect(
          find.text('已导入 2 个优先标签、$maxRecommendExcludedTags 个排除标签'),
          findsOneWidget,
        );
        await revealRecommendAction(
          tester,
          find.byKey(recommendImportedTagsCardKey),
          delta: -200,
        );
        expect(
          find.descendant(
            of: find.byKey(recommendImportedTagsCardKey),
            matching: find.text('导入优先标签：旅行、奇幻'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(recommendImportedTagsCardKey),
            matching: find.textContaining('純愛'),
          ),
          findsNothing,
        );
        expect(h.folders.listCalls, 0);
        expect(h.folders.fetchCalls, 0);
        await tester.pumpWidget(const SizedBox.shrink());
        h.controller.dispose();
      },
    );

    testWidgets(
      'JM confirmation previews alias conflict & near-100 cap in merge/replace and applies exact preview on confirm',
      (tester) async {
        final h = await buildSeededController();
        final savedExcluded = _savedExclusionsWithAlias();
        final kvBefore = h.kv.values[labTagRecommendPropertyKey];

        mockJmChannel((call) async {
          return <String, Object>{
            'orderedTags': <String>['純愛', '猎奇', '旅行'],
            'excludedTags': <String>['猎奇', '纯爱'],
          };
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(
              controllerForTest: h.controller,
              jmImporterForTest: JmPreferenceImporter(isAndroid: () => true),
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
          find.text('优先标签（2/$maxRecommendOrderedTags）：旅行、奇幻'),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            '排除标签（$maxRecommendExcludedTags/$maxRecommendExcludedTags）：',
          ),
          findsOneWidget,
        );
        expect(find.text('已按排除优先忽略 2 个冲突优先标签。'), findsOneWidget);
        expect(find.textContaining('因上限未合并'), findsNothing);
        expect(h.kv.values[labTagRecommendPropertyKey], equals(kvBefore));

        // Toggle read-only to replace: incoming aliases resolve before display.
        await tester.ensureVisible(
          find.byKey(recommendJmImportReplaceOptionKey),
        );
        await tester.tap(find.byKey(recommendJmImportReplaceOptionKey));
        await tester.pumpAndSettle();
        expect(
          find.text('优先标签（1/$maxRecommendOrderedTags）：旅行'),
          findsOneWidget,
        );
        expect(
          find.text('排除标签（2/$maxRecommendExcludedTags）：猎奇、纯爱'),
          findsOneWidget,
        );
        expect(find.text('已按排除优先忽略 2 个冲突优先标签。'), findsOneWidget);
        expect(h.kv.values[labTagRecommendPropertyKey], equals(kvBefore));

        // Switch back to merge and confirm -> applied payload agrees with preview.
        await tester.ensureVisible(find.byKey(recommendJmImportMergeOptionKey));
        await tester.tap(find.byKey(recommendJmImportMergeOptionKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(recommendJmImportConfirmKey));
        await tester.pumpAndSettle();

        final applied = h.controller.storedState.importedTags;
        expect(applied.orderedTags, equals(const <String>['旅行', '奇幻']));
        expect(applied.excludedTags, equals(<String>[...savedExcluded, '纯爱']));
        expect(
          find.text('已导入 2 个优先标签、$maxRecommendExcludedTags 个排除标签'),
          findsOneWidget,
        );
        expect(h.folders.listCalls, 0);
        expect(h.folders.fetchCalls, 0);
        await tester.pumpWidget(const SizedBox.shrink());
        h.controller.dispose();
      },
    );

    testWidgets(
      'falls back cleanly to defaultCanonicalizeTag when optional T2S loader fails',
      (tester) async {
        final h = await buildSeededController(
          loader: () async => throw const FormatException('dictionary missing'),
          ordered: const <String>['純愛'],
          excluded: const <String>[],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: RecommendScreen(controllerForTest: h.controller),
          ),
        );
        await tester.pumpAndSettle();

        await revealRecommendAction(
          tester,
          find.byKey(recommendPasteImportButtonKey),
        );
        await tester.tap(find.byKey(recommendPasteImportButtonKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(recommendImportTextFieldKey),
          '{"excludedTags":["纯爱"]}',
        );
        await tester.tap(find.byKey(recommendImportPreviewButtonKey));
        await tester.pumpAndSettle();

        expect(find.text('优先标签（1）：純愛'), findsOneWidget);
        expect(find.text('排除标签（1）：纯爱'), findsOneWidget);
        expect(find.textContaining('冲突优先标签'), findsNothing);

        await tester.tap(find.byKey(recommendImportConfirmButtonKey));
        await tester.pumpAndSettle();

        final applied = h.controller.storedState.importedTags;
        expect(applied.orderedTags, equals(const <String>['純愛']));
        expect(applied.excludedTags, equals(const <String>['纯爱']));
        await tester.pumpWidget(const SizedBox.shrink());
        h.controller.dispose();
      },
    );
  });
}
