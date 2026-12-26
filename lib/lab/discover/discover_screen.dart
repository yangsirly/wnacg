import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/serial_async_queue.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart' show loginEvent;
import 'package:wnacg/screens/comic_info_screen.dart';

import 'creator_watch.dart' show WatchedArtist, creatorWatchController;
import 'discover_filter.dart';
import 'feed_exclusions.dart';
import 'discover_matcher.dart';
import 'discover_models.dart';
import 'discover_store.dart';
import 'discover_view_evaluation.dart';
import 'recommend_preference_bridge.dart';
import '../recommend/discovery_screen.dart' show RecommendDiscoveryScreen;
import '../recommend/recommend_controller.dart' show labTagRecommendController;

const Key discoverOpenRecommendDiscoveryActionKey = Key(
  'DISCOVER_OPEN_RECOMMEND_DISCOVERY',
);

enum _DiscoverViewTab { filtered, subscriptions, rules }

class _RecommendPreferenceSignature {
  final bool isEnabled;
  final int styleEpoch;
  final Object? storageIssue;
  final Object storedState;
  final Object? ranking;

  const _RecommendPreferenceSignature({
    required this.isEnabled,
    required this.styleEpoch,
    required this.storageIssue,
    required this.storedState,
    required this.ranking,
  });

  factory _RecommendPreferenceSignature.capture() {
    final snapshot = labTagRecommendController.snapshot;
    return _RecommendPreferenceSignature(
      isEnabled: snapshot.isEnabled,
      styleEpoch: labTagRecommendController.styleEpoch,
      storageIssue: snapshot.storageIssue,
      storedState: snapshot.stored,
      ranking: snapshot.ranking,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is _RecommendPreferenceSignature &&
        other.isEnabled == isEnabled &&
        other.styleEpoch == styleEpoch &&
        identical(other.storageIssue, storageIssue) &&
        identical(other.storedState, storedState) &&
        identical(other.ranking, ranking);
  }

  @override
  int get hashCode => Object.hash(
    isEnabled,
    styleEpoch,
    identityHashCode(storageIssue),
    identityHashCode(storedState),
    identityHashCode(ranking),
  );
}

class _DiscoverRecommendationEntry {
  final DiscoverEvaluatedItem evaluated;
  final DiscoverRecommendation recommendation;

  const _DiscoverRecommendationEntry({
    required this.evaluated,
    required this.recommendation,
  });
}

/// Standalone Lab Discover screen for keyword subscriptions and lightweight
/// filtering over already-loaded public Updates / Rank pages.
class DiscoverScreen extends StatefulWidget {
  @visibleForTesting
  final DiscoverViewEvaluation? viewEvaluationForTest;

  const DiscoverScreen({super.key, this.viewEvaluationForTest});

  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends State<DiscoverScreen> {
  late final DiscoverViewEvaluation _viewEvaluation =
      widget.viewEvaluationForTest ?? DiscoverViewEvaluation();
  DiscoverSource _source = DiscoverSource.updates;
  _DiscoverViewTab _tab = _DiscoverViewTab.filtered;
  // Opt-in, screen-local results; null restores the unchanged current tab.
  List<_DiscoverRecommendationEntry>? _recommendations;
  int _ruleIdCounter = 0;
  DiscoverRuleSet? _cachedEffectiveRulesSource;
  BridgedRecommendPreferences? _cachedEffectiveRulesBridge;
  DiscoverRuleSet? _cachedEffectiveRules;

  final Map<DiscoverSource, DiscoverRuleSet> _rulesBySource =
      <DiscoverSource, DiscoverRuleSet>{
        DiscoverSource.updates: DiscoverRuleSet.empty,
        DiscoverSource.rank: DiscoverRuleSet.empty,
      };
  final Map<DiscoverSource, DiscoverRuleSet?> _undoBySource =
      <DiscoverSource, DiscoverRuleSet?>{
        DiscoverSource.updates: null,
        DiscoverSource.rank: null,
      };
  final Map<DiscoverSource, bool> _showAllBySource = <DiscoverSource, bool>{
    DiscoverSource.updates: false,
    DiscoverSource.rank: false,
  };
  final Map<DiscoverSource, bool> _loadingBySource = <DiscoverSource, bool>{
    DiscoverSource.updates: true,
    DiscoverSource.rank: true,
  };
  final Map<DiscoverSource, bool> _loadFailedBySource = <DiscoverSource, bool>{
    DiscoverSource.updates: false,
    DiscoverSource.rank: false,
  };
  final Map<DiscoverSource, String?> _saveErrorBySource =
      <DiscoverSource, String?>{
        DiscoverSource.updates: null,
        DiscoverSource.rank: null,
      };
  final Map<DiscoverSource, int> _pendingWritesBySource = <DiscoverSource, int>{
    DiscoverSource.updates: 0,
    DiscoverSource.rank: 0,
  };
  final KeyedSerialAsyncQueue<DiscoverSource> _sourceQueues =
      KeyedSerialAsyncQueue<DiscoverSource>();
  final Map<DiscoverSource, Map<String, DiscoverDetailMetadata>>
  _metadataBySource = <DiscoverSource, Map<String, DiscoverDetailMetadata>>{};
  final Map<DiscoverSource, int> _metadataGeneration = <DiscoverSource, int>{};
  BridgedRecommendPreferences _bridgedPreferences =
      BridgedRecommendPreferences.empty;
  bool _bridgedPreferencesLoaded = false;
  _RecommendPreferenceSignature? _lastRecommendSignature;
  int _bridgedLoadGen = 0;
  bool _savingFeedExclusions = false;

  @override
  void initState() {
    super.initState();
    final origin = currentDiscoverOrigin();
    final updatesSnap = discoverStore.snapshotFor(
      origin: origin,
      source: DiscoverSource.updates,
    );
    final rankSnap = discoverStore.snapshotFor(
      origin: origin,
      source: DiscoverSource.rank,
    );
    if (updatesSnap.isEmpty && rankSnap.isNotEmpty) {
      _source = DiscoverSource.rank;
    }
    _lastRecommendSignature = _RecommendPreferenceSignature.capture();
    discoverStore.addListener(_onStoreChanged);
    discoverFeedExclusionsOptIn.addListener(_onFeedExclusionsChanged);
    labTagRecommendController.addListener(_onRecommendChanged);
    creatorWatchController.addListener(_onCreatorWatchChanged);
    hostEvent.addListener(_onHostChanged);
    loginEvent.addListener(_onLoginChanged);
    unawaited(_initAsync());
  }

  @override
  void dispose() {
    discoverStore.removeListener(_onStoreChanged);
    discoverFeedExclusionsOptIn.removeListener(_onFeedExclusionsChanged);
    labTagRecommendController.removeListener(_onRecommendChanged);
    creatorWatchController.removeListener(_onCreatorWatchChanged);
    hostEvent.removeListener(_onHostChanged);
    loginEvent.removeListener(_onLoginChanged);
    super.dispose();
  }

  Future<void> _initAsync() async {
    await Future.wait<void>([
      _loadSourceRules(DiscoverSource.updates),
      _loadSourceRules(DiscoverSource.rank),
      _loadMatcher(),
      loadDiscoverFeedExclusionsEnabled(),
      _loadBridgedPreferences(),
      _loadCreatorWatchesBestEffort(),
    ]);
  }

  Future<void> _loadCreatorWatchesBestEffort({bool reloadScope = false}) async {
    try {
      if (reloadScope) {
        await creatorWatchController.reloadForScopeChange();
      } else {
        await creatorWatchController.load();
      }
    } catch (_) {
      // Missing or uninitialized local KV degrades safely to no creator boost.
    }
  }

  void _onCreatorWatchChanged() {
    if (mounted) {
      setState(() {
        _recommendations = null;
      });
    }
  }

  void _onLoginChanged() {
    if (!mounted) {
      return;
    }
    setState(() {
      _recommendations = null;
    });
    unawaited(_loadBridgedPreferences());
    unawaited(_loadSourceRules(DiscoverSource.updates));
    unawaited(_loadSourceRules(DiscoverSource.rank));
    unawaited(_loadCreatorWatchesBestEffort(reloadScope: true));
  }

  void _onFeedExclusionsChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onRecommendChanged() {
    if (!mounted) {
      return;
    }
    final nextSignature = _RecommendPreferenceSignature.capture();
    if (nextSignature == _lastRecommendSignature) {
      return;
    }
    _lastRecommendSignature = nextSignature;
    unawaited(_loadBridgedPreferences());
  }

  Future<void> _loadBridgedPreferences() async {
    final gen = ++_bridgedLoadGen;
    _lastRecommendSignature = _RecommendPreferenceSignature.capture();
    final bridged = await recommendPreferenceBridge.loadForRanking();
    if (!mounted || gen != _bridgedLoadGen) {
      return;
    }
    _lastRecommendSignature = _RecommendPreferenceSignature.capture();
    _bridgedPreferencesLoaded = true;
    discoverFilterMetadata.setBridgedNeedsMetadata(bridged.needsTagMetadata);
    if (bridged == _bridgedPreferences) {
      return;
    }
    setState(() {
      _bridgedPreferences = bridged;
      _recommendations = null;
    });
    for (final source in DiscoverSource.values) {
      unawaited(_refreshFilterMetadata(source));
    }
  }

  Future<void> _toggleFeedExclusions(bool enabled) async {
    if (_savingFeedExclusions) {
      return;
    }
    setState(() {
      _savingFeedExclusions = true;
    });
    final ok = await setDiscoverFeedExclusionsEnabled(enabled);
    if (!mounted) {
      return;
    }
    setState(() {
      _savingFeedExclusions = false;
    });
    if (!ok) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(const SnackBar(content: Text('保存排除开关失败，请稍后重试')));
    }
  }

  Future<void> _loadMatcher() async {
    await discoverMatcherProvider.ensureLoaded();
    if (mounted) {
      setState(() {
        _recommendations = null;
      });
    }
  }

  Future<void> _loadSourceRules(DiscoverSource source) {
    return _sourceQueues.run(source, () async {
      if (mounted) {
        setState(() {
          _loadingBySource[source] = true;
          _recommendations = null;
        });
      }
      try {
        final loaded = await discoverRuleRepository.load(source);
        if (!mounted) {
          return;
        }
        setState(() {
          _rulesBySource[source] = loaded;
          discoverFilterMetadata.setRules(source, loaded);
          _loadFailedBySource[source] = false;
          _saveErrorBySource[source] = null;
          _undoBySource[source] = null;
          if (!loaded.hasExcludes) {
            _showAllBySource[source] = false;
          }
          _loadingBySource[source] = false;
        });
        unawaited(_refreshFilterMetadata(source));
      } catch (_) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loadFailedBySource[source] = true;
          _loadingBySource[source] = false;
        });
      }
    });
  }

  void _onStoreChanged() {
    if (mounted) {
      setState(() {
        _recommendations = null;
      });
      unawaited(_refreshFilterMetadata(_source));
    }
  }

  void _onHostChanged() {
    _metadataBySource.clear();
    for (final source in DiscoverSource.values) {
      _metadataGeneration[source] = (_metadataGeneration[source] ?? 0) + 1;
    }
    if (mounted) {
      setState(() {
        _recommendations = null;
      });
      unawaited(_loadBridgedPreferences());
      unawaited(_loadSourceRules(DiscoverSource.updates));
      unawaited(_loadSourceRules(DiscoverSource.rank));
      unawaited(_loadCreatorWatchesBestEffort(reloadScope: true));
      unawaited(_refreshFilterMetadata(_source));
    }
  }

  static bool _hasMetadataRules(DiscoverRuleSet rules) => rules.rules.any(
    (rule) =>
        rule.target == DiscoverRuleTarget.tag ||
        rule.target == DiscoverRuleTarget.uploader ||
        rule.target == DiscoverRuleTarget.completed,
  );
  DiscoverRuleSet _resolveEffectiveRules(DiscoverRuleSet rules) {
    if (identical(_cachedEffectiveRulesSource, rules) &&
        identical(_cachedEffectiveRulesBridge, _bridgedPreferences) &&
        _cachedEffectiveRules != null) {
      return _cachedEffectiveRules!;
    }
    final merged = _bridgedPreferences.mergeExclusionsInto(rules);
    _cachedEffectiveRulesSource = rules;
    _cachedEffectiveRulesBridge = _bridgedPreferences;
    _cachedEffectiveRules = merged;
    return merged;
  }

  Future<void> _refreshFilterMetadata(DiscoverSource source) async {
    final rules = _rulesBySource[source] ?? DiscoverRuleSet.empty;
    final effectiveRules = _resolveEffectiveRules(rules);
    final needsBridgedTags = _bridgedPreferences.needsTagMetadata;
    discoverFilterMetadata.setRules(source, rules);
    if (_bridgedPreferencesLoaded) {
      discoverFilterMetadata.setBridgedNeedsMetadata(needsBridgedTags);
    }
    if (!_hasMetadataRules(effectiveRules) && !needsBridgedTags) {
      _metadataGeneration[source] = (_metadataGeneration[source] ?? 0) + 1;
      _metadataBySource.remove(source);
      return;
    }
    final generation = (_metadataGeneration[source] ?? 0) + 1;
    _metadataGeneration[source] = generation;
    final snapshot = discoverStore.snapshotFor(
      origin: currentDiscoverOrigin(),
      source: source,
    );
    final result = await loadDiscoverFilterMetadata(
      enabled: true,
      origin: snapshot.origin,
      items: snapshot.items,
      rules: effectiveRules,
      includeDetailTags: needsBridgedTags,
    );
    if (!mounted || _metadataGeneration[source] != generation) return;
    setState(() {
      _metadataBySource[source] = result;
      _recommendations = null;
    });
  }

  DiscoverRuleSet get _currentRules =>
      _rulesBySource[_source] ?? DiscoverRuleSet.empty;

  DiscoverRuleSet? get _currentUndo => _undoBySource[_source];

  bool get _showAll => _showAllBySource[_source] ?? false;

  bool _isSourceLoading(DiscoverSource source) =>
      _loadingBySource[source] ?? false;

  bool _isSourceLoadFailed(DiscoverSource source) =>
      _loadFailedBySource[source] ?? false;

  bool _canMutateSource(DiscoverSource source) =>
      !_isSourceLoading(source) && !_isSourceLoadFailed(source);

  bool get _currentSourceLoading => _isSourceLoading(_source);

  bool get _currentSourceLoadFailed => _isSourceLoadFailed(_source);

  String? get _currentSaveError => _saveErrorBySource[_source];

  bool get _currentSourceSaving => (_pendingWritesBySource[_source] ?? 0) > 0;

  void _showFeedbackSnackBar(String message, {SnackBarAction? action}) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) {
      return;
    }
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(message), action: action));
  }

  String _nextRuleId(DiscoverRuleKind kind) {
    _ruleIdCounter++;
    final ts = DateTime.now().microsecondsSinceEpoch;
    return '${kind.id}_${ts}_$_ruleIdCounter';
  }

  Future<bool> _enqueueRuleMutation({
    required DiscoverSource source,
    required DiscoverRuleSet? Function(DiscoverRuleSet current) transform,
    required String Function(DiscoverRuleSet previous, DiscoverRuleSet next)
    successMessage,
    required String failureMessage,
    bool recordUndo = true,
    bool isUndo = false,
  }) {
    return _sourceQueues.run(source, () async {
      if (!mounted) {
        return false;
      }
      if (!_canMutateSource(source)) {
        _showFeedbackSnackBar('「${source.fullLabel}」规则读取失败，已暂停修改，请先重试读取');
        return false;
      }
      final previous = _rulesBySource[source] ?? DiscoverRuleSet.empty;
      final next = transform(previous);
      if (next == null || next == previous) {
        return false;
      }

      setState(() {
        _pendingWritesBySource[source] =
            (_pendingWritesBySource[source] ?? 0) + 1;
      });
      try {
        await discoverRuleRepository.save(source, next);
        discoverFeedRuleCache.invalidate(source);
      } catch (_) {
        if (!mounted) {
          return false;
        }
        setState(() {
          final remaining = (_pendingWritesBySource[source] ?? 1) - 1;
          _pendingWritesBySource[source] = remaining < 0 ? 0 : remaining;
          _saveErrorBySource[source] = failureMessage;
        });
        _showFeedbackSnackBar(failureMessage);
        return false;
      }

      if (!mounted) {
        return false;
      }
      setState(() {
        final remaining = (_pendingWritesBySource[source] ?? 1) - 1;
        _pendingWritesBySource[source] = remaining < 0 ? 0 : remaining;
        if (isUndo) {
          _undoBySource[source] = null;
        } else if (recordUndo) {
          _undoBySource[source] = previous;
        }
        _rulesBySource[source] = next;
        _recommendations = null;
        _saveErrorBySource[source] = null;
        if (!next.hasExcludes) {
          _showAllBySource[source] = false;
        }
      });
      unawaited(_refreshFilterMetadata(source));

      final message = successMessage(previous, next);
      _showFeedbackSnackBar(
        message,
        action: recordUndo && !isUndo
            ? SnackBarAction(
                label: '撤销',
                onPressed: () {
                  unawaited(_undoRuleChange(source));
                },
              )
            : null,
      );
      return true;
    });
  }

  Future<void> _undoRuleChange(DiscoverSource source) async {
    await _enqueueRuleMutation(
      source: source,
      transform: (_) => _undoBySource[source],
      successMessage: (_, _) => '已撤销「${source.fullLabel}」上次规则变更',
      failureMessage: '撤销失败：无法写入本地规则，原有状态未变',
      recordUndo: false,
      isUndo: true,
    );
  }

  Future<void> _clearRulesFor(DiscoverSource source) async {
    await _enqueueRuleMutation(
      source: source,
      transform: (current) => current.isEmpty ? null : DiscoverRuleSet.empty,
      successMessage: (previous, _) =>
          '已清除「${source.fullLabel}」的 ${previous.rules.length} 条规则',
      failureMessage: '清除规则失败：无法写入本地规则，已保留原规则',
    );
  }

  Future<void> _openRuleDialog({
    DiscoverRule? editing,
    DiscoverRuleKind? initialKind,
  }) async {
    final source = _source;
    if (!_canMutateSource(source)) {
      _showFeedbackSnackBar(
        _isSourceLoadFailed(source)
            ? '「${source.fullLabel}」规则读取失败，请先重试读取以防覆盖原规则'
            : '正在读取「${source.fullLabel}」规则，请稍候',
      );
      return;
    }
    final existingRules = _rulesBySource[source] ?? DiscoverRuleSet.empty;

    final saved = await showDialog<DiscoverRule>(
      context: context,
      builder: (BuildContext dialogContext) {
        return _DiscoverRuleEditorDialog(
          source: source,
          existingRules: existingRules,
          editing: editing,
          initialKind: initialKind,
          nextRuleId: _nextRuleId,
        );
      },
    );

    if (saved == null || !mounted) {
      return;
    }

    await _enqueueRuleMutation(
      source: source,
      transform: (current) {
        if (editing == null) {
          if (current.containsDuplicateKeyword(
            kind: saved.kind,
            keyword: saved.keyword,
            target: saved.target,
          )) {
            return null;
          }
          return current.withAdded(saved);
        }
        if (!current.rules.any((rule) => rule.id == editing.id)) {
          return null;
        }
        if (current.containsDuplicateKeyword(
          kind: saved.kind,
          keyword: saved.keyword,
          target: saved.target,
          excludingId: editing.id,
        )) {
          return null;
        }
        return current.withUpdated(saved);
      },
      successMessage: (_, _) => editing == null
          ? '已添加${saved.kind.shortLabel}「${saved.keyword}」'
          : '已更新${saved.kind.shortLabel}「${saved.keyword}」',
      failureMessage: editing == null
          ? '添加规则失败：无法写入本地规则，已保留原规则'
          : '更新规则失败：无法写入本地规则，已保留原规则',
    );
  }

  Future<void> _deleteRule(DiscoverRule rule) async {
    final source = _source;
    await _enqueueRuleMutation(
      source: source,
      transform: (current) {
        if (!current.rules.any((item) => item.id == rule.id)) {
          return null;
        }
        return current.withRemoved(rule.id);
      },
      successMessage: (_, _) => '已删除${rule.kind.shortLabel}「${rule.keyword}」',
      failureMessage: '删除规则失败：无法写入本地规则，已保留原规则',
    );
  }

  void _toggleRecommendations([DiscoverEvaluationResult? evaluation]) {
    if (_recommendations != null) {
      setState(() {
        _recommendations = null;
      });
      return;
    }
    if (!_canMutateSource(_source) || _currentSourceSaving) {
      return;
    }

    final snapshot = discoverStore.snapshotFor(
      origin: currentDiscoverOrigin(),
      source: _source,
    );
    final matcher = discoverMatcherProvider.current;
    final rules = _currentRules;
    final currentEvaluation = evaluation;
    if (currentEvaluation == null) {
      return;
    }
    final watchedArtists =
        creatorWatchController.state?.authors ?? const <WatchedArtist>[];
    // Only this explicit action ranks candidates. Never use the temporary
    // show-all override: excluded items must remain absent from recommendations.
    final ranked = DiscoverRecommendationMatcher(textMatcher: matcher)
        .recommend(
          items: snapshot.items,
          rules: rules,
          metadata: _metadataBySource[_source],
          bridgedPreferences: _bridgedPreferences,
          watchedArtists: watchedArtists,
        );
    final eligibleByItem = <DiscoverLoadedItem, DiscoverEvaluatedItem>{
      for (final evaluated in currentEvaluation.visibleFilteredItems)
        evaluated.item: evaluated,
    };
    setState(() {
      _recommendations = List<_DiscoverRecommendationEntry>.unmodifiable([
        for (final recommendation in ranked)
          if (eligibleByItem[recommendation.item] case final evaluated?)
            _DiscoverRecommendationEntry(
              evaluated: evaluated,
              recommendation: recommendation,
            ),
      ]);
    });
  }

  void _openComicDetail(ComicSimple comic) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => ComicInfoScreen(comic),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final origin = currentDiscoverOrigin();
    final updatesSnapshot = discoverStore.snapshotFor(
      origin: origin,
      source: DiscoverSource.updates,
    );
    final rankSnapshot = discoverStore.snapshotFor(
      origin: origin,
      source: DiscoverSource.rank,
    );
    final activeSnapshot = _source == DiscoverSource.updates
        ? updatesSnapshot
        : rankSnapshot;
    final rules = _currentRules;
    final effectiveRules = _resolveEffectiveRules(rules);
    final matcher = discoverMatcherProvider.current;
    final filterMetadata = _metadataBySource[_source];
    final evaluation = _viewEvaluation.evaluate(
      snapshot: activeSnapshot,
      rules: effectiveRules,
      matcher: matcher,
      showAll: _showAll,
      metadata: filterMetadata,
    );
    final rescuedCount = evaluation.rescuedCount;

    return Scaffold(
      appBar: AppBar(
        title: const Text('发现筛选'),
        actions: [
          IconButton(
            key: discoverOpenRecommendDiscoveryActionKey,
            tooltip: '个性发现',
            icon: const Icon(Icons.explore_outlined),
            onPressed: () {
              unawaited(
                Navigator.of(context)
                    .push(
                      MaterialPageRoute<void>(
                        builder: (_) => RecommendDiscoveryScreen(
                          controller: labTagRecommendController,
                        ),
                      ),
                    )
                    .then((_) {
                      if (mounted) {
                        unawaited(_loadBridgedPreferences());
                      }
                    }),
              );
            },
          ),
          IconButton(
            key: const Key('DISCOVER_ADD_RULE_ACTION'),
            tooltip: '新增规则',
            icon: const Icon(Icons.add),
            onPressed: () => unawaited(_openRuleDialog()),
          ),
          IconButton(
            key: const Key('DISCOVER_SETTINGS_ACTION'),
            tooltip: '筛选设置',
            icon: const Icon(Icons.tune),
            onPressed: () => _openSettingsSheet(
              context: context,
              activeSnapshot: activeSnapshot,
              rules: rules,
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          _buildHeaderControls(
            context: context,
            updatesCount: updatesSnapshot.items.length,
            rankCount: rankSnapshot.items.length,
            activeSnapshot: activeSnapshot,
            rules: rules,
            evaluation: evaluation,
            rescuedCount: rescuedCount,
          ),
          const Divider(height: 1),
          Expanded(
            child: _buildBodyContent(
              context: context,
              snapshot: activeSnapshot,
              rules: rules,
              evaluation: evaluation,
              recommendations: _recommendations,
            ),
          ),
        ],
      ),
    );
  }

  void _openSettingsSheet({
    required BuildContext context,
    required DiscoverSourceSnapshot activeSnapshot,
    required DiscoverRuleSet rules,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final subtleSurface = theme.brightness == Brightness.dark
        ? colorScheme.onSurface.withValues(alpha: 0.06)
        : colorScheme.onSurface.withValues(alpha: 0.04);
    final zhNote = discoverMatcherProvider.current.supportsZhScriptFolding
        ? '支持繁简标题匹配'
        : (discoverMatcherProvider.loadFailed
              ? '当前只按标题原文匹配，不区分大小写'
              : '繁简匹配准备中，当前按标题原文匹配');
    final evictedNote = activeSnapshot.evictedCount > 0 ? '，较早内容未全部显示' : '';
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '筛选设置',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    key: const Key('DISCOVER_SCOPE_BANNER'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: subtleSurface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: theme.dividerColor.withValues(alpha: 0.8),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '仅对本次已加载页面生效（${activeSnapshot.loadedPageCount}页·${activeSnapshot.items.length}条$evictedNote），不抓取不轮询，退出不留内容。',
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '$zhNote · 规则按来源本地保存；已知标签/上传者按本地详情、已读完按本地阅读历史判定；未知信息不隐藏',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 11.5,
                            color: colorScheme.onSurface.withValues(
                              alpha: 0.72,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  ValueListenableBuilder<bool>(
                    valueListenable: discoverFeedExclusionsOptIn,
                    builder: (context, enabled, _) => SwitchListTile.adaptive(
                      key: const Key('DISCOVER_FEED_EXCLUSIONS_OPT_IN'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: const Text('在更新和排行中隐藏排除项'),
                      subtitle: Text(
                        _savingFeedExclusions
                            ? '正在保存...'
                            : '仅对已接入的页面生效；持久保存，关闭发现筛选时自动停用',
                      ),
                      value: enabled,
                      onChanged: _savingFeedExclusions
                          ? null
                          : (next) async {
                              await _toggleFeedExclusions(next);
                              if (sheetContext.mounted) {
                                setSheetState(() {});
                              }
                            },
                    ),
                  ),
                  const Divider(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      OutlinedButton.icon(
                        key: const Key('DISCOVER_MANAGE_RULES_ACTION'),
                        onPressed: () {
                          Navigator.of(sheetContext).pop();
                          setState(() {
                            _tab = _DiscoverViewTab.rules;
                            _recommendations = null;
                          });
                        },
                        icon: const Icon(Icons.rule_outlined, size: 18),
                        label: Text('管理规则 (${rules.rules.length})'),
                      ),
                      if (_currentUndo != null)
                        ActionChip(
                          key: const Key('DISCOVER_UNDO_ACTION'),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          avatar: const Icon(Icons.undo, size: 15),
                          label: const Text('撤销'),
                          onPressed: () {
                            Navigator.of(sheetContext).pop();
                            unawaited(_undoRuleChange(_source));
                          },
                        ),
                      if (rules.isNotEmpty)
                        ActionChip(
                          key: const Key('DISCOVER_CLEAR_RULES_ACTION'),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          avatar: const Icon(
                            Icons.delete_sweep_outlined,
                            size: 15,
                          ),
                          label: const Text('清除规则'),
                          onPressed: () {
                            Navigator.of(sheetContext).pop();
                            unawaited(_clearRulesFor(_source));
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildHeaderControls({
    required BuildContext context,
    required int updatesCount,
    required int rankCount,
    required DiscoverSourceSnapshot activeSnapshot,
    required DiscoverRuleSet rules,
    required DiscoverEvaluationResult evaluation,
    required int rescuedCount,
  }) {
    final showStatus =
        _tab != _DiscoverViewTab.rules &&
        (evaluation.excludedCount > 0 ||
            rescuedCount > 0 ||
            _showAll ||
            _currentUndo != null ||
            rules.isNotEmpty ||
            _currentSourceSaving);

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ChoiceChip(
                      key: const Key('DISCOVER_SOURCE_UPDATES'),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      label: Text('公开更新 ($updatesCount)'),
                      selected: _source == DiscoverSource.updates,
                      onSelected: (_) {
                        if (_source != DiscoverSource.updates) {
                          setState(() {
                            _source = DiscoverSource.updates;
                            _recommendations = null;
                          });
                          unawaited(_refreshFilterMetadata(_source));
                        }
                      },
                    ),
                    ChoiceChip(
                      key: const Key('DISCOVER_SOURCE_RANK'),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      label: Text('排行榜 ($rankCount)'),
                      selected: _source == DiscoverSource.rank,
                      onSelected: (_) {
                        if (_source != DiscoverSource.rank) {
                          setState(() {
                            _source = DiscoverSource.rank;
                            _recommendations = null;
                          });
                          unawaited(_refreshFilterMetadata(_source));
                        }
                      },
                    ),
                  ],
                ),
              ),
              if (_tab == _DiscoverViewTab.filtered)
                TextButton(
                  key: const Key('DISCOVER_RECOMMENDATIONS_TOGGLE'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed:
                      activeSnapshot.isEmpty ||
                          _currentSourceLoading ||
                          _currentSourceLoadFailed ||
                          _currentSourceSaving
                      ? null
                      : () => _toggleRecommendations(evaluation),
                  child: Text(_recommendations == null ? '兴趣推荐' : '恢复原列表'),
                ),
            ],
          ),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _buildViewTabButton(
                  context: context,
                  key: const Key('DISCOVER_TAB_FILTERED'),
                  label: '过滤列表 (${evaluation.visibleFilteredItems.length})',
                  selected: _tab == _DiscoverViewTab.filtered,
                  onTap: () {
                    setState(() {
                      _tab = _DiscoverViewTab.filtered;
                    });
                  },
                ),
                const SizedBox(width: 10),
                _buildViewTabButton(
                  context: context,
                  key: const Key('DISCOVER_TAB_SUBSCRIPTIONS'),
                  label: '订阅命中 (${evaluation.visibleSubscriptionItems.length})',
                  selected: _tab == _DiscoverViewTab.subscriptions,
                  onTap: () {
                    setState(() {
                      _tab = _DiscoverViewTab.subscriptions;
                    });
                  },
                ),
                const SizedBox(width: 10),
                _buildViewTabButton(
                  context: context,
                  key: const Key('DISCOVER_TAB_RULES'),
                  label: '规则 (${rules.rules.length})',
                  selected: _tab == _DiscoverViewTab.rules,
                  onTap: () {
                    setState(() {
                      _tab = _DiscoverViewTab.rules;
                      _recommendations = null;
                    });
                  },
                ),
              ],
            ),
          ),
          if (_currentSourceLoadFailed || _currentSaveError != null) ...[
            const SizedBox(height: 6),
            _buildStorageErrorBanner(context),
          ],
          if (showStatus) ...[
            const SizedBox(height: 6),
            _buildStatusStrip(
              context: context,
              rules: rules,
              evaluation: evaluation,
              rescuedCount: rescuedCount,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildViewTabButton({
    required BuildContext context,
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final color = selected
        ? cs.onSurface
        : cs.onSurface.withValues(alpha: 0.62);
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.only(bottom: 6, top: 2),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: selected ? cs.onSurface : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Text(
          label,
          style: theme.textTheme.labelLarge?.copyWith(
            color: color,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _buildStorageErrorBanner(BuildContext context) {
    final theme = Theme.of(context);
    final errorColor = theme.colorScheme.error;
    final bgAlpha = theme.brightness == Brightness.dark ? 0.2 : 0.1;
    final isLoadFailed = _currentSourceLoadFailed;
    final message = isLoadFailed
        ? '读取「${_source.fullLabel}」本地规则失败，已暂停修改以防覆盖原规则。'
        : (_currentSaveError ?? '规则保存失败，请重试。');

    return Container(
      key: const Key('DISCOVER_STORAGE_ERROR_BANNER'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: errorColor.withValues(alpha: bgAlpha),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: errorColor.withValues(alpha: 0.5)),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            message,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface,
            ),
          ),
          if (isLoadFailed)
            TextButton(
              key: const Key('DISCOVER_STORAGE_RETRY_BUTTON'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => unawaited(_loadSourceRules(_source)),
              child: const Text('重试读取'),
            )
          else
            TextButton(
              key: const Key('DISCOVER_STORAGE_ERROR_DISMISS'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () {
                setState(() {
                  _saveErrorBySource[_source] = null;
                });
              },
              child: const Text('知道了'),
            ),
        ],
      ),
    );
  }

  Widget _buildStatusStrip({
    required BuildContext context,
    required DiscoverRuleSet rules,
    required DiscoverEvaluationResult evaluation,
    required int rescuedCount,
  }) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    final statusParts = <String>[
      if (rules.isEmpty)
        '无规则（原序显示）'
      else if (_showAll)
        '暂看全部（原隐藏 ${evaluation.excludedCount} 条）'
      else
        '已过滤 ${evaluation.excludedCount} / ${evaluation.totalCount} 条',
      if (rescuedCount > 0) '优先保留 $rescuedCount 条',
      if (_currentSourceSaving) '保存中…',
    ];

    return Row(
      children: [
        Expanded(
          child: Text(
            statusParts.join(' · '),
            key: const Key('DISCOVER_FILTER_SUMMARY'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
        ),
        if (evaluation.excludedCount > 0 || _showAll)
          TextButton(
            key: const Key('DISCOVER_SHOW_ALL_TOGGLE'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              minimumSize: const Size(0, 28),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () {
              setState(() {
                _showAllBySource[_source] = !_showAll;
              });
            },
            child: Text(_showAll ? '恢复过滤' : '暂看全部'),
          ),
      ],
    );
  }

  Widget _buildBodyContent({
    required BuildContext context,
    required DiscoverSourceSnapshot snapshot,
    required DiscoverRuleSet rules,
    required DiscoverEvaluationResult evaluation,
    required List<_DiscoverRecommendationEntry>? recommendations,
  }) {
    if (_currentSourceLoading) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.2),
        ),
      );
    }

    switch (_tab) {
      case _DiscoverViewTab.rules:
        return _buildRulesView(context: context, rules: rules);
      case _DiscoverViewTab.filtered:
        return _buildFilteredListView(
          context: context,
          snapshot: snapshot,
          rules: rules,
          evaluation: evaluation,
          recommendations: recommendations,
        );
      case _DiscoverViewTab.subscriptions:
        return _buildSubscriptionsView(
          context: context,
          snapshot: snapshot,
          rules: rules,
          evaluation: evaluation,
        );
    }
  }

  Widget _buildFilteredListView({
    required BuildContext context,
    required DiscoverSourceSnapshot snapshot,
    required DiscoverRuleSet rules,
    required DiscoverEvaluationResult evaluation,
    required List<_DiscoverRecommendationEntry>? recommendations,
  }) {
    if (snapshot.isEmpty) {
      return _buildNoLoadedDataEmptyState(context);
    }

    if (recommendations != null) {
      if (recommendations.isEmpty) {
        return _buildEmptyStateScaffold(
          context: context,
          key: const Key('DISCOVER_RECOMMENDATIONS_EMPTY'),
          icon: Icons.explore_outlined,
          title: '当前没有可推荐的已加载内容',
          subtitle: _bridgedPreferences.active
              ? '可先加载公开更新或排行榜页面；推荐会结合本地订阅/标题规则与已启用的阅读偏好进行排序和过滤。'
              : '可先加载公开更新或排行榜页面；推荐仅按本地订阅规则和标题规则排序。',
          actions: [
            TextButton(
              onPressed: _toggleRecommendations,
              child: const Text('恢复原列表'),
            ),
          ],
        );
      }
      return ListView.separated(
        key: Key('DISCOVER_RECOMMENDATIONS_LIST_${_source.id}'),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 20),
        itemCount: recommendations.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (BuildContext context, int index) {
          final entry = recommendations[index];
          return _buildComicResultCard(
            context: context,
            evaluated: entry.evaluated,
            recommendation: entry.recommendation,
            orderIndex: index + 1,
          );
        },
      );
    }

    if (evaluation.visibleFilteredItems.isEmpty && !_showAll) {
      return _buildEmptyStateScaffold(
        context: context,
        key: const Key('DISCOVER_FILTERED_EMPTY'),
        icon: Icons.filter_alt_off_outlined,
        title: '已加载的 ${evaluation.totalCount} 条均被当前规则过滤',
        subtitle: '这不是站点故障或无内容，仅表示当前已加载页面全部命中排除规则。可临时查看全部，或撤销/清除规则。',
        actions: [
          ElevatedButton(
            key: const Key('DISCOVER_EMPTY_SHOW_ALL'),
            onPressed: () {
              setState(() {
                _showAllBySource[_source] = true;
              });
            },
            child: const Text('暂看全部'),
          ),
          if (_currentUndo != null)
            OutlinedButton(
              key: const Key('DISCOVER_EMPTY_UNDO'),
              onPressed: () => unawaited(_undoRuleChange(_source)),
              child: const Text('撤销'),
            ),
          if (rules.isNotEmpty)
            OutlinedButton(
              key: const Key('DISCOVER_EMPTY_CLEAR'),
              onPressed: () => unawaited(_clearRulesFor(_source)),
              child: const Text('清除规则'),
            ),
        ],
      );
    }

    final items = evaluation.visibleFilteredItems;
    return ListView.separated(
      key: Key('DISCOVER_FILTERED_LIST_${_source.id}'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 20),
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (BuildContext context, int index) {
        return _buildComicResultCard(
          context: context,
          evaluated: items[index],
          orderIndex: index + 1,
        );
      },
    );
  }

  Widget _buildSubscriptionsView({
    required BuildContext context,
    required DiscoverSourceSnapshot snapshot,
    required DiscoverRuleSet rules,
    required DiscoverEvaluationResult evaluation,
  }) {
    if (_currentSourceLoadFailed) {
      return _buildLoadFailedEmptyState(context);
    }
    if (!rules.hasSubscriptions) {
      return _buildEmptyStateScaffold(
        context: context,
        key: const Key('DISCOVER_SUBSCRIPTION_NO_RULES'),
        icon: Icons.bookmarks_outlined,
        title: '尚未设置${_source.fullLabel}关键词订阅',
        subtitle: '添加作者、汉化组、系列或标题关键词后，会在已加载页面中匹配并说明命中原因；规则为空不改变官网原列表。',
        actions: [
          ElevatedButton.icon(
            onPressed: () => unawaited(
              _openRuleDialog(initialKind: DiscoverRuleKind.subscribe),
            ),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('新增关键词订阅'),
          ),
        ],
      );
    }

    if (snapshot.isEmpty) {
      return _buildNoLoadedDataEmptyState(context);
    }

    if (evaluation.visibleSubscriptionItems.isEmpty) {
      if (evaluation.hiddenSubscriptionHitCount > 0 && !_showAll) {
        return _buildEmptyStateScaffold(
          context: context,
          key: const Key('DISCOVER_SUBSCRIPTION_HIDDEN_EMPTY'),
          icon: Icons.visibility_off_outlined,
          title: '有 ${evaluation.hiddenSubscriptionHitCount} 条订阅命中被排除规则隐藏',
          subtitle: '可点击「暂看全部」临时查看被隐藏的命中项，或为其添加「优先保留例外」关键词。',
          actions: [
            ElevatedButton(
              onPressed: () {
                setState(() {
                  _showAllBySource[_source] = true;
                });
              },
              child: const Text('暂看全部'),
            ),
            OutlinedButton(
              onPressed: () => unawaited(
                _openRuleDialog(initialKind: DiscoverRuleKind.keepException),
              ),
              child: const Text('新增保留例外'),
            ),
          ],
        );
      }

      return _buildEmptyStateScaffold(
        context: context,
        key: const Key('DISCOVER_SUBSCRIPTION_NO_HITS'),
        icon: Icons.search_off_outlined,
        title: '已加载的 ${evaluation.totalCount} 条中暂无订阅命中',
        subtitle: '当前仅检查本次已加载的 ${snapshot.loadedPageCount} 页，未加载的后续分页不代表没有更新。',
        actions: [
          OutlinedButton.icon(
            onPressed: () => unawaited(
              _openRuleDialog(initialKind: DiscoverRuleKind.subscribe),
            ),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('新增订阅'),
          ),
          if (Navigator.canPop(context))
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('返回继续浏览'),
            ),
        ],
      );
    }

    final items = evaluation.visibleSubscriptionItems;
    return ListView.separated(
      key: Key('DISCOVER_SUBSCRIPTION_LIST_${_source.id}'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 20),
      itemCount:
          items.length +
          (evaluation.hiddenSubscriptionHitCount > 0 && !_showAll ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (BuildContext context, int index) {
        if (index >= items.length) {
          return _buildHiddenSubscriptionNotice(
            context: context,
            hiddenCount: evaluation.hiddenSubscriptionHitCount,
          );
        }
        return _buildComicResultCard(
          context: context,
          evaluated: items[index],
          orderIndex: index + 1,
        );
      },
    );
  }

  Widget _buildHiddenSubscriptionNotice({
    required BuildContext context,
    required int hiddenCount,
  }) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '另有 $hiddenCount 条订阅命中被排除规则隐藏',
              style: theme.textTheme.bodySmall,
            ),
            TextButton(
              onPressed: () {
                setState(() {
                  _showAllBySource[_source] = true;
                });
              },
              child: const Text('暂看全部'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRulesView({
    required BuildContext context,
    required DiscoverRuleSet rules,
  }) {
    if (_currentSourceLoadFailed) {
      return _buildLoadFailedEmptyState(context);
    }
    if (rules.isEmpty) {
      return _buildEmptyStateScaffold(
        context: context,
        key: const Key('DISCOVER_RULES_EMPTY'),
        icon: Icons.rule_folder_outlined,
        title: '「${_source.fullLabel}」暂无规则',
        subtitle: '规则为空时不会改变官网原列表。规则仅保存在本地，分别为「公开更新」和「排行榜」保存。',
        actions: [
          ElevatedButton.icon(
            onPressed: () => unawaited(_openRuleDialog()),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('新增规则'),
          ),
          if (_currentUndo != null)
            OutlinedButton.icon(
              onPressed: () => unawaited(_undoRuleChange(_source)),
              icon: const Icon(Icons.undo, size: 18),
              label: const Text('撤销清除'),
            ),
        ],
      );
    }

    final groups = <(DiscoverRuleKind, List<DiscoverRule>)>[
      (DiscoverRuleKind.subscribe, rules.subscriptions),
      (DiscoverRuleKind.exclude, rules.excludes),
      (DiscoverRuleKind.keepException, rules.keepExceptions),
    ];

    return ListView(
      key: Key('DISCOVER_RULES_LIST_${_source.id}'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ElevatedButton.icon(
              key: const Key('DISCOVER_RULES_ADD_BUTTON'),
              onPressed: () => unawaited(_openRuleDialog()),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('新增规则'),
            ),
            if (_currentUndo != null)
              OutlinedButton.icon(
                key: const Key('DISCOVER_RULES_UNDO_BUTTON'),
                onPressed: () => unawaited(_undoRuleChange(_source)),
                icon: const Icon(Icons.undo, size: 18),
                label: const Text('撤销'),
              ),
            OutlinedButton.icon(
              key: const Key('DISCOVER_RULES_CLEAR_BUTTON'),
              onPressed: () => unawaited(_clearRulesFor(_source)),
              icon: const Icon(Icons.delete_sweep_outlined, size: 18),
              label: const Text('清除全部'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        for (final (kind, list) in groups) ...[
          _buildRuleGroupSection(context: context, kind: kind, rules: list),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  Widget _buildRuleGroupSection({
    required BuildContext context,
    required DiscoverRuleKind kind,
    required List<DiscoverRule> rules,
  }) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${kind.label} (${rules.length})',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton.icon(
                  onPressed: () =>
                      unawaited(_openRuleDialog(initialKind: kind)),
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('添加'),
                ),
              ],
            ),
            Text(kind.helperText, style: theme.textTheme.bodySmall),
            if (rules.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 2),
                child: Text(
                  '暂无${kind.label}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              )
            else ...[
              const SizedBox(height: 6),
              for (final rule in rules)
                ListTile(
                  key: Key('DISCOVER_RULE_TILE_${rule.id}'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    rule.displayKeyword,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    rule.note.isEmpty
                        ? rule.target.label
                        : '${rule.target.label} · ${rule.note}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        key: Key('DISCOVER_RULE_EDIT_${rule.id}'),
                        tooltip: '编辑',
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        onPressed: () =>
                            unawaited(_openRuleDialog(editing: rule)),
                      ),
                      IconButton(
                        key: Key('DISCOVER_RULE_DELETE_${rule.id}'),
                        tooltip: '删除',
                        icon: const Icon(Icons.delete_outline, size: 18),
                        onPressed: () => unawaited(_deleteRule(rule)),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  static String? _preferenceReasonLabel(
    DiscoverRecommendation? recommendation,
  ) {
    if (recommendation == null) {
      return null;
    }
    final creators = recommendation.matchedCreators;
    final tags = recommendation.matchedPreferenceTags;
    if (recommendation.preferenceScore <= 0.0 && creators.isEmpty) {
      return null;
    }
    final parts = <String>[];
    if (creators.isNotEmpty) {
      final shownCreators = creators.take(2).join('、');
      final suffix = creators.length > 2 ? ' 等' : '';
      parts.add('关注画师：$shownCreators$suffix');
    }
    if (tags.isNotEmpty) {
      final shownTags = tags.take(2).join('、');
      final suffix = tags.length > 2 ? ' 等' : '';
      parts.add('偏好匹配：$shownTags$suffix');
    }
    if (parts.isNotEmpty) {
      return parts.join(' · ');
    }
    return '阅读偏好加权';
  }

  Widget _buildComicResultCard({
    required BuildContext context,
    required DiscoverEvaluatedItem evaluated,
    required int orderIndex,
    DiscoverRecommendation? recommendation,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final item = evaluated.item;
    final comic = item.comic;
    final subReason = evaluated.subscriptionExplanation;
    final filterReason = evaluated.filterExplanation;
    final preferenceReason = _preferenceReasonLabel(recommendation);

    final borderColor = evaluated.isExcluded
        ? colorScheme.error.withValues(alpha: 0.45)
        : (evaluated.hasSubscriptionHit
              ? colorScheme.secondary.withValues(alpha: 0.55)
              : theme.dividerColor);

    return Card(
      key: Key('DISCOVER_ITEM_${comic.id}'),
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: borderColor),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _openComicDetail(comic),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 30,
                height: 30,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colorScheme.onSurface.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '$orderIndex',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CcText(
                      comic.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${item.channelLabel} · 第${item.page}页 · ID ${comic.id}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurface.withValues(alpha: 0.68),
                      ),
                    ),
                    if (subReason != null ||
                        filterReason != null ||
                        preferenceReason != null) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          if (subReason != null)
                            _buildReasonBadge(
                              context: context,
                              text: subReason,
                              accent: colorScheme.secondary,
                            ),
                          if (filterReason != null)
                            _buildReasonBadge(
                              context: context,
                              text: filterReason,
                              accent: evaluated.isExcluded
                                  ? colorScheme.error
                                  : Colors.teal,
                            ),
                          if (preferenceReason != null)
                            _buildReasonBadge(
                              key: Key(
                                'DISCOVER_PREFERENCE_REASON_${comic.id}',
                              ),
                              context: context,
                              text: preferenceReason,
                              accent: colorScheme.primary,
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right,
                size: 20,
                color: colorScheme.onSurface.withValues(alpha: 0.5),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildReasonBadge({
    Key? key,
    required BuildContext context,
    required String text,
    required Color accent,
  }) {
    final theme = Theme.of(context);
    final bgAlpha = theme.brightness == Brightness.dark ? 0.22 : 0.12;
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: bgAlpha),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: accent.withValues(alpha: 0.45)),
      ),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          fontSize: 12,
          color: theme.colorScheme.onSurface,
        ),
      ),
    );
  }

  Widget _buildLoadFailedEmptyState(BuildContext context) {
    return _buildEmptyStateScaffold(
      context: context,
      key: Key('DISCOVER_RULES_LOAD_FAILED_${_source.id}'),
      icon: Icons.error_outline,
      title: '读取「${_source.fullLabel}」本地规则失败',
      subtitle: '为防止覆盖原有规则，已暂停新增、编辑与清除操作。请重试读取本地规则。',
      actions: [
        ElevatedButton.icon(
          key: const Key('DISCOVER_RULES_RETRY_BUTTON'),
          onPressed: () => unawaited(_loadSourceRules(_source)),
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('重试读取'),
        ),
      ],
    );
  }

  Widget _buildNoLoadedDataEmptyState(BuildContext context) {
    return _buildEmptyStateScaffold(
      context: context,
      key: Key('DISCOVER_NO_DATA_${_source.id}'),
      icon: Icons.explore_outlined,
      title: '尚未加载${_source.fullLabel}页面',
      subtitle:
          '先去浏览「${_source.fullLabel}」加载至少一页，再回到此处即可查看订阅命中与过滤结果。首次无规则不会改变官网原列表，本页不主动抓取。',
      actions: [
        if (Navigator.canPop(context))
          ElevatedButton.icon(
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.arrow_back, size: 18),
            label: const Text('先去浏览'),
          ),
        OutlinedButton.icon(
          onPressed: () => unawaited(_openRuleDialog()),
          icon: const Icon(Icons.add, size: 18),
          label: const Text('预先配置规则'),
        ),
      ],
    );
  }

  Widget _buildEmptyStateScaffold({
    required BuildContext context,
    required IconData icon,
    required String title,
    required String subtitle,
    required List<Widget> actions,
    Key? key,
  }) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return SingleChildScrollView(
          key: key,
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 72),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: (constraints.maxHeight - 88).clamp(
                0.0,
                double.infinity,
              ),
            ),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    size: 40,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.45),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    subtitle,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(
                        alpha: 0.72,
                      ),
                    ),
                  ),
                  if (actions.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: actions,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DiscoverRuleEditorDialog extends StatefulWidget {
  final DiscoverSource source;
  final DiscoverRuleSet existingRules;
  final DiscoverRule? editing;
  final DiscoverRuleKind? initialKind;
  final String Function(DiscoverRuleKind kind) nextRuleId;

  const _DiscoverRuleEditorDialog({
    required this.source,
    required this.existingRules,
    required this.editing,
    required this.initialKind,
    required this.nextRuleId,
  });

  @override
  State<_DiscoverRuleEditorDialog> createState() =>
      _DiscoverRuleEditorDialogState();
}

class _DiscoverRuleEditorDialogState extends State<_DiscoverRuleEditorDialog> {
  late DiscoverRuleKind _selectedKind;
  late DiscoverRuleTarget _selectedTarget;
  late final TextEditingController _keywordController;
  late final TextEditingController _noteController;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _selectedKind =
        widget.editing?.kind ??
        widget.initialKind ??
        DiscoverRuleKind.subscribe;
    _selectedTarget = widget.editing?.target ?? DiscoverRuleTarget.title;
    _keywordController = TextEditingController(
      text: widget.editing?.target == DiscoverRuleTarget.completed
          ? ''
          : (widget.editing?.keyword ?? ''),
    );
    _noteController = TextEditingController(text: widget.editing?.note ?? '');
  }

  List<DiscoverRuleTarget> _availableTargets() {
    final allowed = DiscoverRuleTarget.allowedFor(_selectedKind);
    if (allowed.contains(_selectedTarget)) {
      return allowed;
    }
    return <DiscoverRuleTarget>[...allowed, _selectedTarget];
  }

  @override
  void dispose() {
    _keywordController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  void _submit() {
    final String keyword;
    if (_selectedTarget == DiscoverRuleTarget.completed) {
      keyword = DiscoverRuleTarget.completed.id;
    } else {
      final rawKeyword = _keywordController.text.trim();
      if (rawKeyword.isEmpty) {
        setState(() {
          _errorText = '请输入关键词';
        });
        return;
      }
      if (_selectedTarget == DiscoverRuleTarget.workDislike) {
        final parsedId = int.tryParse(rawKeyword);
        if (parsedId == null || parsedId <= 0) {
          setState(() {
            _errorText = '请输入正整数作品 ID';
          });
          return;
        }
        keyword = parsedId.toString();
      } else {
        keyword = rawKeyword;
      }
    }
    final isDuplicate = widget.existingRules.containsDuplicateKeyword(
      kind: _selectedKind,
      keyword: keyword,
      target: _selectedTarget,
      excludingId: widget.editing?.id,
    );
    if (isDuplicate) {
      setState(() {
        _errorText = _selectedTarget == DiscoverRuleTarget.completed
            ? '同类型下已存在该规则'
            : '同类型下已存在该关键词';
      });
      return;
    }
    final rule = DiscoverRule(
      id: widget.editing?.id ?? widget.nextRuleId(_selectedKind),
      kind: _selectedKind,
      keyword: keyword,
      note: _noteController.text.trim(),
      target: _selectedTarget,
    );
    Navigator.of(context).pop(rule);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final availableTargets = _availableTargets();
    final isCompletedTarget = _selectedTarget == DiscoverRuleTarget.completed;

    return AlertDialog(
      title: Text(widget.editing == null ? '新增规则' : '编辑规则'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '作用域：${widget.source.fullLabel}（本地保存）',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final kind in DiscoverRuleKind.values)
                  ChoiceChip(
                    label: Text(kind.shortLabel),
                    selected: _selectedKind == kind,
                    onSelected: (_) {
                      setState(() {
                        _selectedKind = kind;
                        if (!DiscoverRuleTarget.allowedFor(
                          kind,
                        ).contains(_selectedTarget)) {
                          _selectedTarget = DiscoverRuleTarget.title;
                        }
                        _errorText = null;
                      });
                    },
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(_selectedKind.helperText, style: theme.textTheme.bodySmall),
            const SizedBox(height: 12),
            DropdownButtonFormField<DiscoverRuleTarget>(
              key: const Key('DISCOVER_RULE_TARGET_INPUT'),
              initialValue: _selectedTarget,
              decoration: const InputDecoration(labelText: '匹配字段'),
              items: [
                for (final target in availableTargets)
                  DropdownMenuItem(value: target, child: Text(target.label)),
              ],
              onChanged: (target) {
                if (target != null) {
                  setState(() {
                    _selectedTarget = target;
                    _errorText = null;
                  });
                }
              },
            ),
            const SizedBox(height: 12),
            if (isCompletedTarget) ...[
              Container(
                key: const Key('DISCOVER_RULE_COMPLETED_INFO'),
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: _errorText != null
                        ? cs.error
                        : cs.outlineVariant.withValues(alpha: 0.7),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.menu_book_outlined,
                        size: 18,
                        color: cs.primary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '已读至末页（本地记录匹配）',
                            style: theme.textTheme.labelLarge?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '仅匹配本地阅读历史中已读至末页的作品，无需手动输入关键词。',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (_errorText != null) ...[
                const SizedBox(height: 6),
                Text(
                  _errorText!,
                  style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
                ),
              ],
            ] else
              TextField(
                key: const Key('DISCOVER_RULE_KEYWORD_INPUT'),
                controller: _keywordController,
                autofocus: true,
                keyboardType: _selectedTarget == DiscoverRuleTarget.workDislike
                    ? TextInputType.number
                    : TextInputType.text,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: _selectedTarget == DiscoverRuleTarget.workDislike
                      ? '作品 ID'
                      : '关键词',
                  hintText: switch (_selectedTarget) {
                    DiscoverRuleTarget.workDislike => '输入正整数作品 ID（例如：123456）',
                    DiscoverRuleTarget.completed => '已读至末页（无需输入）',
                    DiscoverRuleTarget.tag => '输入详情中已知的标签文本',
                    DiscoverRuleTarget.uploader => '输入已知上传者名称或 UID',
                    DiscoverRuleTarget.seriesDislike => '输入作品标题中的系列关键词',
                    DiscoverRuleTarget.title =>
                      _selectedKind == DiscoverRuleKind.exclude
                          ? '例如：生肉、无修正、AI'
                          : '例如：汉化、作者名、社团名',
                  },
                  errorText: _errorText,
                ),
                onChanged: (_) {
                  if (_errorText != null) {
                    setState(() {
                      _errorText = null;
                    });
                  }
                },
              ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('DISCOVER_RULE_NOTE_INPUT'),
              controller: _noteController,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(
                labelText: '备注（可选）',
                hintText: '例如：作者 / 汉化组 / 系列',
              ),
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        ElevatedButton(
          key: const Key('DISCOVER_RULE_SAVE_BUTTON'),
          onPressed: _submit,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
