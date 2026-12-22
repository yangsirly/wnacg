import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/jm_native_metadata.dart';

class _FakeChannel extends MethodChannel {
  final Future<Object?> Function(String, Object?) handler;
  int calls = 0;

  _FakeChannel(this.handler) : super('opensource.wnacg/jm_metadata');

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    calls++;
    return await handler(method, arguments) as T?;
  }
}

Matcher _failsWith(String code) => throwsA(
  isA<JmNativeLookupException>().having((error) => error.code, 'code', code),
);

JmNativeMetadataClient _client(_FakeChannel channel) =>
    JmNativeMetadataClient(channel: channel, isAvailable: () => true);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('sends only normalized ID and cleans metadata', () async {
    final channel = _FakeChannel((method, arguments) async {
      expect(method, 'lookup');
      expect(arguments, {'id': '123456'});
      return {
        'id': '123456',
        'title': '  Example\n title  ',
        'author': '  Example\t author ',
      };
    });
    final result = await _client(channel).lookup(' 123456 ');
    expect(result, (id: '123456', title: 'Example title', author: 'Example author'));
    expect(channel.calls, 1);
  });

  test('accepts absent, null and blank optional authors', () async {
    for (final response in <Map<String, Object?>>[
      {'id': '12', 'title': 'Title'},
      {'id': '12', 'title': 'Title', 'author': null},
      {'id': '12', 'title': 'Title', 'author': ' \n '},
    ]) {
      final result = await _client(_FakeChannel((_, _) async => response))
          .lookup('12');
      expect(result, (id: '12', title: 'Title', author: null));
    }
  });

  test('rejects invalid input before invoking transport', () async {
    final channel = _FakeChannel((_, _) async => null);
    for (final id in ['', '0', '0012', '-12', 'JM12', '12/3', '12345678901', '１２']) {
      await expectLater(_client(channel).lookup(id), _failsWith('INVALID_ID'));
    }
    expect(channel.calls, 0);
  });

  test('rejects null, malformed and mismatched native responses', () async {
    for (final response in <Object?>[
      null,
      'Title',
      <String, Object?>{},
      {'id': 12, 'title': 'Title'},
      {'id': '13', 'title': 'Title'},
      {'id': ' 12 ', 'title': 'Title'},
      {'id': '12'},
      {'id': '12', 'title': 42},
      {'id': '12', 'title': ' \n '},
      {'id': '12', 'title': 'Bad\u0000title'},
      {'id': '12', 'title': 'Title', 'author': 42},
      {'id': '12', 'title': 'Title', 'author': 'Bad\u007fauthor'},
    ]) {
      await expectLater(
        _client(_FakeChannel((_, _) async => response)).lookup('12'),
        _failsWith('INVALID_DATA'),
      );
    }
  });

  test('only transport unavailability permits fallback', () async {
    for (final error in <Exception>[
      MissingPluginException(),
      PlatformException(code: 'UNAVAILABLE'),
    ]) {
      final channel = _FakeChannel((_, _) async => throw error);
      expect(await _client(channel).lookup('12'), isNull);
    }
    for (final code in [
      'NOT_FOUND', 'RATE_LIMITED', 'FORBIDDEN', 'BLOCKED', 'INVALID_ID',
      'INVALID_DATA', 'TIMEOUT', 'UNEXPECTED_NATIVE_FAILURE',
    ]) {
      final channel = _FakeChannel((_, _) async => throw PlatformException(
        code: code,
        message: 'native details must not escape',
      ));
      await expectLater(_client(channel).lookup('12'), _failsWith(code));
    }
  });

  test('platform error preserves code but excludes native details', () async {
    final channel = _FakeChannel((_, _) async => throw PlatformException(
      code: 'FORBIDDEN',
      message: 'private native detail',
      details: {'secret': 'private native detail'},
    ));
    try {
      await _client(channel).lookup('12');
      fail('Expected a typed native error');
    } on JmNativeLookupException catch (error) {
      expect(error.code, 'FORBIDDEN');
      expect(error.toString(), isNot(contains('private native detail')));
      expect(error.toString(), 'JmNativeLookupException(FORBIDDEN)');
    }
  });

  test('local short timeout is typed TIMEOUT and maximum is 32 seconds', () async {
    final pending = Completer<Object?>();
    final channel = _FakeChannel((_, _) => pending.future);
    final client = JmNativeMetadataClient(
      channel: channel,
      isAvailable: () => true,
      timeout: Duration.zero,
    );
    await expectLater(client.lookup('12'), _failsWith('TIMEOUT'));
    pending.complete({'id': '12', 'title': 'Late result'});
    expect(
      JmNativeMetadataClient(timeout: const Duration(minutes: 1)).timeout,
      const Duration(seconds: 32),
    );
    expect(
      JmNativeMetadataClient().timeout,
      const Duration(seconds: 32),
    );
  });

  test('unavailable platform never invokes the channel', () async {
    final channel = _FakeChannel((_, _) async => throw StateError('must not run'));
    final client = JmNativeMetadataClient(
      channel: channel,
      isAvailable: () => false,
    );
    expect(await client.lookup('12'), isNull);
    expect(channel.calls, 0);
  });

  test('public helper returns null off Android; default client skips channel', () async {
    final original = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = original);
    final channel = _FakeChannel((_, _) async => throw StateError('must not run'));
    expect(await lookupJmNativeMetadata('12'), isNull);
    expect(await JmNativeMetadataClient(channel: channel).lookup('12'), isNull);
    expect(channel.calls, 0);
  });
}
