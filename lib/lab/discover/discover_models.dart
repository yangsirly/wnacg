import 'dart:convert';

import 'package:wnacg/basic/entities.dart';

/// Public feed source tracked by Lab Discover.
enum DiscoverSource {
  updates(id: 'updates', label: '更新', fullLabel: '公开更新'),
  rank(id: 'rank', label: '排行', fullLabel: '排行榜');

  final String id;
  final String label;
  final String fullLabel;

  const DiscoverSource({
    required this.id,
    required this.label,
    required this.fullLabel,
  });

  static DiscoverSource? fromId(String? raw) {
    switch (raw?.trim()) {
      case 'updates':
        return DiscoverSource.updates;
      case 'rank':
        return DiscoverSource.rank;
      default:
        return null;
    }
  }
}

/// Lightweight keyword rule kinds supported by Lab Discover.
enum DiscoverRuleKind {
  subscribe(
    id: 'subscribe',
    label: '关键词订阅',
    shortLabel: '订阅',
    helperText: '命中所选字段的已加载作品会汇总到「订阅命中」，多条命中只显示一次。',
  ),
  exclude(
    id: 'exclude',
    label: '排除关键词',
    shortLabel: '排除',
    helperText: '仅在所选字段有可靠本地证据时隐藏；未知信息始终保留。',
  ),
  keepException(
    id: 'keep_exception',
    label: '优先保留例外',
    shortLabel: '保留例外',
    helperText: '优先级高于排除规则；同时命中排除与例外时仍保留并说明原因。',
  );

  final String id;
  final String label;
  final String shortLabel;
  final String helperText;

  const DiscoverRuleKind({
    required this.id,
    required this.label,
    required this.shortLabel,
    required this.helperText,
  });

  static DiscoverRuleKind? fromId(String? raw) {
    switch (raw?.trim()) {
      case 'subscribe':
        return DiscoverRuleKind.subscribe;
      case 'exclude':
        return DiscoverRuleKind.exclude;
      case 'keep_exception':
        return DiscoverRuleKind.keepException;
      default:
        return null;
    }
  }
}

/// Field matched by a Discover rule. Existing persisted rules default to title.
enum DiscoverRuleTarget {
  title('title', '标题'),
  tag('tag', '已知标签'),
  uploader('uploader', '上传者'),
  completed('completed', '已读至末页'),
  workDislike('work_dislike', '作品不喜欢'),
  seriesDislike('series_dislike', '系列不喜欢');

  final String id;
  final String label;
  const DiscoverRuleTarget(this.id, this.label);

  static List<DiscoverRuleTarget> allowedFor(DiscoverRuleKind kind) {
    return switch (kind) {
      DiscoverRuleKind.subscribe ||
      DiscoverRuleKind.keepException => const <DiscoverRuleTarget>[
        DiscoverRuleTarget.title,
        DiscoverRuleTarget.tag,
        DiscoverRuleTarget.uploader,
        DiscoverRuleTarget.completed,
      ],
      DiscoverRuleKind.exclude => DiscoverRuleTarget.values,
    };
  }

  static DiscoverRuleTarget fromId(Object? raw) {
    for (final target in values) {
      if (target.id == raw?.toString()) return target;
    }
    return title;
  }
}

/// Single persisted keyword rule.
class DiscoverRule {
  final String id;
  final DiscoverRuleKind kind;
  final String keyword;
  final String note;
  final DiscoverRuleTarget target;
  final int updatedAt;

  const DiscoverRule({
    required this.id,
    required this.kind,
    required this.keyword,
    this.note = '',
    this.target = DiscoverRuleTarget.title,
    this.updatedAt = 0,
  });

  /// User-facing keyword text; displays the target label for canonical
  /// local read-to-last-page (`completed`) rules instead of the raw token.
  String get displayKeyword {
    if (target == DiscoverRuleTarget.completed &&
        keyword.trim().toLowerCase() == DiscoverRuleTarget.completed.id) {
      return target.label;
    }
    return keyword;
  }

  DiscoverRule copyWith({
    String? id,
    DiscoverRuleKind? kind,
    String? keyword,
    String? note,
    DiscoverRuleTarget? target,
    int? updatedAt,
  }) {
    return DiscoverRule(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      keyword: keyword ?? this.keyword,
      note: note ?? this.note,
      target: target ?? this.target,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'kind': kind.id,
    'keyword': keyword,
    if (target != DiscoverRuleTarget.title) 'target': target.id,
    if (note.isNotEmpty) 'note': note,
    if (updatedAt > 0) 'updatedAt': updatedAt,
  };

  static DiscoverRule? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final kind = DiscoverRuleKind.fromId(raw['kind']?.toString());
    final keyword = raw['keyword']?.toString().trim() ?? '';
    if (kind == null || keyword.isEmpty) {
      return null;
    }
    final rawId = raw['id']?.toString().trim() ?? '';
    final id = rawId.isNotEmpty ? rawId : '${kind.id}:$keyword';
    final note = raw['note']?.toString().trim() ?? '';
    final rawUpdatedAt = raw['updatedAt'];
    final updatedAt = rawUpdatedAt is int && rawUpdatedAt > 0
        ? rawUpdatedAt
        : 0;
    return DiscoverRule(
      id: id,
      kind: kind,
      keyword: keyword,
      note: note,
      target: DiscoverRuleTarget.fromId(raw['target']),
      updatedAt: updatedAt,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DiscoverRule &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          kind == other.kind &&
          keyword == other.keyword &&
          note == other.note &&
          target == other.target &&
          updatedAt == other.updatedAt;

  @override
  int get hashCode => Object.hash(id, kind, keyword, note, target, updatedAt);
}

/// Immutable per-source rule collection persisted as compact JSON in KV storage.
class DiscoverRuleSet {
  static const int schemaVersion = 1;
  static const int maxDeletedTombstones = 500;
  static const DiscoverRuleSet empty = DiscoverRuleSet._(
    <DiscoverRule>[],
    <String, int>{},
  );

  final List<DiscoverRule> rules;
  final Map<String, int> deletedAt;

  const DiscoverRuleSet._(this.rules, this.deletedAt);

  factory DiscoverRuleSet(
    Iterable<DiscoverRule> rules, {
    Map<String, int> deletedAt = const <String, int>{},
  }) {
    final normalized = <DiscoverRule>[];
    final seenIds = <String>{};
    for (final rule in rules) {
      final keyword = rule.keyword.trim();
      if (keyword.isEmpty) {
        continue;
      }
      final id = rule.id.trim().isEmpty
          ? '${rule.kind.id}:$keyword'
          : rule.id.trim();
      if (!seenIds.add(id)) {
        continue;
      }
      normalized.add(
        rule.copyWith(
          id: id,
          keyword: keyword,
          note: rule.note.trim(),
          updatedAt: rule.updatedAt > 0 ? rule.updatedAt : 0,
        ),
      );
    }
    final sanitizedDeleted = _sanitizeRuleTombstones(
      deletedAt,
      maxDeletedTombstones,
    );
    if (normalized.isEmpty && sanitizedDeleted.isEmpty) {
      return empty;
    }
    return DiscoverRuleSet._(
      List<DiscoverRule>.unmodifiable(normalized),
      Map<String, int>.unmodifiable(sanitizedDeleted),
    );
  }

  bool get isEmpty => rules.isEmpty;
  bool get isNotEmpty => rules.isNotEmpty;
  bool get hasTombstones => deletedAt.isNotEmpty;

  List<DiscoverRule> rulesOfKind(DiscoverRuleKind kind) =>
      rules.where((rule) => rule.kind == kind).toList(growable: false);

  List<DiscoverRule> get subscriptions =>
      rulesOfKind(DiscoverRuleKind.subscribe);
  List<DiscoverRule> get excludes => rulesOfKind(DiscoverRuleKind.exclude);
  List<DiscoverRule> get keepExceptions =>
      rulesOfKind(DiscoverRuleKind.keepException);

  bool get hasSubscriptions =>
      rules.any((rule) => rule.kind == DiscoverRuleKind.subscribe);
  bool get hasExcludes =>
      rules.any((rule) => rule.kind == DiscoverRuleKind.exclude);

  bool containsDuplicateKeyword({
    required DiscoverRuleKind kind,
    required String keyword,
    DiscoverRuleTarget target = DiscoverRuleTarget.title,
    String? excludingId,
  }) {
    final normalizedKeyword = keyword.trim().toLowerCase();
    if (normalizedKeyword.isEmpty) {
      return false;
    }
    for (final rule in rules) {
      if (rule.kind != kind || rule.target != target) {
        continue;
      }
      if (excludingId != null && rule.id == excludingId) {
        continue;
      }
      if (rule.keyword.trim().toLowerCase() == normalizedKeyword) {
        return true;
      }
    }
    return false;
  }

  DiscoverRuleSet withAdded(DiscoverRule rule, {int? atMs}) {
    final keyword = rule.keyword.trim();
    if (keyword.isEmpty) {
      return this;
    }
    final id = rule.id.trim().isEmpty
        ? '${rule.kind.id}:$keyword'
        : rule.id.trim();
    final stamp =
        atMs ??
        (rule.updatedAt > 0
            ? rule.updatedAt
            : DateTime.now().millisecondsSinceEpoch);
    final stampedRule = rule.copyWith(
      id: id,
      keyword: keyword,
      note: rule.note.trim(),
      updatedAt: stamp > 0 ? stamp : rule.updatedAt,
    );
    final nextDeleted = <String, int>{...deletedAt}..remove(id);
    return DiscoverRuleSet(<DiscoverRule>[
      ...rules,
      stampedRule,
    ], deletedAt: nextDeleted);
  }

  DiscoverRuleSet withUpdated(DiscoverRule updated, {int? atMs}) {
    final stamp = atMs ?? DateTime.now().millisecondsSinceEpoch;
    final stamped = updated.copyWith(
      updatedAt: stamp > 0 ? stamp : updated.updatedAt,
    );
    final next = <DiscoverRule>[
      for (final rule in rules)
        if (rule.id == updated.id) stamped else rule,
    ];
    final nextDeleted = <String, int>{...deletedAt}..remove(updated.id.trim());
    return DiscoverRuleSet(next, deletedAt: nextDeleted);
  }

  DiscoverRuleSet withRemoved(String id, {int? atMs}) {
    final trimmedId = id.trim();
    if (!rules.any((rule) => rule.id == trimmedId)) {
      return this;
    }
    final next = rules
        .where((rule) => rule.id != trimmedId)
        .toList(growable: false);
    final stamp = atMs ?? DateTime.now().millisecondsSinceEpoch;
    final nextDeleted = <String, int>{...deletedAt};
    if (trimmedId.isNotEmpty && stamp > 0) {
      nextDeleted[trimmedId] = stamp;
    }
    return DiscoverRuleSet(next, deletedAt: nextDeleted);
  }

  String encodeJson() {
    if (rules.isEmpty && deletedAt.isEmpty) {
      return '';
    }
    return jsonEncode(<String, Object?>{
      'v': schemaVersion,
      'rules': <Map<String, Object?>>[for (final rule in rules) rule.toJson()],
      if (deletedAt.isNotEmpty) 'deletedAt': deletedAt,
    });
  }

  static DiscoverRuleSet parseJsonStrict(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return empty;
    }
    final decoded = jsonDecode(trimmed);
    final Object? rawList;
    var parsedDeleted = const <String, int>{};
    if (decoded is Map) {
      rawList = decoded['rules'];
      if (decoded.containsKey('deletedAt')) {
        final rawDeleted = decoded['deletedAt'];
        if (rawDeleted is! Map) {
          throw const FormatException(
            'Discover rules deletedAt must be a JSON object',
          );
        }
        final out = <String, int>{};
        for (final entry in rawDeleted.entries) {
          final key = entry.key.toString().trim();
          final value = entry.value;
          if (key.isNotEmpty && value is int && value > 0) {
            out[key] = value;
          }
        }
        parsedDeleted = out;
      }
    } else if (decoded is List) {
      rawList = decoded;
    } else {
      throw const FormatException(
        'Discover rules payload must be a JSON object or list',
      );
    }
    if (rawList is! List) {
      throw const FormatException('Discover rules payload missing rules list');
    }
    final parsed = <DiscoverRule>[];
    for (final entry in rawList) {
      final rule = DiscoverRule.fromJson(entry);
      if (rule != null) {
        parsed.add(rule);
      }
    }
    return DiscoverRuleSet(parsed, deletedAt: parsedDeleted);
  }

  static DiscoverRuleSet decodeJson(String raw) {
    try {
      return parseJsonStrict(raw);
    } catch (_) {
      return empty;
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! DiscoverRuleSet ||
        rules.length != other.rules.length ||
        deletedAt.length != other.deletedAt.length) {
      return false;
    }
    for (var i = 0; i < rules.length; i++) {
      if (rules[i] != other.rules[i]) {
        return false;
      }
    }
    for (final entry in deletedAt.entries) {
      if (other.deletedAt[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAll(rules),
    Object.hashAllUnordered(
      deletedAt.entries.map((entry) => Object.hash(entry.key, entry.value)),
    ),
  );
}

Map<String, int> _sanitizeRuleTombstones(Map<String, int> raw, int cap) {
  if (cap <= 0 || raw.isEmpty) {
    return const <String, int>{};
  }
  final out = <String, int>{};
  for (final entry in raw.entries) {
    final key = entry.key.trim();
    if (key.isEmpty || entry.value <= 0) {
      continue;
    }
    final prev = out[key] ?? 0;
    if (entry.value > prev) {
      out[key] = entry.value;
    }
  }
  if (out.length <= cap) {
    return out;
  }
  final ranked = out.entries.toList()
    ..sort((a, b) {
      final cmp = b.value.compareTo(a.value);
      if (cmp != 0) {
        return cmp;
      }
      return a.key.compareTo(b.key);
    });
  return <String, int>{
    for (final entry in ranked.take(cap)) entry.key: entry.value,
  };
}

/// In-memory record of a comic observed from an already-loaded public page.
/// Never persisted to disk; cleared when the process exits.
class DiscoverLoadedItem {
  final String origin;
  final DiscoverSource source;
  final String channelKey;
  final String channelLabel;
  final int page;
  final ComicSimple comic;

  const DiscoverLoadedItem({
    required this.origin,
    required this.source,
    required this.channelKey,
    required this.channelLabel,
    required this.page,
    required this.comic,
  });

  /// Stable cross-origin identity: `<origin>#<comicId>`.
  String get stableKey => '$origin#${comic.id}';
}

/// Immutable snapshot of bounded in-memory items for one `(origin, source)`.
class DiscoverSourceSnapshot {
  final String origin;
  final DiscoverSource source;
  final List<DiscoverLoadedItem> items;
  final int loadedPageCount;
  final int evictedCount;

  const DiscoverSourceSnapshot({
    required this.origin,
    required this.source,
    required this.items,
    required this.loadedPageCount,
    required this.evictedCount,
  });

  bool get isEmpty => items.isEmpty;
  bool get isNotEmpty => items.isNotEmpty;
}

/// Single rule match with explanation of whether Traditional/Simplified
/// conversion was needed.
class DiscoverRuleMatch {
  final DiscoverRule rule;
  final bool viaScriptConvert;

  const DiscoverRuleMatch({required this.rule, required this.viaScriptConvert});

  String formatLabel() {
    final suffix = viaScriptConvert ? '（繁简）' : '';
    final label = rule.displayKeyword;
    if (rule.note.isNotEmpty) {
      return '$label$suffix·${rule.note}';
    }
    return '$label$suffix';
  }
}

/// Evaluation outcome for one loaded comic.
class DiscoverEvaluatedItem {
  final DiscoverLoadedItem item;
  final List<DiscoverRuleMatch> subscriptionMatches;
  final List<DiscoverRuleMatch> excludeMatches;
  final List<DiscoverRuleMatch> exceptionMatches;

  const DiscoverEvaluatedItem({
    required this.item,
    required this.subscriptionMatches,
    required this.excludeMatches,
    required this.exceptionMatches,
  });

  bool get hasSubscriptionHit => subscriptionMatches.isNotEmpty;
  bool get hasExcludeHit => excludeMatches.isNotEmpty;
  bool get isRescuedByException => hasExcludeHit && exceptionMatches.isNotEmpty;
  bool get isExcluded => hasExcludeHit && exceptionMatches.isEmpty;

  String? get subscriptionExplanation {
    if (subscriptionMatches.isEmpty) {
      return null;
    }
    final labels = subscriptionMatches.map((m) => m.formatLabel()).join('、');
    return '命中订阅：$labels';
  }

  String? get filterExplanation {
    if (isRescuedByException) {
      final keepLabels = exceptionMatches.map((m) => m.formatLabel()).join('、');
      final excludeLabels = excludeMatches
          .map((m) => m.formatLabel())
          .join('、');
      return '优先保留：$keepLabels（覆盖排除：$excludeLabels）';
    }
    if (isExcluded) {
      final excludeLabels = excludeMatches
          .map((m) => m.formatLabel())
          .join('、');
      return '已按排除隐藏：$excludeLabels';
    }
    return null;
  }
}

/// Full evaluation summary for one source snapshot + rule set.
class DiscoverEvaluationResult {
  final List<DiscoverEvaluatedItem> allItems;
  final List<DiscoverEvaluatedItem> visibleFilteredItems;
  final List<DiscoverEvaluatedItem> visibleSubscriptionItems;
  final int totalCount;
  final int excludedCount;
  final int rescuedCount;
  final int totalSubscriptionHitCount;
  final int hiddenSubscriptionHitCount;
  final bool usedZhConverter;

  const DiscoverEvaluationResult({
    required this.allItems,
    required this.visibleFilteredItems,
    required this.visibleSubscriptionItems,
    required this.totalCount,
    required this.excludedCount,
    required this.rescuedCount,
    required this.totalSubscriptionHitCount,
    required this.hiddenSubscriptionHitCount,
    required this.usedZhConverter,
  });
}
