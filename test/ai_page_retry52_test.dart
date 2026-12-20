import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/screens/components/ai_reader.dart';

Future<File> _writePixel(Directory directory) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 2, 2),
    Paint()..color = const Color(0xFFFFFFFF),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(2, 2);
  picture.dispose();
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('${directory.path}${Platform.pathSeparator}original.png');
    await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
    return file;
  } finally {
    image.dispose();
  }
}

Future<ui.Image> _resolve(ImageProvider provider) async {
  final stream = provider.resolve(ImageConfiguration.empty);
  final done = Completer<ui.Image>();
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (ImageInfo info, bool _) {
      stream.removeListener(listener);
      done.complete(info.image);
    },
    onError: (Object error, StackTrace? stack) {
      stream.removeListener(listener);
      done.completeError(error, stack);
    },
  );
  stream.addListener(listener);
  return done.future;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxPumps = 100,
}) async {
  for (var pump = 0; pump < maxPumps; pump++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await tester.pump();
  }
  expect(
    condition(),
    isTrue,
    reason: 'condition did not become true after $maxPumps pumps',
  );
}

String _keyFn(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  final path = (uri != null && uri.hasScheme) ? uri.path : trimmed;
  return path.startsWith('/') ? path.substring(1) : path;
}

class _NoticeClient implements AiReaderClient {
  final Map<String, String> resultPages;

  int colorStatusCalls = 0;
  int resultCalls = 0;
  int requestCalls = 0;

  _NoticeClient({required this.resultPages});

  @override
  Future<Map<String, dynamic>> status(AiKind kind) {
    if (kind != AiKind.color) {
      throw StateError('unexpected translation status request');
    }
    colorStatusCalls++;
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'ok': 1,
      'state': 'done',
      'total': 3,
    });
  }

  @override
  Future<Map<String, dynamic>> request(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
  }) {
    requestCalls++;
    throw StateError('generation/contribution request must not be sent');
  }

  @override
  Future<Map<String, dynamic>> result(AiKind kind) {
    if (kind != AiKind.color) {
      throw StateError('unexpected translation result request');
    }
    resultCalls++;
    return Future<Map<String, dynamic>>.value(<String, dynamic>{
      'ok': 1,
      'state': 'done',
      'pages': <String, dynamic>{
        for (final entry in resultPages.entries)
          entry.key: <String, dynamic>{'url': entry.value},
      },
    });
  }

  @override
  void close() {}
}

class _NoticeHarness extends StatelessWidget {
  final Future<CacheImageResult> Function(String url) cacheImage;
  final String retryPageUrl;
  final String blockedPageUrl;
  final String unrelatedPageUrl;
  final void Function(AiReaderState state) onState;

  const _NoticeHarness({
    required this.cacheImage,
    required this.retryPageUrl,
    required this.blockedPageUrl,
    required this.unrelatedPageUrl,
    required this.onState,
  });

  Widget _pageImage(AiReaderState state, String url) {
    return SizedBox(
      key: ValueKey<String>('image_$url'),
      width: 2,
      height: 2,
      child: Image(
        image: AiPageImageProvider(
          url: url,
          state: state,
          pageKeyFn: _keyFn,
          cacheImageFn: cacheImage,
        ),
      ),
    );
  }

  Widget _notice(String key, String url) {
    return KeyedSubtree(
      key: ValueKey<String>('notice_$key'),
      child: AiPageFailureNotice(url: url),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = AiReaderScope.of(context);
    if (state == null) return const SizedBox.shrink();
    onState(state);
    return SingleChildScrollView(
      child: Column(
        children: <Widget>[
          _pageImage(state, retryPageUrl),
          _pageImage(state, blockedPageUrl),
          _pageImage(state, unrelatedPageUrl),
          _notice('retry', retryPageUrl),
          _notice('blocked', blockedPageUrl),
          _notice('unrelated', unrelatedPageUrl),
        ],
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('AI page color failure is observable and retry gets a fresh key',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final directory = Directory.systemTemp.createTempSync('ai_page_retry52_');
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      try {
        final original = await _writePixel(directory);
        const pageUrl = 'https://img.wnimg2.cfd/data/901/01.jpg';
        const colorUrl = 'https://color.wnimg2.cfd/c/901/01.jpg';
        var colorAttempts = 0;
        Future<CacheImageResult> cache(String url) async {
          if (url == colorUrl) {
            colorAttempts++;
            throw const SocketException('offline');
          }
          return CacheImageResult(localPath: original.path, width: 2, height: 2);
        }

        final state = AiReaderState(
          aid: 901,
          colorEnabled: true,
          colorPages: const <String, String>{'data/901/01.jpg': colorUrl},
          siteHost: 'https://wnacg.com',
        );
        Set<AiPageFailure>? observed;
        final first = AiPageImageProvider(
          url: pageUrl,
          state: state,
          cacheImageFn: cache,
          onPageResult: (_, failures) => observed = failures,
        );
        final fallback = await _resolve(first);
        expect(fallback.width, 2);
        expect(observed, contains(AiPageFailure.colorLoad));
        fallback.dispose();

        final retriedState = state.copyWith(
          pageRetryVersions: const <String, int>{pageUrl: 1},
        );
        final retry = AiPageImageProvider(
          url: pageUrl,
          state: retriedState,
          cacheImageFn: cache,
          onPageResult: (_, failures) => observed = failures,
        );
        expect(retry, isNot(equals(first)));
        final retryFallback = await _resolve(retry);
        expect(retryFallback.width, 2);
        expect(colorAttempts, 2);
        expect(observed, contains(AiPageFailure.colorLoad));
        retryFallback.dispose();
      } finally {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        directory.deleteSync(recursive: true);
      }
    });
  });

  testWidgets(
      'visible page notice retries only after tap under inherited scope and isolates blocked/unrelated pages',
      (WidgetTester tester) async {
    await tester.runAsync(() async {
      final directory = Directory.systemTemp.createTempSync('ai_notice52_');
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      try {
        final original = await _writePixel(directory);
        const retryPageUrl = 'https://img.wnimg2.cfd/data/901/01.jpg';
        const blockedPageUrl = 'https://img.wnimg2.cfd/data/901/02.jpg';
        const unrelatedPageUrl = 'https://img.wnimg2.cfd/data/901/03.jpg';
        const retryColorUrl = 'https://color.wnimg2.cfd/c/901/01.jpg';
        const blockedColorUrl = 'http://evil.example.invalid/c/901/02.jpg';
        var colorAttempts = 0;
        final colorLoadFinished = Completer<void>();
        final cacheCalls = <String>[];
        Future<CacheImageResult> cache(String url) async {
          cacheCalls.add(url);
          if (url == retryColorUrl) {
            colorAttempts++;
            try {
              throw const SocketException('offline');
            } finally {
              if (!colorLoadFinished.isCompleted) {
                colorLoadFinished.complete();
              }
            }
          }
          return CacheImageResult(localPath: original.path, width: 2, height: 2);
        }

        final client = _NoticeClient(
          resultPages: const <String, String>{
            'data/901/01.jpg': retryColorUrl,
            'data/901/02.jpg': blockedColorUrl,
          },
        );
        AiReaderState? latest;

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 901,
              translationAvailable: false,
              siteHost: 'https://wnacg.com',
              pageKey: _keyFn,
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: _NoticeHarness(
                  cacheImage: cache,
                  retryPageUrl: retryPageUrl,
                  blockedPageUrl: blockedPageUrl,
                  unrelatedPageUrl: unrelatedPageUrl,
                  onState: (AiReaderState state) => latest = state,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();
        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        expect(colorSwitch, findsOneWidget);
        await tester.tap(colorSwitch);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('关闭'));
        await tester.pumpAndSettle();

        await colorLoadFinished.future.timeout(const Duration(seconds: 1));
        await _pumpUntil(tester, () {
          final state = latest;
          return state != null &&
              state.pageFailures[retryPageUrl]
                      ?.contains(AiPageFailure.colorLoad) ==
                  true &&
              state.pageFailures[blockedPageUrl]
                      ?.contains(AiPageFailure.colorBlocked) ==
                  true;
        });

        expect(latest, isNotNull);
        expect(latest!.colorEnabled, isTrue);
        expect(latest!.pageFailures[retryPageUrl],
            contains(AiPageFailure.colorLoad));
        expect(latest!.pageFailures[blockedPageUrl],
            contains(AiPageFailure.colorBlocked));
        expect(colorAttempts, 1);
        expect(find.text('上色图加载失败，已显示原图'), findsOneWidget);
        expect(find.text('上色图地址不符合安全策略，已显示原图'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('notice_retry')),
            matching: find.text('重试'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('notice_blocked')),
            matching: find.text('重试'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('notice_unrelated')),
            matching: find.textContaining('上色图'),
          ),
          findsNothing,
        );

        // A failed page remains idle until the explicit button is tapped.
        await tester.pump(const Duration(milliseconds: 100));
        expect(colorAttempts, 1);

        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey<String>('notice_retry')),
            matching: find.text('重试'),
          ),
        );
        await tester.pumpAndSettle();
        await _pumpUntil(tester, () => colorAttempts == 2);

        expect(colorAttempts, 2);
        expect(latest!.pageRetryVersions[retryPageUrl], 1);
        expect(client.requestCalls, 0);
        expect(client.resultCalls, 1);
        expect(cacheCalls, isNot(contains(blockedColorUrl)));
      } finally {
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        directory.deleteSync(recursive: true);
      }
    });
  });
}
