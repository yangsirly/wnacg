import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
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

  test('release versions compare prerelease identifiers per SemVer', () {
    final stable130 = ReleaseVersion.parse('1.3.0+70');
    final beta1 = ReleaseVersion.parse('1.3.1-beta.1+71');
    final beta2 = ReleaseVersion.parse('1.3.1-beta.2+72');
    final beta10 = ReleaseVersion.parse('1.3.1-beta.10+80');
    final stable131 = ReleaseVersion.parse('1.3.1+73');

    expect(beta1.isPrerelease, isTrue);
    expect(beta1.displayName, '1.3.1-beta.1');
    expect(beta1.toString(), '1.3.1-beta.1+71');
    expect(beta1.withBuild(75).toString(), '1.3.1-beta.1+75');
    expect(stable130.isPrerelease, isFalse);

    expect(beta1.compareTo(stable130), greaterThan(0));
    expect(beta2.compareTo(beta1), greaterThan(0));
    expect(beta10.compareTo(beta2), greaterThan(0));
    expect(stable131.compareTo(beta2), greaterThan(0));
    expect(beta2.compareTo(stable131), lessThan(0));
  });

  test('resolveAppChannel respects APP_CHANNEL define and package suffix', () {
    expect(
      resolveAppChannel(define: 'beta', packageName: 'opensource.wnacg'),
      AppChannel.beta,
    );
    expect(
      resolveAppChannel(define: 'stable', packageName: 'opensource.wnacg.beta'),
      AppChannel.stable,
    );
    expect(
      resolveAppChannel(define: '', packageName: 'opensource.wnacg.beta'),
      AppChannel.beta,
    );
    expect(
      resolveAppChannel(define: '', packageName: 'opensource.wnacg'),
      AppChannel.stable,
    );
    expect(resolveAppChannel(define: '', packageName: ''), AppChannel.stable);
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
    expect(() => ReleaseVersion.parse('1.0.0-'), throwsFormatException);
    expect(() => ReleaseVersion.parse('1.0.0-beta..1'), throwsFormatException);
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
        _releaseJson(tag: 'v1.0.2+65', apkName: 'wnacg-v1.0.2+65-arm64.apk'),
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
        await expectLater(
          _checkRelease(json),
          throwsA(isA<AppUpdateException>()),
        );
      });
    }

    test('requires the corresponding checksum attachment', () async {
      final json = _releaseJson(checksumName: 'other.apk.sha256');
      await expectLater(
        _checkRelease(json),
        throwsA(isA<AppUpdateException>()),
      );
    });

    for (final name in <String>[
      'wnacg-v1.0.3-x86_64.apk',
      'wnacg-v1.0.3-arm64-debug.apk',
      'wnacg-v1.0.3-arm64-beta.apk',
      'wnacg-v1.0.3-arm64.zip',
    ]) {
      test('stable channel rejects $name', () async {
        await expectLater(
          _checkRelease(_releaseJson(apkName: name)),
          throwsA(isA<AppUpdateException>()),
        );
      });
    }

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

  group('beta channel prerelease discovery (mock HTTP only)', () {
    test(
      'selects latest valid prerelease and beta APK from releases list',
      () async {
        final releases = <Map<String, dynamic>>[
          _releaseJson(
            tag: 'v1.3.0+70',
            apkName: 'wnacg-v1.3.0-arm64.apk',
            prerelease: false,
          ),
          _releaseJson(
            tag: 'v1.3.2-beta.1+75',
            apkName: 'wnacg-v1.3.2-beta.1-arm64-beta.apk',
            draft: true,
            prerelease: true,
          ),
          _releaseJson(
            tag: 'v1.3.1-beta.2+72',
            apkName: 'wnacg-v1.3.1-beta.2-arm64-beta.apk',
            prerelease: true,
          ),
          _releaseJson(
            tag: 'v1.3.1-beta.1+71',
            apkName: 'wnacg-v1.3.1-beta.1-arm64-beta.apk',
            prerelease: true,
          ),
          _releaseJson(
            tag: 'v1.3.3-beta.1+80',
            apkName: 'wnacg-v1.3.3-arm64.apk', // missing -beta marker
            prerelease: true,
          ),
        ];
        final release = await _checkBetaReleases(
          releases,
          current: '1.3.1-beta.1+71',
        );
        expect(release, isNotNull);
        expect(release!.tagName, 'v1.3.1-beta.2+72');
        expect(release.version.displayName, '1.3.1-beta.2');
        expect(release.apkName, 'wnacg-v1.3.1-beta.2-arm64-beta.apk');
      },
    );

    test(
      'beta channel allows updating from stable 1.3.0+70 to 1.3.1-beta.1+71',
      () async {
        final releases = <Map<String, dynamic>>[
          _releaseJson(
            tag: 'v1.3.1-beta.1+71',
            apkName: 'wnacg-v1.3.1-beta.1-arm64-beta.apk',
            prerelease: true,
          ),
        ];
        final release = await _checkBetaReleases(releases, current: '1.3.0+70');
        expect(release, isNotNull);
        expect(release!.tagName, 'v1.3.1-beta.1+71');
      },
    );

    test('beta channel returns null when already on latest beta', () async {
      final releases = <Map<String, dynamic>>[
        _releaseJson(
          tag: 'v1.3.1-beta.1+71',
          apkName: 'wnacg-v1.3.1-beta.1-arm64-beta.apk',
          prerelease: true,
        ),
      ];
      expect(
        await _checkBetaReleases(releases, current: '1.3.1-beta.1+71'),
        isNull,
      );
    });

    test('beta channel returns null when only stable releases exist', () async {
      final releases = <Map<String, dynamic>>[
        _releaseJson(
          tag: 'v1.3.0+70',
          apkName: 'wnacg-v1.3.0-arm64.apk',
          prerelease: false,
        ),
      ];
      expect(await _checkBetaReleases(releases, current: '1.2.0+69'), isNull);
    });
  });

  group('cached APK verification, reuse, and cleanup', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wnacg_update_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    AppUpdateRelease makeRelease({
      String tag = 'v1.0.3+66',
      String apkName = 'wnacg-v1.0.3-arm64.apk',
    }) {
      final base =
          'https://github.com/$githubRepositoryOwner/$githubRepositoryName/releases/download/$tag';
      return AppUpdateRelease(
        version: ReleaseVersion.parse(tag),
        tagName: tag,
        releaseName: '1.0.3',
        apkUri: Uri.parse('$base/$apkName'),
        checksumUri: Uri.parse('$base/SHA256SUMS.txt'),
        apkName: apkName,
        apkSize: 1024,
      );
    }

    test('reuses valid cached APK without downloading APK again', () async {
      final release = makeRelease();
      final payload = utf8.encode('valid-apk-bytes-v1.0.3');
      final hash = sha256.convert(payload).toString();
      final cachedApk = File(
        '${tempDir.path}${Platform.pathSeparator}${release.apkName}',
      );
      await cachedApk.writeAsBytes(payload);
      final stalePart = File(
        '${tempDir.path}${Platform.pathSeparator}${release.apkName}.part',
      );
      await stalePart.writeAsString('half-downloaded');

      var apkRequests = 0;
      var checksumRequests = 0;
      var reusedCallbackCalled = false;
      final client = MockClient((request) async {
        if (request.url == release.apkUri) {
          apkRequests += 1;
          return http.Response('should not be downloaded', 500);
        }
        if (request.url == release.checksumUri) {
          checksumRequests += 1;
          return http.Response('$hash  ${release.apkName}\n', 200);
        }
        return http.Response('not found', 404);
      });

      final service = AppUpdateService(
        client: client,
        updateDirectory: () async => tempDir,
      );
      try {
        final result = await service.downloadOrReuseVerifiedApk(
          release,
          onReused: () => reusedCallbackCalled = true,
        );
        expect(result.reused, isTrue);
        expect(result.path, cachedApk.path);
        expect(reusedCallbackCalled, isTrue);
        expect(apkRequests, 0);
        expect(checksumRequests, 1);
        expect(await stalePart.exists(), isFalse);
        expect(await cachedApk.exists(), isTrue);
      } finally {
        service.close();
      }
    });

    test(
      'deletes corrupted cached APK, re-downloads, and verifies against release checksum',
      () async {
        final release = makeRelease();
        final validPayload = utf8.encode('fresh-valid-apk-bytes');
        final validHash = sha256.convert(validPayload).toString();
        final cachedApk = File(
          '${tempDir.path}${Platform.pathSeparator}${release.apkName}',
        );
        await cachedApk.writeAsBytes(utf8.encode('corrupted-apk-bytes'));

        var apkRequests = 0;
        var checksumRequests = 0;
        final client = MockClient((request) async {
          if (request.url == release.apkUri) {
            apkRequests += 1;
            return http.Response.bytes(validPayload, 200);
          }
          if (request.url == release.checksumUri) {
            checksumRequests += 1;
            return http.Response('$validHash  ${release.apkName}\n', 200);
          }
          return http.Response('not found', 404);
        });

        final service = AppUpdateService(
          client: client,
          updateDirectory: () async => tempDir,
        );
        try {
          final result = await service.downloadOrReuseVerifiedApk(release);
          expect(result.reused, isFalse);
          expect(result.path, cachedApk.path);
          expect(apkRequests, 1);
          expect(checksumRequests, 1);
          expect(await cachedApk.readAsBytes(), validPayload);
        } finally {
          service.close();
        }
      },
    );

    test('cleans up stale old-version APKs and partial files', () async {
      final release = makeRelease();
      final payload = utf8.encode('current-version-apk');
      final hash = sha256.convert(payload).toString();
      final currentApk = File(
        '${tempDir.path}${Platform.pathSeparator}${release.apkName}',
      );
      final oldApk = File(
        '${tempDir.path}${Platform.pathSeparator}wnacg-v1.0.2-arm64.apk',
      );
      final oldPart = File(
        '${tempDir.path}${Platform.pathSeparator}wnacg-v1.0.1-arm64.apk.part',
      );
      await currentApk.writeAsBytes(payload);
      await oldApk.writeAsString('old-apk');
      await oldPart.writeAsString('old-part');

      final client = MockClient((request) async {
        if (request.url == release.checksumUri) {
          return http.Response('$hash  ${release.apkName}\n', 200);
        }
        return http.Response('unexpected', 500);
      });

      final service = AppUpdateService(
        client: client,
        updateDirectory: () async => tempDir,
      );
      try {
        final result = await service.downloadOrReuseVerifiedApk(release);
        expect(result.reused, isTrue);
        expect(await currentApk.exists(), isTrue);
        expect(await oldApk.exists(), isFalse);
        expect(await oldPart.exists(), isFalse);
      } finally {
        service.close();
      }
    });

    test('deletes empty cached APK and re-downloads', () async {
      final release = makeRelease();
      final validPayload = utf8.encode('non-empty-apk');
      final validHash = sha256.convert(validPayload).toString();
      final cachedApk = File(
        '${tempDir.path}${Platform.pathSeparator}${release.apkName}',
      );
      await cachedApk.writeAsBytes(const <int>[]);

      var apkRequests = 0;
      final client = MockClient((request) async {
        if (request.url == release.apkUri) {
          apkRequests += 1;
          return http.Response.bytes(validPayload, 200);
        }
        if (request.url == release.checksumUri) {
          return http.Response('$validHash  ${release.apkName}\n', 200);
        }
        return http.Response('not found', 404);
      });

      final service = AppUpdateService(
        client: client,
        updateDirectory: () async => tempDir,
      );
      try {
        final result = await service.downloadOrReuseVerifiedApk(release);
        expect(result.reused, isFalse);
        expect(apkRequests, 1);
        expect(await cachedApk.readAsBytes(), validPayload);
      } finally {
        service.close();
      }
    });

    test('keeps cached APK when checksum fetch fails transiently', () async {
      final release = makeRelease();
      final payload = utf8.encode('valid-apk-bytes');
      final cachedApk = File(
        '${tempDir.path}${Platform.pathSeparator}${release.apkName}',
      );
      await cachedApk.writeAsBytes(payload);

      final client = MockClient((request) async {
        if (request.url == release.checksumUri) {
          return http.Response('error', 503);
        }
        return http.Response('unexpected', 500);
      });

      final service = AppUpdateService(
        client: client,
        updateDirectory: () async => tempDir,
      );
      try {
        await expectLater(
          service.downloadOrReuseVerifiedApk(release),
          throwsA(isA<AppUpdateException>()),
        );
        expect(await cachedApk.exists(), isTrue);
        expect(await cachedApk.readAsBytes(), payload);
      } finally {
        service.close();
      }
    });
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
  bool draft = false,
  bool prerelease = false,
}) {
  final base =
      'https://github.com/$githubRepositoryOwner/$githubRepositoryName/releases/download';
  return <String, dynamic>{
    'tag_name': tag,
    'name': tag,
    'draft': draft,
    'prerelease': prerelease,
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
    appChannel: AppChannel.stable,
    currentVersion: () async => ReleaseVersion.parse(current),
  );
  try {
    return await service.checkForUpdate();
  } finally {
    service.close();
  }
}

Future<AppUpdateRelease?> _checkBetaReleases(
  List<Map<String, dynamic>> jsonList, {
  String current = '1.3.0+70',
}) async {
  final client = MockClient((request) async {
    expect(request.method, 'GET');
    expect(request.url, githubReleasesListUri);
    return http.Response(jsonEncode(jsonList), 200);
  });
  final service = AppUpdateService(
    client: client,
    appChannel: AppChannel.beta,
    currentVersion: () async => ReleaseVersion.parse(current),
  );
  try {
    return await service.checkForUpdate();
  } finally {
    service.close();
  }
}
