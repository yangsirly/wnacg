import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/screens/search_screen.dart';

class _CountingMemoryKv implements RecommendKvStore {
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

class _FakeLocalDataSource implements RecommendLocalDataSource {
  RecommendLocalDataset dataset;

  _FakeLocalDataSource(this.dataset);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    return dataset;
  }
}

String _t2sCanonicalizer(String raw) {
  final folded = defaultCanonicalizeTag(raw);
  return folded
      .replaceAll('純愛', '纯爱')
      .replaceAll('後宮', '后宫')
      .replaceAll('學園', '校园');
}

ComicSimple _comic(int id, {String? title}) {
  return ComicSimple(
    id: id,
    cover: 'https://example.invalid/$id.jpg',
    title: title ?? 'Work $id',
    favouriteId: 0,
  );
}

void main() {
  group('untagged explicit dislike precedence', () {
    test(
      'forwards untagged dislike in _recomputeRanking, supersedes folder tags, and excludes from discovery_mixer',
      () async {
        final kv = _CountingMemoryKv();
        final store = RecommendStore(kv: kv, nowMs: () => 1700000000000);
        await store.setEnabled(true);
        // Folder work 101 has tags only in folderSnapshot.fetchedTags (not in
        // dataset.taggedById), plus work 102 is a liked/folder work for contrast.
        await store.saveFolderSnapshot(
          const RecommendFolderSnapshot(
            folderId: 7,
            folderName: 'Favorites',
            taggedWorkIds: <int>[101, 102],
            untaggedWorkIds: <int>[],
            fetchedTags: <int, List<String>>{
              101: <String>['disliked_only_tag', 'shared_tag'],
              102: <String>['positive_only_tag'],
            },
            missingTagCount: 0,
            fetchedPages: 1,
            maxPage: 1,
            capturedAtMs: 1700000000000,
          ),
        );
        // Save an untagged explicit dislike on work 101 (no local tags) and
        // an untagged explicit dislike on work 103 (not even in folder).
        await store.setFeedback(
          workId: 101,
          vote: TagFeedbackVote.dislike,
          tags: const <String>[],
        );
        await store.setFeedback(
          workId: 103,
          vote: TagFeedbackVote.dislike,
          tags: const <String>[],
        );
        // Untagged positive like should remain ignored (invalid).
        expect(
          const RecommendFeedbackEntry(
            workId: 104,
            vote: TagFeedbackVote.like,
            tags: <String>[],
          ).isValid,
          isFalse,
        );

        final localData = _FakeLocalDataSource(
          RecommendLocalDataset(
            taggedWorks: const <RecommendLocalWork>[],
            untaggedLocalCount: 0,
            taggedHistoryCount: 0,
            untaggedHistoryCount: 0,
          ),
        );

        final controller = TagRecommendController(
          store: store,
          localDataSource: localData,
          tagCanonicalizerLoader: () async => _t2sCanonicalizer,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700000000000),
        );
        addTearDown(controller.dispose);

        await controller.loadView(forceReloadLocal: true);
        final ranking = controller.snapshot.ranking!;
        final profile = ranking.profile;

        // Both untagged dislikes are recorded in profile.dislikedWorkIds.
        expect(profile.dislikedWorkIds, containsAll(<int>[101, 103]));
        // Folder work 101 is superseded by explicit dislike instead of staying
        // positive in the folder channel.
        expect(profile.channelStats.supersededFolderWorkCount, 1);
        expect(profile.channelStats.folderWorkCount, 1);
        expect(
          profile.resolvedWorkSources[101],
          TagSignalSource.explicitFeedback,
        );
        // Folder tag exclusively from work 101 must have negative affinity, not positive.
        final dislikedTagAffinity = profile.tagAffinities['disliked_only_tag'];
        expect(dislikedTagAffinity, isNotNull);
        expect(dislikedTagAffinity!.score, lessThan(0.0));
        expect(dislikedTagAffinity.folderContribution, 0.0);
        expect(dislikedTagAffinity.explicitContribution, lessThan(0.0));

        // Work 101 as a candidate is marked isExplicitlyDisliked.
        final candidateCheck =
            TagRecommendationEngine(
              canonicalizer: controller.tagCanonicalizer,
            ).rankCandidates(
              profile: profile,
              candidates: const <TagWorkCandidate>[
                TagWorkCandidate(
                  workId: 101,
                  tags: <String>['positive_only_tag'],
                ),
                TagWorkCandidate(
                  workId: 103,
                  tags: <String>['positive_only_tag'],
                ),
                TagWorkCandidate(
                  workId: 201,
                  tags: <String>['positive_only_tag'],
                ),
              ],
            );
        expect(
          candidateCheck.items
              .firstWhere((item) => item.workId == 101)
              .isExplicitlyDisliked,
          isTrue,
        );
        expect(
          candidateCheck.items
              .firstWhere((item) => item.workId == 103)
              .isExplicitlyDisliked,
          isTrue,
        );

        // DiscoveryMixer excludes both untagged disliked works (101 and 103).
        final mixed = mixDiscovery(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            'positive_only_tag': <ComicSimple>[
              _comic(101),
              _comic(103),
              _comic(201),
            ],
          },
          excludedIds: const <int>{},
          seenIds: const <int>{},
        );
        final mixedIds = mixed.map((item) => item.comic.id).toList();
        expect(mixedIds, isNot(contains(101)));
        expect(mixedIds, isNot(contains(103)));
        expect(mixedIds, contains(201));
      },
    );
  });

  group('shared RecommendImportedTags.planExcludeTags', () {
    test(
      'deduplicates T2S aliases, evicts ordered conflicts, and enforces cap',
      () {
        const base = RecommendImportedTags(
          orderedTags: <String>['純愛', '後宮'],
          excludedTags: <String>['學園'],
        );

        // Already excluded via Traditional/Simplified alias.
        final alreadyPlan = base.planExcludeTags(
          tags: const <String>['校园'],
          canonicalizer: _t2sCanonicalizer,
        );
        expect(alreadyPlan.hasValidInput, isTrue);
        expect(alreadyPlan.allAlreadyExcluded, isTrue);
        expect(alreadyPlan.isBlockedByCap, isFalse);
        expect(alreadyPlan.admittedTags, isEmpty);

        // Simplified alias of ordered Traditional tag removes ordered entry and
        // stores one exclusion entry.
        final conflictPlan = base.planExcludeTags(
          tags: const <String>['纯爱'],
          canonicalizer: _t2sCanonicalizer,
        );
        expect(conflictPlan.hasChanges, isTrue);
        expect(conflictPlan.admittedTags, <String>['纯爱']);
        expect(conflictPlan.conflictDroppedOrderedCount, 1);
        expect(conflictPlan.tags.orderedTags, <String>['後宮']);
        expect(conflictPlan.tags.excludedTags, <String>['學園', '纯爱']);

        // Full-cap blocking.
        final full = RecommendImportedTags(
          excludedTags: List<String>.generate(
            maxRecommendExcludedTags,
            (i) => 'tag_$i',
          ),
        );
        final blockedPlan = full.planExcludeTags(
          tags: const <String>['overflow_1'],
          canonicalizer: _t2sCanonicalizer,
        );
        expect(blockedPlan.isBlockedByCap, isTrue);
        expect(blockedPlan.admittedTags, isEmpty);
        expect(blockedPlan.skippedExcludedCount, 1);

        // Partial-cap admission (98 + 3 -> 2 admitted, 1 skipped).
        final nearFull = RecommendImportedTags(
          excludedTags: List<String>.generate(
            maxRecommendExcludedTags - 2,
            (i) => 'tag_$i',
          ),
        );
        final partialPlan = nearFull.planExcludeTags(
          tags: const <String>['new_1', 'new_2', 'new_3'],
          canonicalizer: _t2sCanonicalizer,
        );
        expect(partialPlan.hasChanges, isTrue);
        expect(partialPlan.isBlockedByCap, isFalse);
        expect(partialPlan.admittedTags, <String>['new_1', 'new_2']);
        expect(partialPlan.skippedExcludedCount, 1);
        expect(partialPlan.tags.excludedTags.length, maxRecommendExcludedTags);
      },
    );
  });

  group('addExcludedTagsToRecommendWithUndo and SearchScreen T2S & cap widgets', () {
    Future<TagRecommendController> createController({
      required _CountingMemoryKv kv,
      List<String> orderedTags = const <String>[],
      List<String> excludedTags = const <String>[],
    }) async {
      final store = RecommendStore(kv: kv);
      await store.setEnabled(true);
      if (orderedTags.isNotEmpty || excludedTags.isNotEmpty) {
        await store.saveImportedTags(
          orderedTags: orderedTags,
          excludedTags: excludedTags,
          canonicalizer: _t2sCanonicalizer,
        );
      }
      final controller = TagRecommendController(
        store: store,
        localDataSource: _FakeLocalDataSource(
          RecommendLocalDataset(
            taggedWorks: const <RecommendLocalWork>[],
            untaggedLocalCount: 0,
            taggedHistoryCount: 0,
            untaggedHistoryCount: 0,
          ),
        ),
        tagCanonicalizerLoader: () async => _t2sCanonicalizer,
      );
      await controller.ensureOptInLoaded();
      return controller;
    }

    testWidgets(
      'blocks write at 100-tag cap, returns false, and displays cap-limit SnackBar',
      (tester) async {
        final kv = _CountingMemoryKv();
        final controller = await createController(
          kv: kv,
          excludedTags: List<String>.generate(
            maxRecommendExcludedTags,
            (i) => 'cap_$i',
          ),
        );
        addTearDown(controller.dispose);
        final writesBefore = kv.writeCount;

        bool? result;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    result = await addExcludedTagsToRecommendWithUndo(
                      context,
                      tags: const <String>['one_too_many'],
                      controller: controller,
                    );
                  },
                  child: const Text('Exclude'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Exclude'));
        await tester.pumpAndSettle();

        expect(result, isFalse);
        expect(kv.writeCount, writesBefore);
        expect(
          controller.snapshot.stored.importedTags.excludedTags.length,
          maxRecommendExcludedTags,
        );
        expect(find.textContaining('排除标签已达上限（100 个）'), findsOneWidget);
      },
    );

    testWidgets(
      'admits 2 of 3 tags at 98 excluded, shows added/skipped SnackBar, and Undo restores 98 tags',
      (tester) async {
        final kv = _CountingMemoryKv();
        final initialExcluded = List<String>.generate(
          maxRecommendExcludedTags - 2,
          (i) => 'keep_$i',
        );
        final controller = await createController(
          kv: kv,
          excludedTags: initialExcluded,
        );
        addTearDown(controller.dispose);

        bool? result;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    result = await addExcludedTagsToRecommendWithUndo(
                      context,
                      tags: const <String>['add_1', 'add_2', 'skip_3'],
                      controller: controller,
                    );
                  },
                  child: const Text('BatchExclude'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('BatchExclude'));
        await tester.pumpAndSettle();

        expect(result, isTrue);
        final afterAdd = controller.snapshot.stored.importedTags.excludedTags;
        expect(afterAdd.length, maxRecommendExcludedTags);
        expect(afterAdd, containsAll(<String>['add_1', 'add_2']));
        expect(afterAdd, isNot(contains('skip_3')));
        expect(find.textContaining('2 个标签'), findsOneWidget);
        expect(find.textContaining('跳过 1 个'), findsOneWidget);
        expect(find.text('撤销'), findsOneWidget);

        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();

        final afterUndo = controller.snapshot.stored.importedTags.excludedTags;
        expect(afterUndo, initialExcluded);
        expect(afterUndo.length, maxRecommendExcludedTags - 2);
        expect(find.text('已撤销'), findsOneWidget);
      },
    );

    testWidgets(
      'deduplicates T2S aliases across quick exclude, orderedTags eviction, and applyImportedTags storage',
      (tester) async {
        final kv = _CountingMemoryKv();
        final controller = await createController(
          kv: kv,
          orderedTags: const <String>['純愛', '後宮'],
          excludedTags: const <String>['學園'],
        );
        addTearDown(controller.dispose);

        bool? firstResult;
        bool? secondResult;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  children: <Widget>[
                    TextButton(
                      onPressed: () async {
                        firstResult = await addExcludedTagToRecommendWithUndo(
                          context,
                          tag: '纯爱',
                          controller: controller,
                        );
                      },
                      child: const Text('ExcludeSimplified'),
                    ),
                    TextButton(
                      onPressed: () async {
                        secondResult = await addExcludedTagToRecommendWithUndo(
                          context,
                          tag: '校园',
                          controller: controller,
                        );
                      },
                      child: const Text('ExcludeAlreadyExcludedAlias'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        // 1. Excluding Simplified '纯爱' evicts Traditional '純愛' from orderedTags.
        await tester.tap(find.text('ExcludeSimplified'));
        await tester.pumpAndSettle();

        expect(firstResult, isTrue);
        expect(controller.snapshot.stored.importedTags.orderedTags, <String>[
          '後宮',
        ]);
        expect(controller.snapshot.stored.importedTags.excludedTags, <String>[
          '學園',
          '纯爱',
        ]);

        // 2. Excluding Simplified '校园' when Traditional '學園' is already excluded
        // performs no store write and shows already-excluded SnackBar.
        final writesBeforeDup = kv.writeCount;
        await tester.tap(find.text('ExcludeAlreadyExcludedAlias'));
        await tester.pumpAndSettle();

        expect(secondResult, isFalse);
        expect(kv.writeCount, writesBeforeDup);
        expect(find.text('该标签已在阅读偏好排除列表中'), findsOneWidget);

        // 3. Direct applyImportedTags passes controller canonicalizer into store.
        await controller.applyImportedTags(
          orderedTags: const <String>['後宮', '后宫', '純愛'],
          excludedTags: const <String>['純愛', '纯爱'],
        );
        expect(controller.snapshot.stored.importedTags.excludedTags, <String>[
          '純愛',
        ]);
        expect(controller.snapshot.stored.importedTags.orderedTags, <String>[
          '後宮',
        ]);
      },
    );

    testWidgets(
      'SearchScreen._unsavedPreferenceExcludedTags recognizes T2S alias as already saved',
      (tester) async {
        final kv = _CountingMemoryKv();
        final controller = await createController(
          kv: kv,
          excludedTags: const <String>['純愛'],
        );
        addTearDown(controller.dispose);
        await controller.ensureTagCanonicalizer();

        final tagCache = ComicTagCache(kv: kv);

        // Simplified '纯爱' matches already-excluded Traditional '純愛', so the
        // save-to-preferences menu item should NOT appear.
        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              initialExcludedTags: const <String>['纯爱'],
              recommendController: controller,
              tagCache: tagCache,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(searchExclusionMenuButtonKey));
        await tester.pumpAndSettle();

        expect(
          find.byKey(searchExclusionSaveToPreferencesChipKey),
          findsNothing,
        );

        // Dismiss menu before pumping updated SearchScreen.
        Navigator.of(
          tester.element(find.byKey(searchExclusionManageTemplatesMenuItemKey)),
        ).pop();
        await tester.pumpAndSettle();

        // Adding a genuinely unsaved tag causes the save menu item to appear.
        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              key: const ValueKey<String>('with_unsaved'),
              initialExcludedTags: const <String>['纯爱', '未排除标签'],
              recommendController: controller,
              tagCache: tagCache,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(searchExclusionMenuButtonKey));
        await tester.pumpAndSettle();

        expect(
          find.byKey(searchExclusionSaveToPreferencesChipKey),
          findsOneWidget,
        );
      },
    );
  });
}
