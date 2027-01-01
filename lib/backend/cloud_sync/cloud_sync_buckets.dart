import 'dart:convert';

import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/lab/recommend/discovery_state_codec.dart'
    show mergeDiscoveryStateMaps;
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
const String cloudSyncRecommendTombstonesKey = portableRecommendTombstonesKey;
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
      'recommend': <String>{
        cloudSyncRecommendKey,
        cloudSyncRecommendTombstonesKey,
      },
      'recommend_folder': <String>{
        cloudSyncRecommendKey,
        cloudSyncRecommendTombstonesKey,
      },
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
  cloudSyncRecommendTombstonesKey,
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
  cloudSyncRecommendTombstonesKey,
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
    this.maxDeletedStyleTombstones = 64,
    this.maxRetractedFeedbackTombstonesPerStyle = 500,
    this.maxRemovedTagTombstonesPerStyle = 150,
    this.maxFolderClearTombstones = 64,
    this.maxUndismissedTombstones = 500,
    this.maxDeletedRuleTombstones = 500,
    this.maxDeletedAuthorTombstones = 200,
    this.tombstoneRetentionMs = 90 * 24 * 60 * 60 * 1000,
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
  final int maxDeletedStyleTombstones;
  final int maxRetractedFeedbackTombstonesPerStyle;
  final int maxRemovedTagTombstonesPerStyle;
  final int maxFolderClearTombstones;
  final int maxUndismissedTombstones;
  final int maxDeletedRuleTombstones;
  final int maxDeletedAuthorTombstones;
  final int tombstoneRetentionMs;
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
    this.hasUnmatchedWholeFolder = false,
  });

  final Map<String, String> properties;
  final List<CloudSyncHistoryRow>? history;
  final String? viewLogCleanNotice;
  final bool hasUnmatchedWholeFolder;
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
    final localTombstones = _parseRecommendTombstonesFromLocal(
      properties[cloudSyncRecommendTombstonesKey],
      limits,
    );
    final explicitClearedAt = parseRecommendExplicitClearedAt(
      properties[cloudSyncRecommendTombstonesKey],
    );
    if (wantsRecommend) {
      final doc = Map<String, Object?>.of(split.document);
      if (doc.isEmpty && explicitClearedAt > 0) {
        doc['cleared'] = true;
        doc['clearedAt'] = explicitClearedAt;
      } else {
        final encodedTombstones = localTombstones.toBucketJson();
        if (encodedTombstones.isNotEmpty) {
          doc['tombstones'] = encodedTombstones;
        }
      }
      buckets['recommend'] = doc;
    }
    if (wantsRecommendFolder) {
      final folderStyles = <String, Object?>{
        for (final entry in split.folderEntries.entries)
          entry.key: Map<String, Object?>.of(entry.value),
      };
      for (final entry in localTombstones.folderCleared.entries) {
        final existing = folderStyles[entry.key];
        final existingAt = existing is Map ? _asInt(existing['at']) : 0;
        if (existing == null || existingAt <= entry.value) {
          folderStyles[entry.key] = <String, Object?>{
            'cleared': true,
            'at': entry.value,
          };
        }
      }
      buckets['recommend_folder'] = <String, Object?>{
        'v': 1,
        'styles': folderStyles,
        if (folderStyles.isEmpty &&
            split.document.isEmpty &&
            explicitClearedAt > 0) ...<String, Object?>{
          'cleared': true,
          'clearedAt': explicitClearedAt,
        },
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
  const SplitRecommend({
    required this.document,
    required this.folderIds,
    this.folderEntries = const <String, Map<String, Object?>>{},
  });

  final Map<String, Object?> document;
  final Map<String, List<int>> folderIds;
  final Map<String, Map<String, Object?>> folderEntries;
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
  final folderEntries = <String, Map<String, Object?>>{};
  if (version == 1) {
    final folder = _splitFolder(
      decoded['folder'],
      'default',
      folderIds,
      folderEntries,
    );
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
      folderEntries: folderEntries,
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
      final folder = _splitFolder(raw['folder'], id, folderIds, folderEntries);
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
    folderEntries: folderEntries,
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
      for (final raw in styles.values) {
        if (raw is List && raw.isNotEmpty) {
          return false;
        }
        if (raw is Map) {
          if (raw['cleared'] == true && _asInt(raw['at']) > 0) {
            return false;
          }
          final ids = raw['ids'];
          if (ids is List && ids.isNotEmpty) {
            return false;
          }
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
    final localClearedAt = _asInt(local?['clearedAt']);
    final remoteClearedAt = _asInt(remote?['clearedAt']);
    if (localClearedAt > 0 || remoteClearedAt > 0) {
      return CloudSyncMergeResult(
        document: _copyDocument(
          remoteClearedAt > localClearedAt ? remote! : local!,
        ),
      );
    }
    return const CloudSyncMergeResult(document: <String, Object?>{});
  }
  if (remoteEmpty) {
    final remoteClearedAt = _asInt(remote?['clearedAt']);
    if (remote?['cleared'] == true &&
        remoteClearedAt > 0 &&
        remoteClearedAt >= _bucketUpdatedAt(name, local!)) {
      return CloudSyncMergeResult(document: _copyDocument(remote!));
    }
    return CloudSyncMergeResult(document: _copyDocument(local!));
  }
  if (localEmpty) {
    final localClearedAt = _asInt(local?['clearedAt']);
    if (local?['cleared'] == true &&
        localClearedAt > 0 &&
        localClearedAt >= _bucketUpdatedAt(name, remote!)) {
      return CloudSyncMergeResult(document: _copyDocument(local!));
    }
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
  var hasUnmatchedWholeFolder = false;
  if (buckets.containsKey('recommend') ||
      buckets.containsKey('recommend_folder')) {
    final stitched = stitchRecommendPropertyDetailed(
      currentRaw: currentProperties[cloudSyncRecommendKey],
      recommend: buckets['recommend'],
      folder: buckets['recommend_folder'],
    );
    // A folder-only pull must never translate missing metadata into a purge.
    if (stitched.property.isNotEmpty ||
        _isRecommendClear(buckets['recommend'])) {
      properties[cloudSyncRecommendKey] = stitched.property;
    }
    hasUnmatchedWholeFolder = stitched.hasUnmatchedWholeFolder;
    final materializedTombstones = _materializeRecommendTombstones(
      currentRaw: currentProperties[cloudSyncRecommendTombstonesKey],
      recommend: buckets['recommend'],
      folder: buckets['recommend_folder'],
    );
    if (materializedTombstones != null) {
      properties[cloudSyncRecommendTombstonesKey] = materializedTombstones;
    }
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
      final dismissedAt = _cleanPositiveIntStampMap(state['dismissedAt']);
      final undismissed = _cleanPositiveIntStampMap(state['undismissed']);
      properties[cloudSyncDiscoveryStateKey] = jsonEncode(<String, Object?>{
        'v': 1,
        'seen': state['seen'] is List ? state['seen'] : const <Object>[],
        'dismissed': state['dismissed'] is List
            ? state['dismissed']
            : const <Object>[],
        if (dismissedAt.isNotEmpty) 'dismissedAt': dismissedAt,
        if (undismissed.isNotEmpty) 'undismissed': undismissed,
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
    hasUnmatchedWholeFolder: hasUnmatchedWholeFolder,
  );
}

String stitchRecommendProperty({
  required String? currentRaw,
  Map<String, Object?>? recommend,
  Map<String, Object?>? folder,
}) => stitchRecommendPropertyDetailed(
  currentRaw: currentRaw,
  recommend: recommend,
  folder: folder,
).property;

({String property, bool hasUnmatchedWholeFolder})
stitchRecommendPropertyDetailed({
  required String? currentRaw,
  Map<String, Object?>? recommend,
  Map<String, Object?>? folder,
}) {
  if (_isRecommendClear(recommend)) {
    return (property: '', hasUnmatchedWholeFolder: false);
  }
  final current = currentRaw == null || currentRaw.trim().isEmpty
      ? null
      : _tryDecodeMap(currentRaw);
  final folderEntries = _folderEntryMap(folder);
  final hasRecommendBucket =
      recommend != null && _recommendHasPayload(recommend);
  final base = hasRecommendBucket
      ? recommend
      : _recommendDocFromProperty(current);
  final hasPendingFolderEntries = folderEntries.values.any(
    (entry) => !entry.cleared && entry.ids.isNotEmpty,
  );
  if (base.isEmpty || !_recommendHasPayload(base)) {
    if (current == null) {
      return (property: '', hasUnmatchedWholeFolder: hasPendingFolderEntries);
    }
  }
  var hasUnmatchedWholeFolder = false;
  final version = _asInt(base['v']);
  if (version == 2 || (version == 0 && base['styles'] is List)) {
    final currentStylesById = _indexStylesById(current);
    final styles = <Map<String, Object?>>[];
    final matchedFolderStyleIds = <String>{};
    final rawStyles = base['styles'];
    if (rawStyles is List) {
      for (final raw in rawStyles) {
        if (raw is! Map) {
          continue;
        }
        final style = _shallowStringMap(raw);
        final id = _string(style['id']);
        final currentStyle = currentStylesById[id];
        final candidateFolder = style['folder'] is Map
            ? style['folder'] as Map
            : (!hasRecommendBucket && currentStyle?['folder'] is Map
                  ? currentStyle!['folder'] as Map
                  : null);
        final bucketEntry = folderEntries[id];
        var rawFolder =
            candidateFolder != null &&
                !_isSyntheticFolderMissingPageBounds(candidateFolder)
            ? candidateFolder
            : null;
        if (rawFolder != null &&
            bucketEntry != null &&
            bucketEntry.cleared &&
            bucketEntry.at >= _asInt(rawFolder['at'])) {
          rawFolder = null;
        }
        if (rawFolder != null) {
          final resolved = _resolveStitchedFolderIds(
            bucketEntry: bucketEntry,
            rawFolder: rawFolder,
            currentFolder: currentStyle?['folder'],
          );
          if (resolved.unmatched) {
            hasUnmatchedWholeFolder = true;
            if (currentStyle?['folder'] is Map) {
              style['folder'] = _copyMap(currentStyle!['folder']);
            } else {
              style.remove('folder');
            }
          } else {
            if (bucketEntry != null) {
              matchedFolderStyleIds.add(id);
            }
            final ids = resolved.ids;
            final ftags = _ftagsFor(currentStyle?['folder'], ids);
            final folderMap = <String, Object?>{};
            rawFolder.forEach((key, value) {
              final k = key is String ? key : key.toString();
              if (k == 'ftags' || k == 'ids') {
                return;
              }
              folderMap[k] = value;
            });
            folderMap['ids'] = ids;
            if (ftags != null) {
              folderMap['ftags'] = ftags;
            }
            style['folder'] = folderMap;
          }
        } else {
          if (bucketEntry != null &&
              !bucketEntry.cleared &&
              bucketEntry.ids.isNotEmpty) {
            hasUnmatchedWholeFolder = true;
          }
          style.remove('folder');
        }
        styles.add(style);
      }
    }
    for (final entry in folderEntries.entries) {
      if (!matchedFolderStyleIds.contains(entry.key) &&
          !entry.value.cleared &&
          entry.value.ids.isNotEmpty) {
        hasUnmatchedWholeFolder = true;
      }
    }
    return (
      property: jsonEncode(<String, Object?>{
        'v': 2,
        'enabled': base['enabled'] == true,
        'activeStyleId': _string(base['activeStyleId']).isEmpty
            ? 'default'
            : _string(base['activeStyleId']),
        'styles': styles,
        if (_asInt(base['at']) > 0) 'at': _asInt(base['at']),
        if (_asInt(base['rev']) > 0) 'rev': _asInt(base['rev']),
        if (_asInt(base['seq']) > 0) 'seq': _asInt(base['seq']),
      }),
      hasUnmatchedWholeFolder: hasUnmatchedWholeFolder,
    );
  }
  var folderMap = _copyMap(base['folder']);
  if (folderMap != null && _isSyntheticFolderMissingPageBounds(folderMap)) {
    folderMap = null;
  }
  final defaultBucketEntry = folderEntries['default'];
  if (folderMap != null &&
      defaultBucketEntry != null &&
      defaultBucketEntry.cleared &&
      defaultBucketEntry.at >= _asInt(folderMap['at'])) {
    folderMap = null;
  }
  if (folderMap != null) {
    final resolved = _resolveStitchedFolderIds(
      bucketEntry: defaultBucketEntry,
      rawFolder: folderMap,
      currentFolder: current?['folder'],
    );
    if (resolved.unmatched) {
      hasUnmatchedWholeFolder = true;
      folderMap = current?['folder'] is Map
          ? _copyMap(current!['folder'])
          : null;
    } else {
      final ids = resolved.ids;
      final ftags = _ftagsFor(current?['folder'], ids);
      folderMap.remove('ftags');
      folderMap.remove('ids');
      if (ids.isNotEmpty) {
        folderMap['ids'] = ids;
      }
      if (ftags != null) {
        folderMap['ftags'] = ftags;
      }
    }
  } else if (defaultBucketEntry != null &&
      !defaultBucketEntry.cleared &&
      defaultBucketEntry.ids.isNotEmpty) {
    hasUnmatchedWholeFolder = true;
  }
  return (
    property: jsonEncode(
      _cleanRecommendRoot(<String, Object?>{
        'v': 1,
        'enabled': base['enabled'] == true,
        if (base['feedback'] is Map) 'feedback': base['feedback'],
        'folder': ?folderMap,
        if (base['imported'] is Map) 'imported': base['imported'],
        if (base['imp'] is bool) 'imp': base['imp'],
        if (_asInt(base['at']) > 0) 'at': _asInt(base['at']),
      }),
    ),
    hasUnmatchedWholeFolder: hasUnmatchedWholeFolder,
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
  final tombstones = _RecommendBucketTombstones.merge(
    _RecommendBucketTombstones.fromBucketJson(local['tombstones'], limits),
    _RecommendBucketTombstones.fromBucketJson(remote['tombstones'], limits),
  );
  final remoteById = <String, Map<String, Object?>>{
    for (final style in remoteStyles) _string(style['id']): style,
  };
  final usedNames = <String, String>{};
  final merged = <Map<String, Object?>>[];
  var stopped = false;

  bool isStyleDeletedByTombstone(String id, int styleAt) {
    if (id.isEmpty || id == 'default') {
      return false;
    }
    final deletedAt = tombstones.deletedStyles[id] ?? 0;
    if (deletedAt <= 0) {
      return false;
    }
    if (styleAt > deletedAt) {
      tombstones.deletedStyles.remove(id);
      return false;
    }
    return true;
  }

  for (final style in localStyles) {
    final id = _string(style['id']);
    final other = remoteById.remove(id);
    final localAt = _asInt(style['at']);
    final remoteAt = other == null ? 0 : _asInt(other['at']);
    final newestAt = localAt > remoteAt ? localAt : remoteAt;
    if (isStyleDeletedByTombstone(id, newestAt)) {
      continue;
    }
    final next = other == null
        ? _applyStyleTombstones(style, tombstones, limits, warnings)
        : _mergeStyle(style, other, limits, warnings, tombstones);
    final nameKey = _string(next['name']).toLowerCase();
    usedNames[nameKey] = id;
    merged.add(next);
  }
  for (final style in remoteStyles) {
    final id = _string(style['id']);
    if (!remoteById.containsKey(id)) {
      continue;
    }
    remoteById.remove(id);
    if (isStyleDeletedByTombstone(id, _asInt(style['at']))) {
      continue;
    }
    if (stopped || merged.length >= limits.maxStyles) {
      stopped = true;
      warnings.add('风格已达 ${limits.maxStyles} 个上限，其余风格没有并入');
      break;
    }
    final cleaned = _applyStyleTombstones(style, tombstones, limits, warnings);
    final nameKey = _string(cleaned['name']).toLowerCase();
    final owner = usedNames[nameKey];
    if (owner != null && owner != id) {
      warnings.add('风格「${_string(cleaned['name'])}」与已有风格重名，已保留原风格');
      continue;
    }
    usedNames[nameKey] = id;
    merged.add(cleaned);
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
  final preferredEnabled = (preferRemote ? remote : local)['enabled'];
  final enabled = preferredEnabled is bool
      ? preferredEnabled
      : (preferRemote ? local : remote)['enabled'] == true;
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
  final maxAt = <int>[
    localAt,
    remoteAt,
    tombstones.maxTimestamp,
  ].reduce((a, b) => a > b ? a : b);
  tombstones.prune(limits: limits, referenceNowMs: maxAt);
  final encodedTombstones = tombstones.toBucketJson();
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
        if (encodedTombstones.isNotEmpty) 'tombstones': encodedTombstones,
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
      if (encodedTombstones.isNotEmpty) 'tombstones': encodedTombstones,
    },
    warnings: warnings,
  );
}

Map<String, Object?> _applyStyleTombstones(
  Map<String, Object?> style,
  _RecommendBucketTombstones tombstones,
  CloudSyncMergeLimits limits,
  List<String> warnings,
) {
  final id = _string(style['id']);
  final feedback = _mergeFeedback(
    _copyMap(style['feedback']) ?? <String, Object?>{},
    const <String, Object?>{},
    limits,
    warnings,
    retractedFeedbackAt: tombstones.retractedFeedback[id],
  );
  final imported = _mergeImported(
    _copyMap(style['imported']),
    null,
    limits,
    removedOrdAt: tombstones.removedOrd[id],
    removedExcAt: tombstones.removedExc[id],
  );
  var folder = _prepareSyncedFolder(_copyMap(style['folder']));
  final folderClearedAt = tombstones.folderCleared[id] ?? 0;
  if (folder != null && folderClearedAt > 0) {
    if (_asInt(folder['at']) <= folderClearedAt) {
      folder = null;
    } else {
      tombstones.folderCleared.remove(id);
    }
  }
  final styleAt = _asInt(style['at']);
  final imp = style['imp'] is bool ? style['imp'] as bool : null;
  return _cleanStyle(<String, Object?>{
    'id': id,
    'name': id == 'default' ? '综合' : _string(style['name']),
    if (feedback.isNotEmpty) 'feedback': feedback,
    if (folder != null && folder.isNotEmpty) 'folder': folder,
    if (imported != null && imported.isNotEmpty) 'imported': imported,
    'imp': ?imp,
    if (styleAt > 0) 'at': styleAt,
  });
}

Map<String, Object?> _mergeStyle(
  Map<String, Object?> local,
  Map<String, Object?> remote,
  CloudSyncMergeLimits limits,
  List<String> warnings,
  _RecommendBucketTombstones tombstones,
) {
  final id = _string(local['id']);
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
    retractedFeedbackAt: tombstones.retractedFeedback[id],
  );
  final imported = _mergeImported(
    _copyMap(local['imported']),
    _copyMap(remote['imported']),
    limits,
    removedOrdAt: tombstones.removedOrd[id],
    removedExcAt: tombstones.removedExc[id],
  );
  var folder = _prepareSyncedFolder(
    _newerMap(_copyMap(local['folder']), _copyMap(remote['folder'])),
  );
  final folderClearedAt = tombstones.folderCleared[id] ?? 0;
  if (folder != null && folderClearedAt > 0) {
    if (_asInt(folder['at']) <= folderClearedAt) {
      folder = null;
    } else {
      tombstones.folderCleared.remove(id);
    }
  }
  final localImp = local['imp'] is bool ? local['imp'] as bool : null;
  final remoteImp = remote['imp'] is bool ? remote['imp'] as bool : null;
  final bool? imp = remoteAt > localAt
      ? (remoteImp ?? localImp)
      : (localImp ?? remoteImp);
  final maxStyleAt = localAt > remoteAt ? localAt : remoteAt;
  return _cleanStyle(<String, Object?>{
    'id': id,
    'name': id == 'default' ? '综合' : name,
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
  List<String> warnings, {
  Map<String, int>? retractedFeedbackAt,
}) {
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
    final winnerAt = _asInt(winner['at']);
    final retractedAt = retractedFeedbackAt?[id] ?? 0;
    if (retractedAt > 0) {
      if (winnerAt <= retractedAt) {
        continue;
      }
      retractedFeedbackAt?.remove(id);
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
      if (winnerAt > 0) 'at': winnerAt,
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
  CloudSyncMergeLimits limits, {
  Map<String, int>? removedOrdAt,
  Map<String, int>? removedExcAt,
}) {
  if (local == null && remote == null) {
    return null;
  }
  final localAt = _asInt(local?['at']);
  final remoteAt = _asInt(remote?['at']);
  final maxAt = localAt > remoteAt ? localAt : remoteAt;
  final ordered = _mergeImportedTagList(
    localTags: _stringList(local?['ord']),
    localAt: localAt,
    remoteTags: _stringList(remote?['ord']),
    remoteAt: remoteAt,
    cap: limits.maxOrderedTags,
    removedAt: removedOrdAt,
  );
  final excluded = _mergeImportedTagList(
    localTags: _stringList(local?['exc']),
    localAt: localAt,
    remoteTags: _stringList(remote?['exc']),
    remoteAt: remoteAt,
    cap: limits.maxExcludedTags,
    removedAt: removedExcAt,
  );
  if (ordered.isEmpty && excluded.isEmpty) {
    return null;
  }
  return <String, Object?>{
    if (ordered.isNotEmpty) 'ord': ordered,
    if (excluded.isNotEmpty) 'exc': excluded,
    if (maxAt > 0) 'at': maxAt,
  };
}

List<String> _mergeImportedTagList({
  required List<String> localTags,
  required int localAt,
  required List<String> remoteTags,
  required int remoteAt,
  required int cap,
  Map<String, int>? removedAt,
}) {
  final localSet = localTags.toSet();
  final remoteSet = remoteTags.toSet();
  final combined = _unionStrings(localTags, remoteTags, cap + 100);
  final kept = <String>[];
  for (final tag in combined) {
    final tombstoneAt = removedAt?[tag] ?? 0;
    if (tombstoneAt > 0) {
      final activeAt = <int>[
        if (localSet.contains(tag)) localAt,
        if (remoteSet.contains(tag)) remoteAt,
      ].fold<int>(0, (a, b) => a > b ? a : b);
      if (activeAt <= tombstoneAt) {
        continue;
      }
      removedAt?.remove(tag);
    }
    if (kept.length >= cap) {
      break;
    }
    kept.add(tag);
  }
  return kept;
}

CloudSyncMergeResult _mergeFolder(
  Map<String, Object?> local,
  Map<String, Object?> remote,
  CloudSyncMergeLimits limits,
) {
  final warnings = <String>[];
  final styles = <String, Object?>{};
  final localStyles = _folderEntryMap(local);
  final remoteStyles = _folderEntryMap(remote);
  final ids = <String>{...localStyles.keys, ...remoteStyles.keys};
  for (final id in ids) {
    final left = localStyles[id];
    final right = remoteStyles[id];
    final _FolderBucketEntry winner;
    if (left == null) {
      winner = right!;
    } else if (right == null) {
      winner = left;
    } else if (right.at > left.at) {
      winner = right;
    } else if (left.at > right.at) {
      winner = left;
    } else if (right.cleared && !left.cleared) {
      winner = right;
    } else if (left.cleared && !right.cleared) {
      winner = left;
    } else if (!right.isLegacyList && left.isLegacyList) {
      winner = right;
    } else {
      winner = left;
    }
    if (winner.cleared) {
      if (winner.at > 0) {
        styles[id] = <String, Object?>{'cleared': true, 'at': winner.at};
      }
      continue;
    }
    final effectiveCap = winner.lim != null && winner.lim! > 0
        ? (winner.lim! - winner.miss < 0 ? 0 : winner.lim! - winner.miss)
        : limits.maxFolderIdsPerStyle;
    final cap = effectiveCap < limits.maxFolderIdsPerStyle
        ? effectiveCap
        : limits.maxFolderIdsPerStyle;
    final kept = <int>[];
    final seen = <int>{};
    for (final workId in winner.ids) {
      if (workId <= 0 || !seen.add(workId)) {
        continue;
      }
      if (kept.length >= cap) {
        warnings.add('风格 $id 的整夹作品已达到 $cap 个上限');
        break;
      }
      kept.add(workId);
    }
    kept.sort();
    if (kept.isEmpty) {
      continue;
    }
    if (winner.isLegacyList) {
      styles[id] = kept;
    } else {
      styles[id] = <String, Object?>{
        'ids': kept,
        'fid': winner.fid,
        'at': winner.at,
        'miss': winner.miss,
        if (winner.lim != null && winner.lim! > 0) 'lim': winner.lim!,
        'whole': winner.whole,
      };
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
      final rightValue = _copyMap(entry.value);
      if (rightValue == null) {
        continue;
      }
      final existing = works[entry.key];
      if (existing is! Map<String, Object?>) {
        works[entry.key] = rightValue;
        continue;
      }
      works[entry.key] = _mergeWorkMetaRecord(existing, rightValue);
    }
    lists[id] = <String, Object?>{
      if (batch != null && batch.isNotEmpty) 'batch': batch,
      if (works.isNotEmpty) 'works': works,
    };
  }
  return <String, Object?>{'v': 1, 'lists': lists};
}

Map<String, Object?> _mergeWorkMetaRecord(
  Map<String, Object?> primary,
  Map<String, Object?> fallback,
) {
  final merged = Map<String, Object?>.of(primary);
  for (final key in const <String>['c', 'h', 'd', 'b']) {
    final current = merged[key];
    final currentStr = current is String ? current.trim() : '';
    if (currentStr.isEmpty) {
      final other = fallback[key];
      if (other is String && other.trim().isNotEmpty) {
        merged[key] = other.trim();
      }
    }
  }
  if ((merged['p'] is! int || (merged['p'] as int) <= 0) &&
      fallback['p'] is int &&
      (fallback['p'] as int) > 0) {
    merged['p'] = fallback['p'];
  }
  final primaryAt = _asInt(merged['at']);
  final fallbackAt = _asInt(fallback['at']);
  if (primaryAt <= 0 && fallbackAt > 0) {
    merged['at'] = fallbackAt;
  } else if (primaryAt > 0 && fallbackAt > 0 && fallbackAt < primaryAt) {
    merged['at'] = fallbackAt;
  }
  final mergedTags = _unionStrings(
    _stringList(merged['t']),
    _stringList(fallback['t']),
    24,
  );
  if (mergedTags.isNotEmpty) {
    merged['t'] = mergedTags;
  }
  return merged;
}

Map<String, Object?> _copyShelfItem(Map raw) {
  final copy = _copyMapEntries(raw);
  if (copy.containsKey('n')) {
    final note = _clip(_string(copy['n']).trim(), 500);
    if (note.isEmpty) {
      copy.remove('n');
    } else {
      copy['n'] = note;
    }
  }
  if (copy.containsKey('c')) {
    final cover = _clip(_string(copy['c']).trim(), 512);
    if (cover.isEmpty || copy['rl'] != true) {
      copy.remove('c');
    } else {
      copy['c'] = cover;
    }
  }
  return copy;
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
      items[id] = _copyShelfItem(b!);
      continue;
    }
    if (b == null) {
      items[id] = _copyShelfItem(a);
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
    final winnerCover = _clip(_string(winner['c']).trim(), 512);
    final other = identical(winner, b) ? a : b;
    final cover = winnerCover.isNotEmpty
        ? winnerCover
        : _clip(_string(other['c']).trim(), 512);
    final note = _clip(_string(winner['n']).trim(), 500);
    final maxAt = aAt > bAt ? aAt : bAt;
    items[id] = <String, Object?>{
      if (winner['rl'] == true) 'rl': true,
      if (winner['rl'] == true && _asInt(winner['la']) > 0)
        'la': _asInt(winner['la']),
      if (title.isNotEmpty) 't': title,
      if (winner['rl'] == true && cover.isNotEmpty) 'c': cover,
      if (tags.isNotEmpty) 'tags': tags,
      if (note.isNotEmpty) 'n': note,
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
    final mergedSource = _mergeRuleSource(
      localRules?[source],
      remoteRules?[source],
      limits,
    );
    if (mergedSource != null) {
      rules[source] = mergedSource;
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
  final deletedAuthors = _mergeStringStampMaps(
    _cleanLowerStringStampMap(local['deletedAuthors']),
    _cleanLowerStringStampMap(remote['deletedAuthors']),
  );
  final authors = <Map<String, Object?>>[];
  final authorsByKey = <String, Map<String, Object?>>{};
  void addAuthors(Object? raw, {required bool isRemote}) {
    if (raw is! List) {
      return;
    }
    for (final item in raw) {
      final author = _copyMap(item);
      if (author == null) {
        continue;
      }
      final name = _string(author['name']).trim();
      if (name.isEmpty) {
        continue;
      }
      final key = name.toLowerCase();
      final authorAt = _asInt(author['updatedAt']);
      final existing = authorsByKey[key];
      if (existing != null) {
        final existingAt = _asInt(existing['updatedAt']);
        final nextAt = authorAt > existingAt ? authorAt : existingAt;
        if (nextAt > 0) {
          existing['updatedAt'] = nextAt;
        }
        if (isRemote && authorAt > existingAt) {
          existing['name'] = name;
        }
        existing['aliases'] = _unionStrings(
          _stringList(existing['aliases']),
          _stringList(author['aliases']),
          12,
          maxChars: 100,
        );
        continue;
      }
      final entry = <String, Object?>{
        'name': name,
        'aliases': _unionStrings(
          _stringList(author['aliases']),
          const <String>[],
          12,
          maxChars: 100,
        ),
        if (authorAt > 0) 'updatedAt': authorAt,
      };
      authorsByKey[key] = entry;
      authors.add(entry);
    }
  }

  addAuthors(local['authors'], isRemote: false);
  addAuthors(remote['authors'], isRemote: true);

  final survivingAuthors = <Map<String, Object?>>[];
  final survivingNames = <String>{};
  var maxAt = 0;
  for (final stamp in deletedAuthors.values) {
    if (stamp > maxAt) {
      maxAt = stamp;
    }
  }
  for (final author in authors) {
    final key = _string(author['name']).toLowerCase();
    final authorAt = _asInt(author['updatedAt']);
    if (authorAt > maxAt) {
      maxAt = authorAt;
    }
    final delAt = deletedAuthors[key] ?? 0;
    if (delAt > 0 && delAt >= authorAt) {
      continue;
    }
    if (authorAt > delAt) {
      deletedAuthors.remove(key);
    }
    if (survivingAuthors.length >= limits.maxAuthors) {
      continue;
    }
    survivingNames.add(key);
    survivingAuthors.add(author);
  }
  _pruneStringStampMap(
    deletedAuthors,
    maxCount: limits.maxDeletedAuthorTombstones,
    referenceNowMs: maxAt,
    retentionMs: limits.tombstoneRetentionMs,
  );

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
      if (id <= 0 ||
          artist.isEmpty ||
          !survivingNames.contains(artist.toLowerCase())) {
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
  return <String, Object?>{
    'v': 1,
    'authors': survivingAuthors,
    'hits': hits,
    if (deletedAuthors.isNotEmpty) 'deletedAuthors': deletedAuthors,
  };
}

Map<String, Object?> _mergeDiscoveryState(
  Object? localRaw,
  Object? remoteRaw,
  CloudSyncMergeLimits limits,
) {
  return mergeDiscoveryStateMaps(
    localRaw,
    remoteRaw,
    maxSeen: limits.maxSeen,
    maxDismissed: limits.maxDismissed,
    maxUndismissedTombstones: limits.maxUndismissedTombstones,
    tombstoneRetentionMs: limits.tombstoneRetentionMs,
  );
}

Map<String, Object?>? _mergeRuleSource(
  Object? localRaw,
  Object? remoteRaw,
  CloudSyncMergeLimits limits,
) {
  final localMap = localRaw is Map ? localRaw : null;
  final remoteMap = remoteRaw is Map ? remoteRaw : null;
  final localRules = _rulesOf(localMap);
  final remoteRules = _rulesOf(remoteMap);
  final deletedAt = _mergeStringStampMaps(
    _cleanStringStampMap(localMap?['deletedAt']),
    _cleanStringStampMap(remoteMap?['deletedAt']),
  );

  final order = <String>[];
  final byId = <String, Map<String, Object?>>{};
  for (final rule in localRules) {
    final id = _string(rule['id']).trim();
    if (id.isEmpty || byId.containsKey(id)) {
      continue;
    }
    byId[id] = rule;
    order.add(id);
  }
  for (final rule in remoteRules) {
    final id = _string(rule['id']).trim();
    if (id.isEmpty) {
      continue;
    }
    final existing = byId[id];
    if (existing == null) {
      byId[id] = rule;
      order.add(id);
    } else if (_asInt(rule['updatedAt']) > _asInt(existing['updatedAt'])) {
      byId[id] = rule;
    }
  }

  var maxAt = 0;
  for (final stamp in deletedAt.values) {
    if (stamp > maxAt) {
      maxAt = stamp;
    }
  }
  final mergedRules = <Map<String, Object?>>[];
  for (final id in order) {
    final rule = byId[id]!;
    final ruleAt = _asInt(rule['updatedAt']);
    if (ruleAt > maxAt) {
      maxAt = ruleAt;
    }
    final delAt = deletedAt[id] ?? 0;
    if (delAt > 0 && delAt >= ruleAt) {
      continue;
    }
    if (ruleAt > delAt) {
      deletedAt.remove(id);
    }
    mergedRules.add(rule);
  }
  _pruneStringStampMap(
    deletedAt,
    maxCount: limits.maxDeletedRuleTombstones,
    referenceNowMs: maxAt,
    retentionMs: limits.tombstoneRetentionMs,
  );
  if (mergedRules.isEmpty && deletedAt.isEmpty) {
    return null;
  }
  return <String, Object?>{
    'v': 1,
    'rules': mergedRules,
    if (deletedAt.isNotEmpty) 'deletedAt': deletedAt,
  };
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
        if (_cleanPositiveIntStampMap(state['dismissedAt']).isNotEmpty)
          'dismissedAt': _cleanPositiveIntStampMap(state['dismissedAt']),
        if (_cleanPositiveIntStampMap(state['undismissed']).isNotEmpty)
          'undismissed': _cleanPositiveIntStampMap(state['undismissed']),
      },
  };
}

({List<int> ids, bool unmatched}) _resolveStitchedFolderIds({
  required _FolderBucketEntry? bucketEntry,
  required Map rawFolder,
  required Object? currentFolder,
}) {
  final isWhole = rawFolder['whole'] == true;
  final rawFid = _asInt(rawFolder['fid']);
  final rawAt = _asInt(rawFolder['at']);
  final rawMiss = _asInt(rawFolder['miss']);
  final rawLim = _asInt(rawFolder['lim']);
  List<int> ids;
  if (isWhole) {
    if (bucketEntry != null && !bucketEntry.cleared) {
      if (bucketEntry.isLegacyList) {
        ids = bucketEntry.ids;
      } else if (bucketEntry.fid == rawFid && bucketEntry.at == rawAt) {
        ids = bucketEntry.ids;
      } else {
        return (ids: const <int>[], unmatched: true);
      }
    } else {
      ids = _idsOf(rawFolder);
      if (ids.isEmpty &&
          currentFolder is Map &&
          _asInt(currentFolder['fid']) == rawFid &&
          _asInt(currentFolder['at']) == rawAt) {
        ids = _idsOf(currentFolder);
      }
      if (ids.isEmpty) {
        if (rawLim > 0 && rawLim - rawMiss <= 0) {
          return (ids: const <int>[], unmatched: false);
        }
        return (ids: const <int>[], unmatched: true);
      }
    }
    if (rawLim > 0) {
      final allowed = rawLim - rawMiss;
      if (allowed <= 0) {
        return (ids: const <int>[], unmatched: false);
      }
      if (ids.length > allowed) {
        ids = ids.sublist(0, allowed);
      }
    }
    return (ids: ids, unmatched: false);
  }
  ids = _idsOf(rawFolder);
  if (ids.isEmpty &&
      currentFolder is Map &&
      _asInt(currentFolder['fid']) == rawFid &&
      _asInt(currentFolder['at']) == rawAt) {
    ids = _idsOf(currentFolder);
  }
  return (ids: ids, unmatched: false);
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
  Map<String, List<int>> intoIds,
  Map<String, Map<String, Object?>> intoEntries,
) {
  if (rawFolder is! Map) {
    return null;
  }
  final isWhole = rawFolder['whole'] == true;
  List<int>? cappedQuickIds;
  if (isWhole) {
    final ids = _idsOf(rawFolder);
    if (ids.isNotEmpty) {
      intoIds[styleId] = ids;
      final lim = _asInt(rawFolder['lim']);
      intoEntries[styleId] = <String, Object?>{
        'ids': ids,
        'fid': _asInt(rawFolder['fid']),
        'at': _asInt(rawFolder['at']),
        'miss': _asInt(rawFolder['miss']),
        if (lim > 0) 'lim': lim,
        'whole': true,
      };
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

bool _isRecommendClear(Map<String, Object?>? document) =>
    document != null &&
    document['cleared'] == true &&
    _asInt(document['clearedAt']) > 0 &&
    !_recommendHasPayload(document);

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
  final tombstones = document['tombstones'];
  if (tombstones is Map && tombstones.isNotEmpty) {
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
    for (final source in const <String>['updates', 'rank']) {
      final entry = rules[source];
      if (entry is Map) {
        final list = entry['rules'];
        final deletedAt = entry['deletedAt'];
        if ((list is List && list.isNotEmpty) ||
            (deletedAt is Map && deletedAt.isNotEmpty)) {
          return true;
        }
      }
    }
  }
  final creators = document['creators'];
  if (creators is Map) {
    final authors = creators['authors'];
    final hits = creators['hits'];
    final deletedAuthors = creators['deletedAuthors'];
    if ((authors is List && authors.isNotEmpty) ||
        (hits is List && hits.isNotEmpty) ||
        (deletedAuthors is Map && deletedAuthors.isNotEmpty)) {
      return true;
    }
  }
  final state = document['state'];
  if (state is Map) {
    final seen = state['seen'];
    final dismissed = state['dismissed'];
    final undismissed = state['undismissed'];
    if ((seen is List && seen.isNotEmpty) ||
        (dismissed is List && dismissed.isNotEmpty) ||
        (undismissed is Map && undismissed.isNotEmpty)) {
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

class _FolderBucketEntry {
  const _FolderBucketEntry({
    required this.ids,
    required this.fid,
    required this.at,
    required this.miss,
    required this.lim,
    required this.whole,
    required this.cleared,
    required this.isLegacyList,
  });

  final List<int> ids;
  final int fid;
  final int at;
  final int miss;
  final int? lim;
  final bool whole;
  final bool cleared;
  final bool isLegacyList;
}

Map<String, _FolderBucketEntry> _folderEntryMap(
  Map<String, Object?>? document,
) {
  final styles = document?['styles'];
  if (styles is! Map) {
    return const <String, _FolderBucketEntry>{};
  }
  final out = <String, _FolderBucketEntry>{};
  for (final entry in styles.entries) {
    final styleId = entry.key.toString();
    final raw = entry.value;
    if (raw is List) {
      final ids = _idsOf(raw);
      if (ids.isNotEmpty) {
        out[styleId] = _FolderBucketEntry(
          ids: ids,
          fid: 0,
          at: 0,
          miss: 0,
          lim: null,
          whole: true,
          cleared: false,
          isLegacyList: true,
        );
      }
      continue;
    }
    if (raw is Map) {
      final cleared = raw['cleared'] == true;
      final at = _asInt(raw['at']);
      if (cleared) {
        if (at > 0) {
          out[styleId] = _FolderBucketEntry(
            ids: const <int>[],
            fid: 0,
            at: at,
            miss: 0,
            lim: null,
            whole: true,
            cleared: true,
            isLegacyList: false,
          );
        }
        continue;
      }
      final ids = _idsOf(raw);
      if (ids.isNotEmpty) {
        final rawLim = _asInt(raw['lim']);
        out[styleId] = _FolderBucketEntry(
          ids: ids,
          fid: _asInt(raw['fid']),
          at: at,
          miss: _asInt(raw['miss']),
          lim: rawLim > 0 ? rawLim : null,
          whole: raw['whole'] != false,
          cleared: false,
          isLegacyList: false,
        );
      }
    }
  }
  return out;
}

int _bucketUpdatedAt(String name, Map<String, Object?> document) {
  switch (name) {
    case 'recommend':
      final styles = _styleList(document);
      final tombstones = _RecommendBucketTombstones.fromBucketJson(
        document['tombstones'],
        const CloudSyncMergeLimits(),
      );
      // Only compare vote clocks for deletion. Changing the document clock
      // on an unchanged merge would invalidate its digest and force a PUT.
      var at = _docAt(document, styles);
      for (final style in styles) {
        // Single-row SQLite votes leave the property and style clocks unchanged.
        final feedback = style['feedback'];
        if (feedback is Map) {
          for (final entry in feedback.values) {
            if (entry is! Map) continue;
            final voteAt = _asInt(entry['at']);
            if (voteAt > at) at = voteAt;
          }
        }
      }
      return at > tombstones.maxTimestamp ? at : tombstones.maxTimestamp;
    case 'recommend_folder':
      var maxAt = 0;
      for (final entry in _folderEntryMap(document).values) {
        if (entry.at > maxAt) {
          maxAt = entry.at;
        }
      }
      return maxAt;
    default:
      return _asInt(document['at']);
  }
}

class _RecommendBucketTombstones {
  _RecommendBucketTombstones({
    required this.deletedStyles,
    required this.retractedFeedback,
    required this.removedOrd,
    required this.removedExc,
    required this.folderCleared,
  });

  factory _RecommendBucketTombstones.empty() => _RecommendBucketTombstones(
    deletedStyles: <String, int>{},
    retractedFeedback: <String, Map<String, int>>{},
    removedOrd: <String, Map<String, int>>{},
    removedExc: <String, Map<String, int>>{},
    folderCleared: <String, int>{},
  );

  final Map<String, int> deletedStyles;
  final Map<String, Map<String, int>> retractedFeedback;
  final Map<String, Map<String, int>> removedOrd;
  final Map<String, Map<String, int>> removedExc;
  final Map<String, int> folderCleared;

  bool get isEmpty =>
      deletedStyles.isEmpty &&
      retractedFeedback.isEmpty &&
      removedOrd.isEmpty &&
      removedExc.isEmpty &&
      folderCleared.isEmpty;

  int get maxTimestamp {
    var maxAt = 0;
    for (final v in deletedStyles.values) {
      if (v > maxAt) maxAt = v;
    }
    for (final v in folderCleared.values) {
      if (v > maxAt) maxAt = v;
    }
    for (final inner in retractedFeedback.values) {
      for (final v in inner.values) {
        if (v > maxAt) maxAt = v;
      }
    }
    for (final inner in removedOrd.values) {
      for (final v in inner.values) {
        if (v > maxAt) maxAt = v;
      }
    }
    for (final inner in removedExc.values) {
      for (final v in inner.values) {
        if (v > maxAt) maxAt = v;
      }
    }
    return maxAt;
  }

  static _RecommendBucketTombstones fromBucketJson(
    Object? raw,
    CloudSyncMergeLimits limits,
  ) {
    if (raw is! Map) {
      return _RecommendBucketTombstones.empty();
    }
    final deletedStyles = _cleanStringStampMap(raw['deletedStyles'])
      ..remove('default');
    final retractedFeedback = _cleanNestedStringStampMap(
      raw['retractedFeedback'],
      requirePositiveIntKey: true,
    );
    final removedOrd = _cleanNestedStringStampMap(raw['removedOrd']);
    final removedExc = _cleanNestedStringStampMap(raw['removedExc']);
    final folderCleared = _cleanStringStampMap(raw['folderCleared']);
    final result = _RecommendBucketTombstones(
      deletedStyles: deletedStyles,
      retractedFeedback: retractedFeedback,
      removedOrd: removedOrd,
      removedExc: removedExc,
      folderCleared: folderCleared,
    );
    result.prune(limits: limits, referenceNowMs: 0);
    return result;
  }

  static _RecommendBucketTombstones merge(
    _RecommendBucketTombstones a,
    _RecommendBucketTombstones b,
  ) {
    return _RecommendBucketTombstones(
      deletedStyles: _mergeStringStampMaps(a.deletedStyles, b.deletedStyles),
      retractedFeedback: _mergeNestedStampMaps(
        a.retractedFeedback,
        b.retractedFeedback,
      ),
      removedOrd: _mergeNestedStampMaps(a.removedOrd, b.removedOrd),
      removedExc: _mergeNestedStampMaps(a.removedExc, b.removedExc),
      folderCleared: _mergeStringStampMaps(a.folderCleared, b.folderCleared),
    );
  }

  void prune({
    required CloudSyncMergeLimits limits,
    required int referenceNowMs,
  }) {
    _pruneStringStampMap(
      deletedStyles,
      maxCount: limits.maxDeletedStyleTombstones,
      referenceNowMs: referenceNowMs,
      retentionMs: limits.tombstoneRetentionMs,
    );
    _pruneStringStampMap(
      folderCleared,
      maxCount: limits.maxFolderClearTombstones,
      referenceNowMs: referenceNowMs,
      retentionMs: limits.tombstoneRetentionMs,
    );
    _pruneNestedStampMap(
      retractedFeedback,
      maxStyles: limits.maxDeletedStyleTombstones,
      maxPerStyle: limits.maxRetractedFeedbackTombstonesPerStyle,
      referenceNowMs: referenceNowMs,
      retentionMs: limits.tombstoneRetentionMs,
    );
    _pruneNestedStampMap(
      removedOrd,
      maxStyles: limits.maxDeletedStyleTombstones,
      maxPerStyle: limits.maxRemovedTagTombstonesPerStyle,
      referenceNowMs: referenceNowMs,
      retentionMs: limits.tombstoneRetentionMs,
    );
    _pruneNestedStampMap(
      removedExc,
      maxStyles: limits.maxDeletedStyleTombstones,
      maxPerStyle: limits.maxRemovedTagTombstonesPerStyle,
      referenceNowMs: referenceNowMs,
      retentionMs: limits.tombstoneRetentionMs,
    );
  }

  Map<String, Object?> toBucketJson() => <String, Object?>{
    if (deletedStyles.isNotEmpty) 'deletedStyles': deletedStyles,
    if (retractedFeedback.isNotEmpty) 'retractedFeedback': retractedFeedback,
    if (removedOrd.isNotEmpty) 'removedOrd': removedOrd,
    if (removedExc.isNotEmpty) 'removedExc': removedExc,
    if (folderCleared.isNotEmpty) 'folderCleared': folderCleared,
  };
}

/// Returns the explicit clear timestamp recorded in
/// `recommend_tombstones_v1_<scope>`, or `0` when no explicit clear marker
/// is present.
int parseRecommendExplicitClearedAt(String? raw) {
  final decoded = _tryDecodeMap(raw);
  if (decoded == null) {
    return 0;
  }
  final at = _asInt(decoded['clearedAt']);
  return at > 0 ? at : 0;
}

_RecommendBucketTombstones _parseRecommendTombstonesFromLocal(
  String? raw,
  CloudSyncMergeLimits limits,
) {
  final decoded = _tryDecodeMap(raw);
  if (decoded == null) {
    return _RecommendBucketTombstones.empty();
  }
  final deletedStyles = _cleanStringStampMap(decoded['sidsAt'])
    ..remove('default');
  final rawSids = decoded['sids'];
  if (rawSids is List) {
    for (final item in rawSids) {
      final id = _string(item);
      if (id.isNotEmpty && id != 'default') {
        deletedStyles.putIfAbsent(id, () => 1);
      }
    }
  }
  final retractedFeedback = _cleanNestedStringStampMap(
    decoded['fbAt'],
    requirePositiveIntKey: true,
  );
  final rawFb = decoded['fb'];
  if (rawFb is Map) {
    for (final entry in rawFb.entries) {
      final styleId = _string(entry.key);
      if (styleId.isEmpty || entry.value is! List) {
        continue;
      }
      final map = retractedFeedback.putIfAbsent(styleId, () => <String, int>{});
      for (final item in entry.value as List) {
        final workId = _asInt(item);
        if (workId > 0) {
          map.putIfAbsent('$workId', () => 1);
        }
      }
    }
  }
  final removedOrd = _cleanNestedStringStampMap(decoded['ordAt']);
  final removedExc = _cleanNestedStringStampMap(decoded['excAt']);
  final folderCleared = _cleanStringStampMap(decoded['fclrAt']);
  final parsed = _RecommendBucketTombstones(
    deletedStyles: deletedStyles,
    retractedFeedback: retractedFeedback,
    removedOrd: removedOrd,
    removedExc: removedExc,
    folderCleared: folderCleared,
  );
  parsed.prune(limits: limits, referenceNowMs: 0);
  return parsed;
}

String? _materializeRecommendTombstones({
  required String? currentRaw,
  Map<String, Object?>? recommend,
  Map<String, Object?>? folder,
}) {
  if (_isRecommendClear(recommend)) {
    final clearedAt = _asInt(recommend!['clearedAt']);
    return jsonEncode(<String, Object?>{'v': 1, 'clearedAt': clearedAt});
  }
  final hasRecommendTombstones =
      recommend != null && recommend['tombstones'] is Map;
  final folderEntries = _folderEntryMap(folder);
  final hasFolderClears = folderEntries.values.any((e) => e.cleared);
  final existingClearedAt = parseRecommendExplicitClearedAt(currentRaw);
  final hasNonEmptyRecommend =
      recommend != null && _recommendHasPayload(recommend);
  if (!hasRecommendTombstones &&
      !hasFolderClears &&
      !(hasNonEmptyRecommend && existingClearedAt > 0)) {
    return null;
  }
  const limits = CloudSyncMergeLimits();
  final existing = _parseRecommendTombstonesFromLocal(currentRaw, limits);
  final incoming = _RecommendBucketTombstones.fromBucketJson(
    recommend?['tombstones'],
    limits,
  );
  final merged = _RecommendBucketTombstones.merge(existing, incoming);
  for (final entry in folderEntries.entries) {
    if (entry.value.cleared && entry.value.at > 0) {
      final prev = merged.folderCleared[entry.key] ?? 0;
      if (entry.value.at > prev) {
        merged.folderCleared[entry.key] = entry.value.at;
      }
    } else if (!entry.value.cleared && entry.value.at > 0) {
      final prev = merged.folderCleared[entry.key] ?? 0;
      if (entry.value.at > prev) {
        merged.folderCleared.remove(entry.key);
      }
    }
  }
  if (merged.isEmpty) {
    return '';
  }
  final currentDecoded = _tryDecodeMap(currentRaw);
  final existingSnames = currentDecoded?['snames'] is List
      ? (currentDecoded!['snames'] as List).whereType<String>().toList()
      : const <String>[];
  return jsonEncode(<String, Object?>{
    'v': 1,
    if (merged.retractedFeedback.isNotEmpty)
      'fb': <String, List<int>>{
        for (final entry in merged.retractedFeedback.entries)
          entry.key: <int>[
            for (final workId in entry.value.keys)
              if (int.tryParse(workId) != null) int.parse(workId),
          ],
      },
    if (merged.retractedFeedback.isNotEmpty) 'fbAt': merged.retractedFeedback,
    if (merged.deletedStyles.isNotEmpty)
      'sids': merged.deletedStyles.keys.toList(growable: false),
    if (merged.deletedStyles.isNotEmpty) 'sidsAt': merged.deletedStyles,
    if (existingSnames.isNotEmpty) 'snames': existingSnames,
    if (merged.removedOrd.isNotEmpty) 'ordAt': merged.removedOrd,
    if (merged.removedExc.isNotEmpty) 'excAt': merged.removedExc,
    if (merged.folderCleared.isNotEmpty) 'fclrAt': merged.folderCleared,
  });
}

Map<String, int> _cleanPositiveIntStampMap(Object? raw) {
  if (raw is! Map) {
    return <String, int>{};
  }
  final out = <String, int>{};
  for (final entry in raw.entries) {
    final id = int.tryParse(entry.key.toString());
    final at = _asInt(entry.value);
    if (id != null && id > 0 && at > 0) {
      out['$id'] = at;
    }
  }
  return out;
}

Map<String, int> _cleanLowerStringStampMap(Object? raw) {
  if (raw is! Map) {
    return <String, int>{};
  }
  final out = <String, int>{};
  for (final entry in raw.entries) {
    final key = entry.key.toString().trim().toLowerCase();
    final at = _asInt(entry.value);
    if (key.isNotEmpty && at > 0) {
      final prev = out[key] ?? 0;
      if (at > prev) {
        out[key] = at;
      }
    }
  }
  return out;
}

Map<String, int> _cleanStringStampMap(Object? raw) {
  if (raw is! Map) {
    return <String, int>{};
  }
  final out = <String, int>{};
  for (final entry in raw.entries) {
    final key = entry.key.toString().trim();
    final at = _asInt(entry.value);
    if (key.isNotEmpty && at > 0) {
      out[key] = at;
    }
  }
  return out;
}

Map<String, Map<String, int>> _cleanNestedStringStampMap(
  Object? raw, {
  bool requirePositiveIntKey = false,
}) {
  if (raw is! Map) {
    return <String, Map<String, int>>{};
  }
  final out = <String, Map<String, int>>{};
  for (final entry in raw.entries) {
    final outerKey = entry.key.toString().trim();
    final innerRaw = entry.value;
    if (outerKey.isEmpty || innerRaw is! Map) {
      continue;
    }
    final inner = <String, int>{};
    for (final item in innerRaw.entries) {
      final k = item.key.toString();
      final at = _asInt(item.value);
      if (k.isEmpty || at <= 0) {
        continue;
      }
      if (requirePositiveIntKey) {
        final parsed = int.tryParse(k);
        if (parsed == null || parsed <= 0) {
          continue;
        }
        inner['$parsed'] = at;
      } else {
        inner[k] = at;
      }
    }
    if (inner.isNotEmpty) {
      out[outerKey] = inner;
    }
  }
  return out;
}

Map<String, int> _mergeStringStampMaps(Map<String, int> a, Map<String, int> b) {
  final out = Map<String, int>.of(a);
  for (final entry in b.entries) {
    final prev = out[entry.key] ?? 0;
    if (entry.value > prev) {
      out[entry.key] = entry.value;
    }
  }
  return out;
}

Map<String, Map<String, int>> _mergeNestedStampMaps(
  Map<String, Map<String, int>> a,
  Map<String, Map<String, int>> b,
) {
  final out = <String, Map<String, int>>{
    for (final entry in a.entries) entry.key: Map<String, int>.of(entry.value),
  };
  for (final entry in b.entries) {
    final target = out.putIfAbsent(entry.key, () => <String, int>{});
    for (final item in entry.value.entries) {
      final prev = target[item.key] ?? 0;
      if (item.value > prev) {
        target[item.key] = item.value;
      }
    }
  }
  return out;
}

void _pruneStringStampMap(
  Map<String, int> map, {
  required int maxCount,
  required int referenceNowMs,
  required int retentionMs,
}) {
  if (referenceNowMs > 0 && retentionMs > 0) {
    final cutoff = referenceNowMs - retentionMs;
    if (cutoff > 0) {
      map.removeWhere((_, at) => at < cutoff);
    }
  }
  if (maxCount <= 0) {
    map.clear();
    return;
  }
  if (map.length <= maxCount) {
    return;
  }
  final ranked = map.entries.toList()
    ..sort((a, b) {
      final cmp = b.value.compareTo(a.value);
      if (cmp != 0) {
        return cmp;
      }
      return a.key.compareTo(b.key);
    });
  map
    ..clear()
    ..addEntries(ranked.take(maxCount));
}

void _pruneNestedStampMap(
  Map<String, Map<String, int>> map, {
  required int maxStyles,
  required int maxPerStyle,
  required int referenceNowMs,
  required int retentionMs,
}) {
  final emptyKeys = <String>[];
  for (final entry in map.entries) {
    _pruneStringStampMap(
      entry.value,
      maxCount: maxPerStyle,
      referenceNowMs: referenceNowMs,
      retentionMs: retentionMs,
    );
    if (entry.value.isEmpty) {
      emptyKeys.add(entry.key);
    }
  }
  for (final key in emptyKeys) {
    map.remove(key);
  }
  if (maxStyles <= 0) {
    map.clear();
    return;
  }
  if (map.length <= maxStyles) {
    return;
  }
  final rankedStyles = map.entries.toList()
    ..sort((a, b) {
      final maxA = a.value.values.fold<int>(0, (x, y) => x > y ? x : y);
      final maxB = b.value.values.fold<int>(0, (x, y) => x > y ? x : y);
      final cmp = maxB.compareTo(maxA);
      if (cmp != 0) {
        return cmp;
      }
      return a.key.compareTo(b.key);
    });
  map
    ..clear()
    ..addEntries(rankedStyles.take(maxStyles));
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
  final deletedAt = _cleanStringStampMap(value['deletedAt']);
  properties[key] = jsonEncode(<String, Object?>{
    'v': 1,
    'rules': value['rules'] is List ? value['rules'] : const <Object>[],
    if (deletedAt.isNotEmpty) 'deletedAt': deletedAt,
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
