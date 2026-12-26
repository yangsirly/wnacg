import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/convert.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/lab/discover/creator_watch_screen.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';

void main() {
  group('literal artist title evidence', () {
    test(
      'finds parentheses after event markers; never suggests circle/uploader',
      () {
        expect(
          suggestArtistFromTitle('(C100) [日本語] [Circle (Artist)] work'),
          'Artist',
        );
        expect(suggestArtistFromTitle('【社团（画师）】作品'), '画师');
        expect(suggestArtistFromTitle('[Artist] work'), isNull);
        expect(suggestArtistFromTitle('[Uploader (Artist)] work'), isNull);
        expect(suggestArtistFromTitle('[翻译组 (Translator)]'), isNull);
        expect(
          suggestArtistFromTitle('[Circle (Artist)] [翻译组 (Translator)]'),
          'Artist',
        );
        expect(suggestArtistFromTitle('[AUTHOR: Artist] work'), 'Artist');
        expect(suggestArtistFromTitle('作者：Artist'), 'Artist');
      },
    );

    test(
      'literal patterns, aliases, and separate evidence; no regex execution',
      () {
        final artist = WatchedArtist(name: 'A.*', aliases: const ['Other']);
        expect(
          matchCreatorTitle('[Circle (A.*)] work', artist)?.evidence,
          CreatorTitleEvidence.artistMarker,
        );
        expect(
          matchCreatorTitle('A.* — work', artist)?.evidence,
          CreatorTitleEvidence.titleOnly,
        );
        expect(matchCreatorTitle('Axxxx — work', artist), isNull);
        expect(matchCreatorTitle('PrefixA.*Suffix', artist), isNull);
        expect(
          matchCreatorTitle('[Circle (Other)] another work', artist)?.alias,
          'Other',
        );
        expect(matchCreatorTitle('[Circle (Different)] work', artist), isNull);
        expect(matchCreatorTitle('[Uploader (A.*)] work', artist), isNull);
        expect(matchCreatorTitle('uploader: A.*', artist), isNull);
        expect(matchCreatorTitle('[translator: Other] work', artist), isNull);
        expect(
          matchCreatorTitle(
            '[Circle (Other)] work',
            WatchedArtist(name: 'Circle'),
          ),
          isNull,
        );
        expect(
          matchCreatorTitle('[AUTHOR: Other] work', artist)?.evidence,
          CreatorTitleEvidence.artistMarker,
        );
        expect(matchCreatorTitle('author: A.*', artist)?.alias, 'A.*');
      },
    );

    test('strict CJK, ASCII and alias boundaries, not substrings', () {
      final artist = WatchedArtist(name: 'Art', aliases: const ['山田']);
      for (final title in [
        'Artful',
        'Art2',
        'Art_2',
        '山田太郎',
        '前山田',
        '[山田太郎]',
      ]) {
        expect(matchCreatorTitle(title, artist), isNull, reason: title);
      }
      expect(
        matchCreatorTitle('[山田] title', artist),
        isNull,
        reason: 'a bare bracket label has no reliable role',
      );
      expect(
        matchCreatorTitle('[Circle (山田)] title', artist)?.evidence,
        CreatorTitleEvidence.artistMarker,
      );
      expect(matchCreatorTitle('art: unrelated title', artist), isNotNull);
      expect(
        matchCreatorTitle('[AUTHOR: Art] work', artist)?.evidence,
        CreatorTitleEvidence.artistMarker,
      );
      expect(matchCreatorTitle('【作者：山田】作品', artist)?.alias, '山田');
      for (final title in [
        '[AUTHOR: Artful] work',
        '[AUTHOR: 山田太郎] work',
        '[translator: Art] work',
        '[Uploader (Art)] work',
        '[AUTHOR: Art_2] work',
        '[AUTHOR: Art2] work',
      ]) {
        expect(matchCreatorTitle(title, artist), isNull, reason: title);
      }
      expect(matchCreatorTitle(List.filled(1001, 'a').join(), artist), isNull);
    });

    test(
      'confirmation model normalizes aliases and rejects unbounded input',
      () {
        final artist = WatchedArtist(
          name: ' Art ',
          aliases: const ['art', ' Other ', 'other'],
        );
        expect(artist.name, 'Art');
        expect(artist.aliases, ['Other']);
        expect(() => WatchedArtist(name: ' '), throwsFormatException);
        expect(
          () => WatchedArtist(name: 'A', aliases: List.filled(13, 'B')),
          throwsFormatException,
        );
      },
    );
  });

  group('bounded local persistence, no I/O beyond injected memory KV', () {
    test(
      'deduplicates across separate works, preserves seen, survives reload',
      () async {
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
        expect(
          reloaded.state!.hits.singleWhere((h) => h.id == 4).seen,
          isFalse,
        );
      },
    );

    test(
      'lazy initialization, opt-in matching and serialized interleaved changes',
      () async {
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
          controller.saveArtist(
            WatchedArtist(name: 'art', aliases: const ['Alias']),
          ),
        ]);
        await _settle(controller);
        expect(memory.reads, 1);
        expect(controller.state!.authors.single.name, 'Art');
        expect(controller.state!.authors.single.aliases, ['Alias']);
        expect(controller.state!.hits.single.seen, isTrue);
      },
    );

    test(
      'uninitialized and loaded-empty observation does not enumerate cards or do I/O',
      () async {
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
      },
    );

    test(
      'observation completion does not wait for blocked persistence',
      () async {
        final memory = _Memory();
        final controller = memory.controller();
        addTearDown(controller.dispose);
        await controller.saveArtist(WatchedArtist(name: 'Art'));
        final gate = Completer<void>();
        memory.writeGate = gate;
        try {
          await observeLoadedCreatorPage([
            _comic(1, '[AUTHOR: Art] work'),
          ], controller: controller);
          expect(gate.isCompleted, isFalse);
          expect(controller.state!.hits, isEmpty);
        } finally {
          gate.complete();
        }
        await _settle(controller);
        expect(controller.state!.hits.single.id, 1);
      },
    );

    test(
      'repeated nonmatches do not write; explicit alias edits reset observation cache',
      () async {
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
        await controller.saveArtist(
          WatchedArtist(name: 'Art', aliases: const ['Other']),
        );
        await controller.observeLoaded([comic]);
        await _settle(controller);
        expect(controller.state!.hits.single.matchedAlias, 'Other');
        expect(memory.writes, writes + 2);
      },
    );

    test(
      'failed observation writes are swallowed and later pages can retry',
      () async {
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
      },
    );

    test('failed lazy load is cached across page completions', () async {
      final memory = _Memory()..raw = 'bad json';
      final controller = memory.controller();
      addTearDown(controller.dispose);
      for (var i = 0; i < 5; i++) {
        await observeLoadedCreatorPage([
          _comic(i + 1, 'Art work'),
        ], controller: controller);
      }
      await _settle(controller);
      expect(memory.reads, 1);
      expect(controller.state, isNull);
      for (var i = 0; i < 5; i++) {
        await observeLoadedCreatorPage([
          _comic(i + 10, 'Art work'),
        ], controller: controller);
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
      await reader.observeLoaded([
        _comic(1, 'Art first'),
        _comic(2, 'Art second'),
      ]);
      await _settle(reader);
      expect(reader.state!.hits.map((h) => h.id), [2, 1]);
      await reader.deleteArtist('Art');
      await reader.observeLoaded([_comic(3, 'Art third')]);
      expect(memory.reads, 2);
      expect(reader.state!.hits, isEmpty);
    });

    test(
      'caps authors, pages and retained evidence without silently dropping watches',
      () async {
        final memory = _Memory();
        final controller = memory.controller();
        addTearDown(controller.dispose);
        await controller.saveArtist(WatchedArtist(name: 'Art'));
        await controller.observeLoaded(
          List.generate(210, (i) => _comic(i + 1, 'Art work $i')),
        );
        await _settle(controller);
        expect(controller.state!.hits.length, 200);
        expect(controller.state!.hits.any((h) => h.id == 201), isFalse);
        await controller.observeLoaded(
          List.generate(200, (i) => _comic(i + 201, 'Art work $i')),
        );
        await _settle(controller);
        expect(controller.state!.hits.length, creatorWatchMaxHits);
        expect(controller.state!.hits.first.id, 400);
        expect(controller.state!.hits.last.id, 161);
        var state = CreatorWatchState();
        for (var i = 0; i < creatorWatchMaxAuthors; i++) {
          state = state.withAuthor(WatchedArtist(name: 'Artist $i'));
        }
        expect(
          () => state.withAuthor(WatchedArtist(name: 'overflow')),
          throwsFormatException,
        );
        expect(state.authors.length, creatorWatchMaxAuthors);
      },
    );

    test(
      'failed writes preserve last good state and do not poison the queue',
      () async {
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
      },
    );

    test(
      'unsupported and corrupt persisted data are not silently replaced',
      () async {
        for (final raw in [
          'bad json',
          '{"v":2,"authors":[],"hits":[]}',
          '{"v":1}',
        ]) {
          final memory = _Memory()..raw = raw;
          final controller = memory.controller();
          await expectLater(controller.load(), throwsFormatException);
          expect(memory.writes, 0);
          controller.dispose();
        }
      },
    );
  });

  testWidgets(
    'candidate rendering/search never marks seen; explicit entry does',
    (tester) async {
      final memory = _Memory();
      final controller = memory.controller();
      final lookups = <String>[];
      final entries = <int>[];
      await controller.saveArtist(WatchedArtist(name: 'Art'));
      await controller.observeLoaded([
        _comic(7, '[Circle (Art)] separate work'),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: CreatorWatchScreen(
            controller: controller,
            onLookup: (keyword) async {
              lookups.add(keyword);
            },
            onOpenHit: (hit) async {
              entries.add(hit.id);
            },
          ),
        ),
      );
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
    },
  );

  testWidgets(
    'confirmation required for deletion; cancellation retains evidence',
    (tester) async {
      final memory = _Memory();
      final controller = memory.controller();
      await controller.saveArtist(WatchedArtist(name: 'Art'));
      await controller.observeLoaded([_comic(7, 'Art work')]);
      await tester.pumpWidget(
        MaterialApp(home: CreatorWatchScreen(controller: controller)),
      );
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
    },
  );

  testWidgets('title suggestion requires explicit name/alias confirmation', (
    tester,
  ) async {
    final memory = _Memory();
    final controller = memory.controller();
    await tester.pumpWidget(
      MaterialApp(
        home: CreatorWatchScreen(
          controller: controller,
          suggestedName: 'Artist',
        ),
      ),
    );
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

  group('structured title candidates (needs review)', () {
    test(
      'retains both bracket prefix and paren alias candidate with source offsets',
      () {
        const title = '[作者(别名)]标题';
        final candidates = parseCreatorTitleCandidates(title);
        expect(candidates, hasLength(2));
        expect(candidates[0].value, '作者');
        expect(candidates[0].kind, CreatorCandidateKind.bracketPrefix);
        expect(candidates[0].label, '方括号前项');
        expect(title.substring(candidates[0].start, candidates[0].end), '作者');
        expect(candidates[1].value, '别名');
        expect(candidates[1].kind, CreatorCandidateKind.parenAliasCandidate);
        expect(candidates[1].label, '圆括号别名候选');
        expect(title.substring(candidates[1].start, candidates[1].end), '别名');
        expect(candidates[0].groupIndex, candidates[1].groupIndex);
        // Legacy helper keeps returning paren item for compatibility.
        expect(suggestArtistFromTitle(title), '别名');
      },
    );

    test(
      'supports [社团(画师)]标题 and fullwidth punctuation without losing compatibility',
      () {
        const asciiTitle = '[社团(画师)]标题';
        final ascii = parseCreatorTitleCandidates(asciiTitle);
        expect(ascii.map((e) => (e.value, e.kind)), [
          ('社团', CreatorCandidateKind.bracketPrefix),
          ('画师', CreatorCandidateKind.parenAliasCandidate),
        ]);
        expect(suggestArtistFromTitle(asciiTitle), '画师');

        const fullTitle = '【作者（别名）】标题';
        final full = parseCreatorTitleCandidates(fullTitle);
        expect(full, hasLength(2));
        expect(fullTitle.substring(full[0].start, full[0].end), '作者');
        expect(fullTitle.substring(full[1].start, full[1].end), '别名');
        expect(full[0].kind, CreatorCandidateKind.bracketPrefix);
        expect(full[1].kind, CreatorCandidateKind.parenAliasCandidate);

        const mixedTitle = '【作者(别名)】标题';
        final mixed = parseCreatorTitleCandidates(mixedTitle);
        expect(mixed, hasLength(2));
        expect(mixedTitle.substring(mixed[0].start, mixed[0].end), '作者');
        expect(mixedTitle.substring(mixed[1].start, mixed[1].end), '别名');
      },
    );

    test(
      'bare brackets become review candidates; explicit author keeps offset; roles skipped',
      () {
        const bareEn = '[Artist] work';
        final en = parseCreatorTitleCandidates(bareEn);
        expect(en, hasLength(1));
        expect(en.single.value, 'Artist');
        expect(en.single.kind, CreatorCandidateKind.bareBracket);
        expect(en.single.label, '方括号候选');
        expect(bareEn.substring(en.single.start, en.single.end), 'Artist');
        expect(suggestArtistFromTitle(bareEn), isNull);

        const bareZh = '[作者] 作品';
        final zh = parseCreatorTitleCandidates(bareZh);
        expect(zh.single.value, '作者');
        expect(zh.single.kind, CreatorCandidateKind.bareBracket);

        const explicitEn = '[AUTHOR: Artist] work';
        final exEn = parseCreatorTitleCandidates(explicitEn);
        expect(exEn.single.value, 'Artist');
        expect(exEn.single.kind, CreatorCandidateKind.explicitAuthor);
        expect(
          explicitEn.substring(exEn.single.start, exEn.single.end),
          'Artist',
        );

        const explicitZh = '【作者：山田】作品';
        final exZh = parseCreatorTitleCandidates(explicitZh);
        expect(exZh.single.value, '山田');
        expect(exZh.single.kind, CreatorCandidateKind.explicitAuthor);
        expect(explicitZh.substring(exZh.single.start, exZh.single.end), '山田');

        const explicitPlain = '作者：Artist';
        final exPlain = parseCreatorTitleCandidates(explicitPlain);
        expect(exPlain.single.value, 'Artist');
        expect(exPlain.single.kind, CreatorCandidateKind.explicitAuthor);
        expect(
          explicitPlain.substring(exPlain.single.start, exPlain.single.end),
          'Artist',
        );

        for (final skipped in [
          '[Uploader (Artist)] work',
          '[翻译组 (Translator)]',
          '[某汉化组] 作品',
          '【上传者】作品',
        ]) {
          expect(
            parseCreatorTitleCandidates(skipped),
            isEmpty,
            reason: skipped,
          );
        }

        const mixed = '[作者(别名)] [翻译组 (Translator)] 作品';
        final mixedCandidates = parseCreatorTitleCandidates(mixed);
        expect(mixedCandidates.map((e) => e.value), ['作者', '别名']);
      },
    );

    test(
      'keeps unsplit multi-alias candidate intact and rejects overlong title',
      () {
        const multi = '[作者(别名1 / 别名2)]标题';
        final candidates = parseCreatorTitleCandidates(multi);
        expect(candidates.map((e) => e.value), ['作者', '别名1 / 别名2']);
        expect(
          parseCreatorTitleCandidates(List.filled(1001, 'a').join()),
          isEmpty,
        );
      },
    );

    test(
      'list observation matches saved name/alias against structured and bare bracket candidates',
      () async {
        final memory = _Memory();
        final controller = memory.controller();
        addTearDown(controller.dispose);
        await controller.saveArtist(
          WatchedArtist(name: '作者', aliases: const ['别名']),
        );
        await controller.observeLoaded([
          _comic(10, '[作者(其他)] 作品一'),
          _comic(11, '[社团(别名)] 作品二'),
          _comic(12, '[作者] 裸括号候选命中'),
          _comic(13, '[上传者(作者)] 跳过角色'),
          _comic(14, '[翻译组(别名)] 跳过角色'),
        ]);
        await _settle(controller);
        final hits = controller.state!.hits;
        expect(hits.map((h) => h.id), [12, 11, 10]);
        expect(hits.singleWhere((h) => h.id == 10).matchedAlias, '作者');
        expect(
          hits.singleWhere((h) => h.id == 10).evidence,
          CreatorTitleEvidence.titleOnly,
        );
        expect(hits.singleWhere((h) => h.id == 11).matchedAlias, '别名');
        expect(
          hits.singleWhere((h) => h.id == 11).evidence,
          CreatorTitleEvidence.artistMarker,
        );
        expect(hits.singleWhere((h) => h.id == 12).matchedAlias, '作者');
        expect(
          hits.singleWhere((h) => h.id == 12).evidence,
          CreatorTitleEvidence.titleOnly,
        );
      },
    );

    test(
      'bare bracket matching and role exclusions in matchWatchedCreatorTitle vs strict matchCreatorTitle',
      () {
        final artist = WatchedArtist(name: '山田');
        expect(matchCreatorTitle('[山田] title', artist), isNull);
        expect(matchCreatorTitle('【山田】 title', artist), isNull);

        final half = matchWatchedCreatorTitle('[山田] title', artist);
        expect(half?.alias, '山田');
        expect(half?.evidence, CreatorTitleEvidence.titleOnly);

        final full = matchWatchedCreatorTitle('【山田】 title', artist);
        expect(full?.alias, '山田');
        expect(full?.evidence, CreatorTitleEvidence.titleOnly);

        for (final excluded in [
          '[漢化組 (山田)] title',
          '[汉化组 (山田)] title',
          '[翻译组 (山田)] title',
          '[Uploader (山田)] title',
          '[上传者] title',
          '[山田太郎] title',
        ]) {
          expect(
            matchWatchedCreatorTitle(excluded, artist),
            isNull,
            reason: excluded,
          );
        }
      },
    );

    test(
      'OpenCC t2s Chinese script folding matches Traditional and Simplified variants across all title positions',
      () async {
        final zhConverter = ZhConverter.fromDictionaries(
          phrasesText: '畫師\t画师\n漢化組\t汉化组\n社團\t社团\n',
          charactersText: '畫\t画\n師\t师\n體\t体\n',
        );
        final simplifiedArtist = WatchedArtist(name: '画师');
        final traditionalArtist = WatchedArtist(name: '畫師');

        // Without converter, cross-script does not match.
        expect(
          matchWatchedCreatorTitle('[Circle (畫師)] title', simplifiedArtist),
          isNull,
        );
        expect(
          matchWatchedCreatorTitle('[畫師] title', simplifiedArtist),
          isNull,
        );

        // Artist marker (Traditional title, Simplified artist & reverse).
        expect(
          matchWatchedCreatorTitle(
            '[Circle (畫師)] title',
            simplifiedArtist,
            zhConverter: zhConverter,
          )?.evidence,
          CreatorTitleEvidence.artistMarker,
        );
        expect(
          matchWatchedCreatorTitle(
            '[AUTHOR: 畫師] title',
            simplifiedArtist,
            zhConverter: zhConverter,
          )?.evidence,
          CreatorTitleEvidence.artistMarker,
        );
        expect(
          matchWatchedCreatorTitle(
            '[Circle (画师)] title',
            traditionalArtist,
            zhConverter: zhConverter,
          )?.evidence,
          CreatorTitleEvidence.artistMarker,
        );

        // Structured bracket prefix.
        expect(
          matchWatchedCreatorTitle(
            '[畫師 (其他)] title',
            simplifiedArtist,
            zhConverter: zhConverter,
          )?.evidence,
          CreatorTitleEvidence.titleOnly,
        );

        // Bare bracket (halfwidth and fullwidth).
        expect(
          matchWatchedCreatorTitle(
            '[畫師] title',
            simplifiedArtist,
            zhConverter: zhConverter,
          )?.evidence,
          CreatorTitleEvidence.titleOnly,
        );
        expect(
          matchWatchedCreatorTitle(
            '【画师】 title',
            traditionalArtist,
            zhConverter: zhConverter,
          )?.evidence,
          CreatorTitleEvidence.titleOnly,
        );

        // Plain title text with word boundaries.
        expect(
          matchWatchedCreatorTitle(
            '畫師 — 作品',
            simplifiedArtist,
            zhConverter: zhConverter,
          )?.evidence,
          CreatorTitleEvidence.titleOnly,
        );
        expect(
          matchWatchedCreatorTitle(
            '畫師太郎 — 作品',
            simplifiedArtist,
            zhConverter: zhConverter,
          ),
          isNull,
        );

        // Role-excluded brackets still rejected even with converter.
        expect(
          matchWatchedCreatorTitle(
            '[漢化組 (畫師)] title',
            simplifiedArtist,
            zhConverter: zhConverter,
          ),
          isNull,
        );

        // CreatorWatchState.observe with explicit zhConverter.
        final observed = CreatorWatchState(authors: [simplifiedArtist])
            .observe([
              _comic(201, '[畫師] 繁體裸括號'),
              _comic(202, '[社團 (畫師)] 繁體括號'),
              _comic(203, '[漢化組 (畫師)] 排除角色'),
            ], zhConverter: zhConverter);
        expect(observed.hits.map((h) => h.id), [202, 201]);
        expect(
          observed.hits.singleWhere((h) => h.id == 201).evidence,
          CreatorTitleEvidence.titleOnly,
        );
        expect(
          observed.hits.singleWhere((h) => h.id == 202).evidence,
          CreatorTitleEvidence.artistMarker,
        );

        // CreatorWatchController reuses discoverMatcherProvider when loaded.
        discoverMatcherProvider.resetForTest(converter: zhConverter);
        addTearDown(() => discoverMatcherProvider.resetForTest());
        final memory = _Memory();
        final controller = memory.controller();
        addTearDown(controller.dispose);
        await controller.saveArtist(simplifiedArtist);
        await controller.observeLoaded([_comic(301, '[畫師] 共享轉換器命中')]);
        await _settle(controller);
        expect(controller.state!.hits.single.id, 301);
        expect(
          controller.state!.hits.single.evidence,
          CreatorTitleEvidence.titleOnly,
        );
      },
    );

    test(
      'scoreWatchedCreatorBoost handles empty inputs, precedence, deduplication, and marker-first ordering',
      () {
        expect(scoreWatchedCreatorBoost('', [WatchedArtist(name: 'Art')]), (
          boost: 0.0,
          matchedCreators: const <String>[],
        ));
        expect(scoreWatchedCreatorBoost('[Circle (Art)] work', const []), (
          boost: 0.0,
          matchedCreators: const <String>[],
        ));
        expect(
          scoreWatchedCreatorBoost('Unrelated work', [
            WatchedArtist(name: 'Art'),
          ]),
          (boost: 0.0, matchedCreators: const <String>[]),
        );

        // Title/bare-bracket match gets title boost (+0.20).
        final bareResult = scoreWatchedCreatorBoost('[山田] 作品', [
          WatchedArtist(name: '山田'),
        ]);
        expect(bareResult.boost, creatorWatchTitleBoost);
        expect(bareResult.matchedCreators, ['山田']);
        expect(
          () => bareResult.matchedCreators.add('x'),
          throwsUnsupportedError,
        );

        // Marker match precedes title match and wins max boost (+0.35),
        // with case-insensitive deduplication.
        final combined = scoreWatchedCreatorBoost(
          '[CircleAlpha (MarkerArtist)] TitleArtist',
          [
            WatchedArtist(name: 'TitleArtist'),
            WatchedArtist(name: 'CircleAlpha'),
            WatchedArtist(name: 'MarkerArtist'),
            WatchedArtist(name: 'markerartist'),
          ],
        );
        expect(combined.boost, creatorWatchMarkerBoost);
        expect(combined.matchedCreators, [
          'MarkerArtist',
          'TitleArtist',
          'CircleAlpha',
        ]);
      },
    );
  });

  testWidgets(
    'candidate chips allow picking primary name, setting alias, or canceling',
    (tester) async {
      const title = '[作者(别名)]标题';
      final candidates = parseCreatorTitleCandidates(title);
      final memory = _Memory();
      final controller = memory.controller();
      await tester.pumpWidget(
        MaterialApp(
          home: CreatorWatchScreen(
            controller: controller,
            suggestedName:
                suggestArtistFromTitle(title) ?? candidates.first.value,
            titleCandidates: candidates,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.state!.authors, isEmpty);

      // Open editor and cancel -> nothing saved.
      await tester.tap(find.text('核对标题候选（需要核对，共 2 项）'));
      await tester.pumpAndSettle();
      expect(find.text('标题候选（需要核对，未自动确认）：'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('creator-candidate-primary-0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('creator-candidate-primary-1')),
        findsOneWidget,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(controller.state!.authors, isEmpty);

      // Reopen, choose bracket prefix as primary, set paren candidate as alias, save.
      await tester.tap(find.text('核对标题候选（需要核对，共 2 项）'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('creator-candidate-primary-0')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('creator-candidate-alias-别名')),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('已核对，保存关注'));
      await tester.tap(find.text('已核对，保存关注'));
      await tester.pumpAndSettle();
      expect(controller.state!.authors.single.name, '作者');
      expect(controller.state!.authors.single.aliases, ['别名']);

      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );

  testWidgets(
    'CreatorWatchButton renders for bare bracket and hides for skipped role',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                CreatorWatchButton(title: '[Artist] work'),
                CreatorWatchButton(title: '[翻译组 (Translator)] work'),
              ],
            ),
          ),
        ),
      );
      expect(find.text('核对并关注画师'), findsOneWidget);
    },
  );

  testWidgets(
    'detail page gating uses parseCreatorTitleCandidates for bare and dual candidates',
    (tester) async {
      const bareTitle = '[Artist] work';
      const dualTitle = '[社团(画师)]标题';
      const skippedTitle = '[翻译组 (Translator)] work';
      expect(suggestArtistFromTitle(bareTitle), isNull);
      expect(parseCreatorTitleCandidates(bareTitle), hasLength(1));
      expect(parseCreatorTitleCandidates(dualTitle), hasLength(2));
      expect(parseCreatorTitleCandidates(skippedTitle), isEmpty);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                CreatorWatchButton(title: bareTitle),
                CreatorWatchButton(title: dualTitle),
                CreatorWatchButton(title: skippedTitle),
              ],
            ),
          ),
        ),
      );
      expect(find.text('核对并关注画师'), findsNWidgets(2));

      final detailSource = File(
        'lib/screens/comic_info_screen.dart',
      ).readAsStringSync();
      expect(detailSource, isNot(contains('suggestArtistFromTitle')));
      expect(
        detailSource,
        contains('if (parseCreatorTitleCandidates(comic.title).isNotEmpty)'),
      );
    },
  );

  group('Solution 3: Creator Watch retry recovery and account scope reset', () {
    testWidgets(
      'CreatorWatchScreen Retry clears cached read failure via forceRetry: true while passive observeLoaded keeps failure cached',
      (tester) async {
        final memory = _Memory()..raw = 'corrupt json';
        final controller = memory.controller();
        addTearDown(controller.dispose);

        // Passive observations fail once and cache the failure (no retry storm).
        for (var i = 0; i < 3; i++) {
          await observeLoadedCreatorPage([
            _comic(i + 1, '[Art] title'),
          ], controller: controller);
        }
        await _settle(controller);
        expect(memory.reads, 1);

        // Opening CreatorWatchScreen retries explicitly (forceRetry: true), still fails while corrupt.
        await tester.pumpWidget(
          MaterialApp(home: CreatorWatchScreen(controller: controller)),
        );
        await tester.pumpAndSettle();
        expect(find.text('本地关注读取失败，未覆盖已有数据。'), findsOneWidget);
        expect(find.text('重试'), findsOneWidget);
        expect(memory.reads, 2);

        // Storage recovers; tapping Retry clears cached failure and loads artist.
        memory.raw = jsonEncode(<String, Object?>{
          'v': 1,
          'authors': <Map<String, Object?>>[
            <String, Object?>{'name': 'RecoveredArt', 'aliases': <String>[]},
          ],
          'hits': const <Object>[],
        });
        await tester.tap(find.text('重试'));
        await tester.pumpAndSettle();

        expect(memory.reads, 3);
        expect(find.text('RecoveredArt'), findsOneWidget);
        expect(find.text('本地关注读取失败，未覆盖已有数据。'), findsNothing);
      },
    );

    test(
      'observeLoaded validates active storage key on scope switch without opening Discover',
      () async {
        var currentScope = 'acct_alpha';
        final kv = <String, String>{
          creatorWatchStorageKeyForScope('acct_alpha'): '',
          creatorWatchStorageKeyForScope('acct_beta'): jsonEncode(
            <String, Object?>{
              'v': 1,
              'authors': <Map<String, Object?>>[
                <String, Object?>{'name': 'BetaArt', 'aliases': <String>[]},
              ],
              'hits': const <Object>[],
            },
          ),
        };
        var reads = 0;
        final controller = CreatorWatchController(
          repository: CreatorWatchRepository(
            read: (key) async {
              reads++;
              return kv[key] ?? '';
            },
            write: (key, value) async => kv[key] = value,
            scopeProvider: () => currentScope,
          ),
        );
        addTearDown(controller.dispose);

        // Account A loads empty (and would short-circuit further observations on A).
        await controller.observeLoaded([_comic(10, '[BetaArt] work')]);
        await _settle(controller);
        expect(reads, 1);
        expect(controller.state!.authors, isEmpty);

        // Switch to Account B without opening Discover or calling reloadForScopeChange.
        currentScope = 'acct_beta';
        await controller.observeLoaded([_comic(10, '[BetaArt] work')]);
        await _settle(controller);

        expect(reads, 2);
        expect(controller.state!.authors.single.name, 'BetaArt');
        expect(controller.state!.hits.single.id, 10);
      },
    );

    test(
      'handleAccountSessionChanged completes pending observation completers and prevents stale in-flight read from overwriting new scope',
      () async {
        var currentScope = 'acct_a';
        final readGate = Completer<void>();
        final kv = <String, String>{
          creatorWatchStorageKeyForScope('acct_a'): jsonEncode(
            <String, Object?>{
              'v': 1,
              'authors': <Map<String, Object?>>[
                <String, Object?>{'name': 'AlphaArt', 'aliases': <String>[]},
              ],
              'hits': const <Object>[],
            },
          ),
          creatorWatchStorageKeyForScope('acct_b'): jsonEncode(
            <String, Object?>{
              'v': 1,
              'authors': <Map<String, Object?>>[
                <String, Object?>{'name': 'BetaArt', 'aliases': <String>[]},
              ],
              'hits': const <Object>[],
            },
          ),
        };
        var gateConsumed = false;
        final controller = CreatorWatchController(
          repository: CreatorWatchRepository(
            read: (key) async {
              if (!gateConsumed) {
                gateConsumed = true;
                await readGate.future;
              }
              return kv[key] ?? '';
            },
            write: (key, value) async => kv[key] = value,
            scopeProvider: () => currentScope,
          ),
        );
        addTearDown(controller.dispose);

        // Start an observation that blocks inside repository.load() on acct_a.
        final pendingA = controller.observeLoaded([
          _comic(1, '[AlphaArt] work'),
        ]);
        final pendingQueued = controller.observeLoaded([
          _comic(2, '[AlphaArt] second'),
        ]);

        // Switch account and reset session while acct_a read is still in-flight.
        currentScope = 'acct_b';
        var notified = 0;
        controller.addListener(() => notified++);
        await controller.handleAccountSessionChanged();
        expect(notified, 1);

        // Queued observation completer must resolve immediately without hanging.
        await pendingQueued.timeout(const Duration(seconds: 2));

        // Unblock the old in-flight acct_a read; it must not pollute acct_b state.
        readGate.complete();
        await pendingA.timeout(const Duration(seconds: 2));
        expect(controller.state, isNull);

        // Loading acct_b yields BetaArt.
        final beta = await controller.load();
        expect(beta.authors.single.name, 'BetaArt');
      },
    );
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
  id: id,
  cover: 'https://example.test/$id.jpg',
  title: title,
  favouriteId: 0,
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
