import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart';
import 'package:wnacg/backend/storage.dart';

const String _testHost = 'https://www.cloudwn.shop';
const int _sevenDaysMs = 1000 * 3600 * 24 * 7;

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8A'
  'AQUBAScY42YAAAAASUVORK5CYII=',
);

Future<({String url, String key, File dataFile, File metaFile})> _seedEntry({
  required Directory cacheDir,
  required String name,
  required DateTime timestamp,
  Uint8List? bytes,
}) async {
  final payload = bytes ?? _png;
  final url = '$_testHost/$name.png';
  final key = sha256.convert(utf8.encode(url)).toString();
  final fileName = '$key.png';
  final dataFile = File(p.join(cacheDir.path, fileName));
  final metaFile = File(p.join(cacheDir.path, '$key.meta.json'));

  await dataFile.writeAsBytes(payload, flush: true);
  await dataFile.setLastModified(timestamp);
  final stat = await dataFile.stat();
  final tsMs = timestamp.millisecondsSinceEpoch;
  final meta = <String, Object>{
    'file': fileName,
    'width': 1,
    'height': 1,
    'size': payload.length,
    'updatedAt': tsMs,
    'accessedAt': tsMs,
    'fileMtime': stat.modified.millisecondsSinceEpoch,
  };
  await metaFile.writeAsString(jsonEncode(meta), flush: true);
  return (url: url, key: key, dataFile: dataFile, metaFile: metaFile);
}

int _percentileUs(List<int> sortedMicros, double percentile) {
  if (sortedMicros.isEmpty) {
    return 0;
  }
  final index = ((sortedMicros.length - 1) * percentile).ceil().clamp(
    0,
    sortedMicros.length - 1,
  );
  return sortedMicros[index];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  late DateTime fakeNow;

  Future<Directory> createTempRoot(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_mlock_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  setUpAll(() {
    HttpOverrides.global = _RejectAllNetworkOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  setUp(() {
    fakeNow = DateTime.utc(2026, 6, 20, 12, 0, 0);
    resetImageCacheForTest();
    configureImageCacheForTest(
      clock: () => fakeNow,
      maxConcurrentDownloads: defaultMaxConcurrentDownloads,
      httpClientFactory: () => _FakeHttpClient((_) => _png),
    );
  });

  tearDown(() async {
    resetImageCacheForTest();
    final pending = activeCacheIndexHydrationForTest;
    if (pending != null) {
      await pending;
    }
    await closeStorage();
    for (final dir in List<Directory>.from(tempDirs)) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  test(
    'active startup cleanup batch scan does not block concurrent cacheImage storage',
    () async {
      final root = await createTempRoot('scan_nonblocking_');
      await initStorage(root: root.path);
      final cacheDir = await Directory(
        p.normalize(p.join(dataDir.path, imageCacheDirName)),
      ).create(recursive: true);

      final seeded =
          <({String url, String key, File dataFile, File metaFile})>[];
      for (var i = 0; i < 6; i++) {
        seeded.add(
          await _seedEntry(
            cacheDir: cacheDir,
            name: 'old_$i',
            timestamp: fakeNow.subtract(const Duration(days: 10)),
          ),
        );
      }

      final metaReadPaused = Completer<void>();
      final releaseMetaRead = Completer<void>();
      var pausedOnce = false;
      final outer = Zone.current;

      await IOOverrides.runZoned(
        () async {
          final sweepFuture = autoCleanStartupBounded(
            expire: _sevenDaysMs,
            batchSize: 6,
          );
          await metaReadPaused.future;

          // While startup cleanup is paused mid-batch reading metadata, a
          // concurrent cacheImage download + store must complete immediately.
          final stored = await cacheImage(
            host: _testHost,
            url: '/urgent_cover.png',
          ).timeout(const Duration(seconds: 2));
          expect(await File(stored.localPath).exists(), isTrue);

          releaseMetaRead.complete();
          expect(await sweepFuture, isTrue);

          for (final entry in seeded) {
            expect(await entry.dataFile.exists(), isFalse);
            expect(await entry.metaFile.exists(), isFalse);
          }
          expect(await File(stored.localPath).exists(), isTrue);
        },
        createFile: (path) {
          final real = outer.run(() => File(path));
          final normalized = p.normalize(path);
          if (!pausedOnce &&
              p.isWithin(cacheDir.path, normalized) &&
              normalized.endsWith('.meta.json')) {
            return _PausedReadStringFile(
              real,
              shouldPause: () {
                if (pausedOnce) {
                  return false;
                }
                pausedOnce = true;
                return true;
              },
              onReached: () {
                if (!metaReadPaused.isCompleted) {
                  metaReadPaused.complete();
                }
              },
              gate: releaseMetaRead.future,
            );
          }
          return real;
        },
      );
    },
  );

  test(
    'concurrent cacheImage calls stage payload temp files in parallel without serializing on _maintenanceLock',
    () async {
      final root = await createTempRoot('parallel_stage_');
      await initStorage(root: root.path);
      final cacheDir = await Directory(
        p.normalize(p.join(dataDir.path, imageCacheDirName)),
      ).create(recursive: true);

      final firstWriteEntered = Completer<void>();
      final secondWriteEntered = Completer<void>();
      final releaseWrites = Completer<void>();
      var activePayloadWrites = 0;
      var maxConcurrentPayloadWrites = 0;
      final outer = Zone.current;

      await IOOverrides.runZoned(
        () async {
          final f1 = cacheImage(host: _testHost, url: '/parallel_1.png');
          final f2 = cacheImage(host: _testHost, url: '/parallel_2.png');

          // Both payload writes must enter concurrently before either finishes.
          await Future.wait<void>(<Future<void>>[
            firstWriteEntered.future,
            secondWriteEntered.future,
          ]).timeout(const Duration(seconds: 2));

          expect(maxConcurrentPayloadWrites, greaterThanOrEqualTo(2));
          releaseWrites.complete();

          final results = await Future.wait(<Future<Object>>[f1, f2]);
          expect(results, hasLength(2));
        },
        createFile: (path) {
          final real = outer.run(() => File(path));
          final normalized = p.normalize(path);
          final name = p.basename(normalized);
          if (p.isWithin(cacheDir.path, normalized) &&
              name.startsWith('.tmp_') &&
              !name.contains('_meta_')) {
            return _GatedWriteBytesFile(
              real,
              onWriteStart: () {
                activePayloadWrites++;
                if (activePayloadWrites > maxConcurrentPayloadWrites) {
                  maxConcurrentPayloadWrites = activePayloadWrites;
                }
                if (!firstWriteEntered.isCompleted) {
                  firstWriteEntered.complete();
                } else if (!secondWriteEntered.isCompleted) {
                  secondWriteEntered.complete();
                }
              },
              onWriteEnd: () {
                activePayloadWrites--;
              },
              gate: releaseWrites.future,
            );
          }
          return real;
        },
      );
    },
  );

  test(
    'concurrent cleanAllCache during in-flight store and startup cleanup leaves zero stale files',
    () async {
      final root = await createTempRoot('clean_all_race_');
      await initStorage(root: root.path);
      final cacheDir = await Directory(
        p.normalize(p.join(dataDir.path, imageCacheDirName)),
      ).create(recursive: true);

      for (var i = 0; i < 6; i++) {
        await _seedEntry(
          cacheDir: cacheDir,
          name: 'stale_$i',
          timestamp: fakeNow.subtract(const Duration(days: 10)),
        );
      }

      final stagePaused = Completer<void>();
      final releaseStage = Completer<void>();
      final batchPaused = Completer<void>();
      final releaseBatch = Completer<void>();
      var pausedStageOnce = false;
      final outer = Zone.current;

      configureImageCacheForTest(
        onStartupCleanBatchForTest: (batchIndex) async {
          if (batchIndex == 1 && !batchPaused.isCompleted) {
            batchPaused.complete();
            await releaseBatch.future;
          }
        },
      );

      await IOOverrides.runZoned(
        () async {
          final sweepFuture = autoCleanStartupBounded(
            expire: _sevenDaysMs,
            batchSize: 2,
          );
          await batchPaused.future;

          final storeFuture = cacheImage(
            host: _testHost,
            url: '/in_flight_during_clear.png',
          );
          await stagePaused.future;

          // Trigger cleanAllCache while both sweep and staged store are in flight.
          await cleanAllCache();

          releaseBatch.complete();
          releaseStage.complete();

          expect(await sweepFuture, isFalse);
          await expectLater(storeFuture, throwsA(isA<ImageCacheException>()));

          final remaining = cacheDir
              .listSync(recursive: false, followLinks: false)
              .whereType<File>()
              .toList();
          expect(remaining, isEmpty);
        },
        createFile: (path) {
          final real = outer.run(() => File(path));
          final normalized = p.normalize(path);
          final name = p.basename(normalized);
          if (!pausedStageOnce &&
              p.isWithin(cacheDir.path, normalized) &&
              name.startsWith('.tmp_') &&
              !name.contains('_meta_')) {
            pausedStageOnce = true;
            return _GatedWriteBytesFile(
              real,
              onWriteStart: () {
                if (!stagePaused.isCompleted) {
                  stagePaused.complete();
                }
              },
              onWriteEnd: () {},
              gate: releaseStage.future,
            );
          }
          return real;
        },
      );
    },
  );

  test(
    'benchmark: 16 concurrent image stores alongside 200-entry startup cleanup pass',
    () async {
      final root = await createTempRoot('bench_');
      await initStorage(root: root.path);
      final cacheDir = await Directory(
        p.normalize(p.join(dataDir.path, imageCacheDirName)),
      ).create(recursive: true);

      // Seed 200 entries (100 expired, 100 fresh).
      for (var i = 0; i < 200; i++) {
        final ts = i < 100
            ? fakeNow.subtract(const Duration(days: 10))
            : fakeNow.subtract(const Duration(hours: 1));
        await _seedEntry(cacheDir: cacheDir, name: 'seed_$i', timestamp: ts);
      }

      // Inject a small deterministic disk I/O delay (3ms per metadata read /
      // payload fsync) to model mobile flash I/O contention reproducibly.
      const simulatedIoDelay = Duration(milliseconds: 3);
      final outer = Zone.current;
      final storeLatenciesUs = <int>[];

      await IOOverrides.runZoned(
        () async {
          final sweepFuture = autoCleanStartupBounded(
            expire: _sevenDaysMs,
            batchSize: defaultStartupCleanBatchSize,
          );

          final storeFutures = List<Future<void>>.generate(16, (index) async {
            final sw = Stopwatch()..start();
            final res = await cacheImage(
              host: _testHost,
              url: '/bench_img_$index.png',
            );
            sw.stop();
            storeLatenciesUs.add(sw.elapsedMicroseconds);
            expect(await File(res.localPath).exists(), isTrue);
          });

          await Future.wait<void>(storeFutures);
          expect(await sweepFuture, isTrue);
        },
        createFile: (path) {
          final real = outer.run(() => File(path));
          final normalized = p.normalize(path);
          if (p.isWithin(cacheDir.path, normalized)) {
            return _DelayedIoFile(real, delay: simulatedIoDelay);
          }
          return real;
        },
      );

      storeLatenciesUs.sort();
      final p50Ms = _percentileUs(storeLatenciesUs, 0.50) / 1000.0;
      final p95Ms = _percentileUs(storeLatenciesUs, 0.95) / 1000.0;
      final maxMs = storeLatenciesUs.last / 1000.0;
      // ignore: avoid_print
      print(
        '[BENCHMARK] 16 concurrent stores + 200-entry startup cleanup: '
        'p50=${p50Ms.toStringAsFixed(1)}ms, '
        'p95=${p95Ms.toStringAsFixed(1)}ms, '
        'max=${maxMs.toStringAsFixed(1)}ms',
      );
      expect(storeLatenciesUs, hasLength(16));
    },
  );
}

class _PausedReadStringFile implements File {
  final File _inner;
  final bool Function() shouldPause;
  final void Function() onReached;
  final Future<void> gate;

  _PausedReadStringFile(
    this._inner, {
    required this.shouldPause,
    required this.onReached,
    required this.gate,
  });

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async {
    if (shouldPause()) {
      onReached();
      await gate;
    }
    return _inner.readAsString(encoding: encoding);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      Function.apply(_innerNoSuchMethod, <Object?>[_inner, invocation]);
}

class _GatedWriteBytesFile implements File {
  final File _inner;
  final void Function() onWriteStart;
  final void Function() onWriteEnd;
  final Future<void> gate;

  _GatedWriteBytesFile(
    this._inner, {
    required this.onWriteStart,
    required this.onWriteEnd,
    required this.gate,
  });

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) async {
    onWriteStart();
    try {
      await gate;
      return await _inner.writeAsBytes(bytes, mode: mode, flush: flush);
    } finally {
      onWriteEnd();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      Function.apply(_innerNoSuchMethod, <Object?>[_inner, invocation]);
}

class _DelayedIoFile implements File {
  final File _inner;
  final Duration delay;

  _DelayedIoFile(this._inner, {required this.delay});

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async {
    await Future<void>.delayed(delay);
    return _inner.readAsString(encoding: encoding);
  }

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) async {
    if (flush) {
      await Future<void>.delayed(delay);
    }
    return _inner.writeAsBytes(bytes, mode: mode, flush: flush);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      Function.apply(_innerNoSuchMethod, <Object?>[_inner, invocation]);
}

dynamic _innerNoSuchMethod(File target, Invocation invocation) {
  if (invocation.isGetter) {
    switch (invocation.memberName) {
      case #path:
        return target.path;
      case #absolute:
        return target.absolute;
      case #parent:
        return target.parent;
      case #uri:
        return target.uri;
      case #isAbsolute:
        return target.isAbsolute;
    }
  }
  if (invocation.isMethod) {
    switch (invocation.memberName) {
      case #exists:
        return target.exists();
      case #existsSync:
        return target.existsSync();
      case #stat:
        return target.stat();
      case #statSync:
        return target.statSync();
      case #delete:
        return target.delete(
          recursive: (invocation.namedArguments[#recursive] as bool?) ?? false,
        );
      case #rename:
        return target.rename(invocation.positionalArguments[0] as String);
      case #setLastModified:
        return target.setLastModified(
          invocation.positionalArguments[0] as DateTime,
        );
      case #readAsBytes:
        return target.readAsBytes();
      case #readAsString:
        return target.readAsString(
          encoding: (invocation.namedArguments[#encoding] as Encoding?) ?? utf8,
        );
      case #writeAsBytes:
        return target.writeAsBytes(
          invocation.positionalArguments[0] as List<int>,
          mode:
              (invocation.namedArguments[#mode] as FileMode?) ?? FileMode.write,
          flush: (invocation.namedArguments[#flush] as bool?) ?? false,
        );
      case #length:
        return target.length();
    }
  }
  throw UnsupportedError('Unhandled File member: ${invocation.memberName}');
}

class _RejectAllNetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw StateError('Unexpected real network access in test');
  }
}

class _FakeHttpClient implements HttpClient {
  final FutureOr<Uint8List> Function(Uri uri) handler;

  _FakeHttpClient(this.handler);

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    final bytes = await handler(url);
    return _FakeHttpClientRequest(url, bytes);
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientRequest implements HttpClientRequest {
  @override
  final Uri uri;
  final Uint8List _bytes;
  @override
  final HttpHeaders headers = _FakeHttpHeaders();
  @override
  bool followRedirects = false;
  @override
  int maxRedirects = 5;

  _FakeHttpClientRequest(this.uri, this._bytes);

  @override
  Future<HttpClientResponse> close() async => _FakeHttpClientResponse(_bytes);

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  final Uint8List _bytes;
  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  _FakeHttpClientResponse(this._bytes);

  @override
  int get statusCode => HttpStatus.ok;

  @override
  int get contentLength => _bytes.length;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(_bytes).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, List<String>> _values = <String, List<String>>{
    HttpHeaders.contentTypeHeader: <String>['image/png'],
  };

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    _values
        .putIfAbsent(name.toLowerCase(), () => <String>[])
        .add(value.toString());
  }

  @override
  String? value(String name) => _values[name.toLowerCase()]?.first;

  @override
  ContentType? get contentType => ContentType('image', 'png');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
