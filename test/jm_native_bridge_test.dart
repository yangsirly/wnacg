import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/jm_bridge.dart';

const _channel = MethodChannel('opensource.wnacg/jm_metadata');
const _host = 'bridge.example.test';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late TargetPlatform? originalPlatform;
  setUp(() {
    originalPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    debugDefaultTargetPlatformOverride = originalPlatform;
    setJmBridgeHttpClient(null);
  });

  test('Android uses parsed numeric ID natively first and returns sourceUri null', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls++;
      expect(call.method, 'lookup');
      expect(call.arguments, {'id': '123456'});
      return {'id': '123456', 'title': 'Native title', 'author': 'Native author'};
    });
    final result = await fetchJmAlbumMetadata(' JM: 123456 ');
    expect(result, const JmAlbumMetadata(
      jmId: '123456', title: 'Native title', author: 'Native author',
    ));
    expect(result.sourceUri, isNull);
    expect(calls, 1);
  });

  test('invalid ID fails before invoking native transport', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(_channel, (_) async {
      calls++;
      return null;
    });
    await expectLater(fetchJmAlbumMetadata('00123'),
        throwsA(isA<JmBridgeException>()));
    expect(calls, 0);
  });

  test('native unavailability falls back to the bounded HTML route', () async {
    final htmlClient = MockClient((request) async {
      if (request.url.host == 'jmcomicgo.org') {
        return http.Response('', 503);
      }
      expect(request.url.host, '18comic.vip');
      return http.Response('<h1 id="book-name">HTML backup</h1>', 200);
    });
    messenger.setMockMethodCallHandler(_channel, (_) async {
      // Install the existing HTML hook only after production chose native.
      setJmBridgeHttpClient(htmlClient);
      throw PlatformException(code: 'UNAVAILABLE');
    });
    final result = await fetchJmAlbumMetadata('12', timeout: const Duration(seconds: 2));
    expect(result.title, 'HTML backup');
    expect(result.sourceUri?.host, '18comic.vip');
  });

  test('typed native errors map to friendly errors and never use HTML fallback', () async {
    final expected = <String, String>{
      'TIMEOUT': 'JM 查询超时',
      'RATE_LIMITED': 'JM 请求较频繁',
      'NOT_FOUND': '没有找到对应的 JM 漫画',
      'FORBIDDEN': '当前网络暂时无法查询',
      'BLOCKED': '当前网络暂时无法查询',
      'INVALID_ID': '请输入有效的数字禁漫号',
      'INVALID_DATA': 'JM 返回的元数据暂不可用',
      'UNEXPECTED_NATIVE_FAILURE': 'JM 查询暂不可用',
    };
    for (final entry in expected.entries) {
      messenger.setMockMethodCallHandler(_channel, (_) async =>
          throw PlatformException(code: entry.key, message: 'private native detail'));
      await expectLater(fetchJmAlbumMetadata('12'), throwsA(
        isA<JmBridgeException>().having((error) => error.message, 'friendly',
            contains(entry.value)),
      ));
    }
  });

  test('custom client and host override do not invoke native transport', () async {
    var nativeCalls = 0;
    messenger.setMockMethodCallHandler(_channel, (_) async {
      nativeCalls++;
      return {'id': '12', 'title': 'Must not run'};
    });
    final seenHosts = <String>[];
    final client = MockClient((request) async {
      seenHosts.add(request.url.host);
      return http.Response('<h1 id="book-name">HTML custom</h1>', 200);
    });
    final byClient = await fetchJmAlbumMetadata('12', client: client,
        allowedHosts: const [_host]);
    final byOverride = await fetchJmAlbumMetadata('12', client: client,
        allowedHosts: const [_host], hostProvider: () async => const [_host]);
    expect(byClient.title, 'HTML custom');
    expect(byOverride.title, 'HTML custom');
    expect(nativeCalls, 0);
    expect(seenHosts, const [_host, _host]);
  });

  test('explicit short deadline bounds native channel wait', () async {
    final pending = Completer<Object?>();
    messenger.setMockMethodCallHandler(_channel, (_) => pending.future);
    await expectLater(fetchJmAlbumMetadata('12', timeout: const Duration(milliseconds: 5)),
        throwsA(isA<JmBridgeException>().having(
            (error) => error.message, 'message', contains('超时'))));
    pending.complete({'id': '12', 'title': 'Late result'});
  });
}
