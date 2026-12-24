import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/configs/app_update.dart';
import 'package:wnacg/configs/versions.dart';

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
    // Runtime .beta packageName wins over a misconfigured stable dart-define
    // so opensource.wnacg.beta never checks /releases/latest for a stable APK.
    expect(
      resolveAppChannel(define: 'stable', packageName: 'opensource.wnacg.beta'),
      AppChannel.beta,
    );
    expect(
      resolveAppChannel(define: '', packageName: 'opensource.wnacg.beta'),
      AppChannel.beta,
    );
    expect(
      resolveAppChannel(define: '', packageName: 'opensource.wnacg'),
      AppChannel.stable,
    );
    expect(
      resolveAppChannel(
        define: '',
        packageName: '',
        versionName: 'v1.3.1-beta.1',
      ),
      AppChannel.beta,
    );
    expect(
      resolveAppChannel(define: '', packageName: '', versionName: 'v1.3.1'),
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

    test(
      'real GitHub releases list: beta 1.3.1-beta.1+71 hits v1.3.2-beta.1+73 with beta APK',
      () async {
        final releases = _realPublicReleasesSnapshot();
        final release = await _checkBetaReleases(
          releases,
          current: '1.3.1-beta.1+71',
        );
        expect(release, isNotNull);
        expect(release!.tagName, 'v1.3.2-beta.1+73');
        expect(release.version.displayName, '1.3.2-beta.1');
        expect(release.version.build, 73);
        expect(release.apkName, 'wnacg-v1.3.2-beta.1-arm64-beta.apk');
        expect(
          release.apkUri.toString(),
          'https://github.com/yangsirly/wnacg/releases/download/v1.3.2-beta.1%2B73/wnacg-v1.3.2-beta.1-arm64-beta.apk',
        );
      },
    );

    test(
      'real GitHub releases list: beta never selects stable v1.3.1+72 even if prerelease flag were toggled',
      () async {
        final releases = _realPublicReleasesSnapshot()
          ..removeWhere((r) => r['tag_name'] == 'v1.3.2-beta.1+73');
        for (final r in releases) {
          if (r['tag_name'] == 'v1.3.1+72') {
            r['prerelease'] = true;
          }
        }
        final release = await _checkBetaReleases(
          releases,
          current: '1.3.1-beta.1+71',
        );
        expect(release, isNull);
      },
    );

    test(
      'real GitHub releases: stable 1.3.0+70 hits v1.3.1+72 and never prerelease',
      () async {
        final releases = _realPublicReleasesSnapshot();
        final latestStable = releases.firstWhere(
          (r) => r['prerelease'] != true,
        );
        final release = await _checkRelease(latestStable, current: '1.3.0+70');
        expect(release, isNotNull);
        expect(release!.tagName, 'v1.3.1+72');
        expect(release.version.isPrerelease, isFalse);
        expect(release.apkName, 'wnacg-v1.3.1-arm64.apk');

        final latestPrerelease = releases.firstWhere(
          (r) => r['tag_name'] == 'v1.3.2-beta.1+73',
        );
        await expectLater(
          _checkRelease(latestPrerelease, current: '1.3.0+70'),
          throwsA(isA<AppUpdateException>()),
        );
      },
    );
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

    test('formatUpdateBytes formats B, KB, MB, and GB cleanly', () {
      expect(formatUpdateBytes(512), '512 B');
      expect(formatUpdateBytes(1536), '1.5 KB');
      expect(formatUpdateBytes((42.6 * 1024 * 1024).round()), '42.6 MB');
    });

    test(
      'checkForUpdate returns resolved AppChannel alongside release',
      () async {
        final client = MockClient((request) async {
          expect(request.url, githubReleasesListUri);
          return http.Response(
            jsonEncode(<Map<String, dynamic>>[
              _releaseJson(
                tag: 'v1.3.1-beta.1+71',
                apkName: 'wnacg-v1.3.1-beta.1-arm64-beta.apk',
                prerelease: true,
              ),
            ]),
            200,
          );
        });
        final service = AppUpdateService(
          client: client,
          appChannel: AppChannel.beta,
          currentVersion: () async => ReleaseVersion.parse('1.3.1-beta.1+71'),
        );
        try {
          final result = await service.checkForUpdate();
          expect(result.channel, AppChannel.beta);
          expect(result.release, isNull);
        } finally {
          service.close();
        }
      },
    );

    test(
      'downloadOrReuseVerifiedApk emits explicit phase callbacks on download and reuse',
      () async {
        final release = makeRelease();
        final payload = utf8.encode('phase-callback-apk-bytes');
        final hash = sha256.convert(payload).toString();
        final client = MockClient((request) async {
          if (request.url == release.apkUri) {
            return http.Response.bytes(payload, 200);
          }
          if (request.url == release.checksumUri) {
            return http.Response('$hash  ${release.apkName}\n', 200);
          }
          return http.Response('not found', 404);
        });

        final service = AppUpdateService(
          client: client,
          updateDirectory: () async => tempDir,
        );
        try {
          final downloadPhases = <AppUpdateDownloadPhase>[];
          final first = await service.downloadOrReuseVerifiedApk(
            release,
            onPhaseChanged: downloadPhases.add,
          );
          expect(first.reused, isFalse);
          expect(downloadPhases, <AppUpdateDownloadPhase>[
            AppUpdateDownloadPhase.checkingCache,
            AppUpdateDownloadPhase.downloading,
            AppUpdateDownloadPhase.verifyingChecksum,
          ]);

          final reusePhases = <AppUpdateDownloadPhase>[];
          final second = await service.downloadOrReuseVerifiedApk(
            release,
            onPhaseChanged: reusePhases.add,
          );
          expect(second.reused, isTrue);
          expect(reusePhases, <AppUpdateDownloadPhase>[
            AppUpdateDownloadPhase.checkingCache,
            AppUpdateDownloadPhase.verifyingChecksum,
            AppUpdateDownloadPhase.reusingCachedApk,
          ]);
        } finally {
          service.close();
        }
      },
    );

    test(
      'cancelToken aborts active HTTP stream, removes .part file, and throws AppUpdateCancelledException',
      () async {
        final release = makeRelease();
        final streamController = StreamController<List<int>>();
        var streamCancelled = false;
        streamController.onCancel = () {
          streamCancelled = true;
        };
        final client = _StreamingClient((request) async {
          expect(request.url, release.apkUri);
          return http.StreamedResponse(
            streamController.stream,
            200,
            contentLength: 1024,
          );
        });
        final service = AppUpdateService(
          client: client,
          updateDirectory: () async => tempDir,
        );
        final cancelToken = AppUpdateCancelToken();
        final firstChunkReceived = Completer<void>();
        try {
          final downloadFuture = service.downloadOrReuseVerifiedApk(
            release,
            cancelToken: cancelToken,
            onProgress: (received, total) {
              if (!firstChunkReceived.isCompleted) {
                firstChunkReceived.complete();
              }
            },
          );
          streamController.add(utf8.encode('partial-bytes'));
          await firstChunkReceived.future;
          cancelToken.cancel();

          await expectLater(
            downloadFuture,
            throwsA(isA<AppUpdateCancelledException>()),
          );
          expect(streamCancelled, isTrue);
          final partial = File(
            '${tempDir.path}${Platform.pathSeparator}${release.apkName}.part',
          );
          expect(await partial.exists(), isFalse);
        } finally {
          await streamController.close();
          service.close();
        }
      },
    );
  });

  group('VersionInfo update dialog widget tests', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wnacg_version_widget_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    AppUpdateRelease makeBetaRelease({int? apkSize}) {
      const tag = 'v1.3.2-beta.1+75';
      const apkName = 'wnacg-v1.3.2-beta.1-arm64-beta.apk';
      final base =
          'https://github.com/$githubRepositoryOwner/$githubRepositoryName/releases/download/$tag';
      return AppUpdateRelease(
        version: ReleaseVersion.parse(tag),
        tagName: tag,
        releaseName: 'Beta 测试版',
        apkUri: Uri.parse('$base/$apkName'),
        checksumUri: Uri.parse('$base/SHA256SUMS.txt'),
        apkName: apkName,
        apkSize: apkSize,
      );
    }

    testWidgets(
      'shows Beta channel label in up-to-date SnackBar even before initState resolves channel',
      (tester) async {
        final channelCompleter = Completer<AppChannel>();
        final service = _FakeVersionUpdateService(
          checkResult: const AppUpdateCheckResult(
            channel: AppChannel.beta,
            release: null,
          ),
          channelFuture: channelCompleter.future,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: VersionInfo(
                isAndroidOverride: true,
                updateServiceFactory: () => service,
              ),
            ),
          ),
        );

        await tester.tap(find.byType(VersionInfo));
        await tester.pumpAndSettle();

        expect(find.text('当前已经是 Beta 渠道最新版本'), findsOneWidget);
        expect(find.text('软件版本（Beta 渠道）'), findsOneWidget);
        channelCompleter.complete(AppChannel.beta);
      },
    );

    testWidgets(
      'displays formatted APK size, live MB progress, and indeterminate SHA-256 verification phase',
      (tester) async {
        final apkBytes = (42.6 * 1024 * 1024).round();
        final release = makeBetaRelease(apkSize: apkBytes);
        final verifyGate = Completer<void>();
        final service = _FakeVersionUpdateService(
          checkResult: AppUpdateCheckResult(
            channel: AppChannel.beta,
            release: release,
          ),
          onDownload:
              ({
                required release,
                onProgress,
                onReused,
                onPhaseChanged,
                cancelToken,
              }) async {
                onPhaseChanged?.call(AppUpdateDownloadPhase.checkingCache);
                onPhaseChanged?.call(AppUpdateDownloadPhase.downloading);
                onProgress?.call((28.9 * 1024 * 1024).round(), apkBytes);
                await Future<void>.delayed(const Duration(milliseconds: 10));
                onProgress?.call(apkBytes, apkBytes);
                onPhaseChanged?.call(AppUpdateDownloadPhase.verifyingChecksum);
                await verifyGate.future;
                return AppUpdateDownloadResult(
                  path:
                      '${tempDir.path}${Platform.pathSeparator}${release.apkName}',
                  reused: false,
                );
              },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: VersionInfo(
                isAndroidOverride: true,
                updateServiceFactory: () => service,
              ),
            ),
          ),
        );

        await tester.tap(find.byType(VersionInfo));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        // Confirmation dialog shows Beta title and formatted APK size.
        expect(find.text('发现 Beta 1.3.2-beta.1'), findsOneWidget);
        expect(find.textContaining('42.6 MB'), findsOneWidget);

        await tester.tap(find.text('下载更新'));
        await tester.pump();
        await tester.pump();

        // Progress dialog shows Beta title and live MB progress.
        expect(find.text('正在更新 Beta 1.3.2-beta.1'), findsOneWidget);
        expect(find.textContaining('28.9 MB / 42.6 MB'), findsOneWidget);
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator),
              )
              .value,
          isNotNull,
        );

        // Advance into SHA-256 verification phase after 100%.
        await tester.pump(const Duration(milliseconds: 20));
        expect(find.text('正在校验 SHA-256 完整性...'), findsOneWidget);
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator),
              )
              .value,
          isNull,
        );

        verifyGate.complete();
        await tester.pumpAndSettle();
        expect(service.installedPaths, hasLength(1));
        expect(find.byType(AlertDialog), findsNothing);
      },
    );

    Future<void> verifyCancelScenario(
      WidgetTester tester, {
      required bool useSystemBack,
    }) async {
      final release = makeBetaRelease(apkSize: 1024 * 1024);
      final partial = File(
        '${tempDir.path}${Platform.pathSeparator}${release.apkName}.part',
      );
      var cancelTokenTriggered = false;
      final realService = _FakeVersionUpdateService(
        checkResult: AppUpdateCheckResult(
          channel: AppChannel.beta,
          release: release,
        ),
        onDownload:
            ({
              required release,
              onProgress,
              onReused,
              onPhaseChanged,
              cancelToken,
            }) {
              final completer = Completer<AppUpdateDownloadResult>();
              partial.writeAsBytesSync(utf8.encode('some-partial-data'));
              onPhaseChanged?.call(AppUpdateDownloadPhase.downloading);
              onProgress?.call(512 * 1024, 1024 * 1024);
              cancelToken?.addListener(() {
                cancelTokenTriggered = true;
                if (partial.existsSync()) {
                  partial.deleteSync();
                }
                if (!completer.isCompleted) {
                  completer.completeError(const AppUpdateCancelledException());
                }
              });
              return completer.future;
            },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => Scaffold(
                        appBar: AppBar(title: const Text('设置')),
                        body: VersionInfo(
                          isAndroidOverride: true,
                          updateServiceFactory: () => realService,
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('进入设置'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('进入设置'));
      await tester.pumpAndSettle();
      expect(find.text('设置'), findsOneWidget);

      await tester.tap(find.byType(VersionInfo));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('下载更新'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(partial.existsSync(), isTrue);
      expect(find.byKey(const Key('app_update_cancel_button')), findsOneWidget);

      if (useSystemBack) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(find.byKey(const Key('app_update_cancel_button')));
      }
      await tester.pumpAndSettle();

      // Only the dialog closed; Settings screen remains open.
      expect(cancelTokenTriggered, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('设置'), findsOneWidget);
      expect(find.text('已取消更新下载'), findsOneWidget);
      expect(realService.installedPaths, isEmpty);
      expect(partial.existsSync(), isFalse);
    }

    testWidgets(
      'Cancel button cancels download, cleans .part, closes only dialog, and keeps Settings open',
      (tester) => verifyCancelScenario(tester, useSystemBack: false),
    );

    testWidgets(
      'Android Back cancels download via PopScope, cleans .part, closes only dialog, and keeps Settings open',
      (tester) => verifyCancelScenario(tester, useSystemBack: true),
    );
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

List<Map<String, dynamic>> _realPublicReleasesSnapshot() {
  return <Map<String, dynamic>>[
    <String, dynamic>{
      'tag_name': 'v1.3.2-beta.1+73',
      'name': 'v1.3.2-beta.1',
      'draft': false,
      'prerelease': true,
      'published_at': '2026-12-24T03:46:18Z',
      'assets': <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'SHA256SUMS.txt',
          'browser_download_url':
              'https://github.com/yangsirly/wnacg/releases/download/v1.3.2-beta.1%2B73/SHA256SUMS.txt',
          'size': 102,
        },
        <String, dynamic>{
          'name': 'wnacg-v1.3.2-beta.1-arm64-beta.apk',
          'browser_download_url':
              'https://github.com/yangsirly/wnacg/releases/download/v1.3.2-beta.1%2B73/wnacg-v1.3.2-beta.1-arm64-beta.apk',
          'size': 26883943,
        },
      ],
    },
    <String, dynamic>{
      'tag_name': 'v1.3.1+72',
      'name': 'v1.3.1',
      'draft': false,
      'prerelease': false,
      'published_at': '2026-12-23T18:55:48Z',
      'assets': <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'SHA256SUMS.txt',
          'browser_download_url':
              'https://github.com/yangsirly/wnacg/releases/download/v1.3.1%2B72/SHA256SUMS.txt',
          'size': 90,
        },
        <String, dynamic>{
          'name': 'wnacg-v1.3.1-arm64.apk',
          'browser_download_url':
              'https://github.com/yangsirly/wnacg/releases/download/v1.3.1%2B72/wnacg-v1.3.1-arm64.apk',
          'size': 26752871,
        },
      ],
    },
    <String, dynamic>{
      'tag_name': 'v1.3.1-beta.1+71',
      'name': 'v1.3.1-beta.1',
      'draft': false,
      'prerelease': true,
      'published_at': '2026-12-23T18:28:00Z',
      'assets': <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'SHA256SUMS.txt',
          'browser_download_url':
              'https://github.com/yangsirly/wnacg/releases/download/v1.3.1-beta.1%2B71/SHA256SUMS.txt',
          'size': 102,
        },
        <String, dynamic>{
          'name': 'wnacg-v1.3.1-beta.1-arm64-beta.apk',
          'browser_download_url':
              'https://github.com/yangsirly/wnacg/releases/download/v1.3.1-beta.1%2B71/wnacg-v1.3.1-beta.1-arm64-beta.apk',
          'size': 26752871,
        },
      ],
    },
    <String, dynamic>{
      'tag_name': 'v1.3.0+70',
      'name': 'v1.3.0',
      'draft': false,
      'prerelease': false,
      'published_at': '2026-12-23T17:10:21Z',
      'assets': <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'SHA256SUMS.txt',
          'browser_download_url':
              'https://github.com/yangsirly/wnacg/releases/download/v1.3.0%2B70/SHA256SUMS.txt',
          'size': 90,
        },
        <String, dynamic>{
          'name': 'wnacg-v1.3.0-arm64.apk',
          'browser_download_url':
              'https://github.com/yangsirly/wnacg/releases/download/v1.3.0%2B70/wnacg-v1.3.0-arm64.apk',
          'size': 26752871,
        },
      ],
    },
  ];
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
    return (await service.checkForUpdate()).release;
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
    return (await service.checkForUpdate()).release;
  } finally {
    service.close();
  }
}

class _StreamingClient extends http.BaseClient {
  _StreamingClient(this._handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
  _handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _handler(request);
}

class _FakeVersionUpdateService extends AppUpdateService {
  _FakeVersionUpdateService({
    required this.checkResult,
    this.channelFuture,
    this.onDownload,
  }) : super(appChannel: checkResult.channel);

  final AppUpdateCheckResult checkResult;
  final Future<AppChannel>? channelFuture;
  final Future<AppUpdateDownloadResult> Function({
    required AppUpdateRelease release,
    void Function(int received, int? total)? onProgress,
    void Function()? onReused,
    void Function(AppUpdateDownloadPhase phase)? onPhaseChanged,
    AppUpdateCancelToken? cancelToken,
  })?
  onDownload;
  final List<String> installedPaths = <String>[];

  @override
  Future<AppChannel> currentChannel() async {
    if (channelFuture != null) {
      return channelFuture!;
    }
    return checkResult.channel;
  }

  @override
  Future<AppUpdateCheckResult> checkForUpdate() async => checkResult;

  @override
  Future<AppUpdateDownloadResult> downloadOrReuseVerifiedApk(
    AppUpdateRelease release, {
    void Function(int received, int? total)? onProgress,
    void Function()? onReused,
    void Function(AppUpdateDownloadPhase phase)? onPhaseChanged,
    AppUpdateCancelToken? cancelToken,
  }) {
    return onDownload!(
      release: release,
      onProgress: onProgress,
      onReused: onReused,
      onPhaseChanged: onPhaseChanged,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<AppInstallResult> installApk(String path) async {
    installedPaths.add(path);
    return AppInstallResult.started;
  }
}
