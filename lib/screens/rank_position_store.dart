import 'dart:convert';

import '../basic/methods.dart';

const int _rankPositionPayloadVersion = 1;
const int _maxStoredTitleLength = 120;

String _boundedStoredTitle(String title) {
  final trimmed = title.trim();
  if (trimmed.length <= _maxStoredTitleLength) {
    return trimmed;
  }
  var end = _maxStoredTitleLength;
  // Keep the UTF-16 storage bound without cutting a valid surrogate pair.
  final last = trimmed.codeUnitAt(end - 1);
  if (last >= 0xD800 && last <= 0xDBFF) {
    final next = trimmed.codeUnitAt(end);
    if (next >= 0xDC00 && next <= 0xDFFF) {
      end--;
    }
  }
  return trimmed.substring(0, end);
}

/// Builds a collision-free property key isolated by ranking [period] and
/// optional [category].
String rankBrowsePositionPropertyKey({
  required String period,
  String category = '',
}) {
  final normalizedPeriod = period.trim().toLowerCase();
  final normalizedCategory = category.trim().toLowerCase();
  return 'rank.manual_position.v1:'
      '${Uri.encodeComponent(normalizedPeriod)}:'
      '${Uri.encodeComponent(normalizedCategory)}';
}

/// Manually saved browsing bookmark for a specific ranking period/category.
class RankBrowsePosition {
  final String period;
  final String category;
  final int page;
  final int comicId;
  final String comicTitle;
  final int indexInPage;
  final int savedAtMillis;

  const RankBrowsePosition({
    required this.period,
    this.category = '',
    required this.page,
    required this.comicId,
    required this.comicTitle,
    required this.indexInPage,
    required this.savedAtMillis,
  });

  String get storageKey =>
      rankBrowsePositionPropertyKey(period: period, category: category);

  Map<String, Object?> toJson() {
    final safeTitle = _boundedStoredTitle(comicTitle);
    return <String, Object?>{
      'v': _rankPositionPayloadVersion,
      'period': period.trim().toLowerCase(),
      'category': category.trim().toLowerCase(),
      'page': page < 1 ? 1 : page,
      'comicId': comicId < 0 ? 0 : comicId,
      'comicTitle': safeTitle,
      'indexInPage': indexInPage < 0 ? 0 : indexInPage,
      'savedAt': savedAtMillis,
    };
  }

  String toEncodedJson() => jsonEncode(toJson());

  static RankBrowsePosition? tryParseJson(
    String raw, {
    String? expectedPeriod,
    String? expectedCategory,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map<Object?, Object?>) {
        return null;
      }
      final version = _asInt(decoded['v']);
      if (version != _rankPositionPayloadVersion) {
        return null;
      }
      final period =
          (decoded['period'] is String
                  ? (decoded['period'] as String).trim().toLowerCase()
                  : '')
              .trim();
      final category = decoded['category'] is String
          ? (decoded['category'] as String).trim().toLowerCase()
          : '';
      if (period.isEmpty) {
        return null;
      }
      if (expectedPeriod != null &&
          period != expectedPeriod.trim().toLowerCase()) {
        return null;
      }
      if (expectedCategory != null &&
          category != expectedCategory.trim().toLowerCase()) {
        return null;
      }
      final page = _asInt(decoded['page']);
      final indexInPage = _asInt(decoded['indexInPage']);
      if (page == null || page < 1 || indexInPage == null || indexInPage < 0) {
        return null;
      }
      final comicId = _asInt(decoded['comicId']) ?? 0;
      final savedAt = _asInt(decoded['savedAt']) ?? 0;
      final rawTitle = decoded['comicTitle'] is String
          ? decoded['comicTitle'] as String
          : '';
      final safeTitle = _boundedStoredTitle(rawTitle);
      return RankBrowsePosition(
        period: period,
        category: category,
        page: page,
        comicId: comicId < 0 ? 0 : comicId,
        comicTitle: safeTitle,
        indexInPage: indexInPage,
        savedAtMillis: savedAt,
      );
    } catch (_) {
      return null;
    }
  }

  static int? _asInt(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value.trim());
    }
    return null;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is RankBrowsePosition &&
        other.period == period &&
        other.category == category &&
        other.page == page &&
        other.comicId == comicId &&
        other.comicTitle == comicTitle &&
        other.indexInPage == indexInPage &&
        other.savedAtMillis == savedAtMillis;
  }

  @override
  int get hashCode => Object.hash(
    period,
    category,
    page,
    comicId,
    comicTitle,
    indexInPage,
    savedAtMillis,
  );
}

typedef RankPropertyReader = Future<String> Function(String key);
typedef RankPropertyWriter = Future<void> Function(String key, String value);

Future<String> _defaultReadProperty(String key) => methods.loadProperty(k: key);

Future<void> _defaultWriteProperty(String key, String value) =>
    methods.saveProperty(k: key, v: value);

/// Persists explicit manual ranking browse bookmarks into the existing local
/// `properties` store, strictly isolated by ranking period and category.
///
/// Never records browsing history automatically: callers must only invoke
/// [save] on explicit user action.
class RankPositionStore {
  final RankPropertyReader _readProperty;
  final RankPropertyWriter _writeProperty;

  const RankPositionStore({
    RankPropertyReader readProperty = _defaultReadProperty,
    RankPropertyWriter writeProperty = _defaultWriteProperty,
  }) : _readProperty = readProperty,
       _writeProperty = writeProperty;

  Future<RankBrowsePosition?> load({
    required String period,
    String category = '',
  }) async {
    final key = rankBrowsePositionPropertyKey(
      period: period,
      category: category,
    );
    final raw = await _readProperty(key);
    return RankBrowsePosition.tryParseJson(
      raw,
      expectedPeriod: period,
      expectedCategory: category,
    );
  }

  Future<void> save(RankBrowsePosition position) async {
    await _writeProperty(position.storageKey, position.toEncodedJson());
  }

  Future<void> clear({required String period, String category = ''}) async {
    final key = rankBrowsePositionPropertyKey(
      period: period,
      category: category,
    );
    await _writeProperty(key, '');
  }
}
