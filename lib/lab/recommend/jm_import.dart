// Flutter-side bridge for the optional "import from jmcomic-next" entry in the
// reading preference import flow (Android only, `EXP-05` add-on).
//
// Platform contract (`android/app/src/main/kotlin/opensource/wnacg/JmPreferencesChannel.kt`):
// - MethodChannel `wnacg/jm_preferences`, method `pickPreferences`, no args.
//   Native code exclusively owns SAF document picking and any password /
//   decryption prompts. It resolves with:
//     * `null` when the user canceled the picker or password prompt;
//     * otherwise a Map containing ONLY the keys `orderedTags` /
//       `excludedTags`, each mapping to a `List<String>`.
// - PlatformException codes this side understands: busy, invalid, unsupported,
//   too_large, auth_failed, empty, io.
//
// Privacy & safety:
// - This file never logs errors or content, never reads the clipboard, and
//   never persists anything by itself. It only converts the returned ordered /
//   excluded string lists into canonical JSON and delegates 100% of tag
//   validation (bounds, control characters, URLs, duplicate keys, backup
//   envelopes, negative-wins) to the existing strict parser in
//   `tag_import.dart`. No native result is trusted without that re-validation.
// - All error handling surfaces fixed, content-free Chinese sentences; raw
//   native payloads are never echoed back to the UI or logs.

import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/services.dart';

import 'tag_import.dart';

/// Name of the platform channel implemented by the Android host.
const String jmPreferencesChannelName = 'wnacg/jm_preferences';

/// The single method this side invokes on [jmPreferencesChannelName].
const String jmPreferencesPickMethod = 'pickPreferences';

/// Fixed, content-free Chinese user messages (never echo native payloads).
const String _msgBusy = '导入正在进行中，请稍后再试';
const String _msgInvalid = '导入内容格式不正确，无法导入';
const String _msgDeviceUnsupported = '当前设备不支持从 jmcomic-next 导入';
const String _msgNativeUnsupported = '暂不支持该备份版本或当前设备无法打开文件选择器';
const String _msgTooLarge = '导入内容过大，请精简后再试';
const String _msgAuthFailed = '密码错误或文件校验失败，请重试';
const String _msgEmpty = '备份中未找到可导入的标签偏好';
const String _msgIo = '读取文件失败，请重试';
const String _msgGeneric = '导入失败，请重试';

/// Failure with a fixed, content-free Chinese message safe to show directly.
class JmPreferenceImportException implements Exception {
  final String userMessage;

  const JmPreferenceImportException(this.userMessage);

  @override
  String toString() => userMessage;
}

/// Invokes the Android-only `pickPreferences` platform channel and returns the
/// strictly validated tag lists, or `null` when the user canceled.
///
/// Everything the native side returns is re-validated through
/// [parseTagImport], so only plain `orderedTags` / `excludedTags` string lists
/// within the parser's bounds can ever come back out of [pickPreferences].
class JmPreferenceImporter {
  final MethodChannel _channel;
  final bool Function()? _isAndroidOverride;

  const JmPreferenceImporter({
    MethodChannel? channel,
    @visibleForTesting bool Function()? isAndroid,
  })  : _channel = channel ??
            const MethodChannel(jmPreferencesChannelName),
        _isAndroidOverride = isAndroid;

  /// Whether the Android-only jmcomic-next import entry is available.
  bool get isAvailable => _isAndroid;

  bool get _isAndroid {
    final override = _isAndroidOverride;
    if (override != null) {
      return override();
    }
    if (kIsWeb) {
      return false;
    }
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  /// Returns the validated import, or `null` if the user canceled.
  ///
  /// Throws [JmPreferenceImportException] with a fixed Chinese message on any
  /// failure; never logs and never echoes native content.
  Future<TagImport?> pickPreferences() async {
    if (!_isAndroid) {
      throw const JmPreferenceImportException(_msgDeviceUnsupported);
    }
    Object? raw;
    try {
      raw = await _channel.invokeMethod<Object?>(jmPreferencesPickMethod);
    } on PlatformException catch (error) {
      throw JmPreferenceImportException(_messageForCode(error.code));
    } catch (_) {
      throw const JmPreferenceImportException(_msgGeneric);
    }
    try {
      return _validateNativeResult(raw);
    } on FormatException catch (error) {
      throw JmPreferenceImportException(
        error.message.isNotEmpty ? error.message : _msgInvalid,
      );
    }
  }

  /// Maps PlatformException codes to fixed friendly Chinese sentences.
  String _messageForCode(String code) {
    switch (code) {
      case 'busy':
        return _msgBusy;
      case 'invalid':
        return _msgInvalid;
      case 'unsupported':
        return _msgNativeUnsupported;
      case 'too_large':
        return _msgTooLarge;
      case 'auth_failed':
        return _msgAuthFailed;
      case 'empty':
        return _msgEmpty;
      case 'io':
        return _msgIo;
      default:
        return _msgGeneric;
    }
  }

  /// Validates the raw native return value. `null` means canceled.
  ///
  /// Accepted shape: a Map with only the optional keys `orderedTags` /
  /// `excludedTags`, each a list of plain strings. The lists are re-encoded to
  /// canonical JSON and passed through [parseTagImport] so every parser bound
  /// (size, tag length/count, control characters, URLs, negative-wins)
  /// applies identically to the paste path.
  TagImport? _validateNativeResult(Object? raw) {
    if (raw == null) {
      return null;
    }
    if (raw is! Map) {
      throw const FormatException(_msgInvalid);
    }
    for (final key in raw.keys) {
      if (key != 'orderedTags' && key != 'excludedTags') {
        throw const FormatException(_msgInvalid);
      }
    }
    final ordered = raw.containsKey('orderedTags')
        ? _readStringList(raw['orderedTags'])
        : const <String>[];
    final excluded = raw.containsKey('excludedTags')
        ? _readStringList(raw['excludedTags'])
        : const <String>[];
    final canonical = jsonEncode(<String, List<String>>{
      'orderedTags': ordered,
      'excludedTags': excluded,
    });
    return parseTagImport(canonical);
  }

  List<String> _readStringList(Object? value) {
    if (value is! List) {
      throw const FormatException(_msgInvalid);
    }
    final result = <String>[];
    for (final item in value) {
      if (item is! String) {
        throw const FormatException(_msgInvalid);
      }
      result.add(item);
    }
    return result;
  }
}
