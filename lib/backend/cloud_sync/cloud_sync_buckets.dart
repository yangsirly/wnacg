import 'dart:convert';

import 'package:wnacg/lab/discover/creator_watch.dart'
    show creatorWatchStorageKeyForScope;
import 'package:wnacg/lab/discover/discover_models.dart' show DiscoverSource;
import 'package:wnacg/lab/discover/discover_store.dart'
    show DiscoverRuleRepository;
import 'package:wnacg/lab/recommend/discovery_state_store.dart'
    show discoveryStateStorageKeyForScope;
import 'package:wnacg/lab/recommend/recommend_store.dart'
    show recommendStorageKeyForScope;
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

const Set<String> cloudSyncSettingsKeys = <String>{
  'appearance.simple_mode',
  'appearance.reduce_animations',
  'appearance.accent_color',
  'contentConvertMode',
  'full_screen_show_page_number',
  'full_screen_page_number_position',
  'gestureSpeed',
  'noReaderAnime',
  'pager_column_number',
  'pager_controller_mode',
  'pager_view_mode',
  'reader_controller_type',
  'readerAutoMarginTrim',
  'readerDirection',
  'readerScrollByScreenPercentage',
  'readerSideInsetMode',
  'readerSideInsetPortrait',
  'readerSideInsetLandscape',
  'reader_slider_position',
  'readerTwoPageDirection',
  'readerWheelMode',
  'readerWheelEventsPerPage',
  'readerWheelStepPercent',
  'readerWheelNoAnimation',
  'readerZoomMinScale',
  'readerZoomMaxScale',
  'readerZoomDoubleTapScale',
  'readerType',
  'readerType.topToBottom',
  'readerType.leftToRight',
  'readerType.rightToLeft',
  'showViewedMark',
  'twoPageDirection',
  'twoPageSingleCover',
  'volumeController',
  'webtoonScrollMode',
  'viewLog_clean',
  'allow_mobile_preload',
  'numeric_search_source',
};

const String cloudSyncViewLogCleanKey = 'viewLog_clean';
const String cloudSyncRecommendKey = 'lab_tag_recommend_v1';
const String cloudSyncListsKey = 'lab_shared_reading_lists_v1';
const String cloudSyncListsMetaKey = 'lab_shared_reading_lists_meta_v1';
const String cloudSyncShelfKey = 'lab_shelf_markers_v1';
const String cloudSyncDiscoverEnabledKey = 'lab_discover_enabled_v1';
const String cloudSyncDiscoverUpdatesKey = 'lab_discover_rules_v1:updates';
const String cloudSyncDiscoverRankKey = 'lab_discover_rules_v1:rank';
const String cloudSyncCreatorWatchKey = 'lab_creator_watch_v1';
const String cloudSyncDiscoveryStateKey = 'lab_discovery_state_v1';
const String cloudSyncThemeLightKey = 'theme.light';
const String cloudSyncThemeDarkKey = 'theme.dark';
const String cloudSyncThemeCustomsKey = 'theme.customs';
const String cloudSyncDeviceMetaKey = 'cloud_sync_device_meta_v1';

const String cloudSyncViewLogCleanNotice =
    '已同步阅读记录保存时长。新设备会按这个周期清理本地阅读历史，请确认这是你想要的。';

/// Quick folder snapshots stay inside the recommend document and are capped
/// here. Whole-folder ids move to the recommend_folder bucket instead.
const int cloudSyncQuickFolderIdCap = 500;

const Set<String> cloudSyncReadablePropertyKeys = <String>{
  ...cloudSyncSettingsKeys,
  cloudSyncThemeLightKey,
  cloudSyncThemeDarkKey,
  cloudSyncThemeCustomsKey,
  cloudSyncRecommendKey,
  cloudSyncListsKey,
  cloudSyncListsMetaKey,
  cloudSyncShelfKey,
  cloudSyncDiscoverEnabledKey,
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
}) {
  switch (logicalKey) {
    case cloudSyncRecommendKey:
      return recommendStorageKeyForScope(accountScope);
    case cloudSyncDiscoverUpdatesKey:
      return DiscoverRuleRepository.storageKeyFor(
        DiscoverSource.updates,
        accountScope: accountScope,
      );
    case cloudSyncDiscoverRankKey:
      return DiscoverRuleRepository.storageKeyFor(
        DiscoverSource.rank,
        accountScope: accountScope,
      );
    case cloudSyncCreatorWatchKey:
      return creatorWatchStorageKeyForScope(accountScope);
    case cloudSyncDiscoveryStateKey:
      return discoveryStateStorageKeyForScope(accountScope);
    default:
      return logicalKey;
  }
}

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
  });

  final Map<String, int> settingsAt;
  final Map<String, String> settingsValues;
  final int themesAt;
  final Map<String, String> themeValues;
  final int discoverEnabledAt;
  final String discoverEnabledValue;

  static CloudSyncStampBook fromMeta(Map<String, Object?> meta) {
    return CloudSyncStampBook(
      settingsAt: _intMap(meta['settingsAt']),
      settingsValues: _stringMap(meta['settingsValues']),
      themesAt: _asInt(meta['themesAt']),
      themeValues: _stringMap(meta['themeValues']),
      discoverEnabledAt: _asInt(meta['discoverEnabledAt']),
      discoverEnabledValue: _string(meta['discoverEnabledValue']),
    );
  }

  Map<String, Object?> toMetaFields() => <String, Object?>{
    'settingsAt': settingsAt,
    'settingsValues': settingsValues,
    'themesAt': themesAt,
    'themeValues': themeValues,
    'discoverEnabledAt': discoverEnabledAt,
    'discoverEnabledValue': discoverEnabledValue,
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
}) {
  final settingsAt = Map<String, int>.from(stamps.settingsAt);
  final settingsValues = Map<String, String>.from(stamps.settingsValues);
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

  final light = properties[cloudSyncThemeLightKey] ?? '';
  final dark = properties[cloudSyncThemeDarkKey] ?? '';
  final customs = properties[cloudSyncThemeCustomsKey] ?? '';
  final previousThemes = stamps.themeValues;
  final themesChanged =
      previousThemes['light'] != light ||
      previousThemes['dark'] != dark ||
      previousThemes['customs'] != customs;
  final themesAt = themesChanged
      ? nowMs
      : (stamps.themesAt == 0 ? nowMs : stamps.themesAt);
  final themes = <String, Object?>{
    'v': 1,
    'at': themesAt,
    if (light.isNotEmpty && light.length <= 256 * 1024) 'light': light,
    if (dark.isNotEmpty && dark.length <= 256 * 1024) 'dark': dark,
    if (customs.isNotEmpty && customs.length <= 256 * 1024) 'customs': customs,
  };

  final bucketErrors = <String, String>{};
  SplitRecommend split;
  try {
    split = splitRecommendDocument(properties[cloudSyncRecommendKey]);
  } on CloudSyncBucketException catch (error) {
    bucketErrors['recommend'] = error.message;
    bucketErrors['recommend_folder'] = error.message;
    split = const SplitRecommend(
      document: <String, Object?>{},
      folderIds: <String, List<int>>{},
    );
  }
  final historyDoc = _historyDocument(history, limits);

  return CloudSyncExported(
    buckets: <String, Map<String, Object?>>{
      'settings': <String, Object?>{'v': 1, 'keys': keys},
      'themes': themes,
      'recommend': split.document,
      'recommend_folder': <String, Object?>{'v': 1, 'styles': split.folderIds},
      'lists': _exportLists(properties),
      'shelf': _exportShelf(properties[cloudSyncShelfKey]),
      'history': historyDoc,
      'discover': _exportDiscover(properties, stamps, nowMs),
    },
    stamps: CloudSyncStampBook(
      settingsAt: settingsAt,
      settingsValues: settingsValues,
      themesAt: themesAt,
      themeValues: <String, String>{
        'light': light,
        'dark': dark,
        'customs': customs,
      },
      discoverEnabledAt:
          (properties[cloudSyncDiscoverEnabledKey] ?? '') ==
                  stamps.discoverEnabledValue &&
              stamps.discoverEnabledAt > 0
          ? stamps.discoverEnabledAt
          : nowMs,
      discoverEnabledValue: properties[cloudSyncDiscoverEnabledKey] ?? '',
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
  final version = _asInt(decoded['v']);
  if (version != 1 && version != 2) {
    throw CloudSyncBucketException('阅读偏好版本无法识别');
  }
  final folderIds = <String, List<int>>{};
  if (version == 1) {
    final folder = _copyMap(decoded['folder']);
    _takeWholeFolderIds(folder, 'default', folderIds);
    _capQuickFolderIds(folder);
    return SplitRecommend(
      document: _cleanRecommendRoot(<String, Object?>{
        'v': 1,
        'enabled': decoded['enabled'] == true,
        if (_copyMap(decoded['feedback']) != null)
          'feedback': _cleanFeedback(_copyMap(decoded['feedback'])!),
        'folder': ?folder,
        if (_copyMap(decoded['imported']) != null)
          'imported': _cleanImported(_copyMap(decoded['imported'])!),
        if (_asInt(decoded['at']) > 0) 'at': _asInt(decoded['at']),
      }),
      folderIds: folderIds,
    );
  }
  final styles = <Map<String, Object?>>[];
  final rawStyles = decoded['styles'];
  if (rawStyles is List) {
    for (final raw in rawStyles) {
      final style = _copyMap(raw);
      if (style == null) {
        continue;
      }
      final id = _string(style['id']);
      if (id.isEmpty) {
        continue;
      }
      final folder = _copyMap(style['folder']);
      _takeWholeFolderIds(folder, id, folderIds);
      _capQuickFolderIds(folder);
      styles.add(
        _cleanStyle(<String, Object?>{
          'id': id,
          'name': _string(style['name']),
          if (_copyMap(style['feedback']) != null)
            'feedback': _cleanFeedback(_copyMap(style['feedback'])!),
          'folder': ?folder,
          if (_copyMap(style['imported']) != null)
            'imported': _cleanImported(_copyMap(style['imported'])!),
          if (_asInt(style['at']) > 0) 'at': _asInt(style['at']),
        }),
      );
    }
  }
  return SplitRecommend(
    document: <String, Object?>{
      'v': 2,
      'enabled': decoded['enabled'] == true,
      'activeStyleId': _string(decoded['activeStyleId']),
      'styles': styles,
      if (_asInt(decoded['at']) > 0) 'at': _asInt(decoded['at']),
      if (_asInt(decoded['rev']) > 0) 'rev': _asInt(decoded['rev']),
      if (_asInt(decoded['seq']) > 0) 'seq': _asInt(decoded['seq']),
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
    final styles = <Map<String, Object?>>[];
    final rawStyles = base['styles'];
    if (rawStyles is List) {
      for (final raw in rawStyles) {
        final style = _copyMap(raw);
        if (style == null) {
          continue;
        }
        final id = _string(style['id']);
        final currentStyle = _styleById(current, id);
        final ids = _preferFolderIds(
          folderIds[id],
          style['folder'],
          currentStyle?['folder'],
        );
        final ftags = _ftagsFor(currentStyle?['folder'], ids);
        final folderMap =
            _copyMap(style['folder']) ?? _copyMap(currentStyle?['folder']);
        if (folderMap != null) {
          folderMap.remove('ftags');
          if (ids.isNotEmpty) {
            folderMap['ids'] = ids;
          }
          style['folder'] = folderMap;
        } else if (ids.isNotEmpty) {
          style['folder'] = <String, Object?>{
            'fid': 0,
            'name': '',
            'ids': ids,
            'miss': 0,
          };
        }
        if (ftags != null) {
          final stored = _copyMap(style['folder']) ?? <String, Object?>{};
          stored['ftags'] = ftags;
          style['folder'] = stored;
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
  final folderMap = _copyMap(base['folder']);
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
      if (_copyMap(base['feedback']) != null) 'feedback': base['feedback'],
      'folder': ?folderMap,
      if (_copyMap(base['imported']) != null) 'imported': base['imported'],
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
  final bothV1 =
      _asInt(local['v']) == 1 && _asInt(remote['v']) == 1 && merged.length == 1;
  if (bothV1) {
    final only = merged.first;
    return CloudSyncMergeResult(
      document: _cleanRecommendRoot(<String, Object?>{
        'v': 1,
        'enabled': enabled,
        if (_copyMap(only['feedback']) != null) 'feedback': only['feedback'],
        if (_copyMap(only['folder']) != null) 'folder': only['folder'],
        if (_copyMap(only['imported']) != null) 'imported': only['imported'],
        'at': localAt > remoteAt ? localAt : remoteAt,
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
      'at': localAt > remoteAt ? localAt : remoteAt,
      'rev': _asInt(local['rev']) > _asInt(remote['rev'])
          ? _asInt(local['rev'])
          : _asInt(remote['rev']),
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
  return _cleanStyle(<String, Object?>{
    'id': _string(local['id']),
    'name': _string(local['id']) == 'default' ? '综合' : name,
    if (feedback.isNotEmpty) 'feedback': feedback,
    if (folder != null && folder.isNotEmpty) 'folder': folder,
    if (imported != null && imported.isNotEmpty) 'imported': imported,
    'at': localAt > remoteAt ? localAt : remoteAt,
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
    if (tags is! List || tags.whereType<String>().isEmpty) {
      continue;
    }
    merged[id] = <String, Object?>{
      'v': vote,
      'tags': tags.whereType<String>().toList(growable: false),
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
  final left = _copyMap(local['items']) ?? <String, Object?>{};
  final right = _copyMap(remote['items']) ?? <String, Object?>{};
  final ids = <String>{...left.keys, ...right.keys};
  final items = <String, Object?>{};
  for (final id in ids) {
    final a = _copyMap(left[id]);
    final b = _copyMap(right[id]);
    if (a == null && b == null) {
      continue;
    }
    if (a == null) {
      items[id] = b!;
      continue;
    }
    if (b == null) {
      items[id] = a;
      continue;
    }
    final winner = _asInt(b['at']) > _asInt(a['at']) ? b : a;
    final tags = _unionStrings(
      _stringList(a['tags']),
      _stringList(b['tags']),
      20,
      maxChars: 24,
    );
    final title = _clip(_string(winner['t']), 120);
    items[id] = <String, Object?>{
      if (winner['rl'] == true) 'rl': true,
      if (winner['rl'] == true && _asInt(winner['la']) > 0)
        'la': _asInt(winner['la']),
      if (title.isNotEmpty) 't': title,
      if (tags.isNotEmpty) 'tags': tags,
      if (_asInt(a['at']) > 0 || _asInt(b['at']) > 0)
        'at': _asInt(a['at']) > _asInt(b['at'])
            ? _asInt(a['at'])
            : _asInt(b['at']),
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
  final rules = <String, Object?>{};
  for (final source in const <String>['updates', 'rank']) {
    final left = _rulesOf(_copyMap(local['rules'])?[source]);
    final right = _rulesOf(_copyMap(remote['rules'])?[source]);
    final merged = _unionRules(left, right);
    if (merged.isNotEmpty) {
      rules[source] = <String, Object?>{'v': 1, 'rules': merged};
    }
  }
  return CloudSyncMergeResult(
    document: <String, Object?>{
      'v': 1,
      if (enabled != null)
        'enabled': <String, Object?>{
          'value': _settingValue(enabled) ?? '',
          'at': _asInt((enabled as Map)['at']),
        },
      if (rules.isNotEmpty) 'rules': rules,
      'creators': _mergeCreators(local['creators'], remote['creators'], limits),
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
    final map = _copyMap(raw);
    if (map == null) {
      continue;
    }
    if (map.containsKey('cover') || map.containsKey('favourite_id')) {
      map.remove('cover');
      map.remove('favourite_id');
    }
    final id = _asInt(map['id']);
    if (id <= 0) {
      continue;
    }
    rows.add(
      CloudSyncHistoryRow(
        id: id,
        title: _string(map['title']),
        page: _asInt(map['page']),
        at: _asInt(map['at']),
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
  final updates = _tryDecodeMap(properties[cloudSyncDiscoverUpdatesKey]);
  final rank = _tryDecodeMap(properties[cloudSyncDiscoverRankKey]);
  final creators = _tryDecodeMap(properties[cloudSyncCreatorWatchKey]);
  final state = _tryDecodeMap(properties[cloudSyncDiscoveryStateKey]);
  return <String, Object?>{
    'v': 1,
    if (enabled.isNotEmpty)
      'enabled': <String, Object?>{'value': enabled, 'at': enabledAt},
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

/// Drops the rebuildable tag cache. Whole-folder work ids are stored in the
/// other bucket, so they are removed here. Quick snapshots keep their ids.
Map<String, Object?>? _prepareSyncedFolder(Map<String, Object?>? folder) {
  if (folder == null) {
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

void _takeWholeFolderIds(
  Map<String, Object?>? folder,
  String styleId,
  Map<String, List<int>> into,
) {
  if (folder == null) {
    return;
  }
  folder.remove('ftags');
  if (folder['whole'] == true) {
    final ids = _idsOf(folder);
    if (ids.isNotEmpty) {
      into[styleId] = ids;
    }
    folder.remove('ids');
  }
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
  final folder = _copyMap(style['folder']);
  if (folder != null) {
    folder.remove('ftags');
    style['folder'] = folder;
  }
  return style;
}

Map<String, Object?> _cleanFeedback(Map<String, Object?> feedback) {
  final cleaned = <String, Object?>{};
  for (final entry in feedback.entries) {
    final value = _copyMap(entry.value);
    if (value == null) {
      continue;
    }
    value.removeWhere((key, _) => key != 'v' && key != 'tags' && key != 'at');
    cleaned[entry.key] = value;
  }
  return cleaned;
}

Map<String, Object?> _cleanImported(Map<String, Object?> imported) {
  return <String, Object?>{
    if (imported['ord'] is List) 'ord': imported['ord'],
    if (imported['exc'] is List) 'exc': imported['exc'],
    if (_asInt(imported['at']) > 0) 'at': _asInt(imported['at']),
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
    return <Map<String, Object?>>[
      for (final raw in styles)
        if (_copyMap(raw) != null) _copyMap(raw)!,
    ];
  }
  return <Map<String, Object?>>[
    <String, Object?>{
      'id': 'default',
      'name': '综合',
      if (_copyMap(document['feedback']) != null)
        'feedback': _copyMap(document['feedback']),
      if (_copyMap(document['folder']) != null)
        'folder': _copyMap(document['folder']),
      if (_copyMap(document['imported']) != null)
        'imported': _copyMap(document['imported']),
      if (_asInt(document['at']) > 0) 'at': _asInt(document['at']),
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
  final split = splitRecommendDocument(jsonEncode(current));
  return split.document;
}

Map<String, Object?>? _styleById(Map<String, Object?>? document, String id) {
  if (document == null) {
    return null;
  }
  if (_asInt(document['v']) != 2 && document['styles'] is! List) {
    if (id == 'default') {
      return document;
    }
    return null;
  }
  final styles = document['styles'];
  if (styles is! List) {
    return null;
  }
  for (final raw in styles) {
    final style = _copyMap(raw);
    if (style != null && _string(style['id']) == id) {
      return style;
    }
  }
  return null;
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
  final map = _copyMap(folder);
  final raw = map?['ftags'];
  if (raw is! Map || ids.isEmpty) {
    return null;
  }
  final allowed = ids.map((id) => '$id').toSet();
  final kept = <String, Object?>{};
  for (final entry in raw.entries) {
    if (allowed.contains(entry.key.toString())) {
      kept[entry.key.toString()] = entry.value;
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
  final meta = _copyMap(raw);
  final lists = meta?['lists'];
  if (lists is Map) {
    return _copyMap(lists) ?? <String, Object?>{};
  }
  return <String, Object?>{};
}

List<Map<String, Object?>> _rulesOf(Object? raw) {
  final map = _copyMap(raw);
  final list = map == null ? null : _asList(map['rules']);
  if (list == null) {
    return const <Map<String, Object?>>[];
  }
  return <Map<String, Object?>>[
    for (final item in list)
      if (_copyMap(item) != null) _copyMap(item)!,
  ];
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
  for (final raw in <String>[...local, ...remote]) {
    var value = raw.trim();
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
    if (out.length >= cap) {
      break;
    }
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
  final map = _copyMap(value);
  if (map == null) {
    return;
  }
  properties[key] = jsonEncode(<String, Object?>{
    'v': 1,
    'rules': map['rules'] is List ? map['rules'] : const <Object>[],
  });
}

Map<String, Object?> _copyDocument(Map<String, Object?> document) {
  return _objectMap(jsonDecode(jsonEncode(document)));
}

Map<String, Object?>? _copyMap(Object? value) {
  if (value is! Map) {
    return null;
  }
  return _objectMap(jsonDecode(jsonEncode(value)));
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
  final map = _copyMap(raw);
  if (map == null) {
    return <String, int>{};
  }
  return <String, int>{
    for (final entry in map.entries) entry.key: _asInt(entry.value),
  };
}

Map<String, String> _stringMap(Object? raw) {
  final map = _copyMap(raw);
  if (map == null) {
    return <String, String>{};
  }
  return <String, String>{
    for (final entry in map.entries)
      if (entry.value is String) entry.key: entry.value as String,
  };
}

class CloudSyncBucketException implements Exception {
  const CloudSyncBucketException(this.message);

  final String message;

  @override
  String toString() => message;
}
