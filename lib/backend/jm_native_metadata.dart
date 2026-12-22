import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A confirmed native lookup failure; callers must not silently fall back.
///
/// Known codes: NOT_FOUND, RATE_LIMITED, FORBIDDEN, BLOCKED, INVALID_ID,
/// INVALID_DATA, and TIMEOUT. Other platform error codes are preserved without
/// native error details.
class JmNativeLookupException implements Exception {
  final String code;

  const JmNativeLookupException(this.code);

  @override
  String toString() => 'JmNativeLookupException($code)';
}

/// Anonymous Android metadata lookup, or null when native transport is absent.
/// The bridge should pass a parsed numeric ID, not a URL or prefixed query.
Future<({String id, String title, String? author})?> lookupJmNativeMetadata(
  String id,
) => JmNativeMetadataClient().lookup(id);

/// Injectable transport and availability predicate allow tests on any host.
class JmNativeMetadataClient {
  static const _channel = MethodChannel('opensource.wnacg/jm_metadata');
  static const _maxTimeout = Duration(seconds: 32);
  static final _idPattern = RegExp(r'^[1-9][0-9]{0,9}$');
  static final _whitespace = RegExp(r'\s+');
  static final _invalidControls = RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]');

  final MethodChannel channel;
  final bool Function() isAvailable;
  final Duration timeout;

  JmNativeMetadataClient({
    this.channel = _channel,
    bool Function()? isAvailable,
    Duration timeout = _maxTimeout,
  }) : isAvailable = isAvailable ?? _isAndroid,
       timeout = timeout > _maxTimeout
           ? _maxTimeout
           : (timeout > Duration.zero ? timeout : Duration.zero);

  static bool _isAndroid() =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<({String id, String title, String? author})?> lookup(String id) async {
    final normalizedId = id.trim();
    if (!_idPattern.hasMatch(normalizedId)) {
      throw const JmNativeLookupException('INVALID_ID');
    }
    if (!isAvailable()) return null;

    final Object? response;
    try {
      response = await channel
          .invokeMethod<Object?>('lookup', {'id': normalizedId})
          .timeout(timeout);
    } on MissingPluginException {
      return null;
    } on TimeoutException {
      throw const JmNativeLookupException('TIMEOUT');
    } on PlatformException catch (error) {
      if (error.code == 'UNAVAILABLE') return null;
      throw JmNativeLookupException(error.code);
    }

    if (response is! Map || response['id'] != normalizedId) {
      throw const JmNativeLookupException('INVALID_DATA');
    }
    final title = _cleanString(response['title']);
    final rawAuthor = response['author'];
    final author = rawAuthor == null ? null : _cleanString(rawAuthor);
    if (title == null || title.isEmpty) {
      throw const JmNativeLookupException('INVALID_DATA');
    }
    if (rawAuthor != null && author == null) {
      throw const JmNativeLookupException('INVALID_DATA');
    }
    return (
      id: normalizedId,
      title: title,
      author: author == null || author.isEmpty ? null : author,
    );
  }

  static String? _cleanString(Object? value) {
    if (value is! String || _invalidControls.hasMatch(value)) return null;
    return value.replaceAll(_whitespace, ' ').trim();
  }
}
