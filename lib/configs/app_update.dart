import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'versions.dart' as version_config;

const String githubRepositoryOwner = 'yangsirly';
const String githubRepositoryName = 'wnacg';
const int maxUpdateApkBytes = 300 * 1024 * 1024;

const String appChannelDefine = String.fromEnvironment(
  'APP_CHANNEL',
  defaultValue: '',
);

enum AppChannel { stable, beta }

AppChannel resolveAppChannel({String? define, String? packageName}) {
  final normalizedDefine = (define ?? appChannelDefine).trim().toLowerCase();
  if (normalizedDefine == 'beta') return AppChannel.beta;
  if (normalizedDefine == 'stable') return AppChannel.stable;
  final normalizedPackage = (packageName ?? '').trim().toLowerCase();
  if (normalizedPackage.endsWith('.beta')) return AppChannel.beta;
  return AppChannel.stable;
}

final Uri githubLatestReleaseUri = Uri.https(
  'api.github.com',
  '/repos/$githubRepositoryOwner/$githubRepositoryName/releases/latest',
);

final Uri githubReleasesListUri = Uri.https(
  'api.github.com',
  '/repos/$githubRepositoryOwner/$githubRepositoryName/releases',
  const <String, String>{'per_page': '10'},
);

class ReleaseVersion implements Comparable<ReleaseVersion> {
  const ReleaseVersion({
    required this.major,
    required this.minor,
    required this.patch,
    this.prerelease = '',
    required this.build,
  });

  final int major;
  final int minor;
  final int patch;
  final String prerelease;
  final int build;

  bool get isPrerelease => prerelease.isNotEmpty;

  static final RegExp _pattern = RegExp(
    r'^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+(\d+))?$',
  );

  factory ReleaseVersion.parse(String value) {
    final match = _pattern.firstMatch(value.trim());
    if (match == null) {
      throw const FormatException('版本格式无效');
    }
    final prerelease = match.group(4) ?? '';
    if (prerelease.isNotEmpty &&
        prerelease.split('.').any((part) => part.isEmpty)) {
      throw const FormatException('版本格式无效');
    }
    return ReleaseVersion(
      major: int.parse(match.group(1)!),
      minor: int.parse(match.group(2)!),
      patch: int.parse(match.group(3)!),
      prerelease: prerelease,
      build: int.tryParse(match.group(5) ?? '0') ?? 0,
    );
  }

  ReleaseVersion withBuild(int value) {
    return ReleaseVersion(
      major: major,
      minor: minor,
      patch: patch,
      prerelease: prerelease,
      build: value,
    );
  }

  @override
  int compareTo(ReleaseVersion other) {
    final display = _compareInts(major, other.major);
    if (display != 0) return display;
    final minorResult = _compareInts(minor, other.minor);
    if (minorResult != 0) return minorResult;
    final patchResult = _compareInts(patch, other.patch);
    if (patchResult != 0) return patchResult;
    final preResult = _comparePrerelease(prerelease, other.prerelease);
    if (preResult != 0) return preResult;
    return _compareInts(build, other.build);
  }

  static int _comparePrerelease(String left, String right) {
    if (left == right) return 0;
    if (left.isEmpty) return 1;
    if (right.isEmpty) return -1;
    final leftParts = left.split('.');
    final rightParts = right.split('.');
    final minLen = leftParts.length < rightParts.length
        ? leftParts.length
        : rightParts.length;
    for (var i = 0; i < minLen; i++) {
      final a = leftParts[i];
      final b = rightParts[i];
      if (a == b) continue;
      final aNum = int.tryParse(a);
      final bNum = int.tryParse(b);
      if (aNum != null && bNum != null) {
        return aNum.compareTo(bNum);
      }
      if (aNum != null) return -1;
      if (bNum != null) return 1;
      return a.compareTo(b);
    }
    return leftParts.length.compareTo(rightParts.length);
  }

  static int _compareInts(int left, int right) => left.compareTo(right);

  @override
  String toString() => '$displayName+$build';

  String get displayName => isPrerelease
      ? '$major.$minor.$patch-$prerelease'
      : '$major.$minor.$patch';
}

class AppUpdateRelease {
  const AppUpdateRelease({
    required this.version,
    required this.tagName,
    required this.releaseName,
    required this.apkUri,
    required this.checksumUri,
    required this.apkName,
    required this.apkSize,
  });

  final ReleaseVersion version;
  final String tagName;
  final String releaseName;
  final Uri apkUri;
  final Uri checksumUri;
  final String apkName;
  final int? apkSize;
}

enum AppInstallResult { started, needsUnknownSourcesPermission }

class AppUpdateException implements Exception {
  const AppUpdateException(this.message);

  final String message;

  @override
  String toString() => message;
}

class AppUpdateDownloadResult {
  const AppUpdateDownloadResult({required this.path, required this.reused});

  final String path;
  final bool reused;
}

class AppUpdateService {
  AppUpdateService({
    http.Client? client,
    MethodChannel? channel,
    AppChannel? appChannel,
    Future<ReleaseVersion> Function()? currentVersion,
    Future<Directory> Function()? updateDirectory,
  }) : _ownsClient = client == null,
       _client = client ?? http.Client(),
       _channel = channel ?? const MethodChannel('methods'),
       _appChannelOverride = appChannel,
       _versionReader = currentVersion,
       _updateDirectoryProvider = updateDirectory;

  final bool _ownsClient;
  final http.Client _client;
  final MethodChannel _channel;
  final AppChannel? _appChannelOverride;
  final Future<ReleaseVersion> Function()? _versionReader;
  final Future<Directory> Function()? _updateDirectoryProvider;

  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }

  Future<AppChannel> currentChannel() async {
    final override = _appChannelOverride;
    if (override != null) return override;
    if (appChannelDefine.trim().isNotEmpty) {
      return resolveAppChannel(define: appChannelDefine);
    }
    final info = await _readAndroidAppInfo();
    return resolveAppChannel(
      define: appChannelDefine,
      packageName: '${info?['packageName'] ?? ''}',
    );
  }

  Future<AppUpdateRelease?> checkForUpdate() async {
    final activeChannel = await currentChannel();
    if (activeChannel == AppChannel.beta) {
      return _checkForBetaUpdate();
    }
    return _checkForStableUpdate();
  }

  Future<AppUpdateRelease?> _checkForStableUpdate() async {
    final response = await _client.get(
      githubLatestReleaseUri,
      headers: const <String, String>{
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'wnacg-app-updater',
      },
    );
    if (response.statusCode == 404) {
      throw const AppUpdateException('当前还没有公开的更新版本');
    }
    if (response.statusCode != 200) {
      throw AppUpdateException('检查更新失败（HTTP ${response.statusCode}）');
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const AppUpdateException('更新信息格式无效');
    }
    final release = _parseRelease(decoded);
    final current = await (_versionReader?.call() ?? _currentVersion());
    // Android requires versionCode to increase even when versionName increases.
    // A build-less tag cannot prove that it is safe for a known installed build.
    if (current.build > 0 && release.version.build <= current.build) {
      return null;
    }
    return release.version.compareTo(current) > 0 ? release : null;
  }

  Future<AppUpdateRelease?> _checkForBetaUpdate() async {
    final response = await _client.get(
      githubReleasesListUri,
      headers: const <String, String>{
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'wnacg-app-updater',
      },
    );
    if (response.statusCode == 404) {
      throw const AppUpdateException('当前还没有可用的测试版本');
    }
    if (response.statusCode != 200) {
      throw AppUpdateException('检查测试版更新失败（HTTP ${response.statusCode}）');
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! List) {
      throw const AppUpdateException('更新信息格式无效');
    }

    AppUpdateRelease? best;
    for (final item in decoded) {
      if (item is! Map) continue;
      final map = item.cast<String, dynamic>();
      if (map['draft'] == true || map['prerelease'] != true) continue;
      final candidate = _tryParseBetaRelease(map);
      if (candidate == null) continue;
      if (best == null || candidate.version.compareTo(best.version) > 0) {
        best = candidate;
      }
    }
    if (best == null) return null;

    final current = await (_versionReader?.call() ?? _currentVersion());
    if (current.build > 0 && best.version.build <= current.build) {
      return null;
    }
    return best.version.compareTo(current) > 0 ? best : null;
  }

  Future<AppUpdateDownloadResult> downloadOrReuseVerifiedApk(
    AppUpdateRelease release, {
    void Function(int received, int? total)? onProgress,
    void Function()? onReused,
  }) async {
    final updateDirectory = await _resolveUpdateDirectory();
    await updateDirectory.create(recursive: true);

    final safeName = release.apkName.split('/').last;
    if (safeName != release.apkName ||
        safeName.isEmpty ||
        safeName.contains('\\') ||
        safeName.contains('..')) {
      throw const AppUpdateException('更新文件名无效');
    }

    // Clean up any partial temp files and stale APKs from older releases while
    // keeping the target APK so we can verify and reuse it before downloading.
    await _cleanupUpdateDirectory(updateDirectory, keepApkName: safeName);

    final partial = File(
      '${updateDirectory.path}${Platform.pathSeparator}$safeName.part',
    );
    final apk = File(
      '${updateDirectory.path}${Platform.pathSeparator}$safeName',
    );

    String? expectedChecksum;
    if (await apk.exists()) {
      final length = await apk.length();
      if (length <= 0 || length > maxUpdateApkBytes) {
        await apk.delete();
      } else {
        final checksumText = await _downloadChecksum(release.checksumUri);
        expectedChecksum = parseSha256Text(checksumText, release.apkName);
        final cachedDigest = await sha256.bind(apk.openRead()).first;
        if (cachedDigest.toString().toLowerCase() ==
            expectedChecksum.toLowerCase()) {
          onReused?.call();
          return AppUpdateDownloadResult(path: apk.path, reused: true);
        }
        await apk.delete();
      }
    }

    final request = http.Request('GET', release.apkUri);
    final response = await _client.send(request);
    if (response.statusCode != 200) {
      throw AppUpdateException('下载更新失败（HTTP ${response.statusCode}）');
    }
    final contentLength = response.contentLength;
    if (contentLength != null && contentLength > maxUpdateApkBytes) {
      throw const AppUpdateException('更新文件超过允许大小');
    }

    var received = 0;
    final sink = partial.openWrite();
    try {
      await for (final chunk in response.stream) {
        received += chunk.length;
        if (received > maxUpdateApkBytes) {
          throw const AppUpdateException('更新文件超过允许大小');
        }
        sink.add(chunk);
        onProgress?.call(received, contentLength);
      }
      await sink.close();
    } catch (_) {
      await sink.close();
      if (await partial.exists()) await partial.delete();
      rethrow;
    }

    final digest = await sha256.bind(partial.openRead()).first;
    final expected =
        expectedChecksum ??
        parseSha256Text(
          await _downloadChecksum(release.checksumUri),
          release.apkName,
        );
    if (digest.toString().toLowerCase() != expected.toLowerCase()) {
      await partial.delete();
      throw const AppUpdateException('更新文件校验失败，已停止安装');
    }
    final verifiedPath = (await partial.rename(apk.path)).path;
    return AppUpdateDownloadResult(path: verifiedPath, reused: false);
  }

  Future<bool> canInstallPackages() async {
    if (!Platform.isAndroid) return false;
    return await _channel.invokeMethod<bool>('androidCanInstallPackages') ??
        false;
  }

  Future<Directory> _resolveUpdateDirectory() async {
    final provider = _updateDirectoryProvider;
    if (provider != null) {
      return provider();
    }
    final temporaryDirectory = await getTemporaryDirectory();
    return Directory(
      '${temporaryDirectory.path}${Platform.pathSeparator}wnacg-updates',
    );
  }

  Future<void> _cleanupUpdateDirectory(
    Directory updateDirectory, {
    required String keepApkName,
  }) async {
    await for (final entity in updateDirectory.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.isEmpty
          ? ''
          : entity.uri.pathSegments.last;
      if (name.isEmpty) continue;
      final lower = name.toLowerCase();
      final isPartial = lower.endsWith('.part');
      final isStaleApk = lower.endsWith('.apk') && name != keepApkName;
      if (isPartial || isStaleApk) {
        try {
          await entity.delete();
        } catch (_) {
          // Best-effort cleanup of stale update artifacts.
        }
      }
    }
  }

  Future<AppInstallResult> installApk(String path) async {
    if (!Platform.isAndroid) {
      throw const AppUpdateException('当前平台暂不支持应用内安装更新');
    }
    final canInstall =
        await _channel.invokeMethod<bool>('androidCanInstallPackages') ?? false;
    if (!canInstall) {
      await _channel.invokeMethod<void>('androidOpenInstallSettings');
      return AppInstallResult.needsUnknownSourcesPermission;
    }
    await _channel.invokeMethod<void>('androidInstallApk', <String, String>{
      'path': path,
    });
    return AppInstallResult.started;
  }

  Future<Map<String, dynamic>?> _readAndroidAppInfo() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMapMethod<String, dynamic>(
        'androidGetAppVersion',
      );
    } catch (_) {
      return null;
    }
  }

  Future<ReleaseVersion> _currentVersion() async {
    final info = await _readAndroidAppInfo();
    if (info != null) {
      final versionName = '${info['versionName'] ?? ''}'.trim();
      final build = int.tryParse('${info['versionCode'] ?? 0}') ?? 0;
      if (versionName.isNotEmpty) {
        try {
          return ReleaseVersion.parse(versionName).withBuild(build);
        } on FormatException {
          // Fall back to the bundled display version for unexpected values.
        }
      }
    }
    return ReleaseVersion.parse(version_config.currentVersion());
  }

  AppUpdateRelease _parseRelease(Map<String, dynamic> json) {
    if (json['draft'] == true || json['prerelease'] == true) {
      throw const AppUpdateException('没有可用的正式更新');
    }
    return _parseReleaseForChannel(json, beta: false);
  }

  AppUpdateRelease? _tryParseBetaRelease(Map<String, dynamic> json) {
    if (json['draft'] == true || json['prerelease'] != true) {
      return null;
    }
    try {
      return _parseReleaseForChannel(json, beta: true);
    } on FormatException {
      return null;
    } on AppUpdateException {
      return null;
    }
  }

  AppUpdateRelease _parseReleaseForChannel(
    Map<String, dynamic> json, {
    required bool beta,
  }) {
    final tagName = '${json['tag_name'] ?? ''}'.trim();
    final version = ReleaseVersion.parse(tagName);
    final rawAssets = json['assets'];
    if (rawAssets is! List) {
      throw const AppUpdateException('更新没有附件');
    }
    final assets = rawAssets
        .whereType<Map>()
        .map((asset) => _ReleaseAsset.fromJson(asset))
        .toList(growable: false);
    final apk = assets.firstWhere(
      (asset) =>
          beta ? _isBetaArm64Apk(asset.name) : _isStableArm64Apk(asset.name),
      orElse: () => throw AppUpdateException(
        beta ? '测试版更新没有 Beta ARM64 APK' : '更新没有 ARM64 APK',
      ),
    );
    final checksumCandidates = assets
        .where((asset) => _isChecksumFor(asset.name, apk.name))
        .toList(growable: false);
    if (checksumCandidates.isEmpty) {
      throw const AppUpdateException('更新没有对应的 SHA-256 校验文件');
    }
    final checksum = checksumCandidates.first;
    final apkUri = _validatedAssetUri(apk.url);
    final checksumUri = _validatedAssetUri(checksum.url);
    var releaseName = '${json['name'] ?? tagName}';
    try {
      // Legacy releases often use the machine tag as their human-facing name.
      releaseName = ReleaseVersion.parse(releaseName).displayName;
    } on FormatException {
      // Preserve descriptive release titles.
    }
    return AppUpdateRelease(
      version: version,
      tagName: tagName,
      releaseName: releaseName,
      apkUri: apkUri,
      checksumUri: checksumUri,
      apkName: apk.name,
      apkSize: apk.size,
    );
  }

  Future<String> _downloadChecksum(Uri uri) async {
    final response = await _client.get(uri);
    if (response.statusCode != 200) {
      throw AppUpdateException('读取更新校验文件失败（HTTP ${response.statusCode}）');
    }
    return response.body;
  }
}

String parseSha256Text(String text, String assetName) {
  final normalizedAsset = assetName.replaceAll('\\', '/');
  final lines = text.split(RegExp(r'\r?\n'));
  String? singleHash;
  for (final line in lines) {
    final match = RegExp(
      r'^\s*([a-fA-F0-9]{64})(?:\s+\*?(.+?))?\s*$',
    ).firstMatch(line);
    if (match == null) continue;
    final hash = match.group(1)!.toLowerCase();
    final file = match.group(2)?.trim().replaceAll('\\', '/');
    if (file == null || file.isEmpty) {
      singleHash ??= hash;
    } else if (file == normalizedAsset || file.endsWith('/$normalizedAsset')) {
      return hash;
    }
  }
  if (singleHash != null) return singleHash;
  throw const AppUpdateException('校验文件中找不到 APK 的 SHA-256');
}

bool _isArm64Apk(String name) {
  final lower = name.toLowerCase();
  return lower.endsWith('.apk') &&
      (lower.contains('arm64') || lower.contains('arm64-v8a')) &&
      !lower.contains('debug');
}

bool _isBetaApkName(String name) {
  final lower = name.toLowerCase();
  return lower.endsWith('-beta.apk') || lower.contains('-beta-');
}

bool _isStableArm64Apk(String name) {
  return _isArm64Apk(name) && !_isBetaApkName(name);
}

bool _isBetaArm64Apk(String name) {
  return _isArm64Apk(name) && _isBetaApkName(name);
}

bool _isChecksumFor(String name, String apkName) {
  final lower = name.toLowerCase();
  final target = apkName.toLowerCase();
  return lower == '$target.sha256' ||
      lower == '$target.sha256sum' ||
      lower == 'sha256sums' ||
      lower == 'sha256sums.txt' ||
      lower == 'checksums.txt';
}

Uri _validatedAssetUri(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null || uri.scheme != 'https' || uri.host != 'github.com') {
    throw const AppUpdateException('更新附件地址不受支持');
  }
  final expectedPrefix =
      '/$githubRepositoryOwner/$githubRepositoryName/releases/download/';
  if (!uri.path.startsWith(expectedPrefix)) {
    throw const AppUpdateException('更新附件地址不受支持');
  }
  return uri;
}

class _ReleaseAsset {
  const _ReleaseAsset({required this.name, required this.url, this.size});

  final String name;
  final String url;
  final int? size;

  factory _ReleaseAsset.fromJson(Map<dynamic, dynamic> json) {
    return _ReleaseAsset(
      name: '${json['name'] ?? ''}',
      url: '${json['browser_download_url'] ?? ''}',
      size: int.tryParse('${json['size'] ?? ''}'),
    );
  }
}
