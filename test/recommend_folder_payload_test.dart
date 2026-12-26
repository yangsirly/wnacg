import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/whole_folder_scan.dart';

class _MemoryKv implements RecommendKvStore {
  String value = '';
  int writes = 0;

  @override
  Future<String> read(String key) async => value;

  @override
  Future<void> write(String key, String next) async {
    value = next;
    writes++;
  }
}

ComicSimple _comic(int id) =>
    ComicSimple(id: id, cover: '', title: 'synthetic-$id', favouriteId: id);

FetchComicResult _page(int page, int maxPage, int start, int count) =>
    FetchComicResult(
      comics: <ComicSimple>[
        for (var id = start; id < start + count; id++) _comic(id),
      ],
      currentPage: page,
      maxPage: maxPage,
    );

const _oversizedWorkCount = 4000;
const _oversizedTagsPerWork = 20;
final _oversizedCjkSuffix = List<String>.filled(16, '甲').join();

List<String> _oversizedTagsFor(int workId) => <String>[
  for (var slot = 0; slot < _oversizedTagsPerWork; slot++)
    '$workId-$slot-$_oversizedCjkSuffix',
];

void main() {
  test('whole-folder scan retains and returns more than 500 works', () async {
    final snapshot = await scanWholeFolder(
      folderId: 9,
      folderName: 'synthetic folder',
      readPage: (page) async => _page(page, 7, (page - 1) * 100 + 1, 100),
      localTaggedIds: <int>{for (var id = 1; id <= 620; id++) id},
      cachedTags: <int, List<String>>{
        for (var id = 621; id <= 700; id++) id: const <String>['cached'],
      },
      checkActive: () {},
    );

    expect(snapshot.taggedWorkIds, hasLength(700));
    expect(snapshot.missingTagCount, 0);
    expect(maxWholeFolderWorks, 100000);
  });

  test('stores and reloads several thousand CJK fetched-tag records', () async {
    final kv = _MemoryKv();
    final store = RecommendStore(kv: kv, nowMs: () => 1700000000000);
    await store.setEnabled(true);
    const workCount = 1600;
    final ids = List<int>.generate(workCount, (index) => index + 1);
    final tags = <int, List<String>>{
      for (final id in ids) id: const <String>['少女漫画', '短篇故事', '日常生活'],
    };
    await store.saveFolderSnapshot(
      RecommendFolderSnapshot(
        folderId: 9,
        folderName: 'CJK sample',
        taggedWorkIds: ids,
        missingTagCount: 0,
        wholeFolder: true,
        fetchedTags: tags,
      ),
    );

    final inspection = await store.inspectState();
    expect(inspection.isHealthy, isTrue);
    expect(inspection.state.folderSnapshot!.fetchedTags, hasLength(workCount));
    expect(maxWholeFolderFetchedTagBytes, 4 * 1024 * 1024);
  });

  test('scan rejects fetched metadata over budget without truncation', () async {
    final cachedTags = <int, List<String>>{
      for (var id = 1; id <= _oversizedWorkCount; id++)
        id: _oversizedTagsFor(id),
    };

    // Prove the input remains distinct after the production normalization cap;
    // a long shared prefix would otherwise collapse/truncate into a small
    // payload and make this boundary check meaningless.
    var normalizedBytes = 0;
    for (final entry in cachedTags.entries) {
      final normalized = normalizeRecommendTagList(entry.value);
      expect(normalized, hasLength(_oversizedTagsPerWork));
      expect(normalized.toSet(), hasLength(_oversizedTagsPerWork));
      expect(
        normalized.every((tag) => tag.startsWith('${entry.key}-')),
        isTrue,
      );
      normalizedBytes += estimateRecommendFetchedTagEntryBytes(
        entry.key,
        normalized,
      );
    }
    expect(_oversizedWorkCount, lessThanOrEqualTo(maxWholeFolderWorks));
    expect(normalizedBytes, greaterThan(maxWholeFolderFetchedTagBytes));

    await expectLater(
      () => scanWholeFolder(
        folderId: 8,
        folderName: 'synthetic large folder',
        readPage: (page) async => _page(page, 8, (page - 1) * 500 + 1, 500),
        localTaggedIds: const <int>{},
        cachedTags: cachedTags,
        checkActive: () {},
      ),
      throwsFormatException,
    );
  });

  test(
    'oversized fetched metadata is rejected without replacing snapshot',
    () async {
      final kv = _MemoryKv();
      final store = RecommendStore(kv: kv, nowMs: () => 1700000000000);
      await store.setEnabled(true);
      await store.saveFolderSnapshot(
        const RecommendFolderSnapshot(
          folderId: 1,
          folderName: 'prior',
          taggedWorkIds: <int>[1],
          missingTagCount: 0,
          wholeFolder: true,
        ),
      );
      final previousPayload = kv.value;
      final previousWrites = kv.writes;

      final ids = List<int>.generate(6000, (index) => index + 1);
      final longCjkTag = List<String>.filled(60, '甲').join();
      final largeTags = <String>[for (var i = 0; i < 4; i++) '$longCjkTag$i'];
      final tags = <int, List<String>>{for (final id in ids) id: largeTags};
      await expectLater(
        () => store.saveFolderSnapshot(
          RecommendFolderSnapshot(
            folderId: 2,
            folderName: 'oversized metadata',
            taggedWorkIds: ids,
            missingTagCount: 0,
            wholeFolder: true,
            fetchedTags: tags,
          ),
        ),
        throwsArgumentError,
      );
      expect(kv.value, previousPayload);
      expect(kv.writes, previousWrites);
    },
  );

  test(
    'oversized fetched metadata in stored JSON is rejected on load',
    () async {
      final longCjkTag = List<String>.filled(60, '甲').join();
      final largeTags = <String>[for (var i = 0; i < 4; i++) '$longCjkTag$i'];
      final rawTags = <String, Object?>{
        for (var id = 1; id <= 6000; id++) '$id': largeTags,
      };
      final ids = List<int>.generate(6000, (index) => index + 1);
      final kv = _MemoryKv()
        ..value = jsonEncode(<String, Object?>{
          'v': 1,
          'enabled': true,
          'folder': <String, Object?>{
            'fid': 3,
            'name': 'synthetic',
            'ids': ids,
            'miss': 0,
            'fp': 1,
            'mp': 1,
            'whole': true,
            'ftags': rawTags,
          },
        });

      final inspection = await RecommendStore(kv: kv).inspectState();
      expect(inspection.isHealthy, isFalse);
      expect(inspection.issue, isA<RecommendStorageException>());
      expect(
        inspection.issue!.kind,
        RecommendStorageErrorKind.invalidStructure,
      );
      expect(kv.writes, 0);
    },
  );

  test(
    'feedback, JSON round-trip, and folder fetchedTags preserve up to 40 tags and drop tag 41',
    () async {
      final raw45Tags = List<String>.generate(45, (i) => 'tag_${i + 1}');
      expect(normalizeRecommendTagList(raw45Tags), hasLength(40));
      expect(normalizeRecommendTagList(raw45Tags).last, 'tag_40');

      final entry = RecommendFeedbackEntry.fromJson(101, <String, Object?>{
        'v': 1,
        'tags': raw45Tags,
        'at': 1700000000000,
      });
      expect(entry.tags, hasLength(40));
      expect(entry.tags.last, 'tag_40');

      final sanitizedFolderTags = sanitizeRecommendFolderFetchedTags(
        <int, List<String>>{101: raw45Tags},
        allowedWorkIds: const <int>{101},
      );
      expect(sanitizedFolderTags[101], hasLength(40));
      expect(sanitizedFolderTags[101]!.last, 'tag_40');

      final kv = _MemoryKv();
      final store = RecommendStore(kv: kv, nowMs: () => 1700000000000);
      await store.setEnabled(true);
      await store.setFeedback(
        workId: 101,
        vote: TagFeedbackVote.like,
        tags: raw45Tags,
      );
      await store.saveFolderSnapshot(
        RecommendFolderSnapshot(
          folderId: 7,
          folderName: '40-tag folder',
          taggedWorkIds: const <int>[101],
          missingTagCount: 0,
          wholeFolder: true,
          fetchedTags: <int, List<String>>{101: raw45Tags},
        ),
      );

      final reloaded = (await RecommendStore(kv: kv).inspectState()).state;
      expect(reloaded.feedback[101]?.tags, hasLength(40));
      expect(reloaded.feedback[101]?.tags.last, 'tag_40');
      expect(reloaded.folderSnapshot?.fetchedTags[101], hasLength(40));
      expect(reloaded.folderSnapshot?.fetchedTags[101]!.last, 'tag_40');
    },
  );
}
