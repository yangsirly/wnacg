import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/configs/app_update.dart';

void main() {
  test('release versions compare display numbers before build numbers', () {
    final current = ReleaseVersion.parse('1.0.0+55');
    expect(ReleaseVersion.parse('1.0.1+1').compareTo(current), greaterThan(0));
    expect(ReleaseVersion.parse('1.0.0+56').compareTo(current), greaterThan(0));
    expect(ReleaseVersion.parse('1.0.0+54').compareTo(current), lessThan(0));
  });

  test('release versions accept an optional v and missing build', () {
    final version = ReleaseVersion.parse('v1.2.3');
    expect(version.major, 1);
    expect(version.minor, 2);
    expect(version.patch, 3);
    expect(version.build, 0);
    expect(version.displayName, '1.2.3');
    expect(version.withBuild(8).toString(), '1.2.3+8');
  });

  test('invalid release versions are rejected', () {
    expect(() => ReleaseVersion.parse(''), throwsFormatException);
    expect(() => ReleaseVersion.parse('1.0.-1'), throwsFormatException);
    expect(() => ReleaseVersion.parse('release-1.0.0'), throwsFormatException);
  });

  test('sha256 parser supports a named checksum file', () {
    const hash =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    expect(
      parseSha256Text(
        '$hash  *wnacg-1.0.0-arm64.apk\n',
        'wnacg-1.0.0-arm64.apk',
      ),
      hash,
    );
  });

  test('sha256 parser supports a single bare checksum', () {
    const hash =
        'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789';
    expect(parseSha256Text(hash, 'anything.apk'), hash);
  });

  test('sha256 parser rejects a checksum for another file', () {
    const hash =
        'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789';
    expect(
      () => parseSha256Text('$hash  other.apk', 'wnacg.apk'),
      throwsA(isA<AppUpdateException>()),
    );
  });
}
