import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/cache.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/screens/components/reader_prefetch.dart';

const _forward = ReaderPrefetchDirection.forward;
const _reverse = ReaderPrefetchDirection.reverse;
final _urls = List<String>.generate(8, (index) => 'https://example.test/$index.jpg');
const _result = CacheImageResult(localPath: 'unused-test-image', width: 1, height: 1);
const _nextResult = ComicPagesResult(pages: <ComicPage>[
  ComicPage(caption: 'first', url: 'https://example.test/next-0.jpg'),
  ComicPage(caption: 'second', url: 'https://example.test/next-1.jpg'),
]);

class _ImageCall {
  final String url;
  final ImageLoadPriority priority;
  final int? maxPrefetchConcurrency;
  final ImageRequestCancelToken token;
  final void Function(ImageDownloadMetric)? onMetric;
  final Completer<CacheImageResult> completer = Completer<CacheImageResult>();

  _ImageCall(this.url, this.priority, this.maxPrefetchConcurrency, this.token, this.onMetric);

  void complete({int bytes = 0, bool fromNetwork = true}) {
    onMetric?.call(ImageDownloadMetric(
      fromNetwork: fromNetwork,
      elapsed: const Duration(milliseconds: 100),
      bytes: bytes,
    ));
    completer.complete(_result);
  }
}

/// Deliberately allows completions after token cancellation, exercising stale
/// waiter/epoch guards without filesystem, HTTP, plugins, or image decoding.
class _FakeImageCache {
  final List<_ImageCall> calls = <_ImageCall>[];

  Future<CacheImageResult> cacheImage(
    String url, {
    bool ignoreFormat = false,
    ImageLoadPriority priority = ImageLoadPriority.visible,
    ImageRequestCancelToken? cancelToken,
    int? maxPrefetchConcurrency,
    void Function(ImageDownloadMetric metric)? onMetric,
  }) {
    final call = _ImageCall(url, priority, maxPrefetchConcurrency, cancelToken!, onMetric);
    calls.add(call);
    return call.completer.future;
  }
}

// Only drains already-scheduled future continuations; no timer or test run I/O.
Future<void> _drain() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.value();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('bounded directional plan', () {
    test('idle, invalid positions and disabled config plan nothing', () {
      for (final index in <int>[-1, 8]) {
        expect(readerPrefetchPlan(pageCount: 8, currentIndex: index, direction: _forward), isEmpty);
      }
      expect(readerPrefetchPlan(pageCount: 0, currentIndex: 0, direction: _forward), isEmpty);
      expect(readerPrefetchPlan(pageCount: 8, currentIndex: 2, direction: ReaderPrefetchDirection.idle), isEmpty);
      expect(readerPrefetchPlan(pageCount: 8, currentIndex: 2, direction: _forward,
          config: const ReaderPrefetchConfig(enabled: false)), isEmpty);
    });

    test('nearest-first forward/reverse windows adapt to speed and stay inside chapter', () {
      expect(readerPrefetchPlan(pageCount: 8, currentIndex: 3, direction: _forward), <int>[4]);
      expect(readerPrefetchPlan(pageCount: 8, currentIndex: 3, direction: _forward,
          speedPxPerSecond: 900), <int>[4, 5]);
      expect(readerPrefetchPlan(pageCount: 8, currentIndex: 3, direction: _forward,
          speedPxPerSecond: 2400), <int>[4, 5, 6]);
      expect(readerPrefetchPlan(pageCount: 8, currentIndex: 3, direction: _reverse,
          speedPxPerSecond: 2400), <int>[2, 1]);
      expect(readerPrefetchPlan(pageCount: 8, currentIndex: 6, direction: _forward,
          speedPxPerSecond: 2400), <int>[7]);
      expect(readerPrefetchPlan(pageCount: 8, currentIndex: 0, direction: _reverse), isEmpty);
    });

    test('configured smaller window is respected', () {
      expect(readerPrefetchPlan(pageCount: 8, currentIndex: 3, direction: _forward,
          speedPxPerSecond: 3000,
          config: const ReaderPrefetchConfig(maxForwardPages: 1)), <int>[4]);
    });
  });

  late FeedNetworkPolicy policy;
  late _FakeImageCache cache;
  late ReaderPrefetchController controller;
  late int epoch;
  late bool allowed;

  setUp(() {
    epoch = 0;
    allowed = true;
    policy = FeedNetworkPolicy.forTesting(
      loadProperty: () async => 'false',
      saveProperty: (_) async {},
      monitorNetwork: false,
    );
    cache = _FakeImageCache();
    controller = ReaderPrefetchController(
      networkPolicy: policy,
      cacheImage: cache.cacheImage,
      cacheEpoch: () => epoch,
      allowPrefetch: () => allowed,
    );
  });

  tearDown(() {
    controller.dispose();
    policy.dispose();
  });

  test('motion updates speed/direction without loading; pending cap and dedup hold', () async {
    controller.updateMotion(deltaPixels: 240, elapsed: const Duration(milliseconds: 100));
    expect(controller.direction, _forward);
    expect(controller.speedPxPerSecond, 2400);
    expect(cache.calls, isEmpty);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 2);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 2);
    expect(cache.calls.map((call) => call.url), <String>[_urls[3], _urls[4]]);
    expect(controller.pendingCount, 2);
    for (final call in cache.calls) {
      expect(call.priority, ImageLoadPriority.prefetch);
      expect(call.maxPrefetchConcurrency, 2);
      expect(call.token.isCancelled, isFalse);
    }
    expect(identical(cache.calls[0].token, cache.calls[1].token), isFalse);
    cache.calls[0].complete();
    cache.calls[1].complete();
    await _drain();
    controller.prefetchPages(pageUrls: _urls, currentIndex: 2);
    expect(cache.calls.map((call) => call.url), <String>[_urls[3], _urls[4], _urls[5]]);
  });

  test('direction flip cancels old tokens before the next page event', () async {
    controller.updateMotion(deltaPixels: 240, elapsed: const Duration(milliseconds: 100));
    controller.prefetchPages(pageUrls: _urls, currentIndex: 4);
    final oldCalls = cache.calls.toList();
    controller.updateMotion(deltaPixels: -240, elapsed: const Duration(milliseconds: 100));
    expect(oldCalls.every((call) => call.token.isCancelled), isTrue);
    expect(controller.pendingCount, 0);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 4);
    expect(cache.calls.skip(2).map((call) => call.url), <String>[_urls[3], _urls[2]]);
    for (final call in oldCalls) {
      call.complete(bytes: 400);
    }
    await _drain();
    expect(controller.sessionPrefetchedBytes, 0);
    expect(controller.pendingCount, 2);
  });

  test('visible pressure reduces cap and full pressure cancels queued waiters', () {
    controller.updateMotion(deltaPixels: 240, elapsed: const Duration(milliseconds: 100));
    controller.prefetchPages(pageUrls: _urls, currentIndex: 2);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 2, pendingImageRequests: 1);
    expect(controller.pendingCount, 1);
    expect(cache.calls.first.token.isCancelled, isFalse);
    expect(cache.calls.last.token.isCancelled, isTrue);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 2, pendingImageRequests: 2);
    expect(controller.pendingCount, 0);
    expect(cache.calls.every((call) => call.token.isCancelled), isTrue);
  });

  test('hidden and disposed controllers cancel and cannot initiate image work', () {
    controller.prefetchPages(pageUrls: _urls, currentIndex: 1, direction: _forward);
    controller.setActive(false);
    expect(cache.calls.single.token.isCancelled, isTrue);
    expect(controller.isActive, isFalse);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 2, direction: _forward);
    expect(cache.calls, hasLength(1));
    controller.setActive(true);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 2, direction: _forward);
    expect(cache.calls, hasLength(2));
    controller.dispose();
    expect(cache.calls.last.token.isCancelled, isTrue);
    controller.setActive(true);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 3, direction: _forward);
    expect(cache.calls, hasLength(2));
  });

  test('stale epoch result and metric cannot poison or remove its replacement', () async {
    controller.prefetchPages(pageUrls: _urls, currentIndex: 1, direction: _forward);
    final stale = cache.calls.single;
    epoch++;
    controller.prefetchPages(pageUrls: _urls, currentIndex: 1, direction: _forward);
    final replacement = cache.calls.last;
    expect(stale.token.isCancelled, isTrue);
    stale.complete(bytes: 999);
    await _drain();
    expect(controller.sessionPrefetchedBytes, 0);
    expect(controller.pendingCount, 1);
    expect(replacement.token.isCancelled, isFalse);
    replacement.complete(bytes: 12);
    await _drain();
    expect(controller.sessionPrefetchedBytes, 12);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 1, direction: _forward);
    expect(cache.calls, hasLength(2));
  });

  test('byte threshold stops new work and survives cache invalidation', () async {
    controller.dispose();
    controller = ReaderPrefetchController(
      config: const ReaderPrefetchConfig(maxSessionPrefetchBytes: 10),
      networkPolicy: policy,
      cacheImage: cache.cacheImage,
      cacheEpoch: () => epoch,
      allowPrefetch: () => allowed,
    );
    controller.prefetchPages(pageUrls: _urls, currentIndex: 0, direction: _forward);
    cache.calls.single.complete(bytes: 10);
    await _drain();
    controller.prefetchPages(pageUrls: _urls, currentIndex: 1, direction: _forward);
    epoch++;
    controller.prefetchPages(pageUrls: _urls, currentIndex: 1, direction: _forward);
    expect(controller.sessionPrefetchedBytes, 10);
    expect(cache.calls, hasLength(1));
  });

  test('cache-hit metric is free; failed image is not retried on every callback', () async {
    controller.prefetchPages(pageUrls: _urls, currentIndex: 0, direction: _forward);
    cache.calls.single.complete(bytes: 1000, fromNetwork: false);
    await _drain();
    expect(controller.sessionPrefetchedBytes, 0);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 1, direction: _forward);
    cache.calls.last.completer.completeError(StateError('optional warmup failed'));
    await _drain();
    controller.prefetchPages(pageUrls: _urls, currentIndex: 1, direction: _forward);
    expect(cache.calls, hasLength(2));
  });

  test('existing network policy gates Wi-Fi, mobile opt-in, unknown and lifecycle', () async {
    controller.dispose();
    controller = ReaderPrefetchController(
      networkPolicy: policy,
      cacheImage: cache.cacheImage,
      cacheEpoch: () => epoch,
    );
    await policy.ensureInitialized();
    policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
    policy.debugSetKind(FeedNetworkKind.mobile);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 1, direction: _forward);
    expect(cache.calls, isEmpty);
    await policy.setAllowMobilePreload(true);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 1, direction: _forward);
    expect(cache.calls, hasLength(1));
    policy.debugSetKind(FeedNetworkKind.other);
    expect(cache.calls.single.token.isCancelled, isTrue);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 2, direction: _forward);
    expect(cache.calls, hasLength(1));
    policy.debugSetKind(FeedNetworkKind.wifi);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 2, direction: _forward);
    expect(cache.calls, hasLength(2));
    policy.didChangeAppLifecycleState(AppLifecycleState.paused);
    expect(cache.calls.last.token.isCancelled, isTrue);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 3, direction: _forward);
    expect(cache.calls, hasLength(2));
  });

  test('only supplied ordinary HTTP images are considered, never private/local URIs', () {
    for (final url in <String>[
      'wnacg-download://page/1/0', 'file:///private/image.png',
      'data:image/png;base64,AA==', 'https://user@example.test/a.jpg', '',
    ]) {
      controller.prefetchPages(pageUrls: <String>[_urls[0], url], currentIndex: 0, direction: _forward);
    }
    expect(cache.calls, isEmpty);
    controller.prefetchPages(pageUrls: <String>[_urls[0], _urls[0]], currentIndex: 0, direction: _forward);
    expect(cache.calls, isEmpty);
  });

  test('next chapter starts only near end, once, and exposes reusable metadata', () async {
    var loads = 0;
    Future<ComicPagesResult> loadNext() async {
      loads++;
      return _nextResult;
    }
    controller.prefetchPages(pageUrls: _urls, currentIndex: 0, direction: _forward,
        approachingEnd: true, nextChapterLoader: loadNext);
    expect(loads, 0);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 7, direction: _reverse,
        nextChapterLoader: loadNext);
    expect(loads, 0);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 7, direction: _forward,
        approachingEnd: false, nextChapterLoader: loadNext);
    expect(loads, 0);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 7, direction: _forward,
        nextChapterLoader: loadNext);
    final metadata = controller.nextChapterPages;
    expect(metadata, isNotNull);
    await _drain();
    expect(loads, 1);
    expect(cache.calls.where((call) => call.url.contains('next-')).map((call) => call.url),
        <String>['https://example.test/next-0.jpg']);
    expect(await metadata!, same(_nextResult));
    controller.prefetchPages(pageUrls: _urls, currentIndex: 7, direction: _forward,
        nextChapterLoader: loadNext);
    await _drain();
    expect(controller.nextChapterPages, same(metadata));
    expect(loads, 1);
    expect(cache.calls.where((call) => call.url.contains('next-')), hasLength(1));
  });

  test('next-chapter completion after hiding cannot schedule its image', () async {
    final metadata = Completer<ComicPagesResult>();
    controller.prefetchPages(pageUrls: _urls, currentIndex: 7, direction: _forward,
        nextChapterLoader: () => metadata.future);
    controller.setActive(false);
    metadata.complete(_nextResult);
    await _drain();
    expect(cache.calls, isEmpty);
  });

  test('next-chapter completion after epoch change or reverse is stale', () async {
    final metadata = Completer<ComicPagesResult>();
    controller.prefetchPages(pageUrls: _urls, currentIndex: 7, direction: _forward,
        nextChapterLoader: () => metadata.future);
    epoch++;
    controller.updateMotion(deltaPixels: -10, elapsed: const Duration(milliseconds: 100));
    metadata.complete(_nextResult);
    await _drain();
    expect(cache.calls, isEmpty);
  });

  test('network and pending pressure forbid optional metadata; errors stay contained', () async {
    var loads = 0;
    Future<ComicPagesResult> loadNext() async {
      loads++;
      throw StateError('optional metadata failure');
    }
    allowed = false;
    controller.prefetchPages(pageUrls: _urls, currentIndex: 7, direction: _forward,
        nextChapterLoader: loadNext);
    allowed = true;
    controller.prefetchPages(pageUrls: _urls, currentIndex: 7, direction: _forward,
        pendingImageRequests: 2, nextChapterLoader: loadNext);
    expect(loads, 0);
    controller.prefetchPages(pageUrls: _urls, currentIndex: 7, direction: _forward,
        nextChapterLoader: loadNext);
    await _drain();
    controller.prefetchPages(pageUrls: _urls, currentIndex: 7, direction: _forward,
        nextChapterLoader: loadNext);
    await _drain();
    expect(loads, 1);
    expect(cache.calls, isEmpty);
  });
}
