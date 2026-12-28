// Local opt-in reading preference insights screen for wnacg Lab (EXP-04 / EXP-05).
//
// Attribution:
// - Original independent Dart/Flutter implementation with zero third-party
//   dependencies.
// - Conceptual inspiration for inspecting preference tags, search, and
//   like/dislike feedback acknowledges HongShi2333/jmcomic-next
//   (commit 50428f13efd23e359897972442afb0ebdd0c7dfd, GPL-3.0) as read-only
//   reference; zero upstream source code was copied.
// - Privacy & opt-in boundary: reuses existing RecommendViewSnapshot,
//   TagPreferenceProfile, stored feedback, and applyImportedTags with no new
//   persistence, zero automatic network calls, and zero clipboard reads.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:wnacg/backend/storage.dart' show db;
import 'package:wnacg/basic/entities.dart' show ComicSimple;
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/comic_info_screen.dart';

import '../discover/discover_filter.dart'
    show DiscoverFilterMetadataIndex, discoverFilterMetadata;
import '../discover/discover_store.dart' show normalizeDiscoverOrigin;
import 'discovery_state_store.dart';
import 'recommend_controller.dart';
import 'recommend_models.dart';
import 'recommend_screen.dart' show RecommendScreen;
import 'recommend_store.dart';
import 'tag_engine.dart';

const Key preferenceInsightsOptInOffKey = Key('PREF_INSIGHT_OPT_IN_OFF');
const Key preferenceInsightsTabBarKey = Key('PREF_INSIGHT_TAB_BAR');
const Key preferenceInsightsTagsTabKey = Key('PREF_INSIGHT_TAB_TAGS');
const Key preferenceInsightsFeedbackTabKey = Key('PREF_INSIGHT_TAB_FEEDBACK');
const Key preferenceInsightsHiddenTabKey = Key('PREF_INSIGHT_TAB_HIDDEN');
const Key preferenceInsightsHiddenListKey = Key('PREF_INSIGHT_HIDDEN_LIST');
const Key preferenceInsightsHiddenEmptyKey = Key('PREF_INSIGHT_HIDDEN_EMPTY');
const Key preferenceInsightsHiddenRestoreAllButtonKey = Key(
  'PREF_INSIGHT_HIDDEN_RESTORE_ALL',
);

Key preferenceInsightsHiddenRestoreButtonKey(int workId) =>
    Key('PREF_INSIGHT_HIDDEN_RESTORE_$workId');
Key preferenceInsightsHiddenItemKey(int workId) =>
    Key('PREF_INSIGHT_HIDDEN_ITEM_$workId');

/// Locally resolved title and cover metadata for a hidden work row.
class HiddenWorkLocalInfo {
  final String title;
  final String cover;

  const HiddenWorkLocalInfo({this.title = '', this.cover = ''});
}

typedef HiddenWorkLocalInfoLoader =
    Future<Map<int, HiddenWorkLocalInfo>> Function(
      String origin,
      List<int> ids,
    );

/// SELECT-only bounded local lookup across `view_log` and `downloads`.
/// Zero network requests; fails open to an empty map on any DB error.
Future<Map<int, HiddenWorkLocalInfo>> _readHiddenWorkLocalInfoBatch(
  String origin,
  List<int> ids,
) async {
  final uniqueIds = ids.where((id) => id > 0).toSet().toList(growable: false);
  if (uniqueIds.isEmpty) {
    return const <int, HiddenWorkLocalInfo>{};
  }
  final result = <int, HiddenWorkLocalInfo>{};
  try {
    final database = db;
    for (var start = 0; start < uniqueIds.length; start += 200) {
      final chunk = uniqueIds.skip(start).take(200).toList(growable: false);
      final placeholders = List<String>.filled(chunk.length, '?').join(',');
      final viewRows = await database.rawQuery(
        'SELECT comic_id, title, cover FROM view_log '
        'WHERE comic_id IN ($placeholders)',
        chunk,
      );
      for (final row in viewRows) {
        final id = row['comic_id'];
        if (id is! int || id <= 0) continue;
        final title = (row['title'] is String ? row['title'] as String : '')
            .trim();
        final cover = (row['cover'] is String ? row['cover'] as String : '')
            .trim();
        if (title.isNotEmpty || cover.isNotEmpty) {
          result[id] = HiddenWorkLocalInfo(title: title, cover: cover);
        }
      }
      final downloadRows = await database.rawQuery(
        'SELECT id, title, cover FROM downloads '
        'WHERE deleting = 0 AND id IN ($placeholders)',
        chunk,
      );
      for (final row in downloadRows) {
        final id = row['id'];
        if (id is! int || id <= 0) continue;
        final dlTitle = (row['title'] is String ? row['title'] as String : '')
            .trim();
        final dlCover = (row['cover'] is String ? row['cover'] as String : '')
            .trim();
        if (dlTitle.isEmpty && dlCover.isEmpty) continue;
        final existing = result[id];
        if (existing == null) {
          result[id] = HiddenWorkLocalInfo(title: dlTitle, cover: dlCover);
        } else {
          final mergedTitle = existing.title.isNotEmpty
              ? existing.title
              : dlTitle;
          final mergedCover = existing.cover.isNotEmpty
              ? existing.cover
              : dlCover;
          result[id] = HiddenWorkLocalInfo(
            title: mergedTitle,
            cover: mergedCover,
          );
        }
      }
    }
  } catch (_) {
    // Fail open to numeric ID fallback if SQLite is unavailable.
  }
  return result;
}

const Key preferenceInsightsSummaryCardKey = Key('PREF_INSIGHT_SUMMARY_CARD');
const Key preferenceInsightsSearchFieldKey = Key('PREF_INSIGHT_SEARCH_FIELD');
const Key preferenceInsightsSearchClearKey = Key('PREF_INSIGHT_SEARCH_CLEAR');
const Key preferenceInsightsTagsListKey = Key('PREF_INSIGHT_TAGS_LIST');
const Key preferenceInsightsEmptyTagsKey = Key('PREF_INSIGHT_EMPTY_TAGS');
const Key preferenceInsightsOpenPreferencesButtonKey = Key(
  'PREF_INSIGHT_OPEN_PREFERENCES',
);
const Key preferenceInsightsSearchEmptyKey = Key('PREF_INSIGHT_SEARCH_EMPTY');
const Key preferenceInsightsExcludedSectionKey = Key(
  'PREF_INSIGHT_EXCLUDED_SECTION',
);
const Key preferenceInsightsNegativeSectionKey = Key(
  'PREF_INSIGHT_NEGATIVE_SECTION',
);
const Key preferenceInsightsNeutralSectionKey = Key(
  'PREF_INSIGHT_NEUTRAL_SECTION',
);
const Key preferenceInsightsFeedbackListKey = Key('PREF_INSIGHT_FEEDBACK_LIST');
const Key preferenceInsightsFeedbackEmptyKey = Key(
  'PREF_INSIGHT_FEEDBACK_EMPTY',
);
const Key preferenceInsightsFeedbackFilterAllKey = Key(
  'PREF_INSIGHT_FEEDBACK_FILTER_ALL',
);
const Key preferenceInsightsFeedbackFilterLikeKey = Key(
  'PREF_INSIGHT_FEEDBACK_FILTER_LIKE',
);
const Key preferenceInsightsFeedbackFilterDislikeKey = Key(
  'PREF_INSIGHT_FEEDBACK_FILTER_DISLIKE',
);
const Key preferenceInsightsStyleBadgeKey = Key('PREF_INSIGHT_STYLE_BADGE');

enum _FeedbackFilter { all, like, dislike }

class _SourceContribution {
  final String shortLabel;
  final String fullLabel;
  final double value;

  const _SourceContribution({
    required this.shortLabel,
    required this.fullLabel,
    required this.value,
  });
}

class _TagEditOutcome {
  final bool canApply;
  final List<String> nextOrdered;
  final List<String> nextExcluded;
  final String message;

  const _TagEditOutcome.blocked(this.message)
    : canApply = false,
      nextOrdered = const <String>[],
      nextExcluded = const <String>[];

  const _TagEditOutcome.ready({
    required this.nextOrdered,
    required this.nextExcluded,
    required this.message,
  }) : canApply = true;
}

class _TagView {
  final TagAffinity affinity;
  final String display;
  final String haystack;

  const _TagView({
    required this.affinity,
    required this.display,
    required this.haystack,
  });
}

class _ExcludedView {
  final String tag;
  final String display;
  final String haystack;

  const _ExcludedView({
    required this.tag,
    required this.display,
    required this.haystack,
  });
}

class _InsightsCache {
  final TagPreferenceProfile? profile;
  final RecommendImportedTags imported;
  final ContentConvertMode convertMode;
  final int styleEpoch;
  final List<_TagView> positive;
  final List<_TagView> negative;
  final List<_TagView> neutralOrdered;
  final List<_ExcludedView> excluded;
  final Map<String, int> positiveRankByKey;
  final Map<String, int> orderedRankByKey;
  final double maxPositiveScore;

  const _InsightsCache({
    required this.profile,
    required this.imported,
    required this.convertMode,
    required this.styleEpoch,
    required this.positive,
    required this.negative,
    required this.neutralOrdered,
    required this.excluded,
    required this.positiveRankByKey,
    required this.orderedRankByKey,
    required this.maxPositiveScore,
  });

  bool isCurrent(
    TagPreferenceProfile? profile,
    RecommendImportedTags imported,
    ContentConvertMode mode,
    int styleEpoch,
  ) {
    return this.styleEpoch == styleEpoch &&
        identical(this.profile, profile) &&
        identical(this.imported, imported) &&
        convertMode == mode;
  }
}

String _searchHaystack(
  String rawTag,
  String canonicalTag,
  String convertedTag,
) {
  return '${canonicalTag.toLowerCase()}\n${rawTag.toLowerCase()}\n'
      '${convertedTag.toLowerCase()}';
}

_TagView _tagViewOf(TagAffinity affinity) {
  final converted = ccConvert(affinity.displayTag);
  return _TagView(
    affinity: affinity,
    display: converted,
    haystack: _searchHaystack(
      affinity.displayTag,
      affinity.canonicalTag,
      converted,
    ),
  );
}

_ExcludedView _excludedViewOf(String tag, TagCanonicalizer tagKey) {
  final converted = ccConvert(tag);
  return _ExcludedView(
    tag: tag,
    display: converted,
    haystack: _searchHaystack(tag, tagKey(tag), converted),
  );
}

Iterable<String> _uniqueTagSpellings(
  Iterable<String> tags,
  TagCanonicalizer tagKey,
) sync* {
  final seen = <String>{};
  for (final tag in tags) {
    final key = tagKey(tag);
    if (key.isNotEmpty && seen.add(key)) yield tag;
  }
}

_InsightsCache _buildInsightsCache({
  required TagPreferenceProfile? profile,
  required RecommendImportedTags imported,
  required ContentConvertMode convertMode,
  required int styleEpoch,
}) {
  final tagKey = profile?.tagKey ?? defaultCanonicalizeTag;
  final positiveAffinities =
      <TagAffinity>[
        if (profile != null)
          for (final item in profile.tagAffinities.values)
            if (item.score > 0.0) item,
      ]..sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        return byScore != 0
            ? byScore
            : a.canonicalTag.compareTo(b.canonicalTag);
      });
  final negativeAffinities =
      <TagAffinity>[
        if (profile != null)
          for (final item in profile.tagAffinities.values)
            if (item.score < 0.0) item,
      ]..sort((a, b) {
        final byScore = a.score.compareTo(b.score);
        return byScore != 0
            ? byScore
            : a.canonicalTag.compareTo(b.canonicalTag);
      });

  final positive = <_TagView>[
    for (final affinity in positiveAffinities) _tagViewOf(affinity),
  ];
  final negative = <_TagView>[
    for (final affinity in negativeAffinities) _tagViewOf(affinity),
  ];
  final positiveRankByKey = <String, int>{};
  for (var i = 0; i < positive.length; i++) {
    positiveRankByKey[positive[i].affinity.canonicalTag] = i + 1;
  }
  final positiveKeys = <String>{
    for (final view in positive) view.affinity.canonicalTag,
  };
  final negativeKeys = <String>{
    for (final view in negative) view.affinity.canonicalTag,
  };
  final excludedKeys = <String>{
    for (final tag in imported.excludedTags) tagKey(tag),
  };

  final orderedRankByKey = <String, int>{};
  final neutralOrdered = <_TagView>[];
  final seenOrdered = <String>{};
  for (var i = 0; i < imported.orderedTags.length; i++) {
    final rawTag = imported.orderedTags[i];
    final key = tagKey(rawTag);
    if (key.isEmpty || excludedKeys.contains(key) || !seenOrdered.add(key)) {
      continue;
    }
    orderedRankByKey[key] = orderedRankByKey.length + 1;
    if (positiveKeys.contains(key) || negativeKeys.contains(key)) {
      continue;
    }
    final affinity =
        profile?.tagAffinities[key] ??
        TagAffinity(
          canonicalTag: key,
          displayTag: rawTag.trim(),
          score: 0.0,
          explicitContribution: 0.0,
          folderContribution: 0.0,
          importedContribution: 0.0,
          implicitContribution: 0.0,
        );
    neutralOrdered.add(_tagViewOf(affinity));
  }

  return _InsightsCache(
    profile: profile,
    imported: imported,
    convertMode: convertMode,
    styleEpoch: styleEpoch,
    positive: positive,
    negative: negative,
    neutralOrdered: neutralOrdered,
    excluded: <_ExcludedView>[
      for (final tag in _uniqueTagSpellings(imported.excludedTags, tagKey))
        _excludedViewOf(tag, tagKey),
    ],
    positiveRankByKey: positiveRankByKey,
    orderedRankByKey: orderedRankByKey,
    maxPositiveScore: positive.isNotEmpty ? positive.first.affinity.score : 0.0,
  );
}

String _formatSignedStrength(double value) {
  final abs = value.abs();
  final digits = (abs > 0.0 && abs < 0.005) ? 3 : 2;
  final formatted = abs.toStringAsFixed(digits);
  if (value > 0.0) {
    return '+$formatted';
  }
  if (value < 0.0) {
    return '-$formatted';
  }
  return '0.00';
}

String _formatRelativeDisplayScore(
  double value, {
  required double referenceMaxAbs,
}) {
  final normalized = normalizeAffinityDisplayScore(
    value,
    referenceMaxAbs: referenceMaxAbs,
  );
  if (normalized == 0.0) {
    return '0';
  }
  final abs = normalized.abs();
  final formatted = abs < 1.0 ? abs.toStringAsFixed(1) : abs.round().toString();
  if (formatted == '0.0' || formatted == '0') {
    return '0';
  }
  return normalized > 0.0 ? '+$formatted' : '-$formatted';
}

/// Formats a concise source breakdown for a [TagAffinity] reusing the same
/// channel labels shown in [PreferenceInsightsScreen].
List<({String label, double value})> describeTagAffinitySources(
  TagAffinity affinity,
) {
  return _extractSourceContributions(affinity)
      .map((entry) => (label: entry.shortLabel, value: entry.value))
      .toList(growable: false);
}

List<_SourceContribution> _extractSourceContributions(TagAffinity affinity) {
  final list = <_SourceContribution>[];
  if (affinity.explicitContribution != 0.0) {
    list.add(
      _SourceContribution(
        shortLabel: '反馈',
        fullLabel: '喜欢/不喜欢反馈',
        value: affinity.explicitContribution,
      ),
    );
  }
  if (affinity.folderContribution != 0.0) {
    list.add(
      _SourceContribution(
        shortLabel: '收藏夹',
        fullLabel: '官网收藏夹',
        value: affinity.folderContribution,
      ),
    );
  }
  if (affinity.importedContribution != 0.0) {
    list.add(
      _SourceContribution(
        shortLabel: '优先/导入',
        fullLabel: '优先/导入标签',
        value: affinity.importedContribution,
      ),
    );
  }
  if (affinity.implicitContribution != 0.0) {
    list.add(
      _SourceContribution(
        shortLabel: '历史',
        fullLabel: '本地阅读历史',
        value: affinity.implicitContribution,
      ),
    );
  }
  return list;
}

bool _sameStringList(List<String> a, List<String> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

bool _sameImportedTagLists(RecommendImportedTags a, RecommendImportedTags b) {
  return _sameStringList(a.orderedTags, b.orderedTags) &&
      _sameStringList(a.excludedTags, b.excludedTags);
}

_TagEditOutcome _planPromoteTagToFront(
  RecommendImportedTags current,
  String rawTag, {
  required TagCanonicalizer tagKey,
}) {
  final normalized = normalizeRecommendTag(rawTag);
  if (normalized == null) {
    return const _TagEditOutcome.blocked('标签内容无效，无法置顶');
  }
  final key = tagKey(normalized);
  if (key.isEmpty) {
    return const _TagEditOutcome.blocked('标签内容无效，无法置顶');
  }
  final isExcluded = current.excludedTags.any((tag) => tagKey(tag) == key);
  if (isExcluded) {
    return const _TagEditOutcome.blocked('该标签当前已被排除，请先恢复后再置顶');
  }
  final existingIndex = current.orderedTags.indexWhere(
    (tag) => tagKey(tag) == key,
  );
  if (existingIndex == 0) {
    return _TagEditOutcome.blocked('「${ccConvert(normalized)}」已在优先列表首位');
  }
  if (existingIndex < 0 &&
      current.orderedTags.length >= maxRecommendOrderedTags) {
    return const _TagEditOutcome.blocked(
      '优先标签已达上限（$maxRecommendOrderedTags 个），为避免覆盖原有标签，请先移出部分优先标签',
    );
  }
  final nextOrdered = <String>[
    // Reordering an alias retains the already stored spelling.
    existingIndex >= 0 ? current.orderedTags[existingIndex] : normalized,
    for (final tag in current.orderedTags)
      if (tagKey(tag) != key) tag,
  ];
  return _TagEditOutcome.ready(
    nextOrdered: nextOrdered,
    nextExcluded: List<String>.of(current.excludedTags),
    message: '已置顶优先「${ccConvert(normalized)}」',
  );
}

_TagEditOutcome _planRemoveOrderedTag(
  RecommendImportedTags current,
  String rawTag, {
  required TagCanonicalizer tagKey,
}) {
  final normalized = normalizeRecommendTag(rawTag);
  if (normalized == null) {
    return const _TagEditOutcome.blocked('标签内容无效');
  }
  final key = tagKey(normalized);
  final exists = current.orderedTags.any((tag) => tagKey(tag) == key);
  if (!exists) {
    return _TagEditOutcome.blocked('「${ccConvert(normalized)}」不在优先列表中');
  }
  final nextOrdered = <String>[
    for (final tag in current.orderedTags)
      if (tagKey(tag) != key) tag,
  ];
  return _TagEditOutcome.ready(
    nextOrdered: nextOrdered,
    nextExcluded: List<String>.of(current.excludedTags),
    message: '已从优先列表移出「${ccConvert(normalized)}」',
  );
}

_TagEditOutcome _planExcludeTag(
  RecommendImportedTags current,
  String rawTag, {
  required TagCanonicalizer tagKey,
}) {
  final normalized = normalizeRecommendTag(rawTag);
  if (normalized == null) {
    return const _TagEditOutcome.blocked('标签内容无效，无法排除');
  }
  final plan = current.planExcludeTags(
    tags: <String>[normalized],
    canonicalizer: tagKey,
  );
  if (!plan.hasValidInput) {
    return const _TagEditOutcome.blocked('标签内容无效，无法排除');
  }
  if (plan.allAlreadyExcluded) {
    return _TagEditOutcome.blocked('「${ccConvert(normalized)}」已在排除列表中');
  }
  if (plan.isBlockedByCap) {
    return const _TagEditOutcome.blocked(
      '排除标签已达上限（$maxRecommendExcludedTags 个），为避免丢失原有记录，请先恢复部分已排除标签',
    );
  }
  return _TagEditOutcome.ready(
    nextOrdered: plan.tags.orderedTags,
    nextExcluded: plan.tags.excludedTags,
    message: '已排除标签「${ccConvert(normalized)}」',
  );
}

_TagEditOutcome _planRestoreExcludedTag(
  RecommendImportedTags current,
  String rawTag, {
  required TagCanonicalizer tagKey,
}) {
  final normalized = normalizeRecommendTag(rawTag);
  if (normalized == null) {
    return const _TagEditOutcome.blocked('标签内容无效');
  }
  final key = tagKey(normalized);
  final exists = current.excludedTags.any((tag) => tagKey(tag) == key);
  if (!exists) {
    return _TagEditOutcome.blocked('「${ccConvert(normalized)}」不在排除列表中');
  }
  final nextExcluded = <String>[
    for (final tag in current.excludedTags)
      if (tagKey(tag) != key) tag,
  ];
  return _TagEditOutcome.ready(
    nextOrdered: List<String>.of(current.orderedTags),
    nextExcluded: nextExcluded,
    message: '已恢复标签「${ccConvert(normalized)}」',
  );
}

/// Uncluttered opt-in local reading preference insights screen (`偏好分析`).
///
/// Reuses existing [TagRecommendController], [RecommendViewSnapshot],
/// [TagPreferenceProfile], stored feedback, and [TagRecommendController.applyImportedTags]
/// without introducing new persistence, network calls, or clipboard reads.
class PreferenceInsightsScreen extends StatelessWidget {
  final TagRecommendController controller;
  final DiscoveryStateStore? discoveryStateStore;
  final DiscoverFilterMetadataIndex? metadataIndexForTest;
  final String Function()? originProviderForTest;
  final HiddenWorkLocalInfoLoader? localWorkInfoLoaderForTest;

  const PreferenceInsightsScreen({
    super.key,
    required this.controller,
    this.discoveryStateStore,
    this.metadataIndexForTest,
    this.originProviderForTest,
    this.localWorkInfoLoaderForTest,
  });

  @override
  Widget build(BuildContext context) {
    return _PreferenceInsightsBody(
      key: ValueKey<TagRecommendController>(controller),
      controller: controller,
      discoveryStateStore: discoveryStateStore,
      metadataIndexForTest: metadataIndexForTest,
      originProviderForTest: originProviderForTest,
      localWorkInfoLoaderForTest: localWorkInfoLoaderForTest,
    );
  }
}

class _PreferenceInsightsBody extends StatefulWidget {
  final TagRecommendController controller;
  final DiscoveryStateStore? discoveryStateStore;
  final DiscoverFilterMetadataIndex? metadataIndexForTest;
  final String Function()? originProviderForTest;
  final HiddenWorkLocalInfoLoader? localWorkInfoLoaderForTest;

  const _PreferenceInsightsBody({
    super.key,
    required this.controller,
    this.discoveryStateStore,
    this.metadataIndexForTest,
    this.originProviderForTest,
    this.localWorkInfoLoaderForTest,
  });

  @override
  State<_PreferenceInsightsBody> createState() =>
      _PreferenceInsightsBodyState();
}

class _PreferenceInsightsBodyState extends State<_PreferenceInsightsBody>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  late final DiscoveryStateStore _discoveryStateStore;
  final TextEditingController _searchController = TextEditingController();
  final Set<String> _expandedTags = <String>{};

  DiscoveryPersistentState _discoveryState = DiscoveryPersistentState.empty;
  Map<int, HiddenWorkLocalInfo> _hiddenLocalInfoById =
      const <int, HiddenWorkLocalInfo>{};
  int _hiddenLocalInfoGen = 0;
  bool _hiddenMutating = false;
  int _activeTab = 0;
  String _searchQuery = '';
  bool _showNegativeTags = false;
  _FeedbackFilter _feedbackFilter = _FeedbackFilter.all;
  bool _loading = false;
  bool _mutating = false;
  Object? _loadError;
  int _operationEpoch = 0;
  int _loadEpoch = 0;
  int _observedStyleEpoch = 0;
  String _observedStyleId = 'default';
  bool _wasSwitchingStyle = false;
  _InsightsCache? _insightsCache;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(_onTabChanged);
    _discoveryStateStore = widget.discoveryStateStore ?? DiscoveryStateStore();
    _discoveryState = _discoveryStateStore.current;
    DiscoveryStateStore.changes.addListener(_onDiscoveryStateChanged);
    _observedStyleEpoch = widget.controller.styleEpoch;
    _observedStyleId = widget.controller.activeStyleId;
    _wasSwitchingStyle = widget.controller.isSwitchingStyle;
    widget.controller.addListener(_onControllerChanged);
    contentConvertEvent.addListener(_onContentConvertChanged);
    unawaited(_ensureLoaded(notifyBeforeAwait: false));
    unawaited(_loadHiddenWorks());
  }

  void _onDiscoveryStateChanged() {
    if (!mounted) {
      return;
    }
    unawaited(_loadHiddenWorks());
  }

  Future<void> _loadHiddenWorks() async {
    try {
      final loaded = await _discoveryStateStore.load();
      if (!mounted) {
        return;
      }
      setState(() {
        _discoveryState = loaded;
      });
      unawaited(_loadHiddenWorksLocalInfo(loaded.dismissedOrder));
    } catch (_) {
      // Corrupt or unreadable state degrades safely without blocking insights.
    }
  }

  Future<void> _loadHiddenWorksLocalInfo(List<int> dismissedOrder) async {
    final gen = ++_hiddenLocalInfoGen;
    if (dismissedOrder.isEmpty) {
      if (mounted && _hiddenLocalInfoById.isNotEmpty) {
        setState(() {
          _hiddenLocalInfoById = const <int, HiddenWorkLocalInfo>{};
        });
      }
      return;
    }
    final origin = widget.originProviderForTest?.call() ?? host_config.host;
    final normalizedOrigin = normalizeDiscoverOrigin(origin);
    final loader =
        widget.localWorkInfoLoaderForTest ?? _readHiddenWorkLocalInfoBatch;
    try {
      final loaded = await loader(normalizedOrigin, dismissedOrder);
      if (!mounted || gen != _hiddenLocalInfoGen) {
        return;
      }
      setState(() {
        _hiddenLocalInfoById = loaded;
      });
    } catch (_) {
      // Fail open to discoverFilterMetadata / numeric ID fallback.
    }
  }

  void _onContentConvertChanged() {
    if (mounted) {
      setState(() {
        _insightsCache = null;
      });
    }
  }

  void _resetTransientUiState() {
    _expandedTags.clear();
    _searchController.clear();
    _searchQuery = '';
    _showNegativeTags = false;
    _feedbackFilter = _FeedbackFilter.all;
    _activeTab = 0;
    if (_tabController.index != 0) {
      _tabController.index = 0;
    }
  }

  void _resetStyleScopedUiState() {
    _expandedTags.clear();
    _searchController.clear();
    _searchQuery = '';
    _showNegativeTags = false;
    _feedbackFilter = _FeedbackFilter.all;
  }

  @override
  void dispose() {
    DiscoveryStateStore.changes.removeListener(_onDiscoveryStateChanged);
    widget.controller.removeListener(_onControllerChanged);
    contentConvertEvent.removeListener(_onContentConvertChanged);
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (!mounted) {
      return;
    }
    if (_activeTab != _tabController.index) {
      setState(() {
        _activeTab = _tabController.index;
      });
    }
  }

  void _onControllerChanged() {
    if (!mounted) {
      return;
    }
    final controller = widget.controller;
    final styleEpoch = controller.styleEpoch;
    final styleId = controller.activeStyleId;
    final switching = controller.isSwitchingStyle;
    final styleChanged =
        _observedStyleEpoch != styleEpoch || _observedStyleId != styleId;
    final switchingFinished = _wasSwitchingStyle && !switching;
    _observedStyleEpoch = styleEpoch;
    _observedStyleId = styleId;
    _wasSwitchingStyle = switching;

    if (styleChanged) {
      _operationEpoch++;
      _loadEpoch++;
      _mutating = false;
      _loading = false;
      _loadError = null;
      _insightsCache = null;
      _resetStyleScopedUiState();
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger != null && messenger.mounted) {
        messenger
          ..clearSnackBars()
          ..removeCurrentSnackBar();
      }
    }
    if (!controller.isEnabled) {
      _operationEpoch++;
      _loadEpoch++;
      _mutating = false;
      _loading = false;
      _loadError = null;
      _insightsCache = null;
      _resetTransientUiState();
    }
    setState(() {});
    if ((styleChanged || switchingFinished) &&
        !switching &&
        controller.isEnabled &&
        (!controller.isOptInLoaded ||
            controller.snapshot.dataset == null ||
            controller.snapshot.ranking == null)) {
      unawaited(_ensureLoaded(notifyBeforeAwait: false));
    }
  }

  Future<void> _ensureLoaded({
    bool forceReloadLocal = false,
    bool notifyBeforeAwait = true,
  }) async {
    final controller = widget.controller;
    if (controller.isSwitchingStyle) {
      return;
    }
    final epoch = ++_loadEpoch;
    final styleEpoch = controller.styleEpoch;
    final snap = controller.snapshot;
    if (!forceReloadLocal &&
        controller.isOptInLoaded &&
        (!snap.isEnabled || (snap.dataset != null && snap.ranking != null))) {
      if (_loading) {
        if (notifyBeforeAwait && mounted) {
          setState(() {
            _loading = false;
            _loadError = null;
          });
        } else {
          _loading = false;
          _loadError = null;
        }
      }
      return;
    }
    if (notifyBeforeAwait && mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    } else {
      _loading = true;
      _loadError = null;
    }
    try {
      await controller.loadView(forceReloadLocal: forceReloadLocal);
      if (!mounted ||
          epoch != _loadEpoch ||
          styleEpoch != controller.styleEpoch ||
          !identical(widget.controller, controller)) {
        return;
      }
      setState(() {
        _loading = false;
        _loadError = null;
      });
    } catch (error) {
      if (!mounted ||
          epoch != _loadEpoch ||
          styleEpoch != controller.styleEpoch ||
          !identical(widget.controller, controller)) {
        return;
      }
      setState(() {
        _loading = false;
        _loadError = error;
      });
    }
  }

  bool _isCurrentStyle(TagRecommendController controller, int styleEpoch) =>
      mounted &&
      identical(widget.controller, controller) &&
      controller.styleEpoch == styleEpoch;

  Future<void> _runEpochGuardedMutation<T>({
    required Future<T> Function(TagRecommendController controller) mutate,
    required String Function(T result) successMessage,
    required String genericErrorMessage,
    required VoidCallback Function({
      required TagRecommendController controller,
      required int styleEpoch,
      required int token,
      required T result,
      required ScaffoldMessengerState? messenger,
    })
    buildOnUndo,
    bool checkSwitchingStyleAfterAwait = false,
  }) async {
    final controller = widget.controller;
    if (_mutating || !controller.isEnabled || controller.isSwitchingStyle) {
      return;
    }
    final styleEpoch = controller.styleEpoch;
    final token = ++_operationEpoch;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final accessibleNavigation =
        MediaQuery.maybeOf(context)?.accessibleNavigation ?? false;
    setState(() {
      _mutating = true;
    });
    try {
      final result = await mutate(controller);
      if (!_isCurrentStyle(controller, styleEpoch)) {
        return;
      }
      if (token != _operationEpoch ||
          !controller.isEnabled ||
          (checkSwitchingStyleAfterAwait && controller.isSwitchingStyle)) {
        return;
      }
      setState(() {
        _mutating = false;
      });
      _showUndoSnack(
        messenger: messenger,
        message: successMessage(result),
        accessibleNavigation: accessibleNavigation,
        onUndo: buildOnUndo(
          controller: controller,
          styleEpoch: styleEpoch,
          token: token,
          result: result,
          messenger: messenger,
        ),
      );
    } on RecommendStorageException catch (error) {
      if (!_isCurrentStyle(controller, styleEpoch) ||
          token != _operationEpoch) {
        return;
      }
      setState(() {
        _mutating = false;
      });
      if (!controller.isEnabled) {
        return;
      }
      _showSnackWithMessenger(
        messenger,
        error.userMessage,
        duration: const Duration(seconds: 4),
      );
    } catch (_) {
      if (!_isCurrentStyle(controller, styleEpoch) ||
          token != _operationEpoch) {
        return;
      }
      setState(() {
        _mutating = false;
      });
      if (!controller.isEnabled) {
        return;
      }
      _showSnackWithMessenger(
        messenger,
        genericErrorMessage,
        duration: const Duration(seconds: 3),
      );
    }
  }

  void _runEpochGuardedUndo({
    required int token,
    required int styleEpoch,
    required ScaffoldMessengerState? messenger,
    required Future<void> Function(TagRecommendController controller) undo,
    required String successMessage,
    required String genericErrorMessage,
    bool Function(
      TagRecommendController controller,
      ScaffoldMessengerState? messenger,
    )?
    canUndo,
  }) {
    final controller = widget.controller;
    if (!_isCurrentStyle(controller, styleEpoch) ||
        token != _operationEpoch ||
        !controller.isEnabled ||
        controller.isSwitchingStyle ||
        _mutating) {
      return;
    }
    if (canUndo != null && !canUndo(controller, messenger)) {
      return;
    }
    final undoToken = ++_operationEpoch;
    setState(() {
      _mutating = true;
    });
    unawaited(
      undo(controller)
          .then((_) {
            if (!_isCurrentStyle(controller, styleEpoch) ||
                undoToken != _operationEpoch) {
              return;
            }
            setState(() {
              _mutating = false;
            });
            if (!controller.isEnabled) {
              return;
            }
            _showSnackWithMessenger(messenger, successMessage);
          })
          .catchError((Object error) {
            if (!_isCurrentStyle(controller, styleEpoch) ||
                undoToken != _operationEpoch) {
              return;
            }
            setState(() {
              _mutating = false;
            });
            if (!controller.isEnabled) {
              return;
            }
            final msg = error is RecommendStorageException
                ? error.userMessage
                : genericErrorMessage;
            _showSnackWithMessenger(
              messenger,
              msg,
              duration: const Duration(seconds: 3),
            );
          }),
    );
  }

  Future<void> _applyTagEdit(
    _TagEditOutcome Function(
      RecommendImportedTags current,
      TagCanonicalizer tagKey,
    )
    planner,
  ) async {
    final controller = widget.controller;
    if (_mutating || !controller.isEnabled || controller.isSwitchingStyle) {
      return;
    }
    final snap = controller.snapshot;
    final previous = snap.stored.importedTags;
    final outcome = planner(
      previous,
      snap.ranking?.profile.tagKey ?? defaultCanonicalizeTag,
    );
    if (!outcome.canApply) {
      _showSnack(outcome.message, duration: const Duration(seconds: 3));
      return;
    }
    await _runEpochGuardedMutation<void>(
      mutate: (ctrl) => ctrl.applyImportedTags(
        orderedTags: outcome.nextOrdered,
        excludedTags: outcome.nextExcluded,
      ),
      successMessage: (_) => outcome.message,
      genericErrorMessage: '更新标签偏好失败，请重试',
      buildOnUndo:
          ({
            required controller,
            required styleEpoch,
            required token,
            required result,
            required messenger,
          }) {
            final applied = controller.storedState.importedTags;
            return () => _undoTagEdit(
              token: token,
              styleEpoch: styleEpoch,
              previous: previous,
              expectedCurrent: applied,
              messenger: messenger,
            );
          },
    );
  }

  void _undoTagEdit({
    required int token,
    required int styleEpoch,
    required RecommendImportedTags previous,
    required RecommendImportedTags expectedCurrent,
    required ScaffoldMessengerState? messenger,
  }) {
    _runEpochGuardedUndo(
      token: token,
      styleEpoch: styleEpoch,
      messenger: messenger,
      canUndo: (controller, activeMessenger) {
        if (!_sameImportedTagLists(
          controller.storedState.importedTags,
          expectedCurrent,
        )) {
          _showSnackWithMessenger(
            activeMessenger,
            '标签列表已变更，未覆盖当前内容',
            duration: const Duration(seconds: 3),
          );
          return false;
        }
        return true;
      },
      undo: (controller) => controller.applyImportedTags(
        orderedTags: previous.orderedTags,
        excludedTags: previous.excludedTags,
      ),
      successMessage: '已撤销',
      genericErrorMessage: '撤销失败，请重试',
    );
  }

  Future<void> _retractFeedback(RecommendFeedbackEntry entry) async {
    await _runEpochGuardedMutation<RecommendFeedbackMutationResult>(
      mutate: (controller) => controller.setFeedback(
        workId: entry.workId,
        vote: TagFeedbackVote.neutral,
        tags: entry.tags,
      ),
      checkSwitchingStyleAfterAwait: true,
      successMessage: (_) => '已撤回反馈',
      genericErrorMessage: '撤回反馈失败，请重试',
      buildOnUndo:
          ({
            required controller,
            required styleEpoch,
            required token,
            required result,
            required messenger,
          }) =>
              () => _runEpochGuardedUndo(
                token: token,
                styleEpoch: styleEpoch,
                messenger: messenger,
                undo: (ctrl) => ctrl.undoFeedbackMutation(result),
                successMessage: '已恢复反馈',
                genericErrorMessage: '恢复反馈失败，请重试',
              ),
    );
  }

  void _showSnack(
    String message, {
    Duration duration = const Duration(seconds: 2),
  }) {
    _showSnackWithMessenger(
      ScaffoldMessenger.maybeOf(context),
      message,
      duration: duration,
    );
  }

  void _showSnackWithMessenger(
    ScaffoldMessengerState? messenger,
    String message, {
    Duration duration = const Duration(seconds: 2),
  }) {
    if (messenger == null || !messenger.mounted) {
      return;
    }
    messenger
      ..clearSnackBars()
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: duration, persist: false),
      );
  }

  void _showUndoSnack({
    required ScaffoldMessengerState? messenger,
    required String message,
    required bool accessibleNavigation,
    required VoidCallback onUndo,
  }) {
    if (messenger == null || !messenger.mounted) {
      return;
    }
    messenger
      ..clearSnackBars()
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 4),
          persist: accessibleNavigation,
          showCloseIcon: accessibleNavigation,
          action: SnackBarAction(label: '撤销', onPressed: onUndo),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final snap = controller.snapshot;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final validFeedbackCount = snap.stored.feedback.values
        .where((entry) => entry.isValid)
        .length;

    final textScaler = MediaQuery.textScalerOf(context);
    final textScale = textScaler.scale(1.0);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isNarrowWidth = screenWidth < 360;
    final stackTitle = textScale >= 1.5 || (isNarrowWidth && textScale >= 1.3);
    final titleFontPx = textScaler.scale(
      theme.textTheme.titleLarge?.fontSize ?? 22.0,
    );
    final badgeFontPx = textScaler.scale(
      theme.textTheme.labelSmall?.fontSize ?? 11.0,
    );
    final toolbarHeight = stackTitle
        ? math.max(
            kToolbarHeight,
            (titleFontPx * 1.45 + badgeFontPx * 1.45 + 24.0).ceilToDouble(),
          )
        : math.max(kToolbarHeight, (titleFontPx * 1.3 + 16.0).ceilToDouble());
    const tabLabelStyle = TextStyle(fontSize: 14, fontWeight: FontWeight.w600);
    const tabUnselectedLabelStyle = TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w400,
    );
    final feedbackTabLabel = validFeedbackCount > 0
        ? '反馈记录（$validFeedbackCount）'
        : '反馈记录';
    final hiddenCount = _discoveryState.dismissedOrder.length;
    final hiddenTabLabel = hiddenCount > 0 ? '已隐藏（$hiddenCount）' : '已隐藏';
    final tabHeight = _measureTabHeight(
      context,
      labels: <String>['标签偏好', feedbackTabLabel, hiddenTabLabel],
      labelStyle: DefaultTextStyle.of(
        context,
      ).style.merge(theme.textTheme.titleSmall).merge(tabLabelStyle),
      maxWidth: math.max(
        1.0,
        (screenWidth - MediaQuery.paddingOf(context).horizontal) / 3 - 20.0,
      ),
    );
    const titleText = Text(
      '偏好分析',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final styleBadge = _StyleNameBadge(
      key: preferenceInsightsStyleBadgeKey,
      name: controller.activeStyleName,
    );

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: toolbarHeight,
        title: stackTitle
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [titleText, const SizedBox(height: 4), styleBadge],
              )
            : Row(
                children: [
                  const Flexible(child: titleText),
                  const SizedBox(width: 8),
                  Flexible(child: styleBadge),
                ],
              ),
        backgroundColor: cs.surface,
        foregroundColor: cs.onSurface,
        surfaceTintColor: Colors.transparent,
        bottom: TabBar(
          key: preferenceInsightsTabBarKey,
          controller: _tabController,
          labelColor: cs.onSurface,
          unselectedLabelColor: cs.onSurfaceVariant,
          labelPadding: const EdgeInsets.symmetric(horizontal: 12),
          labelStyle: tabLabelStyle,
          unselectedLabelStyle: tabUnselectedLabelStyle,
          indicatorColor: cs.onSurface,
          onTap: (index) {
            if (_activeTab != index) {
              setState(() {
                _activeTab = index;
              });
            }
          },
          tabs: [
            Tab(
              key: preferenceInsightsTagsTabKey,
              height: tabHeight,
              child: const Text(
                '标签偏好',
                softWrap: true,
                textAlign: TextAlign.center,
              ),
            ),
            Tab(
              key: preferenceInsightsFeedbackTabKey,
              height: tabHeight,
              child: Text(
                feedbackTabLabel,
                softWrap: true,
                textAlign: TextAlign.center,
              ),
            ),
            Tab(
              key: preferenceInsightsHiddenTabKey,
              height: tabHeight,
              child: Text(
                hiddenTabLabel,
                softWrap: true,
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
      body: SafeArea(child: _buildBody(context, snap)),
    );
  }

  double _measureTabHeight(
    BuildContext context, {
    required List<String> labels,
    required TextStyle labelStyle,
    required double maxWidth,
  }) {
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    var maxHeight = 0.0;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: labelStyle),
        textDirection: textDirection,
        textScaler: textScaler,
        textAlign: TextAlign.center,
        locale: locale,
      )..layout(maxWidth: maxWidth);
      if (painter.height > maxHeight) {
        maxHeight = painter.height;
      }
      painter.dispose();
    }
    return math.max(48.0, (maxHeight + 16.0).ceilToDouble());
  }

  Widget _buildBody(BuildContext context, RecommendViewSnapshot snap) {
    final colorScheme = Theme.of(context).colorScheme;

    if (widget.controller.isSwitchingStyle) {
      return const Center(
        child: CircularProgressIndicator(semanticsLabel: '正在切换偏好风格'),
      );
    }

    if (_loading && snap.dataset == null && snap.ranking == null) {
      return const Center(
        child: CircularProgressIndicator(semanticsLabel: '正在加载偏好分析'),
      );
    }

    if (_loadError != null && !snap.isEnabled) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, color: colorScheme.error, size: 36),
              const SizedBox(height: 8),
              const Text('加载偏好分析失败'),
              const SizedBox(height: 12),
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  tapTargetSize: MaterialTapTargetSize.padded,
                ),
                onPressed: () => unawaited(_ensureLoaded()),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }

    if (_activeTab == 2) {
      return _buildHiddenWorksTab(context, snap);
    }

    if (!snap.isEnabled) {
      return _buildOptInOffView(context, snap);
    }

    if (_loadError != null && snap.dataset == null && snap.ranking == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, color: colorScheme.error, size: 36),
              const SizedBox(height: 8),
              const Text('读取本地偏好数据失败'),
              const SizedBox(height: 12),
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  tapTargetSize: MaterialTapTargetSize.padded,
                ),
                onPressed: () =>
                    unawaited(_ensureLoaded(forceReloadLocal: true)),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }

    if (_activeTab == 1) {
      return _buildFeedbackTab(context, snap);
    }
    if (_activeTab == 2) {
      return _buildHiddenWorksTab(context, snap);
    }
    return _buildTagsTab(context, snap);
  }

  ({String? title, String cover}) _resolveHiddenWorkLocalInfo(int workId) {
    final origin = widget.originProviderForTest?.call() ?? host_config.host;
    final normalizedOrigin = normalizeDiscoverOrigin(origin);
    final index = widget.metadataIndexForTest ?? discoverFilterMetadata;
    final metaTitle = index.forOriginAndId(normalizedOrigin, workId)?.title;
    final localInfo = _hiddenLocalInfoById[workId];
    final cover = localInfo?.cover ?? '';
    if (metaTitle != null && metaTitle.trim().isNotEmpty) {
      return (title: metaTitle.trim(), cover: cover);
    }
    final dbTitle = localInfo?.title;
    if (dbTitle != null && dbTitle.trim().isNotEmpty) {
      return (title: dbTitle.trim(), cover: cover);
    }
    return (title: null, cover: cover);
  }

  void _openHiddenWorkPreview(
    int workId, {
    required String? title,
    required String cover,
  }) {
    if (!mounted || workId <= 0) {
      return;
    }
    final comic = ComicSimple(
      id: workId,
      cover: cover,
      title: (title != null && title.isNotEmpty) ? title : '作品 #$workId',
      favouriteId: 0,
    );
    unawaited(
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => ComicInfoScreen(comic))),
    );
  }

  Future<void> _restoreHiddenWork(int workId) async {
    if (_hiddenMutating || workId <= 0) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() {
      _hiddenMutating = true;
    });
    try {
      final next = await _discoveryStateStore.undismiss(<int>[workId]);
      if (!mounted) {
        return;
      }
      setState(() {
        _discoveryState = next;
        _hiddenMutating = false;
      });
      _showSnackWithMessenger(messenger, '已恢复作品 #$workId');
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _hiddenMutating = false;
      });
      _showSnackWithMessenger(messenger, '恢复失败，请稍后重试');
    }
  }

  Future<void> _confirmAndRestoreAllHiddenWorks() async {
    if (_hiddenMutating || _discoveryState.dismissedOrder.isEmpty) {
      return;
    }
    final count = _discoveryState.dismissedOrder.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('恢复全部已隐藏作品？'),
        content: Text('将清除本地已隐藏的 $count 部作品记录，它们会重新在首页、更新、排行、搜索和发现中显示。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('全部恢复'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() {
      _hiddenMutating = true;
    });
    try {
      final next = await _discoveryStateStore.clearDismissed();
      if (!mounted) {
        return;
      }
      setState(() {
        _discoveryState = next;
        _hiddenMutating = false;
      });
      _showSnackWithMessenger(messenger, '已恢复全部隐藏作品');
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _hiddenMutating = false;
      });
      _showSnackWithMessenger(messenger, '全部恢复失败，请稍后重试');
    }
  }

  Widget _buildHiddenWorksTab(
    BuildContext context,
    RecommendViewSnapshot snap,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.72);
    final dismissedReversed = _discoveryState.dismissedOrder.reversed.toList(
      growable: false,
    );

    if (dismissedReversed.isEmpty) {
      return ListView(
        key: preferenceInsightsHiddenEmptyKey,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          if (_discoveryStateStore.hasCorruption)
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              color: cs.error.withValues(alpha: 0.09),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  '检测到本地隐藏记录数据格式异常，已保留原始数据且未覆盖。',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                '暂无已隐藏作品。在首页、分类、排行、搜索或个性发现中隐藏作品后，'
                '作品编号会保存在本地列表，可随时在此恢复显示（不发起网络请求）。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: muted,
                  height: 1.45,
                ),
              ),
            ),
          ),
        ],
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '已隐藏 ${dismissedReversed.length} 部作品（按最近隐藏排序）',
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
              ),
              TextButton.icon(
                key: preferenceInsightsHiddenRestoreAllButtonKey,
                onPressed: _hiddenMutating
                    ? null
                    : () => unawaited(_confirmAndRestoreAllHiddenWorks()),
                icon: const Icon(Icons.restore, size: 18),
                label: const Text('全部恢复'),
              ),
            ],
          ),
        ),
        if (_discoveryStateStore.hasCorruption)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
            child: Card(
              margin: EdgeInsets.zero,
              color: cs.error.withValues(alpha: 0.09),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Text(
                  '检测到本地隐藏记录数据格式异常，已保留原始数据且未覆盖。',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ),
          ),
        Expanded(
          child: ListView.builder(
            key: preferenceInsightsHiddenListKey,
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
            itemCount: dismissedReversed.length,
            itemBuilder: (context, index) {
              final workId = dismissedReversed[index];
              final resolved = _resolveHiddenWorkLocalInfo(workId);
              final resolvedTitle = resolved.title;
              return Card(
                clipBehavior: Clip.antiAlias,
                margin: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        key: preferenceInsightsHiddenItemKey(workId),
                        onTap: () => _openHiddenWorkPreview(
                          workId,
                          title: resolvedTitle,
                          cover: resolved.cover,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (resolvedTitle != null)
                                CcText(
                                  resolvedTitle,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w500,
                                  ),
                                )
                              else
                                Text(
                                  '作品 #$workId',
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              if (resolvedTitle != null) ...[
                                const SizedBox(height: 2),
                                Text(
                                  'ID: $workId',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: muted,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: OutlinedButton(
                        key: preferenceInsightsHiddenRestoreButtonKey(workId),
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                        ),
                        onPressed: _hiddenMutating
                            ? null
                            : () => unawaited(_restoreHiddenWork(workId)),
                        child: const Text('恢复'),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildOptInOffView(BuildContext context, RecommendViewSnapshot snap) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.72);

    return ListView(
      key: preferenceInsightsOptInOffKey,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        if (snap.storageIssue != null)
          Card(
            margin: const EdgeInsets.only(bottom: 10),
            color: cs.error.withValues(alpha: 0.09),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                snap.storageIssue!.userMessage,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '本地阅读偏好未开启',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '开启本地阅读偏好后，这里会展示你偏好的标签和喜欢、不喜欢的记录，点标签可查看原因或调整。'
                  '当前未读取本地历史、下载或书架标签，也不会自动联网或读取剪贴板。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: muted,
                    height: 1.45,
                  ),
                ),
                if (Navigator.of(context).canPop()) ...[
                  const SizedBox(height: 12),
                  OutlinedButton(
                    style: _actionOutlinedStyle(),
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: const Text('返回'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTagsTab(BuildContext context, RecommendViewSnapshot snap) {
    final dataset = snap.dataset ?? RecommendLocalDataset.empty;
    final profile = snap.ranking?.profile;
    final imported = snap.stored.importedTags;
    final convertMode = currentContentConvertMode;
    final styleEpoch = widget.controller.styleEpoch;

    final existingCache = _insightsCache;
    final _InsightsCache cache;
    if (existingCache != null &&
        existingCache.isCurrent(profile, imported, convertMode, styleEpoch)) {
      cache = existingCache;
    } else {
      cache = _buildInsightsCache(
        profile: profile,
        imported: imported,
        convertMode: convertMode,
        styleEpoch: styleEpoch,
      );
      _insightsCache = cache;
    }
    final orderedCount = cache.orderedRankByKey.length;

    final displayQuery = _searchQuery.trim();
    final query =
        profile?.tagKey(displayQuery) ?? defaultCanonicalizeTag(displayQuery);
    final isSearching = query.isNotEmpty;
    final filteredPositive = isSearching
        ? cache.positive
              .where((view) => view.haystack.contains(query))
              .toList(growable: false)
        : cache.positive;
    final filteredNegative = isSearching
        ? cache.negative
              .where((view) => view.haystack.contains(query))
              .toList(growable: false)
        : cache.negative;
    final filteredNeutral = isSearching
        ? cache.neutralOrdered
              .where((view) => view.haystack.contains(query))
              .toList(growable: false)
        : cache.neutralOrdered;
    final filteredExcluded = isSearching
        ? cache.excluded
              .where((view) => view.haystack.contains(query))
              .toList(growable: false)
        : cache.excluded;

    final rows = <_InsightListItem>[];
    if (snap.storageIssue != null) {
      rows.add(_InsightListItem.storageIssue(snap.storageIssue!.userMessage));
    }
    rows.add(
      _InsightListItem.summary(
        positiveCount: cache.positive.length,
        taggedWorkCount: dataset.taggedWorks.length,
        orderedCount: orderedCount,
        excludedCount: cache.excluded.length,
        untaggedLocalCount: dataset.untaggedLocalCount,
        untaggedHistoryCount: dataset.untaggedHistoryCount,
        hasFolderSnapshot: snap.stored.folderSnapshot != null,
        folderMissingTagCount: snap.totalFolderMissingTagCount,
      ),
    );

    if (isSearching &&
        filteredPositive.isEmpty &&
        filteredNeutral.isEmpty &&
        filteredNegative.isEmpty &&
        filteredExcluded.isEmpty) {
      rows.add(_InsightListItem.searchEmpty(displayQuery));
    } else {
      if (!isSearching && cache.positive.isEmpty && filteredNeutral.isEmpty) {
        rows.add(
          _InsightListItem.emptyPositive(
            untaggedLocalCount: dataset.untaggedLocalCount,
            taggedWorkCount: dataset.taggedWorks.length,
            excludedTagCount: cache.excluded.length,
            excludedWorkCount: snap.ranking?.excludedCount ?? 0,
          ),
        );
      } else if (filteredPositive.isNotEmpty) {
        rows.add(
          _InsightListItem.sectionHeader(
            title: isSearching
                ? '偏好标签（匹配 ${filteredPositive.length}/${cache.positive.length}）'
                : '偏好标签（${cache.positive.length}）',
          ),
        );
        for (final view in filteredPositive) {
          final affinity = view.affinity;
          rows.add(
            _InsightListItem.positiveTag(
              affinity: affinity,
              display: view.display,
              rank: cache.positiveRankByKey[affinity.canonicalTag] ?? 1,
              relativeRatio: cache.maxPositiveScore > 0.0
                  ? (affinity.score / cache.maxPositiveScore).clamp(0.0, 1.0)
                  : 0.0,
              orderedRank: cache.orderedRankByKey[affinity.canonicalTag],
            ),
          );
        }
      }

      if (filteredNeutral.isNotEmpty) {
        rows.add(
          _InsightListItem.sectionHeader(
            key: preferenceInsightsNeutralSectionKey,
            title: isSearching
                ? '暂无明显偏好的优先标签（匹配 ${filteredNeutral.length}/${cache.neutralOrdered.length}）'
                : '暂无明显偏好的优先标签（${cache.neutralOrdered.length}）',
          ),
        );
        for (final view in filteredNeutral) {
          rows.add(
            _InsightListItem.negativeTag(
              affinity: view.affinity,
              display: view.display,
              orderedRank: cache.orderedRankByKey[view.affinity.canonicalTag],
            ),
          );
        }
      }

      if (filteredNegative.isNotEmpty) {
        final expanded = isSearching || _showNegativeTags;
        rows.add(
          _InsightListItem.negativeToggle(
            count: filteredNegative.length,
            expanded: expanded,
          ),
        );
        if (expanded) {
          for (final view in filteredNegative) {
            rows.add(
              _InsightListItem.negativeTag(
                affinity: view.affinity,
                display: view.display,
                orderedRank: cache.orderedRankByKey[view.affinity.canonicalTag],
              ),
            );
          }
        }
      }

      if (filteredExcluded.isNotEmpty) {
        rows.add(
          _InsightListItem.sectionHeader(
            key: preferenceInsightsExcludedSectionKey,
            title:
                '已排除标签（${filteredExcluded.length}/$maxRecommendExcludedTags）',
          ),
        );
        for (final view in filteredExcluded) {
          rows.add(_InsightListItem.excludedTag(view.tag, view.display));
        }
      }
    }

    final showSearchBar =
        cache.positive.isNotEmpty ||
        cache.negative.isNotEmpty ||
        cache.neutralOrdered.isNotEmpty ||
        cache.excluded.isNotEmpty ||
        isSearching;

    return Column(
      children: [
        if (showSearchBar)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
            child: TextField(
              key: preferenceInsightsSearchFieldKey,
              controller: _searchController,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: '搜索标签',
                prefixIcon: const Icon(Icons.search, size: 20),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 48,
                  minHeight: 48,
                ),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        key: preferenceInsightsSearchClearKey,
                        tooltip: '清除搜索',
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () {
                          _searchController.clear();
                          setState(() {
                            _searchQuery = '';
                          });
                        },
                      )
                    : null,
                suffixIconConstraints: const BoxConstraints(
                  minWidth: 48,
                  minHeight: 48,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
              ),
              onChanged: (value) {
                setState(() {
                  _searchQuery = value;
                });
              },
            ),
          ),
        Expanded(
          child: ListView.builder(
            key: preferenceInsightsTagsListKey,
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
            itemCount: rows.length,
            itemBuilder: (context, index) => _buildInsightRow(
              context,
              rows[index],
              orderedCount: orderedCount,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildInsightRow(
    BuildContext context,
    _InsightListItem item, {
    required int orderedCount,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.72);

    switch (item.kind) {
      case _InsightRowKind.storageIssue:
        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          color: cs.error.withValues(alpha: 0.09),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Text(item.text ?? '', style: theme.textTheme.bodySmall),
          ),
        );
      case _InsightRowKind.summary:
        return _InsightSummaryCard(item: item);
      case _InsightRowKind.searchEmpty:
        return Card(
          key: preferenceInsightsSearchEmptyKey,
          margin: const EdgeInsets.only(bottom: 10),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '未找到包含「${item.text ?? ''}」的标签',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  style: _actionOutlinedStyle(),
                  onPressed: () {
                    _searchController.clear();
                    setState(() {
                      _searchQuery = '';
                    });
                  },
                  child: const Text('清除搜索'),
                ),
              ],
            ),
          ),
        );
      case _InsightRowKind.emptyPositive:
        final String reason;
        if (item.excludedTagCount > 0 && item.excludedWorkCount > 0) {
          reason =
              '目前没有偏好的标签，已有 ${item.excludedWorkCount} 本作品因包含已排除标签而隐藏，可在下方恢复这些标签。';
        } else if (item.taggedWorkCount == 0 && item.untaggedLocalCount > 0) {
          reason =
              '本机记录目前均缺少标签（已跳过 ${item.untaggedLocalCount} 条，不会算作不喜欢）。可在「我的清单」→「标签整理」为作品补充标签，或导入优先标签后查看分析。';
        } else {
          reason = '还没有偏好的标签。你可以给带标签的作品标记喜欢，或导入优先标签。';
        }
        return Card(
          key: preferenceInsightsEmptyTagsKey,
          margin: const EdgeInsets.only(bottom: 10),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  reason,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: muted,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  key: preferenceInsightsOpenPreferencesButtonKey,
                  style: _actionOutlinedStyle(),
                  onPressed: () {
                    unawaited(
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              RecommendScreen(controller: widget.controller),
                        ),
                      ),
                    );
                  },
                  icon: const Icon(Icons.tune, size: 18),
                  label: const Text('前往阅读偏好'),
                ),
              ],
            ),
          ),
        );
      case _InsightRowKind.sectionHeader:
        return Padding(
          key: item.rowKey,
          padding: const EdgeInsets.fromLTRB(2, 8, 2, 6),
          child: Text(
            item.text ?? '',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        );
      case _InsightRowKind.positiveTag:
        return _buildTagAffinityRow(
          item,
          orderedCount: orderedCount,
          rank: item.rank,
          relativeRatio: item.relativeRatio,
          allowPromote: true,
        );
      case _InsightRowKind.negativeToggle:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: InkWell(
            key: preferenceInsightsNegativeSectionKey,
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              setState(() {
                _showNegativeTags = !_showNegativeTags;
              });
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '较少偏好的标签（${item.count}）',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Icon(
                      item.expanded ? Icons.expand_less : Icons.expand_more,
                      size: 20,
                      color: muted,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      case _InsightRowKind.negativeTag:
        return _buildTagAffinityRow(item, orderedCount: orderedCount);
      case _InsightRowKind.excludedTag:
        final tag = item.text ?? '';
        return _ExcludedTagRow(
          canonicalTag:
              widget.controller.snapshot.ranking?.profile.tagKey(tag) ??
              defaultCanonicalizeTag(tag),
          display: item.display ?? ccConvert(tag),
          busy: _mutating || widget.controller.isSwitchingStyle,
          onRestore: () => unawaited(
            _applyTagEdit(
              (current, tagKey) =>
                  _planRestoreExcludedTag(current, tag, tagKey: tagKey),
            ),
          ),
        );
    }
  }

  Widget _buildTagAffinityRow(
    _InsightListItem item, {
    required int orderedCount,
    int? rank,
    double relativeRatio = 0.0,
    bool allowPromote = false,
  }) {
    final affinity = item.affinity!;
    final expanded = _expandedTags.contains(affinity.canonicalTag);
    final referenceMaxAbs =
        widget.controller.snapshot.ranking?.profile.maxAbsAffinity ?? 0.0;
    return _TagAffinityCard(
      affinity: affinity,
      displayTag: item.display ?? affinity.displayTag,
      rank: rank,
      relativeRatio: relativeRatio,
      referenceMaxAbs: referenceMaxAbs,
      orderedRank: item.orderedRank,
      orderedTotal: orderedCount,
      expanded: expanded,
      busy: _mutating || widget.controller.isSwitchingStyle,
      onToggleExpand: () {
        setState(() {
          if (!_expandedTags.remove(affinity.canonicalTag)) {
            _expandedTags.add(affinity.canonicalTag);
          }
        });
      },
      onPromote: allowPromote
          ? () => unawaited(
              _applyTagEdit(
                (current, tagKey) => _planPromoteTagToFront(
                  current,
                  affinity.displayTag,
                  tagKey: tagKey,
                ),
              ),
            )
          : null,
      onRemoveOrdered: item.orderedRank == null
          ? null
          : () => unawaited(
              _applyTagEdit(
                (current, tagKey) => _planRemoveOrderedTag(
                  current,
                  affinity.displayTag,
                  tagKey: tagKey,
                ),
              ),
            ),
      onExclude: () => unawaited(
        _applyTagEdit(
          (current, tagKey) =>
              _planExcludeTag(current, affinity.displayTag, tagKey: tagKey),
        ),
      ),
    );
  }

  Widget _buildFeedbackTab(BuildContext context, RecommendViewSnapshot snap) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    final validEntries = snap.stored.feedback.values
        .where((entry) => entry.isValid)
        .toList(growable: false);

    int compareEntries(RecommendFeedbackEntry a, RecommendFeedbackEntry b) {
      final byTime = b.updatedAtMs.compareTo(a.updatedAtMs);
      if (byTime != 0) {
        return byTime;
      }
      return b.workId.compareTo(a.workId);
    }

    final liked =
        validEntries
            .where((entry) => entry.vote == TagFeedbackVote.like)
            .toList()
          ..sort(compareEntries);
    final disliked =
        validEntries
            .where((entry) => entry.vote == TagFeedbackVote.dislike)
            .toList()
          ..sort(compareEntries);

    if (liked.isEmpty && disliked.isEmpty) {
      return ListView(
        key: preferenceInsightsFeedbackEmptyKey,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                '暂无喜欢或不喜欢反馈记录。在推荐列表或带标签作品详情页点击喜欢或不喜欢后，'
                '记录会显示在这里，并支持随时撤回。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: muted,
                  height: 1.45,
                ),
              ),
            ),
          ),
        ],
      );
    }

    final rows = <_FeedbackListItem>[];
    if (_feedbackFilter == _FeedbackFilter.all) {
      if (liked.isNotEmpty) {
        rows.add(_FeedbackListItem.header('喜欢的作品（${liked.length}）'));
        for (final entry in liked) {
          rows.add(_FeedbackListItem.entry(entry));
        }
      }
      if (disliked.isNotEmpty) {
        rows.add(_FeedbackListItem.header('不喜欢的作品（${disliked.length}）'));
        for (final entry in disliked) {
          rows.add(_FeedbackListItem.entry(entry));
        }
      }
    } else if (_feedbackFilter == _FeedbackFilter.like) {
      if (liked.isEmpty) {
        rows.add(const _FeedbackListItem.emptyFilter('暂无喜欢反馈记录'));
      } else {
        for (final entry in liked) {
          rows.add(_FeedbackListItem.entry(entry));
        }
      }
    } else {
      if (disliked.isEmpty) {
        rows.add(const _FeedbackListItem.emptyFilter('暂无不喜欢反馈记录'));
      } else {
        for (final entry in disliked) {
          rows.add(_FeedbackListItem.entry(entry));
        }
      }
    }

    final dataset = snap.dataset;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ChoiceChip(
                  key: preferenceInsightsFeedbackFilterAllKey,
                  visualDensity: VisualDensity.standard,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                  label: Text('全部（${liked.length + disliked.length}）'),
                  selected: _feedbackFilter == _FeedbackFilter.all,
                  onSelected: (_) {
                    setState(() {
                      _feedbackFilter = _FeedbackFilter.all;
                    });
                  },
                ),
                ChoiceChip(
                  key: preferenceInsightsFeedbackFilterLikeKey,
                  visualDensity: VisualDensity.standard,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                  label: Text('喜欢（${liked.length}）'),
                  selected: _feedbackFilter == _FeedbackFilter.like,
                  onSelected: (_) {
                    setState(() {
                      _feedbackFilter = _FeedbackFilter.like;
                    });
                  },
                ),
                ChoiceChip(
                  key: preferenceInsightsFeedbackFilterDislikeKey,
                  visualDensity: VisualDensity.standard,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                  label: Text('不喜欢（${disliked.length}）'),
                  selected: _feedbackFilter == _FeedbackFilter.dislike,
                  onSelected: (_) {
                    setState(() {
                      _feedbackFilter = _FeedbackFilter.dislike;
                    });
                  },
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            key: preferenceInsightsFeedbackListKey,
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 24),
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final row = rows[index];
              if (row.isHeader) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(2, 8, 2, 6),
                  child: Text(
                    row.label!,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                );
              }
              if (row.isEmptyFilter) {
                return Card(
                  margin: const EdgeInsets.only(top: 6),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Text(
                      row.label!,
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  ),
                );
              }
              final entry = row.entry!;
              final localWork = dataset?.taggedById[entry.workId];
              return _FeedbackRecordCard(
                entry: entry,
                localWork: localWork,
                tagKey: snap.ranking?.profile.tagKey ?? defaultCanonicalizeTag,
                busy: _mutating || widget.controller.isSwitchingStyle,
                onRetract: () => unawaited(_retractFeedback(entry)),
              );
            },
          ),
        ),
      ],
    );
  }
}

enum _InsightRowKind {
  storageIssue,
  summary,
  searchEmpty,
  emptyPositive,
  sectionHeader,
  positiveTag,
  negativeToggle,
  negativeTag,
  excludedTag,
}

class _InsightListItem {
  final _InsightRowKind kind;
  final Key? rowKey;
  final String? text;
  final String? display;
  final TagAffinity? affinity;
  final int rank;
  final double relativeRatio;
  final int? orderedRank;
  final int count;
  final bool expanded;
  final int positiveCount;
  final int taggedWorkCount;
  final int orderedCount;
  final int excludedCount;
  final int untaggedLocalCount;
  final int untaggedHistoryCount;
  final bool hasFolderSnapshot;
  final int folderMissingTagCount;
  final int excludedTagCount;
  final int excludedWorkCount;

  const _InsightListItem._({
    required this.kind,
    this.rowKey,
    this.text,
    this.display,
    this.affinity,
    this.rank = 0,
    this.relativeRatio = 0.0,
    this.orderedRank,
    this.count = 0,
    this.expanded = false,
    this.positiveCount = 0,
    this.taggedWorkCount = 0,
    this.orderedCount = 0,
    this.excludedCount = 0,
    this.untaggedLocalCount = 0,
    this.untaggedHistoryCount = 0,
    this.hasFolderSnapshot = false,
    this.folderMissingTagCount = 0,
    this.excludedTagCount = 0,
    this.excludedWorkCount = 0,
  });

  factory _InsightListItem.storageIssue(String message) =>
      _InsightListItem._(kind: _InsightRowKind.storageIssue, text: message);

  factory _InsightListItem.summary({
    required int positiveCount,
    required int taggedWorkCount,
    required int orderedCount,
    required int excludedCount,
    required int untaggedLocalCount,
    required int untaggedHistoryCount,
    required bool hasFolderSnapshot,
    required int folderMissingTagCount,
  }) => _InsightListItem._(
    kind: _InsightRowKind.summary,
    positiveCount: positiveCount,
    taggedWorkCount: taggedWorkCount,
    orderedCount: orderedCount,
    excludedCount: excludedCount,
    untaggedLocalCount: untaggedLocalCount,
    untaggedHistoryCount: untaggedHistoryCount,
    hasFolderSnapshot: hasFolderSnapshot,
    folderMissingTagCount: folderMissingTagCount,
  );

  factory _InsightListItem.searchEmpty(String query) =>
      _InsightListItem._(kind: _InsightRowKind.searchEmpty, text: query);

  factory _InsightListItem.emptyPositive({
    required int untaggedLocalCount,
    required int taggedWorkCount,
    required int excludedTagCount,
    required int excludedWorkCount,
  }) => _InsightListItem._(
    kind: _InsightRowKind.emptyPositive,
    untaggedLocalCount: untaggedLocalCount,
    taggedWorkCount: taggedWorkCount,
    excludedTagCount: excludedTagCount,
    excludedWorkCount: excludedWorkCount,
  );

  factory _InsightListItem.sectionHeader({Key? key, required String title}) =>
      _InsightListItem._(
        kind: _InsightRowKind.sectionHeader,
        rowKey: key,
        text: title,
      );

  factory _InsightListItem.positiveTag({
    required TagAffinity affinity,
    required String display,
    required int rank,
    required double relativeRatio,
    required int? orderedRank,
  }) => _InsightListItem._(
    kind: _InsightRowKind.positiveTag,
    affinity: affinity,
    display: display,
    rank: rank,
    relativeRatio: relativeRatio,
    orderedRank: orderedRank,
  );

  factory _InsightListItem.negativeToggle({
    required int count,
    required bool expanded,
  }) => _InsightListItem._(
    kind: _InsightRowKind.negativeToggle,
    count: count,
    expanded: expanded,
  );

  factory _InsightListItem.negativeTag({
    required TagAffinity affinity,
    required String display,
    int? orderedRank,
  }) => _InsightListItem._(
    kind: _InsightRowKind.negativeTag,
    affinity: affinity,
    display: display,
    orderedRank: orderedRank,
  );

  factory _InsightListItem.excludedTag(String tag, String display) =>
      _InsightListItem._(
        kind: _InsightRowKind.excludedTag,
        text: tag,
        display: display,
      );
}

class _FeedbackListItem {
  final bool isHeader;
  final bool isEmptyFilter;
  final String? label;
  final RecommendFeedbackEntry? entry;

  const _FeedbackListItem.header(String title)
    : isHeader = true,
      isEmptyFilter = false,
      label = title,
      entry = null;

  const _FeedbackListItem.emptyFilter(String message)
    : isHeader = false,
      isEmptyFilter = true,
      label = message,
      entry = null;

  const _FeedbackListItem.entry(RecommendFeedbackEntry this.entry)
    : isHeader = false,
      isEmptyFilter = false,
      label = null;
}

class _StyleNameBadge extends StatelessWidget {
  final String name;

  const _StyleNameBadge({super.key, required this.name});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Semantics(
      label: '当前偏好风格：$name',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: cs.onSurface.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.tune, size: 12, color: cs.onSurfaceVariant),
            const SizedBox(width: 3),
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InsightSummaryCard extends StatelessWidget {
  final _InsightListItem item;

  const _InsightSummaryCard({required this.item});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    final folderSuffix = item.hasFolderSnapshot
        ? '；收藏夹缺标签 ${item.folderMissingTagCount} 条'
        : '';

    return Card(
      key: preferenceInsightsSummaryCardKey,
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _InsightPill(label: '偏好标签 ${item.positiveCount}'),
                _InsightPill(label: '已带标签 ${item.taggedWorkCount}'),
                if (item.orderedCount > 0)
                  _InsightPill(
                    label: '优先 ${item.orderedCount}/$maxRecommendOrderedTags',
                  ),
                if (item.excludedCount > 0)
                  _InsightPill(
                    label:
                        '已排除 ${item.excludedCount}/$maxRecommendExcludedTags',
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '已跳过缺标签本地记录 ${item.untaggedLocalCount} 条'
              '（其中历史 ${item.untaggedHistoryCount} 条）$folderSuffix，'
              '不会算作不喜欢。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: muted,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '条形越长，表示目前越偏好；点标签可查看原因和调整。',
              style: theme.textTheme.labelSmall?.copyWith(color: muted),
            ),
          ],
        ),
      ),
    );
  }
}

class _InsightPill extends StatelessWidget {
  final String label;

  const _InsightPill({required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: cs.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(label, style: theme.textTheme.labelSmall),
    );
  }
}

class _TagAffinityCard extends StatelessWidget {
  final TagAffinity affinity;
  final String displayTag;
  final int? rank;
  final double relativeRatio;
  final double referenceMaxAbs;
  final int? orderedRank;
  final int orderedTotal;
  final bool expanded;
  final bool busy;
  final VoidCallback onToggleExpand;
  final VoidCallback? onPromote;
  final VoidCallback? onRemoveOrdered;
  final VoidCallback? onExclude;

  const _TagAffinityCard({
    required this.affinity,
    required this.displayTag,
    required this.rank,
    required this.relativeRatio,
    this.referenceMaxAbs = 0.0,
    required this.orderedRank,
    required this.orderedTotal,
    required this.expanded,
    required this.busy,
    required this.onToggleExpand,
    required this.onPromote,
    required this.onRemoveOrdered,
    required this.onExclude,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.72);
    final isPositive = affinity.score > 0.0;
    final accent = isPositive
        ? cs.primary
        : (affinity.score < 0.0 ? cs.error : muted);
    final rawScoreLabel = _formatSignedStrength(affinity.score);
    final scoreLabel = referenceMaxAbs > 0.0 && affinity.score != 0.0
        ? _formatRelativeDisplayScore(
            affinity.score,
            referenceMaxAbs: referenceMaxAbs,
          )
        : rawScoreLabel;
    final contributions = _extractSourceContributions(affinity);
    final sourceSummary = contributions.isEmpty
        ? '来源：暂无记录'
        : '来源：${contributions.map((c) => c.shortLabel).join(' · ')}';

    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final isNarrowWidth = MediaQuery.sizeOf(context).width < 360;
    final stackHeader = textScale >= 1.5 || (isNarrowWidth && textScale >= 1.3);

    final rankBadge = rank != null
        ? Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              '#$rank',
              style: theme.textTheme.labelSmall?.copyWith(
                color: accent,
                fontWeight: FontWeight.w700,
              ),
            ),
          )
        : null;
    final orderedBadge = orderedRank != null
        ? Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: cs.secondary.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              '优先#$orderedRank',
              style: theme.textTheme.labelSmall?.copyWith(color: cs.secondary),
            ),
          )
        : null;

    return Card(
      key: Key('PREF_INSIGHT_TAG_${affinity.canonicalTag}'),
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            button: true,
            label: referenceMaxAbs > 0.0 && affinity.score != 0.0
                ? '$displayTag，相对强度 $scoreLabel，$sourceSummary'
                : '$displayTag，偏好强度 $scoreLabel，$sourceSummary',
            hint: expanded ? '双击收起明细' : '双击展开来源明细与操作',
            child: InkWell(
              onTap: onToggleExpand,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (stackHeader) ...[
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Text(
                                displayTag,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Icon(
                              expanded ? Icons.expand_less : Icons.expand_more,
                              size: 20,
                              color: muted,
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            ?rankBadge,
                            ?orderedBadge,
                            Text(
                              scoreLabel,
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: accent,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ] else
                        Row(
                          children: [
                            if (rankBadge != null) ...[
                              rankBadge,
                              const SizedBox(width: 8),
                            ],
                            Expanded(
                              child: Text(
                                displayTag,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (orderedBadge != null) ...[
                              const SizedBox(width: 8),
                              orderedBadge,
                            ],
                            const SizedBox(width: 8),
                            Text(
                              scoreLabel,
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: accent,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              expanded ? Icons.expand_less : Icons.expand_more,
                              size: 20,
                              color: muted,
                            ),
                          ],
                        ),
                      if (isPositive) ...[
                        const SizedBox(height: 6),
                        ExcludeSemantics(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: SizedBox(
                              height: 5,
                              width: double.infinity,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: cs.onSurface.withValues(alpha: 0.08),
                                ),
                                child: FractionallySizedBox(
                                  alignment: Alignment.centerLeft,
                                  widthFactor: relativeRatio.clamp(0.0, 1.0),
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(color: accent),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 5),
                      Text(
                        sourceSummary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (expanded)
            Padding(
              key: Key('PREF_INSIGHT_TAG_DETAIL_${affinity.canonicalTag}'),
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Divider(height: 12),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '相对强度 $scoreLabel（综合多个来源，根据阅读记录调整）',
                      style: theme.textTheme.labelSmall?.copyWith(color: muted),
                    ),
                  ),
                  for (final contrib in contributions)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              contrib.fullLabel,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: muted,
                              ),
                            ),
                          ),
                          Text(
                            _formatSignedStrength(contrib.value),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: contrib.value >= 0.0
                                  ? cs.primary
                                  : cs.error,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (orderedRank != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '位于优先列表第 $orderedRank 位（共 $orderedTotal/$maxRecommendOrderedTags）',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: muted,
                        ),
                      ),
                    ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (onPromote != null && orderedRank != 1)
                        OutlinedButton.icon(
                          key: Key(
                            'PREF_INSIGHT_PROMOTE_${affinity.canonicalTag}',
                          ),
                          style: _actionOutlinedStyle(),
                          onPressed: busy ? null : onPromote,
                          icon: const Icon(Icons.vertical_align_top, size: 18),
                          label: const Text('置顶优先'),
                        ),
                      if (onRemoveOrdered != null)
                        OutlinedButton.icon(
                          key: Key(
                            'PREF_INSIGHT_UNPIN_${affinity.canonicalTag}',
                          ),
                          style: _actionOutlinedStyle(),
                          onPressed: busy ? null : onRemoveOrdered,
                          icon: const Icon(
                            Icons.remove_circle_outline,
                            size: 18,
                          ),
                          label: const Text('移出优先'),
                        ),
                      if (onExclude != null)
                        TextButton.icon(
                          key: Key(
                            'PREF_INSIGHT_EXCLUDE_${affinity.canonicalTag}',
                          ),
                          style: _actionTextStyle(foreground: cs.error),
                          onPressed: busy ? null : onExclude,
                          icon: const Icon(Icons.block_outlined, size: 18),
                          label: const Text('排除标签'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ExcludedTagRow extends StatelessWidget {
  final String canonicalTag;
  final String display;
  final bool busy;
  final VoidCallback onRestore;

  const _ExcludedTagRow({
    required this.canonicalTag,
    required this.display,
    required this.busy,
    required this.onRestore,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final isNarrowWidth = MediaQuery.sizeOf(context).width < 360;
    final stackAction = textScale >= 1.6 || (isNarrowWidth && textScale >= 1.3);

    final restoreButton = TextButton(
      key: Key('PREF_INSIGHT_RESTORE_$canonicalTag'),
      style: _actionTextStyle(),
      onPressed: busy ? null : onRestore,
      child: const Text('恢复'),
    );

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
          child: stackAction
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Icon(Icons.block, size: 18, color: cs.error),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            display,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerRight,
                      child: restoreButton,
                    ),
                  ],
                )
              : Row(
                  children: [
                    Icon(Icons.block, size: 18, color: cs.error),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        display,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                    const SizedBox(width: 4),
                    restoreButton,
                  ],
                ),
        ),
      ),
    );
  }
}

class _FeedbackRecordCard extends StatelessWidget {
  final RecommendFeedbackEntry entry;
  final RecommendLocalWork? localWork;
  final TagCanonicalizer tagKey;
  final bool busy;
  final VoidCallback onRetract;

  const _FeedbackRecordCard({
    required this.entry,
    required this.localWork,
    required this.tagKey,
    required this.busy,
    required this.onRetract,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.72);
    final isLike = entry.vote == TagFeedbackVote.like;
    final accent = isLike ? cs.primary : cs.error;
    final voteLabel = isLike ? '喜欢' : '不喜欢';

    final rawLocalTitle = localWork?.displayTitle.trim() ?? '';
    final title = rawLocalTitle.isNotEmpty
        ? ccConvert(rawLocalTitle)
        : '作品 #${entry.workId}';

    final mergedTags = _uniqueTagSpellings(
      localWork != null
          ? normalizeRecommendTagList(<String>[
              ...entry.tags,
              ...localWork!.tags,
            ], maxCount: maxRecommendTagsPerWork)
          : entry.tags,
      tagKey,
    ).toList(growable: false);
    final tagsText = mergedTags.take(6).map(ccConvert).join(' · ');
    final moreSuffix = mergedTags.length > 6 ? ' 等${mergedTags.length}个标签' : '';

    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final isNarrowWidth = MediaQuery.sizeOf(context).width < 360;
    final stackHeader = textScale >= 1.6 || (isNarrowWidth && textScale >= 1.3);

    final voteBadge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isLike
                ? Icons.thumb_up_alt_outlined
                : Icons.thumb_down_alt_outlined,
            size: 14,
            color: accent,
          ),
          const SizedBox(width: 4),
          Text(
            voteLabel,
            style: theme.textTheme.labelSmall?.copyWith(
              color: accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
    final retractButton = Semantics(
      button: true,
      label: '撤回对$title的$voteLabel反馈',
      child: TextButton(
        key: Key('PREF_INSIGHT_RETRACT_${entry.workId}'),
        style: _actionTextStyle(),
        onPressed: busy ? null : onRetract,
        child: const Text('撤回'),
      ),
    );

    return Card(
      key: Key('PREF_INSIGHT_FEEDBACK_${entry.workId}'),
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (stackHeader) ...[
              Text(
                title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [voteBadge, retractButton],
              ),
            ] else
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  voteBadge,
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  retractButton,
                ],
              ),
            if (tagsText.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                '$tagsText$moreSuffix',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ],
            if (localWork == null) ...[
              const SizedBox(height: 3),
              Text(
                '本地列表暂未包含此作品，已存标签仍参与计算',
                style: theme.textTheme.labelSmall?.copyWith(color: muted),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

ButtonStyle _actionOutlinedStyle() {
  return OutlinedButton.styleFrom(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    minimumSize: const Size(48, 48),
    tapTargetSize: MaterialTapTargetSize.padded,
  );
}

ButtonStyle _actionTextStyle({Color? foreground}) {
  return TextButton.styleFrom(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    minimumSize: const Size(48, 48),
    tapTargetSize: MaterialTapTargetSize.padded,
    foregroundColor: foreground,
  );
}
