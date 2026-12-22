import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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
    expect(version.withBuild(8).displayName, '1.2.3');
    expect(ReleaseVersion.parse('v1.0.3+66').displayName, '1.0.3');
  });

  test('invalid release versions are rejected', () {
    expect(() => ReleaseVersion.parse(''), throwsFormatException);
    expect(() => ReleaseVersion.parse('1.0.-1'), throwsFormatException);
    expect(() => ReleaseVersion.parse('release-1.0.0'), throwsFormatException);
  });

  group('release assets and update eligibility (mock HTTP only)', () {
    for (final apkName in <String>[
      'wnacg-v1.0.3-arm64.apk',
      'wnacg-v1.0.3+66-arm64.apk',
    ]) {
      for (final checksumName in <String>[
        '$apkName.sha256',
        '$apkName.sha256sum',
        'SHA256SUMS.txt',
      ]) {
        test('accepts $apkName with $checksumName', () async {
          final release = await _checkRelease(
            _releaseJson(apkName: apkName, checksumName: checksumName),
          );
          expect(release, isNotNull);
          expect(release!.tagName, 'v1.0.3+66');
          expect(release.version.build, 66);
          expect(release.version.displayName, '1.0.3');
          expect(release.releaseName, '1.0.3');
          expect(release.apkName, apkName);
          expect(release.apkUri.pathSegments.last, apkName);
          expect(release.checksumUri.pathSegments.last, checksumName);
          expect(release.apkSize, 1024);
        });
      }
    }

    test('legacy published version and asset names remain supported', () async {
      final release = await _checkRelease(
        _releaseJson(
          tag: 'v1.0.2+65',
          apkName: 'wnacg-v1.0.2+65-arm64.apk',
        ),
        current: '1.0.1+64',
      );
      expect(release!.tagName, 'v1.0.2+65');
      expect(release.releaseName, '1.0.2');
    });

    test('preserves descriptive release titles', () async {
      final json = _releaseJson()..['name'] = 'Maintenance release';
      expect((await _checkRelease(json))!.releaseName, 'Maintenance release');
    });

    test('missing release title uses a human version', () async {
      final json = _releaseJson()..remove('name');
      expect((await _checkRelease(json))!.releaseName, '1.0.3');
    });

    for (final tag in <String>[
      'v1.0.2+65', // Already installed.
      'v1.0.2+64', // Older build.
      'v1.0.1+100', // Older display version despite a larger build.
      'v1.0.3+64', // New display version with a downgrade versionCode.
      'v1.0.3+65', // New display version but unchanged versionCode.
      'v1.0.3', // Cannot prove versionCode is newer.
    ]) {
      test('does not offer $tag over installed 1.0.2+65', () async {
        expect(await _checkRelease(_releaseJson(tag: tag)), isNull);
      });
    }

    test('same display version with a newer build remains eligible', () async {
      final release = await _checkRelease(_releaseJson(), current: '1.0.3+65');
      expect(release!.version.build, 66);
      expect(release.version.displayName, '1.0.3');
    });

    for (final flag in <String>['draft', 'prerelease']) {
      test('rejects $flag releases', () async {
        final json = _releaseJson()..[flag] = true;
        await expectLater(_checkRelease(json), throwsA(isA<AppUpdateException>()));
      });
    }

    test('requires the corresponding checksum attachment', () async {
      final json = _releaseJson(checksumName: 'other.apk.sha256');
      await expectLater(_checkRelease(json), throwsA(isA<AppUpdateException>()));
    });

    test('requires a release ARM64 APK', () async {
      for (final name in <String>[
        'wnacg-v1.0.3-x86_64.apk',
        'wnacg-v1.0.3-arm64-debug.apk',
        'wnacg-v1.0.3-arm64.zip',
      ]) {
        await expectLater(
          _checkRelease(_releaseJson(apkName: name)),
          throwsA(isA<AppUpdateException>()),
        );
      }
    });

    for (final assetIndex in <int>[0, 1]) {
      for (final url in <String>[
        'http://github.com/$githubRepositoryOwner/$githubRepositoryName/releases/download/v1.0.3+66/file',
        'https://example.invalid/file',
        'https://github.com/other/project/releases/download/v1.0.3+66/file',
        'https://github.com/$githubRepositoryOwner/$githubRepositoryName/blob/main/file',
      ]) {
        test('rejects untrusted URL on attachment $assetIndex: $url', () async {
          final json = _releaseJson();
          final assets = json['assets'] as List<Map<String, dynamic>>;
          assets[assetIndex]['browser_download_url'] = url;
          await expectLater(
            _checkRelease(json),
            throwsA(isA<AppUpdateException>()),
          );
        });
      }
    }
  });

  test('new APK checksum must name the new asset, not the machine tag', () {
    const hash =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    const apkName = 'wnacg-v1.0.3-arm64.apk';
    expect(parseSha256Text('$hash  $apkName\n', apkName), hash);
    expect(
      () => parseSha256Text('$hash  wnacg-v1.0.3+66-arm64.apk', apkName),
      throwsA(isA<AppUpdateException>()),
    );
    expect(
      () => parseSha256Text('not-a-sha256  $apkName', apkName),
      throwsA(isA<AppUpdateException>()),
    );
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

  test('close does not close an externally injected http client', () async {
    final sharedClient = _TrackingClient();
    final service = AppUpdateService(
      client: sharedClient,
      currentVersion: () async => ReleaseVersion.parse('1.0.2+65'),
    );
    await service.checkForUpdate();
    service.close();
    expect(sharedClient.closed, isFalse);

    // Caller can keep using the shared client after service.close().
    final response = await sharedClient.get(githubLatestReleaseUri);
    expect(response.statusCode, 200);
    sharedClient.close();
    expect(sharedClient.closed, isTrue);
  });
}

class _TrackingClient extends http.BaseClient {
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (closed) {
      throw StateError('Client is already closed');
    }
    final body = utf8.encode(jsonEncode(_releaseJson()));
    return http.StreamedResponse(
      Stream<List<int>>.value(body),
      200,
      headers: const <String, String>{'content-type': 'application/json'},
    );
  }

  @override
  void close() {
    closed = true;
  }
}

Map<String, dynamic> _releaseJson({
  String tag = 'v1.0.3+66',
  String apkName = 'wnacg-v1.0.3-arm64.apk',
  String checksumName = 'SHA256SUMS.txt',
}) {
  final base =
      'https://github.com/$githubRepositoryOwner/$githubRepositoryName/releases/download';
  return <String, dynamic>{
    'tag_name': tag,
    'name': tag,
    'draft': false,
    'prerelease': false,
    'assets': <Map<String, dynamic>>[
      <String, dynamic>{
        'name': apkName,
        'browser_download_url': '$base/$tag/$apkName',
        'size': 1024,
      },
      <String, dynamic>{
        'name': checksumName,
        'browser_download_url': '$base/$tag/$checksumName',
      },
    ],
  };
}

Future<AppUpdateRelease?> _checkRelease(
  Map<String, dynamic> json, {
  String current = '1.0.2+65',
}) async {
  final client = MockClient((request) async {
    expect(request.method, 'GET');
    expect(request.url, githubLatestReleaseUri);
    return http.Response(jsonEncode(json), 200);
  });
  final service = AppUpdateService(
    client: client,
    currentVersion: () async => ReleaseVersion.parse(current),
  );
  try {
    return await service.checkForUpdate();
  } finally {
    service.close();
  }
}
