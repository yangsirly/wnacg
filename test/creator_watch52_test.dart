import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/lab/discover/creator_watch_screen.dart';

void main() {
  group('literal artist title evidence', () {
    test('finds parentheses after event markers; never suggests circle/uploader', () {
      expect(suggestArtistFromTitle('(C100) [日本語] [Circle (Artist)] work'), 'Artist');
      expect(suggestArtistFromTitle('【社团（画师）】作品'), '画师');
      expect(suggestArtistFromTitle('[Artist] work'), isNull);
      expect(suggestArtistFromTitle('[Uploader (Artist)] work'), isNull);
      expect(suggestArtistFromTitle('[翻译组 (Translator)]'), isNull);
      expect(suggestArtistFromTitle('[Circle (Artist)] [翻译组 (Translator)]'), 'Artist');
      expect(suggestArtistFromTitle('[AUTHOR: Artist] work'), 'Artist');
      expect(suggestArtistFromTitle('作者：Artist'), 'Artist');
    });

    test('literal patterns, aliases, and separate evidence; no regex execution', () {
      final artist = WatchedArtist(name: 'A.*', aliases: const ['Other']);
      expect(matchCreatorTitle('[Circle (A.*)] work', artist)?.evidence,
          CreatorTitleEvidence.artistMarker);
      expect(matchCreatorTitle('A.* — work', artist)?.evidence,
          CreatorTitleEvidence.titleOnly);
      expect(matchCreatorTitle('Axxxx — work', artist), isNull);
      expect(matchCreatorTitle('PrefixA.*Suffix', artist), isNull);
      expect(matchCreatorTitle('[Circle (Other)] another work', artist)?.alias, 'Other');
      expect(matchCreatorTitle('[Circle (Different)] work', artist), isNull);
      expect(matchCreatorTitle('[Uploader (A.*)] work', artist), isNull);
      expect(matchCreatorTitle('uploader: A.*', artist), isNull);
      expect(matchCreatorTitle('[translator: Other] work', artist), isNull);
      expect(matchCreatorTitle('[Circle (Other)] work', WatchedArtist(name: 'Circle')), isNull);
      expect(matchCreatorTitle('[AUTHOR: Other] work', artist)?.evidence,
          CreatorTitleEvidence.artistMarker);
      expect(matchCreatorTitle('author: A.*', artist)?.alias, 'A.*');
    });

    test('strict CJK, ASCII and alias boundaries, not substrings', () {
      final artist = WatchedArtist(name: 'Art', aliases: const ['山田']);
      for (final title in ['Artful', 'Art2', 'Art_2', '山田太郎', '前山田', '[山田太郎]']) {
        expect(matchCreatorTitle(title, artist), isNull, reason: title);
      }
      expect(matchCreatorTitle('[山田] title', artist), isNull,
          reason: 'a bare bracket label has no reliable role');
      expect(matchCreatorTitle('[Circle (山田)] title', artist)?.evidence,
          CreatorTitleEvidence.artistMarker);
      expect(matchCreatorTitle('art: unrelated title', artist), isNotNull);
      expect(matchCreatorTitle('[AUTHOR: Art] work', artist)?.evidence,
          CreatorTitleEvidence.artistMarker);
      expect(matchCreatorTitle('【作者：山田】作品', artist)?.alias, '山田');
      for (final title in [
        '[AUTHOR: Artful] work', '[AUTHOR: 山田太郎] work',
        '[translator: Art] work', '[Uploader (Art)] work',
        '[AUTHOR: Art_2] work', '[AUTHOR: Art2] work',
      ]) {
        expect(matchCreatorTitle(title, artist), isNull, reason: title);
      }
      expect(matchCreatorTitle(List.filled(1001, 'a').join(), artist), isNull);
    });

    test('confirmation model normalizes aliases and rejects unbounded input', () {
      final artist = WatchedArtist(name: ' Art ', aliases: const ['art', ' Other ', 'other']);
      expect(artist.name, 'Art');
      expect(artist.aliases, ['Other']);
      expect(() => WatchedArtist(name: ' '), throwsFormatException);
      expect(() => WatchedArtist(name: 'A', aliases: List.filled(13, 'B')), throwsFormatException);
    });
  });

  group('bounded local persistence, no I/O beyond injected memory KV', () {
    test('deduplicates across separate works, preserves seen, survives reload', () async {
      final memory = _Memory();
      final controller = memory.controller();
      addTearDown(controller.dispose);
      await controller.saveArtist(WatchedArtist(name: 'Art'));
      await observeLoadedCreatorPage([
        _comic(1, '[Circle (Art)] first work'),
        _comic(1, '[Circle (Art)] duplicate'),
        _comic(2, '[Uploader (Art)] false'),
        _comic(3, 'Artless false'),
        _comic(4, '[Circle (Art)] different work'),
        _comic(0, '[Circle (Art)] invalid'),
      ], controller: controller);
      await _settle(controller);
      expect(controller.state!.hits.map((h) => h.id), [4, 1]);
      expect(controller.state!.hits.every((h) => !h.seen), isTrue);
      final writes = memory.writes;
      await controller.observeLoaded([_comic(1, '[Circle (Art)] duplicate')]);
      await _settle(controller);
      expect(memory.writes, writes);
      await controller.enterHit(1);
      final reloaded = memory.controller();
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.state!.hits.map((h) => h.id), [4, 1]);
      expect(reloaded.state!.hits.singleWhere((h) => h.id == 1).seen, isTrue);
      expect(reloaded.state!.hits.singleWhere((h) => h.id == 4).seen, isFalse);
    });

    test('lazy initialization, opt-in matching and serialized interleaved changes', () async {
      final memory = _Memory();
      final controller = memory.controller();
      addTearDown(controller.dispose);
      expect(memory.reads, 0);
      await controller.observeLoaded([_comic(1, 'Art')]);
      await _settle(controller);
      expect(memory.reads, 1);
      expect(memory.writes, 0);
      await controller.saveArtist(WatchedArtist(name: 'Art'));
      await Future.wait<void>([
        controller.observeLoaded([_comic(1, '[Circle (Art)] first')]),
        controller.enterHit(1),
        controller.saveArtist(WatchedArtist(name: 'art', aliases: const ['Alias'])),
      ]);
      await _settle(controller);
      expect(memory.reads, 1);
      expect(controller.state!.authors.single.name, 'Art');
      expect(controller.state!.authors.single.aliases, ['Alias']);
      expect(controller.state!.hits.single.seen, isTrue);
    });

    test('uninitialized and loaded-empty observation does not enumerate cards or do I/O', () async {
      final memory = _Memory();
      final controller = memory.controller();
      addTearDown(controller.dispose);
      var scans = 0;
      Iterable<ComicSimple> page() sync* {
        scans++;
        yield _comic(1, 'Art');
      }
      for (var i = 0; i < 5; i++) {
        await observeLoadedCreatorPage(page(), controller: controller);
      }
      await _settle(controller);
      expect(memory.reads, 1);
      expect(controller.state!.authors, isEmpty);
      expect(scans, 1);
      for (var i = 0; i < 5; i++) {
        await controller.observeLoaded(page());
      }
      expect(scans, 1);
      expect(memory.reads, 1);
      expect(memory.writes, 0);
    });

    test('observation completion does not wait for blocked persistence', () async {
      final memory = _Memory();
      final controller = memory.controller();
      addTearDown(controller.dispose);
      await controller.saveArtist(WatchedArtist(name: 'Art'));
      final gate = Completer<void>();
      memory.writeGate = gate;
      try {
        await observeLoadedCreatorPage([_comic(1, '[AUTHOR: Art] work')],
            controller: controller);
        expect(gate.isCompleted, isFalse);
        expect(controller.state!.hits, isEmpty);
      } finally {
        gate.complete();
      }
      await _settle(controller);
      expect(controller.state!.hits.single.id, 1);
    });

    test('repeated nonmatches do not write; explicit alias edits reset observation cache', () async {
      final memory = _Memory();
      final controller = memory.controller();
      addTearDown(controller.dispose);
      await controller.saveArtist(WatchedArtist(name: 'Art'));
      final comic = _comic(1, '[AUTHOR: Other] first');
      await controller.observeLoaded([comic]);
      await _settle(controller);
      final writes = memory.writes;
      await controller.observeLoaded([comic]);
      await _settle(controller);
      expect(memory.writes, writes);
      await controller.saveArtist(WatchedArtist(name: 'Art'));
      await controller.observeLoaded([comic]);
      await _settle(controller);
      expect(memory.writes, writes);
      await controller.saveArtist(WatchedArtist(name: 'Art', aliases: const ['Other']));
      await controller.observeLoaded([comic]);
      await _settle(controller);
      expect(controller.state!.hits.single.matchedAlias, 'Other');
      expect(memory.writes, writes + 2);
    });

    test('failed observation writes are swallowed and later pages can retry', () async {
      final memory = _Memory();
      final controller = memory.controller();
      addTearDown(controller.dispose);
      await controller.saveArtist(WatchedArtist(name: 'Art'));
      memory.failWrite = true;
      await controller.observeLoaded([_comic(1, 'Art work')]);
      await _settle(controller);
      expect(controller.state!.hits, isEmpty);
      expect(memory.writes, 1);
      memory.failWrite = false;
      await controller.observeLoaded([_comic(1, 'Art work')]);
      await _settle(controller);
      expect(controller.state!.hits.single.id, 1);
    });

    test('failed lazy load is cached across page completions', () async {
      final memory = _Memory()..raw = 'bad json';
      final controller = memory.controller();
      addTearDown(controller.dispose);
      for (var i = 0; i < 5; i++) {
        await observeLoadedCreatorPage([_comic(i + 1, 'Art work')],
            controller: controller);
      }
      await _settle(controller);
      expect(memory.reads, 1);
      expect(controller.state, isNull);
      for (var i = 0; i < 5; i++) {
        await observeLoadedCreatorPage([_comic(i + 10, 'Art work')],
            controller: controller);
      }
      await _settle(controller);
      expect(memory.reads, 1);
    });

    test('persisted watches activate after explicit feature entry', () async {
      final memory = _Memory();
      final writer = memory.controller();
      addTearDown(writer.dispose);
      await writer.saveArtist(WatchedArtist(name: 'Art'));
      final reader = memory.controller();
      addTearDown(reader.dispose);
      await reader.load();
      expect(memory.reads, 2);
      await reader.observeLoaded([_comic(1, 'Art first'), _comic(2, 'Art second')]);
      await _settle(reader);
      expect(reader.state!.hits.map((h) => h.id), [2, 1]);
      await reader.deleteArtist('Art');
      await reader.observeLoaded([_comic(3, 'Art third')]);
      expect(memory.reads, 2);
      expect(reader.state!.hits, isEmpty);
    });

    test('caps authors, pages and retained evidence without silently dropping watches', () async {
      final memory = _Memory();
      final controller = memory.controller();
      addTearDown(controller.dispose);
      await controller.saveArtist(WatchedArtist(name: 'Art'));
      await controller.observeLoaded(List.generate(210, (i) => _comic(i + 1, 'Art work $i')));
      await _settle(controller);
      expect(controller.state!.hits.length, 200);
      expect(controller.state!.hits.any((h) => h.id == 201), isFalse);
      await controller.observeLoaded(List.generate(200, (i) => _comic(i + 201, 'Art work $i')));
      await _settle(controller);
      expect(controller.state!.hits.length, creatorWatchMaxHits);
      expect(controller.state!.hits.first.id, 400);
      expect(controller.state!.hits.last.id, 161);
      var state = CreatorWatchState();
      for (var i = 0; i < creatorWatchMaxAuthors; i++) {
        state = state.withAuthor(WatchedArtist(name: 'Artist $i'));
      }
      expect(() => state.withAuthor(WatchedArtist(name: 'overflow')), throwsFormatException);
      expect(state.authors.length, creatorWatchMaxAuthors);
    });

    test('failed writes preserve last good state and do not poison the queue', () async {
      final memory = _Memory();
      final controller = memory.controller();
      addTearDown(controller.dispose);
      await controller.saveArtist(WatchedArtist(name: 'Art'));
      memory.failWrite = true;
      await expectLater(controller.deleteArtist('Art'), throwsStateError);
      expect(controller.state!.authors.single.name, 'Art');
      memory.failWrite = false;
      await controller.observeLoaded([_comic(1, 'Art work')]);
      await controller.deleteArtist('Art');
      expect(controller.state!.authors, isEmpty);
      expect(controller.state!.hits, isEmpty);
    });

    test('unsupported and corrupt persisted data are not silently replaced', () async {
      for (final raw in ['bad json', '{"v":2,"authors":[],"hits":[]}', '{"v":1}']) {
        final memory = _Memory()..raw = raw;
        final controller = memory.controller();
        await expectLater(controller.load(), throwsFormatException);
        expect(memory.writes, 0);
        controller.dispose();
      }
    });
  });

  testWidgets('candidate rendering/search never marks seen; explicit entry does', (tester) async {
    final memory = _Memory();
    final controller = memory.controller();
    final lookups = <String>[];
    final entries = <int>[];
    await controller.saveArtist(WatchedArtist(name: 'Art'));
    await controller.observeLoaded([_comic(7, '[Circle (Art)] separate work')]);
    await tester.pumpWidget(MaterialApp(home: CreatorWatchScreen(
      controller: controller,
      onLookup: (keyword) async { lookups.add(keyword); },
      onOpenHit: (hit) async { entries.add(hit.id); },
    )));
    await tester.pumpAndSettle();
    expect(controller.state!.hits.single.seen, isFalse);
    expect(lookups, isEmpty);
    await tester.tap(find.byTooltip('按 Art 主动搜索作品'));
    await tester.pumpAndSettle();
    expect(lookups, ['Art']);
    expect(controller.state!.hits.single.seen, isFalse);
    await tester.tap(find.byIcon(Icons.fiber_new_outlined).first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('creator-hit-7')), findsOneWidget);
    expect(controller.state!.hits.single.seen, isFalse);
    await tester.tap(find.byKey(const ValueKey('creator-hit-7')));
    await tester.pumpAndSettle();
    expect(entries, [7]);
    expect(controller.state!.hits.single.seen, isTrue);
    await tester.tap(find.byIcon(Icons.visibility_outlined).first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('creator-hit-7')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('confirmation required for deletion; cancellation retains evidence', (tester) async {
    final memory = _Memory();
    final controller = memory.controller();
    await controller.saveArtist(WatchedArtist(name: 'Art'));
    await controller.observeLoaded([_comic(7, 'Art work')]);
    await tester.pumpWidget(MaterialApp(home: CreatorWatchScreen(controller: controller)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('删除关注'));
    await tester.tap(find.text('删除关注'));
    await tester.pumpAndSettle();
    expect(controller.state!.authors, hasLength(1));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(controller.state!.hits, hasLength(1));
    await tester.tap(find.text('删除关注'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(controller.state!.authors, isEmpty);
    expect(controller.state!.hits, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('title suggestion requires explicit name/alias confirmation', (tester) async {
    final memory = _Memory();
    final controller = memory.controller();
    await tester.pumpWidget(MaterialApp(home: CreatorWatchScreen(
      controller: controller, suggestedName: 'Artist',
    )));
    await tester.pumpAndSettle();
    expect(controller.state!.authors, isEmpty);
    await tester.tap(find.text('核对标题中的画师候选：Artist'));
    await tester.pumpAndSettle();
    expect(controller.state!.authors, isEmpty);
    final nameField = tester.widget<TextField>(find.byType(TextField).first);
    expect(nameField.controller!.text, 'Artist');
    await tester.enterText(find.byType(TextField).last, 'Alias，Other');
    await tester.ensureVisible(find.text('已核对，保存关注'));
    await tester.tap(find.text('已核对，保存关注'));
    await tester.pumpAndSettle();
    expect(controller.state!.authors.single.name, 'Artist');
    expect(controller.state!.authors.single.aliases, ['Alias', 'Other']);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
}

// Explicit feature load is serialized behind any queued observation write.
Future<void> _settle(CreatorWatchController controller) async {
  try {
    await controller.load();
  } catch (_) {
    // Drain a failed background observation without turning it into a test fetch failure.
  }
}

ComicSimple _comic(int id, String title) => ComicSimple(
  id: id, cover: 'https://example.test/$id.jpg', title: title, favouriteId: 0,
);

class _Memory {
  String raw = '';
  int reads = 0;
  int writes = 0;
  bool failWrite = false;
  Completer<void>? writeGate;

  CreatorWatchController controller() => CreatorWatchController(
    repository: CreatorWatchRepository(
      read: (key) async {
        expect(key, CreatorWatchRepository.storageKey);
        reads++;
        return raw;
      },
      write: (key, value) async {
        expect(key, CreatorWatchRepository.storageKey);
        if (failWrite) throw StateError('injected write failure');
        final gate = writeGate;
        if (gate != null) await gate.future;
        writes++;
        raw = value;
      },
    ),
  );
}
