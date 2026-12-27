import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/favorite_import/credential_store.dart';
import 'package:wnacg/backend/favorite_import/eh_favorites.dart';
import 'package:wnacg/backend/favorite_import/import_checkpoint.dart';
import 'package:wnacg/backend/favorite_import/pica_client.dart';
import 'package:wnacg/backend/site.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/screens/components/streaming_progress_card.dart';
import 'package:wnacg/screens/eh_cookie_login_screen.dart';
import 'package:wnacg/screens/favorite_import_screen.dart';

class _MemorySecureStorage extends FlutterSecureStorage {
  _MemorySecureStorage() : super();

  final Map<String, String> data = <String, String>{};

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => data[key];

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    data.remove(key);
  }
}

ImportCheckpointStore _memoryCheckpointStore({String initial = ''}) {
  var raw = initial;
  return ImportCheckpointStore(
    read: (_) async => raw,
    write: (_, value) async => raw = value,
  );
}

void main() {
  testWidgets('disables actions while restoring checkpoint', (tester) async {
    final completer = Completer<String>();
    final store = ImportCheckpointStore(
      read: (_) => completer.future,
      write: (_, _) async {},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: FavoriteImportScreen(
          store: store,
          credentials: ExternalCredentialStore(storage: _MemorySecureStorage()),
          wait: (_) async {},
        ),
      ),
    );
    final pullButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '拉取收藏'),
    );
    expect(pullButton.onPressed, isNull);

    completer.complete('');
    await tester.pumpAndSettle();
    final enabledButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '拉取收藏'),
    );
    expect(enabledButton.onPressed, isNotNull);
  });

  testWidgets(
    'hides other-source items on switch and forgets only current source',
    (tester) async {
      final storage = _MemorySecureStorage();
      storage.data[ExternalCredentialStore.picaKey] = '{"token":"p-tok"}';
      storage.data[ExternalCredentialStore.ehKey] =
          '{"cookie":"ipb_member_id=1; ipb_pass_hash=x"}';
      final initial = ImportCheckpoint(
        source: 'pica',
        listName: '外部收藏',
        items: const <ImportItem>[ImportItem(externalId: 'p1', title: '哔咔作品A')],
      ).encode();

      await tester.pumpWidget(
        MaterialApp(
          home: FavoriteImportScreen(
            store: _memoryCheckpointStore(initial: initial),
            credentials: ExternalCredentialStore(storage: storage),
            wait: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('哔咔作品A'), findsOneWidget);

      await tester.tap(find.text('E-Hentai'));
      await tester.pumpAndSettle();
      expect(find.text('哔咔作品A'), findsNothing);
      expect(find.text('忘记当前来源登录信息'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(favoriteImportSavedSessionCardKey),
          matching: find.text('清除凭据'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('清除凭据'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('仅忘记凭据'));
      await tester.pumpAndSettle();

      expect(storage.data.containsKey(ExternalCredentialStore.ehKey), isFalse);
      expect(storage.data.containsKey(ExternalCredentialStore.picaKey), isTrue);
    },
  );

  testWidgets('pauses on pica page mismatch without overwriting checkpoint', (
    tester,
  ) async {
    final storage = _MemorySecureStorage();
    storage.data[ExternalCredentialStore.picaKey] = '{"token":"p-tok"}';
    final saved = <ImportCheckpoint>[];
    var raw = '';
    final store = ImportCheckpointStore(
      read: (_) async => raw,
      write: (_, value) async {
        raw = value;
        final decoded = ImportCheckpoint.decode(value);
        if (decoded != null) {
          saved.add(decoded);
        }
      },
    );
    final mock = MockClient((request) async {
      final page = request.url.queryParameters['page'];
      if (page == '1') {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'code': 200,
              'data': {
                'comics': {
                  'page': 1,
                  'pages': 2,
                  'docs': [
                    {'_id': 'a', 'title': '第一页'},
                  ],
                },
              },
            }),
          ),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }
      // Return wrong page number (1 instead of 2).
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'code': 200,
            'data': {
              'comics': {
                'page': 1,
                'pages': 2,
                'docs': [
                  {'_id': 'a', 'title': '第一页'},
                ],
              },
            },
          }),
        ),
        200,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: FavoriteImportScreen(
          store: store,
          credentials: ExternalCredentialStore(storage: storage),
          picaClient: PicaClient(client: mock),
          wait: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('拉取收藏'));
    await tester.pumpAndSettle();

    expect(find.textContaining('页码与请求不符'), findsOneWidget);
    expect(saved.last.nextPage, 2);
    expect(saved.last.paused, isTrue);
    expect(saved.last.items.length, 1);
  });

  testWidgets('EH page 0 resume and consecutive duplicate page pause', (
    tester,
  ) async {
    final storage = _MemorySecureStorage();
    storage.data[ExternalCredentialStore.ehKey] =
        '{"cookie":"ipb_member_id=1; ipb_pass_hash=x"}';
    final requestedPages = <String?>[];
    final mock = MockClient((request) async {
      requestedPages.add(request.url.queryParameters['page']);
      return http.Response.bytes(
        utf8.encode('''
<html><body>
<a href="https://e-hentai.org/g/12345/abcdef0123/"><div class="glink">重复书</div></a>
<a href="favorites.php?page=2">2</a>
</body></html>
'''),
        200,
        headers: const {'content-type': 'text/html; charset=utf-8'},
      );
    });
    final initial = ImportCheckpoint(
      source: 'eh',
      listName: '外部收藏',
      nextPage: 0,
      pullComplete: false,
    ).encode();

    await tester.pumpWidget(
      MaterialApp(
        home: FavoriteImportScreen(
          store: _memoryCheckpointStore(initial: initial),
          credentials: ExternalCredentialStore(storage: storage),
          ehClient: EhFavoritesClient(client: mock),
          wait: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('拉取收藏'));
    await tester.pumpAndSettle();

    expect(requestedPages, ['0', '1']);
    expect(find.textContaining('连续拉取到重复整页'), findsOneWidget);
  });

  testWidgets('renders 1000-item list and handles retry dialog cleanly', (
    tester,
  ) async {
    final items = <ImportItem>[
      for (var i = 0; i < 1000; i++)
        ImportItem(
          externalId: 'id_$i',
          title: '作品 $i',
          phase: i == 0 ? ImportItemPhase.miss : ImportItemPhase.pending,
          query: '旧词$i',
        ),
    ];
    final initial = ImportCheckpoint(
      source: 'pica',
      listName: '大列表',
      items: items,
      pullComplete: true,
    ).encode();

    await tester.pumpWidget(
      MaterialApp(
        home: FavoriteImportScreen(
          store: _memoryCheckpointStore(initial: initial),
          credentials: ExternalCredentialStore(storage: _MemorySecureStorage()),
          search: (_) async => const <({int id, String title})>[],
          fold: (text) => text,
          wait: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('改词重试'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('改词重试'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '新搜索词');
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(find.text('待匹配'), findsWidgets);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -4000));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'E-Hentai manual cookie import parses multiline text and saves igneous',
    (tester) async {
      final storage = _MemorySecureStorage();
      final credentials = ExternalCredentialStore(storage: storage);

      await tester.pumpWidget(
        MaterialApp(
          home: FavoriteImportScreen(
            store: _memoryCheckpointStore(),
            credentials: credentials,
            wait: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('E-Hentai'));
      await tester.pumpAndSettle();
      expect(find.byKey(ehOpenWebViewLoginKey), findsOneWidget);
      expect(find.byKey(ehOpenManualCookieKey), findsOneWidget);

      await tester.tap(find.byKey(ehOpenManualCookieKey));
      await tester.pumpAndSettle();

      // Missing required fields shows validation error.
      await tester.tap(find.byKey(ehManualCookieSaveKey));
      await tester.pumpAndSettle();
      expect(find.textContaining('请填写必填项'), findsOneWidget);

      // Paste multi-line text with full-width colon, quotes, and unrelated key.
      await tester.enterText(
        find.byKey(ehManualCookiePasteKey),
        'ipb_member_id： "112233"\nipb_pass_hash: \'hash_abc\'\nigneous: ig_999\nfoo: bar',
      );
      await tester.tap(find.byKey(ehManualCookieParseTextKey));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<TextField>(find.byKey(ehManualMemberIdKey))
            .controller!
            .text,
        '112233',
      );
      expect(
        tester
            .widget<TextField>(find.byKey(ehManualPassHashKey))
            .controller!
            .text,
        'hash_abc',
      );
      expect(
        tester
            .widget<TextField>(find.byKey(ehManualIgneousKey))
            .controller!
            .text,
        'ig_999',
      );

      await tester.tap(find.byKey(ehManualCookieSaveKey));
      await tester.pumpAndSettle();

      expect(
        await credentials.readEhCookie(),
        'ipb_member_id=112233; ipb_pass_hash=hash_abc; igneous=ig_999',
      );
      final saved = await credentials.readEhCredentials();
      expect(saved?.igneous, 'ig_999');

      // Forgetting current source clears igneous too.
      expect(find.text('忘记当前来源登录信息'), findsNothing);
      await tester.tap(find.text('清除凭据'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('仅忘记凭据'));
      await tester.pumpAndSettle();

      expect(await credentials.readEhCredentials(), isNull);
      expect(storage.data.containsKey(ExternalCredentialStore.ehKey), isFalse);
    },
  );

  test(
    'E-Hentai WebView helper avoids wv token and allows Cloudflare challenges',
    () {
      final androidUa = buildEhWebViewUserAgent(
        platform: TargetPlatform.android,
      );
      expect(androidUa, isNot(contains('; wv)')));
      expect(androidUa, contains('Chrome/'));

      final iosUa = buildEhWebViewUserAgent(platform: TargetPlatform.iOS);
      expect(iosUa, contains('Mobile/'));

      expect(
        isAllowedEhLoginUrl(Uri.parse('https://e-hentai.org/favorites.php')),
        isTrue,
      );
      expect(
        isAllowedEhLoginUrl(Uri.parse('https://forums.e-hentai.org/index.php')),
        isTrue,
      );
      expect(
        isAllowedEhLoginUrl(
          Uri.parse('https://challenges.cloudflare.com/turnstile'),
        ),
        isTrue,
      );
      expect(
        isAllowedEhLoginUrl(Uri.parse('https://evil.example.com/')),
        isFalse,
      );
      expect(isAllowedEhLoginUrl(Uri.parse('http://e-hentai.org/')), isFalse);
    },
  );

  testWidgets('only the active action button displays its busy label', (
    tester,
  ) async {
    final storage = _MemorySecureStorage();
    storage.data[ExternalCredentialStore.picaKey] = '{"token":"p-tok"}';

    final pullCompleter = Completer<http.Response>();
    final pullClient = MockClient((_) => pullCompleter.future);
    final matchCompleter = Completer<List<({int id, String title})>>();
    final saveReadCompleter = Completer<String?>();
    final listStore = ReadingListStore(
      read: (_) => saveReadCompleter.future,
      write: (_, _) async {},
    );

    final initial = ImportCheckpoint(
      source: 'pica',
      listName: '外部收藏',
      items: const <ImportItem>[
        ImportItem(
          externalId: 'p1',
          title: '测试漫画',
          phase: ImportItemPhase.pending,
        ),
      ],
    ).encode();

    await tester.pumpWidget(
      MaterialApp(
        home: FavoriteImportScreen(
          store: _memoryCheckpointStore(initial: initial),
          credentials: ExternalCredentialStore(storage: storage),
          lists: listStore,
          picaClient: PicaClient(client: pullClient),
          search: (_) => matchCompleter.future,
          fold: (text) => text,
          wait: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1) Pull active -> only pull button shows 拉取中…
    await tester.tap(find.text('拉取收藏'));
    await tester.pump();
    expect(find.text('拉取中…'), findsOneWidget);
    expect(find.text('匹配 WNACG'), findsOneWidget);
    expect(find.text('保存到我的清单'), findsOneWidget);
    expect(find.text('匹配中…'), findsNothing);
    expect(find.text('保存中…'), findsNothing);

    pullCompleter.complete(
      http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'code': 200,
            'data': {
              'comics': {
                'page': 1,
                'pages': 1,
                'docs': [
                  {'_id': 'p1', 'title': '测试漫画'},
                ],
              },
            },
          }),
        ),
        200,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      ),
    );
    await tester.pumpAndSettle();

    // 2) Match active -> only match button shows 匹配中…
    await tester.tap(find.text('匹配 WNACG'));
    await tester.pump();
    expect(find.text('匹配中…'), findsOneWidget);
    expect(find.text('拉取收藏'), findsOneWidget);
    expect(find.text('保存到我的清单'), findsOneWidget);
    expect(find.text('拉取中…'), findsNothing);
    expect(find.text('保存中…'), findsNothing);

    matchCompleter.complete(const <({int id, String title})>[
      (id: 101, title: '测试漫画'),
    ]);
    await tester.pumpAndSettle();

    // 3) Save active -> only save button shows 保存中…
    await tester.tap(find.text('保存到我的清单'));
    await tester.pump();
    expect(find.text('保存中…'), findsOneWidget);
    expect(find.text('拉取收藏'), findsOneWidget);
    expect(find.text('匹配 WNACG'), findsOneWidget);
    expect(find.text('拉取中…'), findsNothing);
    expect(find.text('匹配中…'), findsNothing);

    saveReadCompleter.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('保存到我的清单'), findsOneWidget);
  });

  testWidgets(
    'matching streams live progress, saves every 5 items, and supports pause',
    (tester) async {
      final items = <ImportItem>[
        for (var i = 1; i <= 7; i++)
          ImportItem(externalId: 'id_$i', title: '漫画标题 $i'),
      ];
      final initial = ImportCheckpoint(
        source: 'pica',
        listName: '外部收藏',
        items: items,
        pullComplete: true,
      ).encode();

      var raw = initial;
      final savedSnapshots = <ImportCheckpoint>[];
      final store = ImportCheckpointStore(
        read: (_) async => raw,
        write: (_, value) async {
          raw = value;
          final decoded = ImportCheckpoint.decode(value);
          if (decoded != null) {
            savedSnapshots.add(decoded);
          }
        },
      );

      final completers = <Completer<List<({int id, String title})>>>[
        for (var i = 0; i < 7; i++) Completer<List<({int id, String title})>>(),
      ];
      var searchIndex = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: FavoriteImportScreen(
            store: store,
            credentials: ExternalCredentialStore(
              storage: _MemorySecureStorage(),
            ),
            fold: (text) => text,
            wait: (_) async {},
            search: (_) => completers[searchIndex++].future,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('匹配 WNACG'));
      await tester.pump();

      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text('正在匹配 0 / 7'), findsOneWidget);
      expect(find.textContaining('当前：漫画标题 1'), findsOneWidget);
      expect(find.text('暂停'), findsOneWidget);

      // Complete first 5 items -> should trigger incremental checkpoint save at item 5.
      for (var i = 0; i < 5; i++) {
        completers[i].complete(<({int id, String title})>[
          (id: 200 + i, title: '漫画标题 ${i + 1}'),
        ]);
        await tester.pump();
      }
      expect(find.text('正在匹配 5 / 7'), findsOneWidget);
      expect(find.textContaining('当前：漫画标题 5'), findsOneWidget);
      expect(savedSnapshots.length, 1);
      expect(
        savedSnapshots.first.items
            .where((item) => item.phase == ImportItemPhase.high)
            .length,
        5,
      );
      expect(
        savedSnapshots.first.items
            .where((item) => item.phase == ImportItemPhase.pending)
            .length,
        2,
      );

      // Pause while item 6 is in flight -> finishes item 6 and pauses before item 7.
      await tester.tap(find.text('暂停'));
      await tester.pump();
      completers[5].complete(const <({int id, String title})>[
        (id: 205, title: '漫画标题 6'),
      ]);
      await tester.pumpAndSettle();

      expect(savedSnapshots.length, 2);
      expect(savedSnapshots.last.paused, isTrue);
      expect(
        savedSnapshots.last.items
            .where((item) => item.phase == ImportItemPhase.high)
            .length,
        6,
      );
      expect(
        savedSnapshots.last.items
            .where((item) => item.phase == ImportItemPhase.pending)
            .length,
        1,
      );
    },
  );

  testWidgets(
    'phase filter chips filter items and preserve original indices for choose and retry',
    (tester) async {
      final initial = ImportCheckpoint(
        source: 'pica',
        listName: '外部收藏',
        pullComplete: true,
        items: const <ImportItem>[
          ImportItem(
            externalId: 'h1',
            title: '高置信漫画',
            phase: ImportItemPhase.high,
            wnacgId: 10,
          ),
          ImportItem(
            externalId: 'r1',
            title: '待确认漫画',
            phase: ImportItemPhase.review,
            candidates: <ImportCandidate>[
              ImportCandidate(id: 21, title: '候选一'),
              ImportCandidate(id: 22, title: '候选二'),
            ],
          ),
          ImportItem(
            externalId: 'm1',
            title: '未命中漫画',
            phase: ImportItemPhase.miss,
            query: '旧关键词',
          ),
          ImportItem(
            externalId: 'f1',
            title: '失败漫画',
            phase: ImportItemPhase.failed,
            query: '失败词',
          ),
          ImportItem(
            externalId: 's1',
            title: '已保存漫画',
            phase: ImportItemPhase.saved,
            wnacgId: 30,
          ),
        ],
      ).encode();

      var raw = initial;
      final store = ImportCheckpointStore(
        read: (_) async => raw,
        write: (_, value) async => raw = value,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: FavoriteImportScreen(
            store: store,
            credentials: ExternalCredentialStore(
              storage: _MemorySecureStorage(),
            ),
            fold: (text) => text,
            search: (query) async {
              if (query == '新关键词') {
                return const <({int id, String title})>[
                  (id: 99, title: '新关键词'),
                ];
              }
              return const <({int id, String title})>[];
            },
            wait: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('全部 5'), findsOneWidget);
      expect(find.text('待确认 1'), findsOneWidget);
      expect(find.text('未命中/失败 2'), findsOneWidget);
      expect(find.text('已就绪 2'), findsOneWidget);

      // Filter to 待确认 and choose candidate 22 on original index 1.
      await tester.tap(find.text('待确认 1'));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -160));
      await tester.pumpAndSettle();
      expect(find.text('待确认漫画'), findsOneWidget);
      expect(find.text('高置信漫画'), findsNothing);
      expect(find.text('未命中漫画'), findsNothing);

      await tester.ensureVisible(find.text('选择').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('选择').last);
      await tester.pumpAndSettle();

      var persisted = ImportCheckpoint.decode(raw)!;
      expect(persisted.items[1].wnacgId, 22);
      expect(persisted.items[0].wnacgId, 10);

      // Filter to 未命中/失败 and retry original index 2.
      await tester.tap(find.text('未命中/失败 2'));
      await tester.pumpAndSettle();
      expect(find.text('未命中漫画'), findsOneWidget);
      expect(find.text('待确认漫画'), findsNothing);

      await tester.ensureVisible(find.text('改词重试').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('改词重试').first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '新关键词');
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();

      persisted = ImportCheckpoint.decode(raw)!;
      expect(persisted.items[2].phase, ImportItemPhase.high);
      expect(persisted.items[2].wnacgId, 99);
      expect(persisted.items[2].queryOverride, '新关键词');
      expect(find.text('未命中/失败 1'), findsOneWidget);
      // Retried item stays visible in place with its updated status.
      expect(find.text('未命中漫画'), findsOneWidget);

      // Filter to 已就绪 -> shows high and saved items (now 3 after retry matched).
      await tester.tap(find.text('已就绪 3'));
      await tester.pumpAndSettle();
      expect(find.text('高置信漫画'), findsOneWidget);
      expect(find.text('失败漫画'), findsNothing);
    },
  );

  testWidgets(
    'review match auto-selects first candidate and supports switching or unselecting',
    (tester) async {
      final initial = ImportCheckpoint(
        source: 'pica',
        listName: '外部收藏',
        pullComplete: true,
        items: const <ImportItem>[
          ImportItem(
            externalId: 'r1',
            title: '某部漫画 第一卷',
            phase: ImportItemPhase.pending,
          ),
        ],
      ).encode();

      var raw = initial;
      final store = ImportCheckpointStore(
        read: (_) async => raw,
        write: (_, value) async => raw = value,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: FavoriteImportScreen(
            store: store,
            credentials: ExternalCredentialStore(
              storage: _MemorySecureStorage(),
            ),
            fold: (text) => text,
            wait: (_) async {},
            search: (_) async => const <({int id, String title})>[
              (id: 301, title: '某部漫画 第一卷 汉化A'),
              (id: 302, title: '某部漫画 第一卷 汉化B'),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('匹配 WNACG'));
      await tester.pumpAndSettle();

      var persisted = ImportCheckpoint.decode(raw)!;
      expect(persisted.items.single.phase, ImportItemPhase.review);
      expect(persisted.items.single.wnacgId, 301);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(find.textContaining('待确认 · 已选第 1 项'), findsOneWidget);
      expect(find.text('取消选中'), findsOneWidget);

      // Switch to second candidate.
      await tester.ensureVisible(find.text('选择').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('选择').first);
      await tester.pumpAndSettle();

      persisted = ImportCheckpoint.decode(raw)!;
      expect(persisted.items.single.wnacgId, 302);
      expect(find.textContaining('待确认 · 已选第 2 项'), findsOneWidget);

      // Unselect to skip this item.
      await tester.tap(find.text('取消选中'));
      await tester.pumpAndSettle();

      persisted = ImportCheckpoint.decode(raw)!;
      expect(persisted.items.single.phase, ImportItemPhase.review);
      expect(persisted.items.single.wnacgId, isNull);
      expect(find.text('待确认 · 未选中（保存时跳过）'), findsOneWidget);
    },
  );

  testWidgets(
    'single-item retry shows inline spinner, guards busy state, keeps item visible, and handles challenge pause',
    (tester) async {
      final initial = ImportCheckpoint(
        source: 'pica',
        listName: '外部收藏',
        pullComplete: true,
        items: const <ImportItem>[
          ImportItem(
            externalId: 'm1',
            title: '夜行巡礼：外传合集',
            phase: ImportItemPhase.miss,
            query: '夜行巡礼',
          ),
          ImportItem(
            externalId: 'm2',
            title: '星海观测记录 Vol.2',
            phase: ImportItemPhase.miss,
            query: '星海观测记录',
          ),
        ],
      ).encode();

      var raw = initial;
      final store = ImportCheckpointStore(
        read: (_) async => raw,
        write: (_, value) async => raw = value,
      );
      final firstRetryCompleter = Completer<List<({int id, String title})>>();
      var callCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: FavoriteImportScreen(
            store: store,
            credentials: ExternalCredentialStore(
              storage: _MemorySecureStorage(),
            ),
            fold: (text) => text,
            wait: (_) async {},
            search: (query) {
              callCount++;
              if (callCount == 1) {
                return firstRetryCompleter.future;
              }
              return Future<List<({int id, String title})>>.error(
                const SiteChallengeException('Cloudflare challenge'),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to 未命中/失败 filter before retrying.
      await tester.tap(find.text('未命中/失败 2'));
      await tester.pumpAndSettle();
      expect(find.text('夜行巡礼：外传合集'), findsOneWidget);

      await tester.ensureVisible(find.text('改词重试').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('改词重试').first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '夜行巡礼 外传');
      await tester.tap(find.text('重试'));
      await tester.pump();

      // Inline loading indicator is visible on the retried card and actions are disabled.
      expect(find.text('夜行巡礼：外传合集'), findsOneWidget);
      expect(find.text('正在按「夜行巡礼 外传」重新匹配…'), findsOneWidget);
      final pullButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '拉取收藏'),
      );
      expect(pullButton.onPressed, isNull);

      // Complete search with a high-confidence hit -> stays visible with updated status.
      firstRetryCompleter.complete(const <({int id, String title})>[
        (id: 777, title: '夜行巡礼 外传'),
      ]);
      await tester.pumpAndSettle();

      expect(find.text('夜行巡礼：外传合集'), findsOneWidget);
      expect(find.text('已自动匹配，保存时自动收入'), findsOneWidget);
      expect(find.textContaining('高置信'), findsNothing);
      expect(find.textContaining('已匹配「夜行巡礼：外传合集」'), findsOneWidget);

      // Retry second item and trigger a challenge -> pauses and shows 待匹配 1 chip.
      await tester.ensureVisible(find.text('改词重试').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('改词重试').first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '星海观测');
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();

      final persisted = ImportCheckpoint.decode(raw)!;
      expect(persisted.paused, isTrue);
      expect(persisted.items[1].phase, ImportItemPhase.pending);
      expect(find.text('待匹配 1'), findsOneWidget);
      expect(find.textContaining('站点要求验证'), findsWidgets);

      // Selecting 待匹配 1 shows only the pending item.
      await tester.tap(find.text('待匹配 1'));
      await tester.pumpAndSettle();
      expect(find.text('星海观测记录 Vol.2'), findsOneWidget);
      expect(find.text('夜行巡礼：外传合集'), findsNothing);
    },
  );

  testWidgets(
    'shows saved-session status card without leaking secrets, supports switch/clear, and clears error on source switch',
    (tester) async {
      final storage = _MemorySecureStorage();
      storage.data[ExternalCredentialStore.picaKey] =
          '{"token":"super-secret-pica-token"}';
      storage.data[ExternalCredentialStore.ehKey] =
          '{"cookie":"ipb_member_id=999; ipb_pass_hash=secret-eh-hash"}';

      final pausedCheckpoint = ImportCheckpoint(
        source: 'pica',
        listName: '外部收藏',
        paused: true,
        pauseReason: '哔咔接口超时，请稍后重试',
      ).encode();

      await tester.pumpWidget(
        MaterialApp(
          home: FavoriteImportScreen(
            store: _memoryCheckpointStore(initial: pausedCheckpoint),
            credentials: ExternalCredentialStore(storage: storage),
            wait: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Saved-session card shown; raw token and blank login fields hidden.
      expect(find.byKey(favoriteImportSavedSessionCardKey), findsOneWidget);
      expect(find.textContaining('已保存哔咔登录态'), findsOneWidget);
      expect(find.textContaining('super-secret-pica-token'), findsNothing);
      expect(find.text('哔咔账号（邮箱）'), findsNothing);
      expect(find.text('哔咔接口超时，请稍后重试'), findsOneWidget);

      // Switching account reveals login fields.
      await tester.tap(find.text('切换账号'));
      await tester.pumpAndSettle();
      expect(find.text('哔咔账号（邮箱）'), findsOneWidget);

      // Switching source to E-Hentai immediately clears previous _error and shows EH session card.
      await tester.tap(find.text('E-Hentai'));
      await tester.pumpAndSettle();
      expect(find.text('哔咔接口超时，请稍后重试'), findsNothing);
      expect(find.textContaining('已保存 E-Hentai 登录态'), findsOneWidget);
      expect(find.textContaining('secret-eh-hash'), findsNothing);
      expect(find.byKey(ehOpenWebViewLoginKey), findsNothing);

      // Clearing credentials via card restores E-Hentai login controls.
      await tester.tap(find.text('清除凭据'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('仅忘记凭据'));
      await tester.pumpAndSettle();

      expect(find.byKey(favoriteImportSavedSessionCardKey), findsNothing);
      expect(find.byKey(ehOpenWebViewLoginKey), findsOneWidget);
      expect(find.byKey(ehOpenManualCookieKey), findsOneWidget);
    },
  );

  testWidgets(
    'saving reading list displays persistent post-save banner and SnackBar action to view list or import cloud favorites',
    (tester) async {
      final initial = ImportCheckpoint(
        source: 'pica',
        listName: '我的导入清单',
        pullComplete: true,
        items: const <ImportItem>[
          ImportItem(
            externalId: 'h1',
            title: '高置信漫画A',
            phase: ImportItemPhase.high,
            wnacgId: 1001,
          ),
        ],
      ).encode();

      final listData = <String, String>{};
      final listStore = ReadingListStore(
        read: (key) async => listData[key],
        write: (key, value) async => listData[key] = value,
      );

      String? openedListName;
      String? importedListName;
      List<ReadingListWorkEntry>? importedWorks;

      await tester.pumpWidget(
        MaterialApp(
          home: FavoriteImportScreen(
            store: _memoryCheckpointStore(initial: initial),
            credentials: ExternalCredentialStore(
              storage: _MemorySecureStorage(),
            ),
            lists: listStore,
            wait: (_) async {},
            onOpenReadingList: (_, listName) async {
              openedListName = listName;
            },
            onImportCloudFavorites: (_, listName, works) async {
              importedListName = listName;
              importedWorks = works;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('保存到我的清单'));
      await tester.pumpAndSettle();

      // Persistent inline banner + SnackBar action both visible.
      expect(find.byKey(favoriteImportPostSaveBannerKey), findsOneWidget);
      expect(find.text('已写入「我的导入清单」：新增 1 部'), findsWidgets);
      expect(find.text('查看清单'), findsOneWidget);
      expect(find.text('一键导入云端收藏'), findsOneWidget);
      expect(find.text('导入云端收藏'), findsOneWidget);

      await tester.tap(find.text('查看清单'));
      await tester.pumpAndSettle();
      expect(openedListName, '我的导入清单');

      await tester.tap(find.text('一键导入云端收藏'));
      await tester.pumpAndSettle();
      expect(importedListName, '我的导入清单');
      expect(importedWorks?.map((w) => w.id).toList(), [1001]);
    },
  );

  testWidgets(
    'restoring legacy review checkpoint auto-selects first item, preserves manual unselect on reload, and supports bulk actions',
    (tester) async {
      var raw = jsonEncode(<String, Object?>{
        'source': 'pica',
        'listName': '旧进度',
        'pullComplete': true,
        'items': <Map<String, Object?>>[
          <String, Object?>{
            'externalId': 'r1',
            'title': '待确认甲',
            'phase': 'review',
            'candidates': <Map<String, Object?>>[
              <String, Object?>{'id': 401, 'title': '甲-候选1'},
              <String, Object?>{'id': 402, 'title': '甲-候选2'},
            ],
          },
          <String, Object?>{
            'externalId': 'r2',
            'title': '待确认乙',
            'phase': 'review',
            'wnacgId': 502,
            'candidates': <Map<String, Object?>>[
              <String, Object?>{'id': 501, 'title': '乙-候选1'},
              <String, Object?>{'id': 502, 'title': '乙-候选2'},
            ],
          },
        ],
      });
      final store = ImportCheckpointStore(
        read: (_) async => raw,
        write: (_, value) async => raw = value,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: FavoriteImportScreen(
            key: const ValueKey('first_mount'),
            store: store,
            credentials: ExternalCredentialStore(
              storage: _MemorySecureStorage(),
            ),
            wait: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Legacy r1 auto-selected candidate 401; r2 kept candidate 502.
      var persisted = ImportCheckpoint.decode(raw)!;
      expect(persisted.items[0].wnacgId, 401);
      expect(persisted.items[1].wnacgId, 502);
      expect(find.text('待确认已选 2 / 2'), findsOneWidget);

      // Manually unselect r1.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -240));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消选中').first);
      await tester.pumpAndSettle();

      persisted = ImportCheckpoint.decode(raw)!;
      expect(persisted.items[0].wnacgId, isNull);
      expect(persisted.items[0].choiceCleared, isTrue);

      // Re-mount screen to simulate app restart: r1 MUST stay unselected.
      await tester.pumpWidget(
        MaterialApp(
          home: FavoriteImportScreen(
            key: const ValueKey('second_mount'),
            store: store,
            credentials: ExternalCredentialStore(
              storage: _MemorySecureStorage(),
            ),
            wait: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      persisted = ImportCheckpoint.decode(raw)!;
      expect(persisted.items[0].wnacgId, isNull);
      expect(persisted.items[0].choiceCleared, isTrue);
      expect(persisted.items[1].wnacgId, 502);
      expect(find.text('待确认已选 1 / 2'), findsOneWidget);

      // Tap 「全部选首项」 -> both r1 and r2 select their first candidate.
      await tester.tap(find.byKey(favoriteImportSelectAllReviewFirstKey));
      await tester.pumpAndSettle();
      persisted = ImportCheckpoint.decode(raw)!;
      expect(persisted.items[0].wnacgId, 401);
      expect(persisted.items[1].wnacgId, 501);
      expect(find.text('待确认已选 2 / 2'), findsOneWidget);

      // Tap 「取消全选」 -> both cleared with choiceCleared=true.
      await tester.tap(find.byKey(favoriteImportClearAllReviewKey));
      await tester.pumpAndSettle();
      persisted = ImportCheckpoint.decode(raw)!;
      expect(persisted.items[0].wnacgId, isNull);
      expect(persisted.items[1].wnacgId, isNull);
      expect(persisted.items.every((e) => e.choiceCleared), isTrue);
      expect(find.text('待确认已选 0 / 2'), findsOneWidget);
      expect(find.byKey(favoriteImportClearAllReviewKey), findsNothing);
    },
  );

  testWidgets(
    'AppBar clear records button confirms, cancels running task, clears checkpoint, and keeps credentials',
    (tester) async {
      final storage = _MemorySecureStorage();
      storage.data[ExternalCredentialStore.picaKey] = '{"token":"keep-me"}';
      var raw = ImportCheckpoint(
        source: 'pica',
        listName: '待清空清单',
        items: const <ImportItem>[
          ImportItem(
            externalId: 'p1',
            title: '正在匹配的漫画',
            phase: ImportItemPhase.pending,
          ),
        ],
      ).encode();
      final store = ImportCheckpointStore(
        read: (_) async => raw,
        write: (_, value) async => raw = value,
      );
      final searchCompleter = Completer<List<({int id, String title})>>();

      await tester.pumpWidget(
        MaterialApp(
          home: FavoriteImportScreen(
            store: store,
            credentials: ExternalCredentialStore(storage: storage),
            fold: (text) => text,
            wait: (_) async {},
            search: (_) => searchCompleter.future,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(favoriteImportClearRecordsKey), findsOneWidget);
      expect(find.text('正在匹配的漫画'), findsOneWidget);

      // Start matching, then clear records while it is still running.
      await tester.tap(find.text('匹配 WNACG'));
      await tester.pump();
      expect(find.text('匹配中…'), findsOneWidget);

      await tester.tap(find.byKey(favoriteImportClearRecordsKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('清除导入记录？'), findsOneWidget);

      await tester.tap(find.text('确认清除'));
      await tester.pumpAndSettle();

      expect(raw, isEmpty);
      expect(find.text('正在匹配的漫画'), findsNothing);
      expect(find.byKey(favoriteImportClearRecordsKey), findsNothing);
      expect(
        storage.data[ExternalCredentialStore.picaKey],
        '{"token":"keep-me"}',
      );

      // Completing the old in-flight search must NOT resurrect the checkpoint.
      searchCompleter.complete(const <({int id, String title})>[
        (id: 999, title: '正在匹配的漫画'),
      ]);
      await tester.pumpAndSettle();
      expect(raw, isEmpty);
      expect(find.text('正在匹配的漫画'), findsNothing);
    },
  );

  testWidgets(
    'signed-out state hides credential clear button, uses plain Chinese copy, and forget dialog shows 忘记并清空进度',
    (tester) async {
      final storage = _MemorySecureStorage();
      final store = _memoryCheckpointStore();

      await tester.pumpWidget(
        MaterialApp(
          home: FavoriteImportScreen(
            store: store,
            credentials: ExternalCredentialStore(storage: storage),
            wait: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Signed-out state shows zero credential-clear buttons.
      expect(find.byKey(favoriteImportSavedSessionCardKey), findsNothing);
      expect(find.text('清除凭据'), findsNothing);
      expect(find.text('忘记当前来源登录信息'), findsNothing);

      // E-Hentai signed-out controls use plain Chinese instead of WebView jargon.
      await tester.tap(find.text('E-Hentai'));
      await tester.pumpAndSettle();
      expect(find.text('网页登录'), findsOneWidget);
      expect(find.textContaining('内置网页'), findsOneWidget);
      expect(find.textContaining('WebView'), findsNothing);
      expect(find.text('清除凭据'), findsNothing);
      expect(find.text('忘记当前来源登录信息'), findsNothing);

      // Signed-in state with same-source progress shows single clear button & updated dialog copy.
      storage.data[ExternalCredentialStore.ehKey] =
          '{"cookie":"ipb_member_id=1; ipb_pass_hash=x"}';
      final ehProgress = ImportCheckpoint(
        source: 'eh',
        listName: '外部收藏',
        items: const <ImportItem>[
          ImportItem(
            externalId: 'e1',
            title: '已匹配作品',
            phase: ImportItemPhase.high,
            wnacgId: 10,
          ),
        ],
      ).encode();

      await tester.pumpWidget(
        MaterialApp(
          home: FavoriteImportScreen(
            key: const ValueKey('signed_in_eh'),
            store: _memoryCheckpointStore(initial: ehProgress),
            credentials: ExternalCredentialStore(storage: storage),
            wait: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(favoriteImportSavedSessionCardKey), findsOneWidget);
      expect(find.text('清除凭据'), findsOneWidget);
      expect(find.text('忘记当前来源登录信息'), findsNothing);
      expect(find.text('已自动匹配，保存时自动收入'), findsOneWidget);
      expect(find.textContaining('高置信'), findsNothing);

      await tester.tap(find.text('清除凭据'));
      await tester.pumpAndSettle();
      expect(find.text('取消'), findsOneWidget);
      expect(find.text('忘记并清空进度'), findsOneWidget);
      expect(find.text('仅忘记凭据'), findsOneWidget);
      expect(find.text('仅忘记并重新开始'), findsNothing);
      expect(find.textContaining('内置浏览器登录状态'), findsOneWidget);
      expect(find.textContaining('WebView'), findsNothing);

      await tester.tap(find.text('忘记并清空进度'));
      await tester.pumpAndSettle();
      expect(storage.data.containsKey(ExternalCredentialStore.ehKey), isFalse);
      expect(find.text('已匹配作品'), findsNothing);
    },
  );

  testWidgets(
    'pull renders inline StreamingProgressCard with indeterminate bar and inline pause (no AppBar pause)',
    (tester) async {
      final storage = _MemorySecureStorage();
      storage.data[ExternalCredentialStore.picaKey] = '{"token":"p-tok"}';
      final page1Completer = Completer<http.Response>();
      final mockClient = MockClient((_) => page1Completer.future);

      await tester.pumpWidget(
        MaterialApp(
          home: FavoriteImportScreen(
            store: _memoryCheckpointStore(),
            credentials: ExternalCredentialStore(storage: storage),
            picaClient: PicaClient(client: mockClient),
            wait: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('拉取收藏'));
      await tester.pump();

      expect(find.byType(StreamingProgressCard), findsOneWidget);
      final indicator = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(indicator.value, isNull);
      expect(find.text('正在拉取收藏 · 已获取 0 条'), findsOneWidget);
      expect(find.textContaining('已自动保存进度'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(StreamingProgressCard),
          matching: find.text('暂停'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byType(AppBar), matching: find.text('暂停')),
        findsNothing,
      );

      // Pause inline while pull is in flight.
      await tester.tap(
        find.descendant(
          of: find.byType(StreamingProgressCard),
          matching: find.text('暂停'),
        ),
      );
      await tester.pump();
      expect(find.text('正在暂停…'), findsOneWidget);

      page1Completer.complete(
        http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'code': 200,
              'data': {
                'comics': {
                  'page': 1,
                  'pages': 2,
                  'docs': [
                    {'_id': 'a', 'title': '第一页'},
                  ],
                },
              },
            }),
          ),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(StreamingProgressCard), findsNothing);
      expect(find.text('已暂停'), findsOneWidget);
    },
  );
}
