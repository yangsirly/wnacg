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

  testWidgets('hides other-source items on switch and forgets only current source', (tester) async {
    final storage = _MemorySecureStorage();
    storage.data[ExternalCredentialStore.picaKey] = '{"token":"p-tok"}';
    storage.data[ExternalCredentialStore.ehKey] =
        '{"cookie":"ipb_member_id=1; ipb_pass_hash=x"}';
    final initial = ImportCheckpoint(
      source: 'pica',
      listName: '外部收藏',
      items: const <ImportItem>[
        ImportItem(externalId: 'p1', title: '哔咔作品A'),
      ],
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

    await tester.tap(find.text('忘记当前来源登录信息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅忘记凭据'));
    await tester.pumpAndSettle();

    expect(storage.data.containsKey(ExternalCredentialStore.ehKey), isFalse);
    expect(storage.data.containsKey(ExternalCredentialStore.picaKey), isTrue);
  });

  testWidgets('pauses on pica page mismatch without overwriting checkpoint', (tester) async {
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

  testWidgets('EH page 0 resume and consecutive duplicate page pause', (tester) async {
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

  testWidgets('renders 1000-item list and handles retry dialog cleanly', (tester) async {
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

  testWidgets('E-Hentai manual cookie import parses multiline text and saves igneous', (tester) async {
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
      tester.widget<TextField>(find.byKey(ehManualMemberIdKey)).controller!.text,
      '112233',
    );
    expect(
      tester.widget<TextField>(find.byKey(ehManualPassHashKey)).controller!.text,
      'hash_abc',
    );
    expect(
      tester.widget<TextField>(find.byKey(ehManualIgneousKey)).controller!.text,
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
    await tester.tap(find.text('忘记当前来源登录信息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅忘记凭据'));
    await tester.pumpAndSettle();

    expect(await credentials.readEhCredentials(), isNull);
    expect(storage.data.containsKey(ExternalCredentialStore.ehKey), isFalse);
  });

  test('E-Hentai WebView helper avoids wv token and allows Cloudflare challenges', () {
    final androidUa = buildEhWebViewUserAgent(platform: TargetPlatform.android);
    expect(androidUa, isNot(contains('; wv)')));
    expect(androidUa, contains('Chrome/'));

    final iosUa = buildEhWebViewUserAgent(platform: TargetPlatform.iOS);
    expect(iosUa, contains('Mobile/'));

    expect(isAllowedEhLoginUrl(Uri.parse('https://e-hentai.org/favorites.php')), isTrue);
    expect(isAllowedEhLoginUrl(Uri.parse('https://forums.e-hentai.org/index.php')), isTrue);
    expect(isAllowedEhLoginUrl(Uri.parse('https://challenges.cloudflare.com/turnstile')), isTrue);
    expect(isAllowedEhLoginUrl(Uri.parse('https://evil.example.com/')), isFalse);
    expect(isAllowedEhLoginUrl(Uri.parse('http://e-hentai.org/')), isFalse);
  });
}
