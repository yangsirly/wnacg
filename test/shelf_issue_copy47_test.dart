import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/screens/components/content_error.dart';

const String _genericInvalidResponse = '页面结构无法确认，请稍后重试';
const String _raw = 'synthetic sensitive hidden data';
const String _f01Suffix = '（F01）';

void _expectNoRawLeak(String message) {
  for (final token in <String>[
    'synthetic',
    'sensitive',
    'hidden',
    _raw,
    'AccountException',
    'invalidResponse',
    'siteSessionUnconfirmed',
  ]) {
    expect(message.contains(token), isFalse, reason: 'Leaked "$token"');
  }
}

void main() {
  test('typed unconfirmed-session invalidResponse ends with fixed F01 code', () {
    final copy = firstLoadFailureCopy(
      account.AccountException.invalidResponse(
        _raw,
        stage: account.AccountFailureStage.siteSessionUnconfirmed,
      ),
    );
    expect(copy, isNotNull);
    expect(copy!.isNetwork, isFalse);
    expect(copy.message.endsWith(_f01Suffix), isTrue);
    expect(
      copy.message.indexOf(_f01Suffix),
      copy.message.length - _f01Suffix.length,
    );
    expect(copy.message, isNot(_genericInvalidResponse));
    expect(copy.message.length, greaterThan(_f01Suffix.length));
    expect(copy.message.trim(), copy.message);
    _expectNoRawLeak(copy.message);
  });

  test('untyped/unrelated invalidResponse containing fake F01 stays generic', () {
    for (final error in <Object>[
      account.AccountException.invalidResponse(
        'unrelated failure fake F01 $_raw',
      ),
      account.AccountException.invalidResponse(
        'fake F01 D01 $_raw',
        stage: account.AccountFailureStage.siteRejectedUnauthenticated,
      ),
    ]) {
      final copy = firstLoadFailureCopy(error);
      expect(copy, (isNetwork: false, message: _genericInvalidResponse));
      expect(copy!.message.contains('F01'), isFalse);
      _expectNoRawLeak(copy.message);
    }
  });

  test('noLogin and challenge stages take priority over issue copy', () {
    final noLogin = firstLoadFailureCopy(
      account.AccountException.noLogin(
        'NO_LOGIN: fake F01 $_raw',
        stage: account.AccountFailureStage.siteSessionUnconfirmed,
      ),
    );
    expect(noLogin, (isNetwork: false, message: '登录态已失效，请重新登录'));
    expect(noLogin!.message.contains('F01'), isFalse);
    _expectNoRawLeak(noLogin.message);

    final challenge = firstLoadFailureCopy(
      account.AccountException.invalidResponse(
        'fake F01 $_raw',
        stage: account.AccountFailureStage.challengeOrBlocked,
      ),
    );
    expect(challenge, (isNetwork: false, message: '站点返回验证拦截，请先完成验证或切换分流后重试'));
    expect(challenge!.message.contains('F01'), isFalse);
    _expectNoRawLeak(challenge.message);
  });

  test('generic fallback and non-account errors are unchanged', () {
    expect(firstLoadFailureCopy(null), isNull);
    expect(firstLoadFailureCopy(StateError(_raw)), isNull);
    expect(firstLoadFailureCopy('permission denied: $_raw'), isNull);
    expect(
      firstLoadFailureCopy('SocketException: Failed host lookup: $_raw'),
      (isNetwork: true, message: '连接不上啦, 请检查网络'),
    );
  });
}
