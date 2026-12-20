import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/folder_tag_checkpoint.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/whole_folder_scan.dart';

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

ComicSimple _comic(int id, {String title = ''}) => ComicSimple(
      id: id,
      cover: '',
      title: title.isEmpty ? 'work-$id' : title,
      favouriteId: id,
    );

FetchComicResult _page(int page, int maxPage, List<int> ids) =>
    FetchComicResult(
      comics: <ComicSimple>[for (final id in ids) _comic(id)],
      currentPage: page,
      maxPage: maxPage,
    );

String _scope({String style = 'default', int folder = 7, int? maxBooks}) =>
    folderTagCheckpointScopeKey(
      verifiedAccountSiteScope: 'verified-site-account-session',
      styleId: style,
      folderId: folder,
      maxBooks: maxBooks,
    )!;

Future<FolderTagCheckpoint> _open(
  FolderTagCheckpointStore store,
  String scope,
) => store.open(
      scopeKey: scope,
      checkScope: () {},
      nowMs: () => 1700000000000,
    );

void main() {
  test('cancel/error flushes completed tags and restart restores only valid scope',
      () async {
    final kv = _MemoryKv();
    final store = FolderTagCheckpointStore(kv: kv);
    final scope = _scope();
    final checkpoint = await _open(store, scope);
    var active = true;

    await expectLater(
      scanWholeFolder(
        folderId: 7,
        folderName: '恢复测试',
        readPage: (_) async => _page(1, 1, const <int>[1, 2, 3]),
        localTaggedIds: const <int>{},
        checkActive: () {
          if (!active) throw StateError('cancelled');
        },
        readTags: (id) async {
          if (id == 1) active = false;
          return <String>['tag-$id'];
        },
        resolveCachedTags: checkpoint.lookup,
        onTagsFetched: (id, tags) => checkpoint.record(
          id,
          tags,
          checkScope: () {},
        ),
        flushCheckpoint: () => checkpoint.flush(checkScope: () {}),
      ),
      throwsStateError,
    );

    final restored = await _open(store, scope);
    final refetched = <int>[];
    final snapshot = await scanWholeFolder(
      folderId: 7,
      folderName: '恢复测试',
      readPage: (_) async => _page(1, 1, const <int>[1, 2, 3]),
      localTaggedIds: const <int>{},
      checkActive: () {},
      readTags: (id) async {
        refetched.add(id);
        return <String>['tag-$id'];
      },
      resolveCachedTags: restored.lookup,
      onTagsFetched: (id, tags) => restored.record(
        id,
        tags,
        checkScope: () {},
      ),
      flushCheckpoint: () => restored.flush(checkScope: () {}),
    );

    expect(refetched, <int>[2, 3]);
    expect(snapshot.missingTagCount, 0);
    expect(snapshot.fetchedTags.keys, <int>{1, 2, 3});
  });

  test('failed scan flushes before detail error and changed card invalidates tag',
      () async {
    final kv = _MemoryKv();
    final store = FolderTagCheckpointStore(kv: kv);
    final checkpoint = await _open(store, _scope());
    await expectLater(
      scanWholeFolder(
        folderId: 7,
        folderName: '失败测试',
        readPage: (_) async => _page(1, 1, const <int>[10, 11]),
        localTaggedIds: const <int>{},
        checkActive: () {},
        readTags: (id) async {
          if (id == 11) throw StateError('detail failed');
          return const <String>['saved-before-failure'];
        },
        resolveCachedTags: checkpoint.lookup,
        onTagsFetched: (id, tags) => checkpoint.record(
          id,
          tags,
          checkScope: () {},
        ),
        flushCheckpoint: () => checkpoint.flush(checkScope: () {}),
      ),
      throwsStateError,
    );

    final restored = await _open(store, _scope());
    expect(restored.lookup(_comic(10)), <String>['saved-before-failure']);
    expect(restored.lookup(_comic(10, title: 'edited-card')), isNull);
  });

  test('style, folder, and recent-N scopes do not cross-restore', () async {
    final kv = _MemoryKv();
    final store = FolderTagCheckpointStore(kv: kv);
    final scope = _scope(maxBooks: 2);
    final checkpoint = await _open(store, scope);
    checkpoint.lookup(_comic(1));
    await checkpoint.record(
      1,
      const <String>['recent'],
      checkScope: () {},
    );
    await checkpoint.flush(checkScope: () {});

    expect((await _open(store, _scope(maxBooks: 3))).lookup(_comic(1)), isNull);
    expect((await _open(store, _scope(style: 'other', maxBooks: 2)))
        .lookup(_comic(1)), isNull);
    expect((await _open(store, _scope(folder: 8, maxBooks: 2)))
        .lookup(_comic(1)), isNull);
    expect(kv.values.values.join('|'), isNot(contains('verified-site-account-session')));

    final recent = await _open(store, scope);
    final calls = <int>[];
    final snapshot = await scanWholeFolder(
      folderId: 7,
      folderName: '最近两项',
      maxBooks: 2,
      readPage: (page) async => page == 1
          ? _page(1, 2, const <int>[1, 2])
          : _page(2, 2, const <int>[3]),
      localTaggedIds: const <int>{},
      checkActive: () {},
      readTags: (id) async {
        calls.add(id);
        return <String>['not-needed-$id'];
      },
      resolveCachedTags: recent.lookup,
      onTagsFetched: (id, tags) => recent.record(
        id,
        tags,
        checkScope: () {},
      ),
      flushCheckpoint: () => recent.flush(checkScope: () {}),
    );
    expect(calls, <int>[2]);
    expect(snapshot.maxBooks, 2);
    expect(snapshot.taggedWorkIds, <int>[1, 2]);
  });

  test('cancellation after an empty tag read skips tag progress', () async {
    var cancelled = false;
    var progressCalled = false;

    await expectLater(
      scanWholeFolder(
        folderId: 7,
        folderName: '空标签取消测试',
        readPage: (_) async => _page(1, 1, const <int>[1]),
        localTaggedIds: const <int>{},
        checkActive: () {
          if (cancelled) throw StateError('cancelled');
        },
        readTags: (_) async {
          cancelled = true;
          return const <String>[];
        },
        onTagProgress: (_, _) {
          progressCalled = true;
        },
      ),
      throwsStateError,
    );

    expect(progressCalled, isFalse);
  });
}
