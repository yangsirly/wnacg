import 'dart:convert';

import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/lab/share/reading_list_codec.dart';

/// Bucket names and the pure export / merge / materialize engine.
///
/// Recommend documents keep feedback, style names, and ordered/excluded tags.
/// This path does not call `local_backup.dart` `_sanitizeRecommend`. That
/// helper drops feedback on purpose; cloud sync must not.

const List<String> cloudSyncBucketNames = <String>[
  'settings',
  'themes',
  'recommend',
  'recommend_folder',
  'lists',
  'shelf',
  'history',
  'discover',
];

const Map<String, String> cloudSyncBucketLabels = <String, String>{
  'settings': '设置',
  'themes': '主题',
  'recommend': '阅读偏好',
  'recommend_folder': '收藏夹作品',
  'lists': '我的清单',
  'shelf': '稍后再看',
  'history': '阅读历史',
  'discover': '发现',
};

const Set<String> cloudSyncSettingsKeys = portableSettingsKeys;

const String cloudSyncViewLogCleanKey = portableViewLogCleanKey;
const String cloudSyncRecommendKey = portableRecommendKey;
const String cloudSyncListsKey = portableListsKey;
const String cloudSyncListsMetaKey = 'lab_shared_reading_lists_meta_v1';
const String cloudSyncShelfKey = portableShelfKey;
const String cloudSyncDiscoverEnabledKey = portableDiscoverEnabledKey;
const String cloudSyncDiscoverFeedExclusionsEnabledKey =
    portableDiscoverFeedExclusionsEnabledKey;
const String cloudSyncDiscoverUpdatesKey = portableDiscoverUpdatesKey;
const String cloudSyncDiscoverRankKey = portableDiscoverRankKey;
const String cloudSyncCreatorWatchKey = portableCreatorWatchKey;
const String cloudSyncDiscoveryStateKey = portableDiscoveryStateKey;
const String cloudSyncThemeModeKey = portableThemeModeKey;
const String cloudSyncThemeLightKey = portableThemeLightKey;
const String cloudSyncThemeDarkKey = portableThemeDarkKey;
const String cloudSyncThemeCustomsKey = portableThemeCustomsKey;
const String cloudSyncDeviceMetaKey = portableCloudSyncDeviceMetaKey;

const String cloudSyncViewLogCleanNotice =
    '已同步阅读记录保存时长。新设备会按这个周期清理本地阅读历史，请确认这是你想要的。';

/// Quick folder snapshots stay inside the recommend document and are capped
/// here. Whole-folder ids move to the recommend_folder bucket instead.
const int cloudSyncQuickFolderIdCap = 500;

/// Maps each cloud sync bucket name to the exact logical property keys
/// required to export it. `history` is backed by `view_log` instead of
/// `properties`, so its property key set is empty.
const Map<String, Set<String>> cloudSyncBucketPropertyKeys =
    <String, Set<String>>{
      'settings': cloudSyncSettingsKeys,
      'themes': <String>{
        cloudSyncThemeModeKey,
        cloudSyncThemeLightKey,
        cloudSyncThemeDarkKey,
        cloudSyncThemeCustomsKey,
      },
      'recommend': <String>{cloudSyncRecommendKey},
      'recommend_folder': <String>{cloudSyncRecommendKey},
      'lists': <String>{cloudSyncListsKey, cloudSyncListsMetaKey},
      'shelf': <String>{cloudSyncShelfKey},
      'history': <String>{},
      'discover': <String>{
        cloudSyncDiscoverEnabledKey,
        cloudSyncDiscoverFeedExclusionsEnabledKey,
        cloudSyncDiscoverUpdatesKey,
        cloudSyncDiscoverRankKey,
        cloudSyncCreatorWatchKey,
        cloudSyncDiscoveryStateKey,
      },
    };

const Set<String> _cloudSyncAccountScopedLogicalKeys = <String>{
  cloudSyncRecommendKey,
  cloudSyncDiscoverUpdatesKey,
  cloudSyncDiscoverRankKey,
  cloudSyncCreatorWatchKey,
  cloudSyncDiscoveryStateKey,
};

/// Maps a committed SQLite physical `properties` key (scoped or unscoped) to
/// the Cloud Sync bucket(s) that depend on it. Device metadata and non-portable
/// keys return an empty set.
Set<String> cloudSyncBucketsForPhysicalPropertyKey(String physicalKey) {
  if (physicalKey.isEmpty ||
      physicalKey == cloudSyncDeviceMetaKey ||
      physicalKey.startsWith('${cloudSyncDeviceMetaKey}_')) {
    return const <String>{};
  }
  var logicalKey = physicalKey;
  for (final candidate in _cloudSyncAccountScopedLogicalKeys) {
    if (physicalKey == candidate || physicalKey.startsWith('${candidate}_')) {
      logicalKey = candidate;
      break;
    }
  }
  final matched = <String>{};
  for (final entry in cloudSyncBucketPropertyKeys.entries) {
    if (entry.value.contains(logicalKey)) {
      matched.add(entry.key);
    }
  }
  return matched;
}

/// Returns the logical property keys needed to read [buckets], or all
/// readable cloud sync property keys when [buckets] is omitted.
Set<String> cloudSyncPropertyKeysForBuckets(Iterable<String>? buckets) {
  if (buckets == null) {
    return cloudSyncReadablePropertyKeys;
  }
  final keys = <String>{};
  for (final bucket in buckets) {
    final bucketKeys = cloudSyncBucketPropertyKeys[bucket];
    if (bucketKeys != null) {
      keys.addAll(bucketKeys);
    }
  }
  return keys;
}

/// Whether reading [buckets] requires scanning the `view_log` history table.
bool cloudSyncBucketsNeedHistory(Iterable<String>? buckets) {
  if (buckets == null) {
    return true;
  }
  return buckets.contains('history');
}

const Set<String> cloudSyncReadablePropertyKeys = <String>{
  ...cloudSyncSettingsKeys,
  cloudSyncThemeModeKey,
  cloudSyncThemeLightKey,
  cloudSyncThemeDarkKey,
  cloudSyncThemeCustomsKey,
  cloudSyncRecommendKey,
  cloudSyncListsKey,
  cloudSyncListsMetaKey,
  cloudSyncShelfKey,
  cloudSyncDiscoverEnabledKey,
  cloudSyncDiscoverFeedExclusionsEnabledKey,
  cloudSyncDiscoverUpdatesKey,
  cloudSyncDiscoverRankKey,
  cloudSyncCreatorWatchKey,
  cloudSyncDiscoveryStateKey,
  cloudSyncDeviceMetaKey,
};

/// Resolves a portable logical cloud-sync property key to the active
/// account-scoped SQLite `properties` key. Guest scope keeps unscoped keys.
String cloudSyncPhysicalPropertyKeyForLogical(
  String logicalKey, {
  String? accountScope,
}) => physicalPropertyKeyForLogical(logicalKey, accountScope: accountScope);

class CloudSyncMergeLimits {
  const CloudSyncMergeLimits({
    this.maxStyles = 12,
    this.maxFeedbackPerStyle = 500,
    this.maxOrderedTags = 50,
    this.maxExcludedTags = 100,
    this.maxFolderIdsPerStyle = 100000,
    this.maxLists = 100,
    this.maxWorks = 10000,
    this.maxWorksPerList = 500,
    this.maxListChars = 256 * 1024,
    this.maxMetaChars = 512 * 1024,
    this.maxHistory = 20000,
    this.maxShelfBytes = 1024 * 1024,
    this.maxSeen = 1000,
    this.maxDismissed = 500,
    this.maxAuthors = 40,
    this.maxHits = 240,
    this.maxHistoryTitleChars = 400,
  });

  final int maxStyles;
  final int maxFeedbackPerStyle;
  final int maxOrderedTags;
  final int maxExcludedTags;
  final int maxFolderIdsPerStyle;
  final int maxLists;
  final int maxWorks;
  final int maxWorksPerList;
  final int maxListChars;
  final int maxMetaChars;
  final int maxHistory;
  final int maxShelfBytes;
  final int maxSeen;
  final int maxDismissed;
  final int maxAuthors;
  final int maxHits;
  final int maxHistoryTitleChars;
}

class CloudSyncMergeResult {
  const CloudSyncMergeResult({
    required this.document,
    this.warnings = const <String>[],
    this.viewLogCleanChanged = false,
  });

  final Map<String, Object?> document;
  final List<String> warnings;
  final bool viewLogCleanChanged;
}

class CloudSyncHistoryRow {
  const CloudSyncHistoryRow({
    required this.id,
    required this.title,
    required this.page,
    required this.at,
  });

  final int id;
  final String title;
  final int page;
  final int at;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'page': page,
    'at': at,
  };
}

class CloudSyncStampBook {
  const CloudSyncStampBook({
    this.settingsAt = const <String, int>{},
    this.settingsValues = const <String, String>{},
    this.themesAt = 0,
    this.themeValues = const <String, String>{},
    this.discoverEnabledAt = 0,
    this.discoverEnabledValue = '',
    this.discoverFeedExclusionsEnabledAt = 0,
    this.discoverFeedExclusionsEnabledValue = '',
  });

  final Map<String, int> settingsAt;
  final Map<String, String> settingsValues;
  final int themesAt;
  final Map<String, String> themeValues;
  final int discoverEnabledAt;
  final String discoverEnabledValue;
  final int discoverFeedExclusionsEnabledAt;
  final String discoverFeedExclusionsEnabledValue;

  static CloudSyncStampBook fromMeta(Map<String, Object?> meta) {
    return CloudSyncStampBook(
      settingsAt: _intMap(meta['settingsAt']),
      settingsValues: _stringMap(meta['settingsValues']),
      themesAt: _asInt(meta['themesAt']),
      themeValues: _stringMap(meta['themeValues']),
      discoverEnabledAt: _asInt(meta['discoverEnabledAt']),
      discoverEnabledValue: _string(meta['discoverEnabledValue']),
      discoverFeedExclusionsEnabledAt: _asInt(
        meta['discoverFeedExclusionsEnabledAt'],
      ),
      discoverFeedExclusionsEnabledValue: _string(
        meta['discoverFeedExclusionsEnabledValue'],
      ),
    );
  }

  Map<String, Object?> toMetaFields() => <String, Object?>{
    'settingsAt': settingsAt,
    'settingsValues': settingsValues,
    'themesAt': themesAt,
    'themeValues': themeValues,
    'discoverEnabledAt': discoverEnabledAt,
    'discoverEnabledValue': discoverEnabledValue,
    'discoverFeedExclusionsEnabledAt': discoverFeedExclusionsEnabledAt,
    'discoverFeedExclusionsEnabledValue': discoverFeedExclusionsEnabledValue,
  };
}

class CloudSyncExported {
  const CloudSyncExported({
    required this.buckets,
    required this.stamps,
    this.bucketErrors = const <String, String>{},
  });

  final Map<String, Map<String, Object?>> buckets;
  final CloudSyncStampBook stamps;
  final Map<String, String> bucketErrors;
}

class CloudSyncMaterialized {
  const CloudSyncMaterialized({
    required this.properties,
    this.history,
    this.viewLogCleanNotice,
  });

  final Map<String, String> properties;
  final List<CloudSyncHistoryRow>? history;
  final String? viewLogCleanNotice;
}

CloudSyncExported exportCloudSyncBuckets({
  required Map<String, String> properties,
  required List<CloudSyncHistoryRow> history,
  required CloudSyncStampBook stamps,
  required int nowMs,
  CloudSyncMergeLimits limits = const CloudSyncMergeLimits(),
  Iterable<String>? bucketNames,
}) {
  final requested = bucketNames?.toSet();
  bool wants(String name) => requested == null || requested.contains(name);

  final buckets = <String, Map<String, Object?>>{};
  final bucketErrors = <String, String>{};

  Map<String, int> settingsAt = stamps.settingsAt;
  Map<String, String> settingsValues = stamps.settingsValues;
  if (wants('settings')) {
    settingsAt = Map<String, int>.from(stamps.settingsAt);
    settingsValues = Map<String, String>.from(stamps.settingsValues);
    final keys = <String, Object?>{};
    for (final key in cloudSyncSettingsKeys) {
      final value = properties[key];
      if (value == null || value.isEmpty || value.length > 4096) {
        continue;
      }
      final previous = settingsValues[key];
      final at = previous == value ? (settingsAt[key] ?? nowMs) : nowMs;
      settingsAt[key] = at;
      settingsValues[key] = value;
      keys[key] = <String, Object?>{
        'value': value,
        'at': at,
        if (key == cloudSyncViewLogCleanKey) 'clearsHistory': true,
      };
    }
    for (final key in settingsValues.keys.toList()) {
      if (!keys.containsKey(key)) {
        settingsValues.remove(key);
        settingsAt.remove(key);
      }
    }
    buckets['settings'] = <String, Object?>{'v': 1, 'keys': keys};
  }

  int themesAt = stamps.themesAt;
  Map<String, String> themeValues = stamps.themeValues;
  if (wants('themes')) {
    final mode = properties[cloudSyncThemeModeKey] ?? '';
    final light = properties[cloudSyncThemeLightKey] ?? '';
    final dark = properties[cloudSyncThemeDarkKey] ?? '';
    final customs = properties[cloudSyncThemeCustomsKey] ?? '';
    final previousThemes = stamps.themeValues;
    final themesChanged =
        previousThemes['mode'] != mode ||
        previousThemes['light'] != light ||
        previousThemes['dark'] != dark ||
        previousThemes['customs'] != customs;
    themesAt = themesChanged
        ? nowMs
        : (stamps.themesAt == 0 ? nowMs : stamps.themesAt);
    themeValues = <String, String>{
      'mode': mode,
      'light': light,
      'dark': dark,
      'customs': customs,
    };
    buckets['themes'] = <String, Object?>{
      'v': 1,
      'at': themesAt,
      if (mode.isNotEmpty && mode.length <= 256 * 1024) 'mode': mode,
      if (light.isNotEmpty && light.length <= 256 * 1024) 'light': light,
      if (dark.isNotEmpty && dark.length <= 256 * 1024) 'dark': dark,
      if (customs.isNotEmpty && customs.length <= 256 * 1024)
        'customs': customs,
    };
  }

  final wantsRecommend = wants('recommend');
  final wantsRecommendFolder = wants('recommend_folder');
  if (wantsRecommend || wantsRecommendFolder) {
    SplitRecommend split;
    try {
      split = splitRecommendDocument(properties[cloudSyncRecommendKey]);
    } on CloudSyncBucketException catch (error) {
      if (wantsRecommend) {
        bucketErrors['recommend'] = error.message;
      }
      if (wantsRecommendFolder) {
        bucketErrors['recommend_folder'] = error.message;
      }
      split = const SplitRecommend(
        document: <String, Object?>{},
        folderIds: <String, List<int>>{},
      );
    }
    if (wantsRecommend) {
      buckets['recommend'] = split.document;
    }
    if (wantsRecommendFolder) {
      buckets['recommend_folder'] = <String, Object?>{
        'v': 1,
        'styles': split.folderIds,
      };
    }
  }

  if (wants('lists')) {
    buckets['lists'] = _exportLists(properties);
  }
  if (wants('shelf')) {
    buckets['shelf'] = _exportShelf(properties[cloudSyncShelfKey]);
  }
  if (wants('history')) {
    buckets['history'] = _historyDocument(history, limits);
  }

  int discoverEnabledAt = stamps.discoverEnabledAt;
  String discoverEnabledValue = stamps.discoverEnabledValue;
  int discoverFeedExclusionsEnabledAt = stamps.discoverFeedExclusionsEnabledAt;
  String discoverFeedExclusionsEnabledValue =
      stamps.discoverFeedExclusionsEnabledValue;
  if (wants('discover')) {
    buckets['discover'] = _exportDiscover(properties, stamps, nowMs);
    final currentDiscoverEnabled =
        properties[cloudSyncDiscoverEnabledKey] ?? '';
    discoverEnabledAt =
        currentDiscoverEnabled == stamps.discoverEnabledValue &&
            stamps.discoverEnabledAt > 0
        ? stamps.discoverEnabledAt
        : nowMs;
    discoverEnabledValue = currentDiscoverEnabled;
    final currentFeedExclusions =
        properties[cloudSyncDiscoverFeedExclusionsEnabledKey] ?? '';
    discoverFeedExclusionsEnabledAt =
        currentFeedExclusions == stamps.discoverFeedExclusionsEnabledValue &&
            stamps.discoverFeedExclusionsEnabledAt > 0
        ? stamps.discoverFeedExclusionsEnabledAt
        : nowMs;
    discoverFeedExclusionsEnabledValue = currentFeedExclusions;
  }

  return CloudSyncExported(
    buckets: buckets,
    stamps: CloudSyncStampBook(
      settingsAt: settingsAt,
      settingsValues: settingsValues,
      themesAt: themesAt,
      themeValues: themeValues,
      discoverEnabledAt: discoverEnabledAt,
      discoverEnabledValue: discoverEnabledValue,
      discoverFeedExclusionsEnabledAt: discoverFeedExclusionsEnabledAt,
      discoverFeedExclusionsEnabledValue: discoverFeedExclusionsEnabledValue,
    ),
    bucketErrors: bucketErrors,
  );
}

class SplitRecommend {
  const SplitRecommend({required this.document, required this.folderIds});

  final Map<String, Object?> document;
  final Map<String, List<int>> folderIds;
}

/// Removes rebuildable fetched tags. Whole-folder work ids move to the
/// `recommend_folder` bucket. Feedback stays on the recommend document.
SplitRecommend splitRecommendDocument(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return const SplitRecommend(
      document: <String, Object?>{},
      folderIds: <String, List<int>>{},
    );
  }
  final decoded = _decodeMap(raw, '阅读偏好');
  return _splitRecommendMap(decoded);
}

SplitRecommend _splitRecommendMap(Map<String, Object?> decoded) {
  final version = _asInt(decoded['v']);
  if (version != 1 && version != 2) {
    throw CloudSyncBucketException('阅读偏好版本无法识别');
  }
  final folderIds = <String, List<int>>{};
  if (version == 1) {
    final folder = _splitFolder(decoded['folder'], 'default', folderIds);
    final rawFeedback = decoded['feedback'];
    final rawImported = decoded['imported'];
    final rawImp = decoded['imp'];
    final at = _asInt(decoded['at']);
    return SplitRecommend(
      document: _cleanRecommendRoot(<String, Object?>{
        'v': 1,
        'enabled': decoded['enabled'] == true,
        if (rawFeedback is Map) 'feedback': _cleanFeedback(rawFeedback),
        'folder': ?folder,
        if (rawImported is Map) 'imported': _cleanImported(rawImported),
        if (rawImp is bool) 'imp': rawImp,
        if (at > 0) 'at': at,
      }),
      folderIds: folderIds,
    );
  }
  final styles = <Map<String, Object?>>[];
  final rawStyles = decoded['styles'];
  if (rawStyles is List) {
    for (final raw in rawStyles) {
      if (raw is! Map) {
        continue;
      }
      final id = _string(raw['id']);
      if (id.isEmpty) {
        continue;
      }
      final folder = _splitFolder(raw['folder'], id, folderIds);
      final rawFeedback = raw['feedback'];
      final rawImported = raw['imported'];
      final rawImp = raw['imp'];
      final styleAt = _asInt(raw['at']);
      styles.add(<String, Object?>{
        'id': id,
        'name': _string(raw['name']),
        if (rawFeedback is Map) 'feedback': _cleanFeedback(rawFeedback),
        'folder': ?folder,
        if (rawImported is Map) 'imported': _cleanImported(rawImported),
        if (rawImp is bool) 'imp': rawImp,
        if (styleAt > 0) 'at': styleAt,
      });
    }
  }
  final at = _asInt(decoded['at']);
  final rev = _asInt(decoded['rev']);
  final seq = _asInt(decoded['seq']);
  return SplitRecommend(
    document: <String, Object?>{
      'v': 2,
      'enabled': decoded['enabled'] == true,
      'activeStyleId': _string(decoded['activeStyleId']),
      'styles': styles,
      if (at > 0) 'at': at,
      if (rev > 0) 'rev': rev,
      if (seq > 0) 'seq': seq,
    },
    folderIds: folderIds,
  );
}

bool cloudSyncBucketIsEmpty(String name, Map<String, Object?>? document) {
  if (document == null || document.isEmpty) {
    return true;
  }
  switch (name) {
    case 'settings':
      final keys = document['keys'];
      return keys is! Map || keys.isEmpty;
    case 'themes':
      return _string(document['light']).isEmpty &&
          _string(document['dark']).isEmpty &&
          _string(document['customs']).isEmpty;
    case 'recommend':
      return !_recommendHasPayload(document);
    case 'recommend_folder':
      final styles = document['styles'];
      if (styles is! Map) {
        return true;
      }
      for (final ids in styles.values) {
        if (ids is List && ids.isNotEmpty) {
          return false;
        }
      }
      return true;
    case 'lists':
      final lists = document['lists'];
      return lists is! List || lists.isEmpty;
    case 'shelf':
      final items = document['items'];
      return items is! Map || items.isEmpty;
    case 'history':
      final items = document['items'];
      return items is! List || items.isEmpty;
    case 'discover':
      return !_discoverHasPayload(document);
    default:
      return true;
  }
}

CloudSyncMergeResult mergeCloudSyncBucket(
  String name,
  Map<String, Object?>? local,
  Map<String, Object?>? remote, {
  CloudSyncMergeLimits limits = const CloudSyncMergeLimits(),
}) {
  final localEmpty = cloudSyncBucketIsEmpty(name, local);
  final remoteEmpty = cloudSyncBucketIsEmpty(name, remote);
  if (localEmpty && remoteEmpty) {
    return const CloudSyncMergeResult(document: <String, Object?>{});
  }
  if (remoteEmpty) {
    return CloudSyncMergeResult(document: _copyDocument(local!));
  }
  if (localEmpty) {
    return CloudSyncMergeResult(document: _copyDocument(remote!));
  }
  switch (name) {
    case 'settings':
      return _mergeSettings(local!, remote!);
    case 'themes':
      return _mergeThemes(local!, remote!);
    case 'recommend':
      return _mergeRecommend(local!, remote!, limits);
    case 'recommend_folder':
      return _mergeFolder(local!, remote!, limits);
    case 'lists':
      return _mergeLists(local!, remote!, limits);
    case 'shelf':
      return _mergeShelf(local!, remote!, limits);
    case 'history':
      return _mergeHistory(local!, remote!, limits);
    case 'discover':
      return _mergeDiscover(local!, remote!, limits);
    default:
      throw CloudSyncBucketException('未知同步桶 $name');
  }
}

CloudSyncMaterialized materializeCloudSyncBuckets({
  required Map<String, String> currentProperties,
  required Map<String, Map<String, Object?>> buckets,
  String? viewLogCleanNotice,
}) {
  final properties = <String, String>{};
  if (buckets.containsKey('settings')) {
    final keys = buckets['settings']!['keys'];
    if (keys is Map) {
      for (final entry in keys.entries) {
        final key = entry.key.toString();
        if (!cloudSyncSettingsKeys.contains(key)) {
          continue;
        }
        final value = entry.value is Map
            ? _string((entry.value as Map)['value'])
            : '';
        if (value.isNotEmpty) {
          properties[key] = value;
        }
      }
    }
  }
  if (buckets.containsKey('themes')) {
    final themes = buckets['themes']!;
    _putTheme(properties, cloudSyncThemeModeKey, themes['mode']);
    _putTheme(properties, cloudSyncThemeLightKey, themes['light']);
    _putTheme(properties, cloudSyncThemeDarkKey, themes['dark']);
    _putTheme(properties, cloudSyncThemeCustomsKey, themes['customs']);
  }
  if (buckets.containsKey('recommend') ||
      buckets.containsKey('recommend_folder')) {
    properties[cloudSyncRecommendKey] = stitchRecommendProperty(
      currentRaw: currentProperties[cloudSyncRecommendKey],
      recommend: buckets['recommend'],
      folder: buckets['recommend_folder'],
    );
  }
  if (buckets.containsKey('lists')) {
    final lists = buckets['lists']!;
    properties[cloudSyncListsKey] = jsonEncode(<String, Object?>{
      'v': 1,
      'lists': lists['lists'] is List ? lists['lists'] : const <Object>[],
    });
    final meta = lists['meta'];
    properties[cloudSyncListsMetaKey] = jsonEncode(
      meta is Map
          ? _copyDocument(_objectMap(meta))
          : <String, Object?>{'v': 1, 'lists': <String, Object?>{}},
    );
  }
  if (buckets.containsKey('shelf')) {
    properties[cloudSyncShelfKey] = jsonEncode(<String, Object?>{
      'v': 1,
      'items': buckets['shelf']!['items'] is Map
          ? buckets['shelf']!['items']
          : <String, Object?>{},
    });
  }
  if (buckets.containsKey('discover')) {
    final discover = buckets['discover']!;
    final enabled = discover['enabled'];
    if (enabled is Map && _string(enabled['value']).isNotEmpty) {
      properties[cloudSyncDiscoverEnabledKey] = _string(enabled['value']);
    }
    final feedExclusions = discover['feedExclusionsEnabled'];
    if (feedExclusions is Map && _string(feedExclusions['value']).isNotEmpty) {
      properties[cloudSyncDiscoverFeedExclusionsEnabledKey] = _string(
        feedExclusions['value'],
      );
    }
    final rules = discover['rules'];
    if (rules is Map) {
      _putRules(properties, cloudSyncDiscoverUpdatesKey, rules['updates']);
      _putRules(properties, cloudSyncDiscoverRankKey, rules['rank']);
    }
    final creators = discover['creators'];
    if (creators is Map) {
      properties[cloudSyncCreatorWatchKey] = jsonEncode(
        _copyDocument(_objectMap(creators)),
      );
    }
    final state = discover['state'];
    if (state is Map) {
      properties[cloudSyncDiscoveryStateKey] = jsonEncode(<String, Object?>{
        'v': 1,
        'seen': state['seen'] is List ? state['seen'] : const <Object>[],
        'dismissed': state['dismissed'] is List
            ? state['dismissed']
            : const <Object>[],
      });
    }
  }
  List<CloudSyncHistoryRow>? history;
  if (buckets.containsKey('history')) {
    history = _historyRows(buckets['history']!);
  }
  return CloudSyncMaterialized(
    properties: properties,
    history: history,
    viewLogCleanNotice: viewLogCleanNotice,
  );
}

String stitchRecommendProperty({
  required String? currentRaw,
  Map<String, Object?>? recommend,
  Map<String, Object?>? folder,
}) {
  final current = currentRaw == null || currentRaw.trim().isEmpty
      ? null
      : _tryDecodeMap(currentRaw);
  final folderIds = _folderIdMap(folder);
  final base = recommend ?? _recommendDocFromProperty(current);
  if (base.isEmpty || !_recommendHasPayload(base)) {
    if (current == null) {
      return '';
    }
  }
  final version = _asInt(base['v']);
  if (version == 2 || (version == 0 && base['styles'] is List)) {
    final currentStylesById = _indexStylesById(current);
    final styles = <Map<String, Object?>>[];
    final rawStyles = base['styles'];
    if (rawStyles is List) {
      for (final raw in rawStyles) {
        if (raw is! Map) {
          continue;
        }
        final style = _shallowStringMap(raw);
        final id = _string(style['id']);
        final currentStyle = currentStylesById[id];
        final ids = _preferFolderIds(
          folderIds[id],
          style['folder'],
          currentStyle?['folder'],
        );
        final ftags = _ftagsFor(currentStyle?['folder'], ids);
        final candidateFolder = style['folder'] is Map
            ? style['folder'] as Map
            : (currentStyle?['folder'] is Map
                  ? currentStyle!['folder'] as Map
                  : null);
        final rawFolder =
            candidateFolder != null &&
                !_isSyntheticFolderMissingPageBounds(candidateFolder)
            ? candidateFolder
            : null;
        Map<String, Object?>? folderMap;
        if (rawFolder != null) {
          folderMap = <String, Object?>{};
          rawFolder.forEach((key, value) {
            final k = key is String ? key : key.toString();
            if (k == 'ftags' || (k == 'ids' && ids.isNotEmpty)) {
              return;
            }
            folderMap![k] = value;
          });
          if (ids.isNotEmpty) {
            folderMap['ids'] = ids;
          }
          if (ftags != null) {
            folderMap['ftags'] = ftags;
          }
          style['folder'] = folderMap;
        } else {
          style.remove('folder');
        }
        styles.add(style);
      }
    }
    return jsonEncode(<String, Object?>{
      'v': 2,
      'enabled': base['enabled'] == true,
      'activeStyleId': _string(base['activeStyleId']).isEmpty
          ? 'default'
          : _string(base['activeStyleId']),
      'styles': styles,
      if (_asInt(base['at']) > 0) 'at': _asInt(base['at']),
      if (_asInt(base['rev']) > 0) 'rev': _asInt(base['rev']),
      if (_asInt(base['seq']) > 0) 'seq': _asInt(base['seq']),
    });
  }
  var folderMap = _copyMap(base['folder']);
  if (folderMap != null && _isSyntheticFolderMissingPageBounds(folderMap)) {
    folderMap = null;
  }
  final ids = _preferFolderIds(
    folderIds['default'],
    folderMap,
    current?['folder'],
  );
  final ftags = _ftagsFor(current?['folder'], ids);
  if (folderMap != null) {
    folderMap.remove('ftags');
    if (ids.isNotEmpty) {
      folderMap['ids'] = ids;
    }
    if (ftags != null) {
      folderMap['ftags'] = ftags;
    }
  }
  return jsonEncode(
    _cleanRecommendRoot(<String, Object?>{
      'v': 1,
      'enabled': base['enabled'] == true,
      if (base['feedback'] is Map) 'feedback': base['feedback'],
      'folder': ?folderMap,
      if (base['imported'] is Map) 'imported': base['imported'],
      if (base['imp'] is bool) 'imp': base['imp'],
      if (_asInt(base['at']) > 0) 'at': _asInt(base['at']),
    }),
  );
}

CloudSyncMergeResult _mergeSettings(
  Map<String, Object?> local,
  Map<String, Object?> remote,
) {
  final localKeys = _copyMap(local['keys']) ?? <String, Object?>{};
  final remoteKeys = _copyMap(remote['keys']) ?? <String, Object?>{};
  final names = <String>{...localKeys.keys, ...remoteKeys.keys};
  final merged = <String, Object?>{};
  var viewLogChanged = false;
  final localClean = _settingValue(localKeys[cloudSyncViewLogCleanKey]);
  for (final name in names) {
    if (!cloudSyncSettingsKeys.contains(name)) {
      continue;
    }
    final left = localKeys[name];
    final right = remoteKeys[name];
    final winner = _newerSetting(left, right);
    if (winner == null) {
      continue;
    }
    final value = _settingValue(winner);
    if (value == null || value.isEmpty) {
      continue;
    }
    merged[name] = <String, Object?>{
      'value': value,
      'at': _asInt(winner is Map ? winner['at'] : null),
      if (name == cloudSyncViewLogCleanKey) 'clearsHistory': true,
    };
  }
  final winningClean = _settingValue(merged[cloudSyncViewLogCleanKey]);
  if (winningClean != null && winningClean != localClean) {
    viewLogChanged = true;
  }
  return CloudSyncMergeResult(
    document: <String, Object?>{'v': 1, 'keys': merged},
    viewLogCleanChanged: viewLogChanged,
    warnings: viewLogChanged
        ? const <String>[cloudSyncViewLogCleanNotice]
        : const <String>[],
  );
}

CloudSyncMergeResult _mergeThemes(
  Map<String, Object?> local,
  Map<String, Object?> remote,
) {
  final winner = _asInt(remote['at']) > _asInt(local['at']) ? remote : local;
  return CloudSyncMergeResult(
    document: <String, Object?>{
      'v': 1,
      'at': _asInt(winner['at']),
      if (_string(winner['light']).isNotEmpty)
        'light': _string(winner['light']),
      if (_string(winner['dark']).isNotEmpty) 'dark': _string(winner['dark']),
      if (_string(winner['customs']).isNotEmpty)
        'customs': _string(winner['customs']),
    },
  );
}

CloudSyncMergeResult _mergeRecommend(
  Map<String, Object?> local,
  Map<String, Object?> remote,
  CloudSyncMergeLimits limits,
) {
  final warnings = <String>[];
  final localStyles = _styleList(local);
  final remoteStyles = _styleList(remote);
  final remoteById = <String, Map<String, Object?>>{
    for (final style in remoteStyles) _string(style['id']): style,
  };
  final usedNames = <String, String>{};
  final merged = <Map<String, Object?>>[];
  var stopped = false;
  for (final style in localStyles) {
    final id = _string(style['id']);
    final other = remoteById.remove(id);
    final next = other == null
        ? style
        : _mergeStyle(style, other, limits, warnings);
    final nameKey = _string(next['name']).toLowerCase();
    usedNames[nameKey] = id;
    merged.add(next);
  }
  for (final style in remoteStyles) {
    final id = _string(style['id']);
    if (!remoteById.containsKey(id)) {
      continue;
    }
    if (stopped || merged.length >= limits.maxStyles) {
      stopped = true;
      warnings.add('风格已达 ${limits.maxStyles} 个上限，其余风格没有并入');
      break;
    }
    final nameKey = _string(style['name']).toLowerCase();
    final owner = usedNames[nameKey];
    if (owner != null && owner != id) {
      warnings.add('风格「${_string(style['name'])}」与已有风格重名，已保留原风格');
      continue;
    }
    usedNames[nameKey] = id;
    merged.add(style);
    remoteById.remove(id);
  }
  if (merged.isEmpty) {
    merged.add(<String, Object?>{'id': 'default', 'name': '综合'});
  }
  final hasDefault = merged.any((style) => _string(style['id']) == 'default');
  if (!hasDefault) {
    if (merged.length >= limits.maxStyles) {
      warnings.add('缺少默认风格，已停止合并并保留本机阅读偏好');
      return CloudSyncMergeResult(
        document: _copyDocument(local),
        warnings: warnings,
      );
    }
    merged.insert(0, <String, Object?>{'id': 'default', 'name': '综合'});
  }
  for (final style in merged) {
    if (_string(style['id']) == 'default') {
      style['name'] = '综合';
    }
  }
  final localAt = _docAt(local, localStyles);
  final remoteAt = _docAt(remote, remoteStyles);
  final preferRemote = remoteAt > localAt;
  final enabled = preferRemote
      ? remote['enabled'] == true
      : local['enabled'] == true;
  final activeCandidate = _string(
    preferRemote ? remote['activeStyleId'] : local['activeStyleId'],
  );
  final fallbackActive = _string(
    preferRemote ? local['activeStyleId'] : remote['activeStyleId'],
  );
  final ids = <String>{for (final style in merged) _string(style['id'])};
  final active = ids.contains(activeCandidate)
      ? activeCandidate
      : (ids.contains(fallbackActive) ? fallbackActive : 'default');
  var maxSerial = 0;
  for (final id in ids) {
    if (id.startsWith('s')) {
      final serial = int.tryParse(id.substring(1)) ?? 0;
      if (serial > maxSerial) {
        maxSerial = serial;
      }
    }
  }
  final seq = <int>[
    _asInt(local['seq']),
    _asInt(remote['seq']),
    maxSerial + 1,
  ].reduce((a, b) => a > b ? a : b);
  final maxAt = localAt > remoteAt ? localAt : remoteAt;
  final localRev = _asInt(local['rev']);
  final remoteRev = _asInt(remote['rev']);
  final maxRev = localRev > remoteRev ? localRev : remoteRev;
  final bothV1 =
      _asInt(local['v']) == 1 && _asInt(remote['v']) == 1 && merged.length == 1;
  if (bothV1) {
    final only = merged.first;
    return CloudSyncMergeResult(
      document: _cleanRecommendRoot(<String, Object?>{
        'v': 1,
        'enabled': enabled,
        if (only['feedback'] is Map) 'feedback': only['feedback'],
        if (only['folder'] is Map) 'folder': only['folder'],
        if (only['imported'] is Map) 'imported': only['imported'],
        if (only['imp'] is bool) 'imp': only['imp'],
        if (maxAt > 0) 'at': maxAt,
      }),
      warnings: warnings,
    );
  }
  return CloudSyncMergeResult(
    document: <String, Object?>{
      'v': 2,
      'enabled': enabled,
      'activeStyleId': active,
      'styles': merged,
      if (maxAt > 0) 'at': maxAt,
      if (maxRev > 0) 'rev': maxRev,
      'seq': seq,
    },
    warnings: warnings,
  );
}

Map<String, Object?> _mergeStyle(
  Map<String, Object?> local,
  Map<String, Object?> remote,
  CloudSyncMergeLimits limits,
  List<String> warnings,
) {
  final localAt = _asInt(local['at']);
  final remoteAt = _asInt(remote['at']);
  final preferred = remoteAt > localAt
      ? _string(remote['name'])
      : _string(local['name']);
  final fallback = remoteAt > localAt
      ? _string(local['name'])
      : _string(remote['name']);
  final name = preferred.isEmpty ? fallback : preferred;
  final feedback = _mergeFeedback(
    _copyMap(local['feedback']) ?? <String, Object?>{},
    _copyMap(remote['feedback']) ?? <String, Object?>{},
    limits,
    warnings,
  );
  final imported = _mergeImported(
    _copyMap(local['imported']),
    _copyMap(remote['imported']),
    limits,
  );
  final folder = _prepareSyncedFolder(
    _newerMap(_copyMap(local['folder']), _copyMap(remote['folder'])),
  );
  final localImp = local['imp'] is bool ? local['imp'] as bool : null;
  final remoteImp = remote['imp'] is bool ? remote['imp'] as bool : null;
  final bool? imp = remoteAt > localAt
      ? (remoteImp ?? localImp)
      : (localImp ?? remoteImp);
  final maxStyleAt = localAt > remoteAt ? localAt : remoteAt;
  return _cleanStyle(<String, Object?>{
    'id': _string(local['id']),
    'name': _string(local['id']) == 'default' ? '综合' : name,
    if (feedback.isNotEmpty) 'feedback': feedback,
    if (folder != null && folder.isNotEmpty) 'folder': folder,
    if (imported != null && imported.isNotEmpty) 'imported': imported,
    'imp': ?imp,
    if (maxStyleAt > 0) 'at': maxStyleAt,
  });
}

Map<String, Object?> _mergeFeedback(
  Map<String, Object?> local,
  Map<String, Object?> remote,
  CloudSyncMergeLimits limits,
  List<String> warnings,
) {
  final ids = <String>{...local.keys, ...remote.keys};
  final merged = <String, Map<String, Object?>>{};
  for (final id in ids) {
    final left = _copyMap(local[id]);
    final right = _copyMap(remote[id]);
    final winner = right == null
        ? left
        : left == null
        ? right
        : (_asInt(right['at']) > _asInt(left['at']) ? right : left);
    if (winner == null) {
      continue;
    }
    final vote = winner['v'];
    final tags = winner['tags'];
    if (vote != 1 && vote != -1) {
      continue;
    }
    if (tags is! List) {
      continue;
    }
    final normalizedTags = tags.whereType<String>().toList(growable: false);
    if (vote != -1 && normalizedTags.isEmpty) {
      continue;
    }
    merged[id] = <String, Object?>{
      'v': vote,
      'tags': normalizedTags,
      if (_asInt(winner['at']) > 0) 'at': _asInt(winner['at']),
    };
  }
  if (merged.length <= limits.maxFeedbackPerStyle) {
    return merged;
  }
  warnings.add('单个风格的反馈超过 ${limits.maxFeedbackPerStyle} 条，已保留较新的记录');
  final ranked = merged.entries.toList()
    ..sort((a, b) {
      final at = _asInt(b.value['at']).compareTo(_asInt(a.value['at']));
      if (at != 0) {
        return at;
      }
      return a.key.compareTo(b.key);
    });
  return <String, Object?>{
    for (final entry in ranked.take(limits.maxFeedbackPerStyle))
      entry.key: entry.value,
  };
}

Map<String, Object?>? _mergeImported(
  Map<String, Object?>? local,
  Map<String, Object?>? remote,
  CloudSyncMergeLimits limits,
) {
  if (local == null && remote == null) {
    return null;
  }
  final ordered = _unionStrings(
    _stringList(local?['ord']),
    _stringList(remote?['ord']),
    limits.maxOrderedTags,
  );
  final excluded = _unionStrings(
    _stringList(local?['exc']),
    _stringList(remote?['exc']),
    limits.maxExcludedTags,
  );
  if (ordered.isEmpty && excluded.isEmpty) {
    return null;
  }
  return <String, Object?>{
    if (ordered.isNotEmpty) 'ord': ordered,
    if (excluded.isNotEmpty) 'exc': excluded,
  };
}

CloudSyncMergeResult _mergeFolder(
  Map<String, Object?> local,
  Map<String, Object?> remote,
  CloudSyncMergeLimits limits,
) {
  final warnings = <String>[];
  final styles = <String, List<int>>{};
  final localStyles = _folderIdMap(local);
  final remoteStyles = _folderIdMap(remote);
  final ids = <String>{...localStyles.keys, ...remoteStyles.keys};
  for (final id in ids) {
    final kept = <int>[];
    final seen = <int>{};
    for (final workId in <int>[...?localStyles[id], ...?remoteStyles[id]]) {
      if (workId <= 0 || !seen.add(workId)) {
        continue;
      }
      if (kept.length >= limits.maxFolderIdsPerStyle) {
        warnings.add('风格 $id 的整夹作品已达到 ${limits.maxFolderIdsPerStyle} 个上限');
        break;
      }
      kept.add(workId);
    }
    kept.sort();
    if (kept.isNotEmpty) {
      styles[id] = kept;
    }
  }
  return CloudSyncMergeResult(
    document: <String, Object?>{'v': 1, 'styles': styles},
    warnings: warnings,
  );
}

CloudSyncMergeResult _mergeLists(
  Map<String, Object?> local,
  Map<String, Object?> remote,
  CloudSyncMergeLimits limits,
) {
  final warnings = <String>[];
  final localLists = _listEntries(local['lists']);
  final remoteLists = _listEntries(remote['lists']);
  final remoteById = <String, _ListEntry>{
    for (final entry in remoteLists) entry.id: entry,
  };
  final merged = <_ListEntry>[];
  var totalWorks = 0;
  var stoppedLists = false;
  for (final entry in localLists) {
    final other = remoteById.remove(entry.id);
    final next = other == null
        ? entry
        : _mergeListEntry(entry, other, limits, warnings);
    if (totalWorks + next.works.length > limits.maxWorks) {
      warnings.add('清单作品已达到 ${limits.maxWorks} 条上限');
      break;
    }
    totalWorks += next.works.length;
    merged.add(next);
  }
  for (final entry in remoteLists) {
    if (!remoteById.containsKey(entry.id)) {
      continue;
    }
    if (stoppedLists || merged.length >= limits.maxLists) {
      stoppedLists = true;
      warnings.add('清单已达到 ${limits.maxLists} 份上限，其余清单没有并入');
      break;
    }
    if (totalWorks + entry.works.length > limits.maxWorks) {
      warnings.add('清单作品已达到 ${limits.maxWorks} 条上限');
      break;
    }
    totalWorks += entry.works.length;
    merged.add(entry);
    remoteById.remove(entry.id);
  }
  final fitted = _fitLists(merged, limits, warnings);
  final meta = _mergeListMeta(local['meta'], remote['meta'], <String>{
    for (final entry in fitted) entry.id,
  });
  return CloudSyncMergeResult(
    document: <String, Object?>{
      'v': 1,
      'lists': <Map<String, Object?>>[
        for (final entry in fitted)
          <String, Object?>{
            'id': entry.id,
            'name': entry.name,
            'works': entry.encoded,
          },
      ],
      'meta': meta,
    },
    warnings: warnings,
  );
}

class _ListEntry {
  _ListEntry({
    required this.id,
    required this.name,
    required this.encoded,
    required this.works,
  });

  final String id;
  final String name;
  String encoded;
  List<SharedWork> works;
}

_ListEntry _mergeListEntry(
  _ListEntry local,
  _ListEntry remote,
  CloudSyncMergeLimits limits,
  List<String> warnings,
) {
  final byKey = <String, SharedWork>{};
  for (final work in local.works) {
    byKey[work.compositeKey] = work;
  }
  for (final work in remote.works) {
    byKey.putIfAbsent(work.compositeKey, () => work);
  }
  var works = byKey.values.toList(growable: false);
  if (works.length > limits.maxWorksPerList) {
    warnings.add('清单「${local.name}」超过单份上限，已截断');
    works = works.take(limits.maxWorksPerList).toList(growable: false);
  }
  final encoded = _encodeWorks(works) ?? local.encoded;
  return _ListEntry(
    id: local.id,
    name: local.name,
    encoded: encoded,
    works: works,
  );
}

int _encodedListEntryLength(_ListEntry entry, String encodedWorks) {
  return jsonEncode(<String, String>{
    'id': entry.id,
    'name': entry.name,
    'works': encodedWorks,
  }).length;
}

List<_ListEntry> _fitLists(
  List<_ListEntry> entries,
  CloudSyncMergeLimits limits,
  List<String> warnings,
) {
  final current = List<_ListEntry>.of(entries);
  if (current.isEmpty) {
    return current;
  }
  final wrapperLength = jsonEncode(<String, Object?>{
    'v': 1,
    'lists': const <Object?>[],
  }).length;
  final entryLengths = <int>[
    for (final entry in current) _encodedListEntryLength(entry, entry.encoded),
  ];
  var totalLength = wrapperLength;
  for (var i = 0; i < entryLengths.length; i++) {
    totalLength += entryLengths[i] + (i == 0 ? 0 : 1);
  }
  if (totalLength <= limits.maxListChars) {
    return current;
  }
  warnings.add('清单体积超过上限，已从末尾减掉作品');
  while (current.isNotEmpty && totalLength > limits.maxListChars) {
    final last = current.last;
    final lastLength = entryLengths.last;
    final commaBeforeLast = current.length == 1 ? 0 : 1;
    final prefixLength = current.length == 1
        ? wrapperLength
        : totalLength - lastLength - 1;
    if (last.works.length <= 1) {
      current.removeLast();
      entryLengths.removeLast();
      totalLength = prefixLength;
      continue;
    }
    final singleEncoded = _encodeWorks(last.works.sublist(0, 1));
    final singleEntryLength = singleEncoded == null
        ? null
        : _encodedListEntryLength(last, singleEncoded);
    if (singleEncoded == null ||
        singleEntryLength == null ||
        prefixLength + commaBeforeLast + singleEntryLength >
            limits.maxListChars) {
      current.removeLast();
      entryLengths.removeLast();
      totalLength = prefixLength;
      continue;
    }
    var low = 2;
    var high = last.works.length - 1;
    var bestCount = 1;
    var bestEncoded = singleEncoded;
    var bestEntryLength = singleEntryLength;
    while (low <= high) {
      final mid = low + ((high - low) >> 1);
      final candidateEncoded = _encodeWorks(last.works.sublist(0, mid));
      if (candidateEncoded != null) {
        final candidateEntryLength = _encodedListEntryLength(
          last,
          candidateEncoded,
        );
        if (prefixLength + commaBeforeLast + candidateEntryLength <=
            limits.maxListChars) {
          bestCount = mid;
          bestEncoded = candidateEncoded;
          bestEntryLength = candidateEntryLength;
          low = mid + 1;
          continue;
        }
      }
      high = mid - 1;
    }
    last.works = last.works.sublist(0, bestCount);
    last.encoded = bestEncoded;
    entryLengths[entryLengths.length - 1] = bestEntryLength;
    totalLength = prefixLength + commaBeforeLast + bestEntryLength;
    break;
  }
  return current;
}

Map<String, Object?> _mergeListMeta(
  Object? localRaw,
  Object? remoteRaw,
  Set<String> listIds,
) {
  final localLists = _metaLists(localRaw);
  final remoteLists = _metaLists(remoteRaw);
  final lists = <String, Object?>{};
  for (final id in listIds) {
    final left = _copyMap(localLists[id]);
    final right = _copyMap(remoteLists[id]);
    if (left == null && right == null) {
      continue;
    }
    final batch = _newerMap(
      _copyMap(left?['batch']),
      _copyMap(right?['batch']),
    );
    final works = <String, Object?>{};
    final leftWorks = _copyMap(left?['works']) ?? <String, Object?>{};
    final rightWorks = _copyMap(right?['works']) ?? <String, Object?>{};
    for (final entry in leftWorks.entries) {
      final value = _copyMap(entry.value);
      if (value != null) {
        works[entry.key] = value;
      }
    }
    for (final entry in rightWorks.entries) {
      if (works.containsKey(entry.key)) {
        continue;
      }
      final value = _copyMap(entry.value);
      if (value != null) {
        works[entry.key] = value;
      }
    }
    lists[id] = <String, Object?>{
      if (batch != null && batch.isNotEmpty) 'batch': batch,
      if (works.isNotEmpty) 'works': works,
    };
  }
  return <String, Object?>{'v': 1, 'lists': lists};
}

CloudSyncMergeResult _mergeShelf(
  Map<String, Object?> local,
  Map<String, Object?> remote,
  CloudSyncMergeLimits limits,
) {
  final warnings = <String>[];
  final left = _asStringKeyedView(local['items']);
  final right = _asStringKeyedView(remote['items']);
  final ids = <String>{...left.keys, ...right.keys};
  final items = <String, Object?>{};
  for (final id in ids) {
    final rawA = left[id];
    final rawB = right[id];
    final a = rawA is Map ? rawA : null;
    final b = rawB is Map ? rawB : null;
    if (a == null && b == null) {
      continue;
    }
    if (a == null) {
      items[id] = _copyMapEntries(b!);
      continue;
    }
    if (b == null) {
      items[id] = _copyMapEntries(a);
      continue;
    }
    final aAt = _asInt(a['at']);
    final bAt = _asInt(b['at']);
    final winner = bAt > aAt ? b : a;
    final tags = _unionStrings(
      _stringList(a['tags']),
      _stringList(b['tags']),
      20,
      maxChars: 24,
    );
    final title = _clip(_string(winner['t']), 120);
    final maxAt = aAt > bAt ? aAt : bAt;
    items[id] = <String, Object?>{
      if (winner['rl'] == true) 'rl': true,
      if (winner['rl'] == true && _asInt(winner['la']) > 0)
        'la': _asInt(winner['la']),
      if (title.isNotEmpty) 't': title,
      if (tags.isNotEmpty) 'tags': tags,
      if (maxAt > 0) 'at': maxAt,
    };
  }
  var document = <String, Object?>{'v': 1, 'items': items};
  final encoded = jsonEncode(document);
  if (encoded.length > limits.maxShelfBytes) {
    warnings.add('稍后再看超过 1MB，已去掉较早的标记');
    final ranked = items.entries.toList()
      ..sort(
        (a, b) => _asInt(
          (b.value as Map)['at'],
        ).compareTo(_asInt((a.value as Map)['at'])),
      );
    final baseLength = jsonEncode(<String, Object?>{
      'v': 1,
      'items': <String, Object?>{},
    }).length;
    var currentLength = baseLength;
    final kept = <String, Object?>{};
    for (final entry in ranked) {
      final entryLength =
          jsonEncode(entry.key).length + 1 + jsonEncode(entry.value).length;
      final nextLength = currentLength + (kept.isEmpty ? 0 : 1) + entryLength;
      if (nextLength > limits.maxShelfBytes) {
        break;
      }
      kept[entry.key] = entry.value;
      currentLength = nextLength;
    }
    document = <String, Object?>{'v': 1, 'items': kept};
  }
  return CloudSyncMergeResult(document: document, warnings: warnings);
}

CloudSyncMergeResult _mergeHistory(
  Map<String, Object?> local,
  Map<String, Object?> remote,
  CloudSyncMergeLimits limits,
) {
  final byId = <int, CloudSyncHistoryRow>{};
  for (final row in _historyRows(local)) {
    byId[row.id] = row;
  }
  for (final row in _historyRows(remote)) {
    final current = byId[row.id];
    if (current == null || row.at > current.at) {
      byId[row.id] = row;
    }
  }
  final rows = byId.values.toList()
    ..sort((a, b) {
      final at = b.at.compareTo(a.at);
      if (at != 0) {
        return at;
      }
      return a.id.compareTo(b.id);
    });
  final capped = rows.length > limits.maxHistory
      ? rows.sublist(0, limits.maxHistory)
      : rows;
  return CloudSyncMergeResult(
    document: <String, Object?>{
      'v': 1,
      'items': <Map<String, Object?>>[for (final row in capped) row.toJson()],
    },
    warnings: rows.length > limits.maxHistory
        ? <String>['阅读历史只保留最近 ${limits.maxHistory} 条']
        : const <String>[],
  );
}

CloudSyncMergeResult _mergeDiscover(
  Map<String, Object?> local,
  Map<String, Object?> remote,
  CloudSyncMergeLimits limits,
) {
  final localEnabled = _copyMap(local['enabled']);
  final remoteEnabled = _copyMap(remote['enabled']);
  final enabled = _newerSetting(localEnabled, remoteEnabled);
  final localFeedExclusions = _copyMap(local['feedExclusionsEnabled']);
  final remoteFeedExclusions = _copyMap(remote['feedExclusionsEnabled']);
  final feedExclusions = _newerSetting(
    localFeedExclusions,
    remoteFeedExclusions,
  );
  final rules = <String, Object?>{};
  final localRules = local['rules'] is Map ? local['rules'] as Map : null;
  final remoteRules = remote['rules'] is Map ? remote['rules'] as Map : null;
  for (final source in const <String>['updates', 'rank']) {
    final left = _rulesOf(localRules?[source]);
    final right = _rulesOf(remoteRules?[source]);
    final merged = _unionRules(left, right);
    if (merged.isNotEmpty) {
      rules[source] = <String, Object?>{'v': 1, 'rules': merged};
    }
  }
  final hasCreators = local['creators'] != null || remote['creators'] != null;
  final hasState = local['state'] != null || remote['state'] != null;
  return CloudSyncMergeResult(
    document: <String, Object?>{
      'v': 1,
      if (enabled != null)
        'enabled': <String, Object?>{
          'value': _settingValue(enabled) ?? '',
          'at': _asInt((enabled as Map)['at']),
        },
      if (feedExclusions != null)
        'feedExclusionsEnabled': <String, Object?>{
          'value': _settingValue(feedExclusions) ?? '',
          'at': _asInt((feedExclusions as Map)['at']),
        },
      if (rules.isNotEmpty) 'rules': rules,
      if (hasCreators)
        'creators': _mergeCreators(
          local['creators'],
          remote['creators'],
          limits,
        ),
      if (hasState)
        'state': _mergeDiscoveryState(local['state'], remote['state'], limits),
    },
  );
}

Map<String, Object?> _mergeCreators(
  Object? localRaw,
  Object? remoteRaw,
  CloudSyncMergeLimits limits,
) {
  final local = _copyMap(localRaw) ?? <String, Object?>{};
  final remote = _copyMap(remoteRaw) ?? <String, Object?>{};
  final authors = <Map<String, Object?>>[];
  final names = <String>{};
  void addAuthors(Object? raw, {required bool allowExistingAliases}) {
    if (raw is! List) {
      return;
    }
    for (final item in raw) {
      final author = _copyMap(item);
      if (author == null) {
        continue;
      }
      final name = _string(author['name']);
      if (name.isEmpty) {
        continue;
      }
      final key = name.toLowerCase();
      if (!names.add(key)) {
        if (!allowExistingAliases) {
          continue;
        }
        final existing = authors.firstWhere(
          (entry) => _string(entry['name']).toLowerCase() == key,
        );
        existing['aliases'] = _unionStrings(
          _stringList(existing['aliases']),
          _stringList(author['aliases']),
          12,
          maxChars: 100,
        );
        continue;
      }
      if (authors.length >= limits.maxAuthors) {
        continue;
      }
      authors.add(<String, Object?>{
        'name': name,
        'aliases': _unionStrings(
          _stringList(author['aliases']),
          const <String>[],
          12,
          maxChars: 100,
        ),
      });
    }
  }

  addAuthors(local['authors'], allowExistingAliases: false);
  addAuthors(remote['authors'], allowExistingAliases: true);
  final hits = <Map<String, Object?>>[];
  final seenIds = <int>{};
  void addHits(Object? raw) {
    if (raw is! List) {
      return;
    }
    for (final item in raw) {
      final hit = _copyMap(item);
      if (hit == null) {
        continue;
      }
      final id = _asInt(hit['id']);
      final artist = _string(hit['artist']);
      if (id <= 0 || artist.isEmpty || !names.contains(artist.toLowerCase())) {
        continue;
      }
      if (!seenIds.add(id)) {
        final existing = hits.firstWhere((entry) => _asInt(entry['id']) == id);
        if (hit['seen'] == true) {
          existing['seen'] = true;
        }
        continue;
      }
      if (hits.length >= limits.maxHits) {
        continue;
      }
      hits.add(hit);
    }
  }

  addHits(local['hits']);
  addHits(remote['hits']);
  return <String, Object?>{'v': 1, 'authors': authors, 'hits': hits};
}

Map<String, Object?> _mergeDiscoveryState(
  Object? localRaw,
  Object? remoteRaw,
  CloudSyncMergeLimits limits,
) {
  final local = _copyMap(localRaw) ?? <String, Object?>{};
  final remote = _copyMap(remoteRaw) ?? <String, Object?>{};
  return <String, Object?>{
    'v': 1,
    'seen': _unionTailIds(local['seen'], remote['seen'], limits.maxSeen),
    'dismissed': _unionTailIds(
      local['dismissed'],
      remote['dismissed'],
      limits.maxDismissed,
    ),
  };
}

List<int> _unionTailIds(Object? local, Object? remote, int cap) {
  final out = <int>[];
  final seen = <int>{};
  for (final raw in <Object?>[...?_asList(local), ...?_asList(remote)]) {
    final id = _asInt(raw);
    if (id <= 0 || !seen.add(id)) {
      continue;
    }
    out.add(id);
  }
  if (out.length <= cap) {
    return out;
  }
  return out.sublist(out.length - cap);
}

List<Map<String, Object?>> _unionRules(
  List<Map<String, Object?>> local,
  List<Map<String, Object?>> remote,
) {
  final order = <String>[];
  final byId = <String, Map<String, Object?>>{};
  for (final rule in local) {
    final id = _string(rule['id']);
    if (id.isEmpty || byId.containsKey(id)) {
      continue;
    }
    byId[id] = rule;
    order.add(id);
  }
  for (final rule in remote) {
    final id = _string(rule['id']);
    if (id.isEmpty || byId.containsKey(id)) {
      continue;
    }
    byId[id] = rule;
    order.add(id);
  }
  return <Map<String, Object?>>[for (final id in order) byId[id]!];
}

Map<String, Object?> _historyDocument(
  List<CloudSyncHistoryRow> history,
  CloudSyncMergeLimits limits,
) {
  final rows =
      <CloudSyncHistoryRow>[
        for (final row in history)
          if (row.id > 0)
            CloudSyncHistoryRow(
              id: row.id,
              title: _clip(row.title, limits.maxHistoryTitleChars),
              page: row.page < 0 ? 0 : row.page,
              at: row.at < 0 ? 0 : row.at,
            ),
      ]..sort((a, b) {
        final at = b.at.compareTo(a.at);
        if (at != 0) {
          return at;
        }
        return a.id.compareTo(b.id);
      });
  final capped = rows.length > limits.maxHistory
      ? rows.sublist(0, limits.maxHistory)
      : rows;
  return <String, Object?>{
    'v': 1,
    'items': <Map<String, Object?>>[for (final row in capped) row.toJson()],
  };
}

List<CloudSyncHistoryRow> _historyRows(Map<String, Object?> document) {
  final items = document['items'];
  if (items is! List) {
    return const <CloudSyncHistoryRow>[];
  }
  final rows = <CloudSyncHistoryRow>[];
  for (final raw in items) {
    if (raw is! Map) {
      continue;
    }
    final id = _asInt(raw['id']);
    if (id <= 0) {
      continue;
    }
    rows.add(
      CloudSyncHistoryRow(
        id: id,
        title: _string(raw['title']),
        page: _asInt(raw['page']),
        at: _asInt(raw['at']),
      ),
    );
  }
  return rows;
}

Map<String, Object?> _exportLists(Map<String, String> properties) {
  final lists = _tryDecodeMap(properties[cloudSyncListsKey]);
  final meta = _tryDecodeMap(properties[cloudSyncListsMetaKey]);
  return <String, Object?>{
    'v': 1,
    'lists': lists?['lists'] is List ? lists!['lists'] : const <Object>[],
    'meta': meta ?? <String, Object?>{'v': 1, 'lists': <String, Object?>{}},
  };
}

Map<String, Object?> _exportShelf(String? raw) {
  final decoded = _tryDecodeMap(raw);
  if (decoded == null) {
    return <String, Object?>{'v': 1, 'items': <String, Object?>{}};
  }
  return <String, Object?>{
    'v': 1,
    'items': decoded['items'] is Map ? decoded['items'] : <String, Object?>{},
  };
}

Map<String, Object?> _exportDiscover(
  Map<String, String> properties,
  CloudSyncStampBook stamps,
  int nowMs,
) {
  final enabled = properties[cloudSyncDiscoverEnabledKey] ?? '';
  final enabledAt =
      enabled == stamps.discoverEnabledValue && stamps.discoverEnabledAt > 0
      ? stamps.discoverEnabledAt
      : nowMs;
  final feedExclusions =
      properties[cloudSyncDiscoverFeedExclusionsEnabledKey] ?? '';
  final feedExclusionsAt =
      feedExclusions == stamps.discoverFeedExclusionsEnabledValue &&
          stamps.discoverFeedExclusionsEnabledAt > 0
      ? stamps.discoverFeedExclusionsEnabledAt
      : nowMs;
  final updates = _tryDecodeMap(properties[cloudSyncDiscoverUpdatesKey]);
  final rank = _tryDecodeMap(properties[cloudSyncDiscoverRankKey]);
  final creators = _tryDecodeMap(properties[cloudSyncCreatorWatchKey]);
  final state = _tryDecodeMap(properties[cloudSyncDiscoveryStateKey]);
  return <String, Object?>{
    'v': 1,
    if (enabled.isNotEmpty)
      'enabled': <String, Object?>{'value': enabled, 'at': enabledAt},
    if (feedExclusions.isNotEmpty)
      'feedExclusionsEnabled': <String, Object?>{
        'value': feedExclusions,
        'at': feedExclusionsAt,
      },
    if (updates != null || rank != null)
      'rules': <String, Object?>{'updates': ?updates, 'rank': ?rank},
    'creators': ?creators,
    if (state != null)
      'state': <String, Object?>{
        'v': 1,
        'seen': state['seen'] is List ? state['seen'] : const <Object>[],
        'dismissed': state['dismissed'] is List
            ? state['dismissed']
            : const <Object>[],
      },
  };
}

List<int> _preferFolderIds(
  List<int>? bucketIds,
  Object? mergedFolder,
  Object? currentFolder,
) {
  if (bucketIds != null && bucketIds.isNotEmpty) {
    return bucketIds;
  }
  final mergedIds = _idsOf(mergedFolder);
  if (mergedIds.isNotEmpty) {
    return mergedIds;
  }
  return _idsOf(currentFolder);
}

bool _isSyntheticFolderMissingPageBounds(Map rawFolder) {
  return !rawFolder.containsKey('fp') &&
      !rawFolder.containsKey('mp') &&
      _asInt(rawFolder['fid']) == 0 &&
      _string(rawFolder['name']).isEmpty &&
      rawFolder['whole'] != true;
}

/// Drops the rebuildable tag cache. Whole-folder work ids are stored in the
/// other bucket, so they are removed here. Quick snapshots keep their ids.
Map<String, Object?>? _prepareSyncedFolder(Map<String, Object?>? folder) {
  if (folder == null || _isSyntheticFolderMissingPageBounds(folder)) {
    return null;
  }
  folder.remove('ftags');
  if (folder['whole'] == true) {
    folder.remove('ids');
  } else {
    _capQuickFolderIds(folder);
  }
  return folder.isEmpty ? null : folder;
}

void _capQuickFolderIds(Map<String, Object?>? folder) {
  if (folder == null || folder['whole'] == true) {
    return;
  }
  final ids = _idsOf(folder);
  if (ids.length > cloudSyncQuickFolderIdCap) {
    folder['ids'] = ids.sublist(0, cloudSyncQuickFolderIdCap);
  }
}

Map<String, Object?>? _splitFolder(
  Object? rawFolder,
  String styleId,
  Map<String, List<int>> into,
) {
  if (rawFolder is! Map) {
    return null;
  }
  final isWhole = rawFolder['whole'] == true;
  List<int>? cappedQuickIds;
  if (isWhole) {
    final ids = _idsOf(rawFolder);
    if (ids.isNotEmpty) {
      into[styleId] = ids;
    }
  } else {
    final ids = _idsOf(rawFolder);
    if (ids.length > cloudSyncQuickFolderIdCap) {
      cappedQuickIds = ids.sublist(0, cloudSyncQuickFolderIdCap);
    }
  }
  final out = <String, Object?>{};
  rawFolder.forEach((key, value) {
    final k = key is String ? key : key.toString();
    if (k == 'ftags') {
      return;
    }
    if (k == 'ids' && (isWhole || cappedQuickIds != null)) {
      return;
    }
    out[k] = _copyJsonValue(value);
  });
  if (cappedQuickIds != null) {
    out['ids'] = cappedQuickIds;
  }
  return out;
}

Map<String, Object?> _cleanRecommendRoot(Map<String, Object?> document) {
  document.removeWhere((key, value) {
    if (value == null) {
      return true;
    }
    if (value is Map && value.isEmpty && key != 'feedback') {
      return true;
    }
    return false;
  });
  return document;
}

Map<String, Object?> _cleanStyle(Map<String, Object?> style) {
  final folder = _copyMapSkipping(style['folder'], skipFtags: true);
  if (folder != null) {
    style['folder'] = folder;
  }
  return style;
}

Map<String, Object?> _cleanFeedback(Map<Object?, Object?> feedback) {
  final cleaned = <String, Object?>{};
  for (final entry in feedback.entries) {
    final raw = entry.value;
    if (raw is! Map) {
      continue;
    }
    final value = <String, Object?>{};
    raw.forEach((key, itemValue) {
      final k = key is String ? key : key.toString();
      if (k == 'v' || k == 'tags' || k == 'at') {
        value[k] = _copyJsonValue(itemValue);
      }
    });
    final key = entry.key is String
        ? entry.key as String
        : entry.key.toString();
    cleaned[key] = value;
  }
  return cleaned;
}

Map<String, Object?> _cleanImported(Map<Object?, Object?> imported) {
  final at = _asInt(imported['at']);
  return <String, Object?>{
    if (imported['ord'] is List) 'ord': _copyJsonValue(imported['ord']),
    if (imported['exc'] is List) 'exc': _copyJsonValue(imported['exc']),
    if (at > 0) 'at': at,
  };
}

bool _recommendHasPayload(Map<String, Object?> document) {
  if (document['enabled'] == true) {
    return true;
  }
  final feedback = document['feedback'];
  if (feedback is Map && feedback.isNotEmpty) {
    return true;
  }
  final imported = document['imported'];
  if (imported is Map && imported.isNotEmpty) {
    return true;
  }
  final folder = document['folder'];
  if (folder is Map && folder.isNotEmpty) {
    return true;
  }
  final styles = document['styles'];
  if (styles is List && styles.isNotEmpty) {
    return true;
  }
  return false;
}

bool _discoverHasPayload(Map<String, Object?> document) {
  final enabled = document['enabled'];
  if (enabled is Map && _string(enabled['value']).isNotEmpty) {
    return true;
  }
  final feedExclusions = document['feedExclusionsEnabled'];
  if (feedExclusions is Map && _string(feedExclusions['value']).isNotEmpty) {
    return true;
  }
  final rules = document['rules'];
  if (rules is Map && rules.isNotEmpty) {
    return true;
  }
  final creators = document['creators'];
  if (creators is Map) {
    final authors = creators['authors'];
    final hits = creators['hits'];
    if ((authors is List && authors.isNotEmpty) ||
        (hits is List && hits.isNotEmpty)) {
      return true;
    }
  }
  final state = document['state'];
  if (state is Map) {
    final seen = state['seen'];
    final dismissed = state['dismissed'];
    if ((seen is List && seen.isNotEmpty) ||
        (dismissed is List && dismissed.isNotEmpty)) {
      return true;
    }
  }
  return false;
}

List<Map<String, Object?>> _styleList(Map<String, Object?> document) {
  if (_asInt(document['v']) == 2 || document['styles'] is List) {
    final styles = document['styles'];
    if (styles is! List) {
      return const <Map<String, Object?>>[];
    }
    final out = <Map<String, Object?>>[];
    for (final raw in styles) {
      final style = _copyMap(raw);
      if (style != null) {
        out.add(style);
      }
    }
    return out;
  }
  final feedback = _copyMap(document['feedback']);
  final folder = _copyMap(document['folder']);
  final imported = _copyMap(document['imported']);
  final rawImp = document['imp'];
  final at = _asInt(document['at']);
  return <Map<String, Object?>>[
    <String, Object?>{
      'id': 'default',
      'name': '综合',
      'feedback': ?feedback,
      'folder': ?folder,
      'imported': ?imported,
      if (rawImp is bool) 'imp': rawImp,
      if (at > 0) 'at': at,
    },
  ];
}

int _docAt(Map<String, Object?> document, List<Map<String, Object?>> styles) {
  var at = _asInt(document['at']);
  for (final style in styles) {
    final styleAt = _asInt(style['at']);
    if (styleAt > at) {
      at = styleAt;
    }
  }
  return at;
}

Map<String, Object?> _recommendDocFromProperty(Map<String, Object?>? current) {
  if (current == null) {
    return <String, Object?>{};
  }
  final split = _splitRecommendMap(current);
  return split.document;
}

Map<String, Map<Object?, Object?>> _indexStylesById(
  Map<String, Object?>? document,
) {
  if (document == null) {
    return const <String, Map<Object?, Object?>>{};
  }
  if (_asInt(document['v']) != 2 && document['styles'] is! List) {
    return <String, Map<Object?, Object?>>{'default': document};
  }
  final styles = document['styles'];
  if (styles is! List) {
    return const <String, Map<Object?, Object?>>{};
  }
  final byId = <String, Map<Object?, Object?>>{};
  for (final raw in styles) {
    if (raw is Map) {
      byId.putIfAbsent(_string(raw['id']), () => raw);
    }
  }
  return byId;
}

Map<String, List<int>> _folderIdMap(Map<String, Object?>? document) {
  final styles = document?['styles'];
  if (styles is! Map) {
    return <String, List<int>>{};
  }
  final out = <String, List<int>>{};
  for (final entry in styles.entries) {
    final ids = _idsOf(entry.value);
    if (ids.isNotEmpty) {
      out[entry.key.toString()] = ids;
    }
  }
  return out;
}

List<int> _idsOf(Object? raw) {
  final map = raw is Map ? raw : null;
  final list = map == null ? _asList(raw) : _asList(map['ids']);
  if (list == null) {
    return const <int>[];
  }
  final ids = <int>[];
  final seen = <int>{};
  for (final item in list) {
    final id = _asInt(item);
    if (id > 0 && seen.add(id)) {
      ids.add(id);
    }
  }
  return ids;
}

Map<String, Object?>? _ftagsFor(Object? folder, List<int> ids) {
  if (folder is! Map || ids.isEmpty) {
    return null;
  }
  final raw = folder['ftags'];
  if (raw is! Map) {
    return null;
  }
  final allowed = <String>{for (final id in ids) '$id'};
  final kept = <String, Object?>{};
  for (final entry in raw.entries) {
    final key = entry.key is String
        ? entry.key as String
        : entry.key.toString();
    if (allowed.contains(key)) {
      kept[key] = entry.value;
    }
  }
  return kept.isEmpty ? null : kept;
}

List<_ListEntry> _listEntries(Object? raw) {
  final list = _asList(raw);
  if (list == null) {
    return const <_ListEntry>[];
  }
  final entries = <_ListEntry>[];
  final seen = <String>{};
  for (final item in list) {
    final map = _copyMap(item);
    if (map == null) {
      continue;
    }
    final id = _string(map['id']);
    final name = _string(map['name']);
    final encoded = _string(map['works']);
    if (id.isEmpty ||
        id.length > 128 ||
        name.isEmpty ||
        name.length > 80 ||
        encoded.isEmpty ||
        !seen.add(id) ||
        RegExp(r'[\x00-\x1F\x7F]').hasMatch(id) ||
        RegExp(r'[\x00-\x1F\x7F]').hasMatch(name)) {
      continue;
    }
    List<SharedWork> works;
    try {
      works = decodeReadingList(encoded);
    } on FormatException {
      continue;
    }
    entries.add(_ListEntry(id: id, name: name, encoded: encoded, works: works));
  }
  return entries;
}

String? _encodeWorks(List<SharedWork> works) {
  try {
    return encodeReadingList(works);
  } on FormatException {
    return null;
  }
}

Map<String, Object?> _metaLists(Object? raw) {
  if (raw is! Map) {
    return <String, Object?>{};
  }
  final lists = raw['lists'];
  if (lists is Map) {
    return _asStringKeyedView(lists);
  }
  return <String, Object?>{};
}

List<Map<String, Object?>> _rulesOf(Object? raw) {
  if (raw is! Map) {
    return const <Map<String, Object?>>[];
  }
  final list = _asList(raw['rules']);
  if (list == null) {
    return const <Map<String, Object?>>[];
  }
  final out = <Map<String, Object?>>[];
  for (final item in list) {
    final rule = _copyMap(item);
    if (rule != null) {
      out.add(rule);
    }
  }
  return out;
}

Object? _newerSetting(Object? local, Object? remote) {
  final left = local is Map ? local : null;
  final right = remote is Map ? remote : null;
  if (left == null) {
    return right;
  }
  if (right == null) {
    return left;
  }
  return _asInt(right['at']) > _asInt(left['at']) ? right : left;
}

String? _settingValue(Object? raw) {
  if (raw is! Map) {
    return null;
  }
  final value = raw['value'];
  return value is String ? value : null;
}

Map<String, Object?>? _newerMap(
  Map<String, Object?>? local,
  Map<String, Object?>? remote,
) {
  if (local == null) {
    return remote;
  }
  if (remote == null) {
    return local;
  }
  return _asInt(remote['at']) > _asInt(local['at']) ? remote : local;
}

List<String> _unionStrings(
  List<String> local,
  List<String> remote,
  int cap, {
  int? maxChars,
}) {
  final out = <String>[];
  final seen = <String>{};
  void addAll(List<String> source) {
    for (var i = 0; i < source.length && out.length < cap; i++) {
      var value = source[i].trim();
      if (value.isEmpty) {
        continue;
      }
      if (maxChars != null && value.length > maxChars) {
        value = value.substring(0, maxChars);
      }
      if (!seen.add(value.toLowerCase())) {
        continue;
      }
      out.add(value);
    }
  }

  addAll(local);
  if (out.length < cap) {
    addAll(remote);
  }
  return out;
}

List<String> _stringList(Object? raw) {
  final list = _asList(raw);
  if (list == null) {
    return const <String>[];
  }
  return <String>[
    for (final item in list)
      if (item is String) item,
  ];
}

void _putTheme(Map<String, String> properties, String key, Object? value) {
  final text = _string(value);
  if (text.isNotEmpty) {
    properties[key] = text;
  }
}

void _putRules(Map<String, String> properties, String key, Object? value) {
  if (value is! Map) {
    return;
  }
  properties[key] = jsonEncode(<String, Object?>{
    'v': 1,
    'rules': value['rules'] is List ? value['rules'] : const <Object>[],
  });
}

Object? _copyJsonValue(Object? value) {
  if (value is String || value is num || value is bool || value == null) {
    return value;
  }
  if (value is Map) {
    return _copyMapEntries(value);
  }
  if (value is List) {
    final out = <Object?>[];
    for (var i = 0; i < value.length; i++) {
      out.add(_copyJsonValue(value[i]));
    }
    return out;
  }
  return value;
}

Map<String, Object?> _shallowStringMap(Map<Object?, Object?> map) {
  final out = <String, Object?>{};
  map.forEach((key, value) {
    out[key is String ? key : key.toString()] = value;
  });
  return out;
}

Map<String, Object?> _copyMapEntries(Map<Object?, Object?> map) {
  final out = <String, Object?>{};
  map.forEach((key, value) {
    out[key is String ? key : key.toString()] = _copyJsonValue(value);
  });
  return out;
}

Map<String, Object?>? _copyMapSkipping(
  Object? value, {
  bool skipFtags = false,
  bool skipIds = false,
}) {
  if (value is! Map) {
    return null;
  }
  final out = <String, Object?>{};
  value.forEach((key, itemValue) {
    final k = key is String ? key : key.toString();
    if ((skipFtags && k == 'ftags') || (skipIds && k == 'ids')) {
      return;
    }
    out[k] = _copyJsonValue(itemValue);
  });
  return out;
}

Map<String, Object?> _asStringKeyedView(Object? value) {
  if (value is! Map) {
    return const <String, Object?>{};
  }
  if (value is Map<String, Object?>) {
    return value;
  }
  return <String, Object?>{
    for (final entry in value.entries)
      (entry.key is String ? entry.key as String : entry.key.toString()):
          entry.value,
  };
}

Map<String, Object?> _copyDocument(Map<String, Object?> document) {
  return _copyMapEntries(document);
}

Map<String, Object?>? _copyMap(Object? value) {
  if (value is! Map) {
    return null;
  }
  return _copyMapEntries(value);
}

Map<String, Object?> _objectMap(Object? decoded) {
  final map = decoded! as Map;
  return <String, Object?>{
    for (final entry in map.entries) entry.key.toString(): entry.value,
  };
}

Map<String, Object?> _decodeMap(String raw, String label) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      return _objectMap(decoded);
    }
  } on FormatException {
    throw CloudSyncBucketException('$label数据无法读取');
  }
  throw CloudSyncBucketException('$label数据无法读取');
}

Map<String, Object?>? _tryDecodeMap(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return null;
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      return _objectMap(decoded);
    }
  } on FormatException {
    return null;
  }
  return null;
}

List<Object?>? _asList(Object? value) {
  if (value is List) {
    return value;
  }
  return null;
}

int _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return 0;
}

String _string(Object? value) => value is String ? value : '';

String _clip(String value, int maxChars) {
  if (value.length <= maxChars) {
    return value;
  }
  var end = maxChars;
  final last = value.codeUnitAt(end - 1);
  if (last >= 0xD800 && last <= 0xDBFF) {
    end--;
  }
  return value.substring(0, end);
}

Map<String, int> _intMap(Object? raw) {
  if (raw is! Map) {
    return <String, int>{};
  }
  return <String, int>{
    for (final entry in raw.entries)
      (entry.key is String ? entry.key as String : entry.key.toString()):
          _asInt(entry.value),
  };
}

Map<String, String> _stringMap(Object? raw) {
  if (raw is! Map) {
    return <String, String>{};
  }
  return <String, String>{
    for (final entry in raw.entries)
      if (entry.value is String)
        (entry.key is String ? entry.key as String : entry.key.toString()):
            entry.value as String,
  };
}

class CloudSyncBucketException implements Exception {
  const CloudSyncBucketException(this.message);

  final String message;

  @override
  String toString() => message;
}
