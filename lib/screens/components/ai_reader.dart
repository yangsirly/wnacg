import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/backend/cache.dart' as image_cache;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart';

import 'ai_overlay.dart';
import 'images.dart' show ImageAutoRetryScheduler, targetGalleryDecodeSize;
import 'reader_dark_sheet.dart';

typedef AiCacheImageFn = Future<CacheImageResult> Function(String url);
typedef AiRenderTranslationFn =
    Future<ui.Image> Function(
      ui.Image source,
      List<Map<String, dynamic>> boxes, {
      required bool simplified,
      required double scale,
    });
typedef AiTextConverterFn = String Function(String text);
typedef AiPageKeyFn = String Function(String url);
typedef AiLoginLauncher = Future<bool> Function(BuildContext context);

bool _defaultSimplifiedForConvertMode(ContentConvertMode mode) {
  switch (mode) {
    case ContentConvertMode.s2t:
      return false;
    case ContentConvertMode.t2s:
    case ContentConvertMode.off:
      return true;
  }
}

String _currentSiteHostSafe() {
  try {
    return host;
  } catch (_) {
    return defaultSiteHost;
  }
}

/// Minimal transport interface used by [AiReaderScope] so tests can inject
/// fakes without depending on uncontracted members of [AiApi].
abstract class AiReaderClient {
  Future<Map<String, dynamic>> status(AiKind kind);
  Future<Map<String, dynamic>> request(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
  });
  Future<Map<String, dynamic>> result(AiKind kind);
  void close();
}

/// Optional extension of [AiReaderClient] for transports that accept an
/// [account.AccountSessionToken] write-freshness guard.
abstract class AiSessionAwareReaderClient implements AiReaderClient {
  Future<Map<String, dynamic>> requestForSession(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
    account.AccountSessionToken? expectedSession,
  });
}

class _AiApiAdapter implements AiSessionAwareReaderClient {
  final AiApi _api;
  _AiApiAdapter(this._api);

  @override
  Future<Map<String, dynamic>> status(AiKind kind) => _api.status(kind);
  @override
  Future<Map<String, dynamic>> request(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
  }) => _api.request(kind, style: style, pool: pool);
  @override
  Future<Map<String, dynamic>> requestForSession(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
    account.AccountSessionToken? expectedSession,
  }) => _api.request(
    kind,
    style: style,
    pool: pool,
    expectedSession: expectedSession,
  );
  @override
  Future<Map<String, dynamic>> result(AiKind kind) => _api.result(kind);
  @override
  void close() => _api.close();
}

enum AiTaskState {
  idle,
  none,
  login,
  unavailable,
  queued,
  running,
  done,
  failed,
  maint,
  pool,
  unknown,
}

AiTaskState parseAiTaskState(Object? raw) {
  if (raw == null) return AiTaskState.idle;
  switch (raw.toString().trim().toLowerCase()) {
    case '':
      return AiTaskState.idle;
    case 'none':
      return AiTaskState.none;
    case 'login':
      return AiTaskState.login;
    case 'unavailable':
      return AiTaskState.unavailable;
    case 'queued':
      return AiTaskState.queued;
    case 'running':
      return AiTaskState.running;
    case 'done':
      return AiTaskState.done;
    case 'failed':
      return AiTaskState.failed;
    case 'maint':
      return AiTaskState.maint;
    case 'pool':
      return AiTaskState.pool;
    default:
      return AiTaskState.unknown;
  }
}

@immutable
class AiQuota {
  final int? remaining;
  final int? limit;
  final int? used;
  final String? rawText;

  const AiQuota({this.remaining, this.limit, this.used, this.rawText});

  bool get isKnown => remaining != null && remaining! >= 0;

  static AiQuota? fromRaw(Object? raw) {
    if (raw == null) return null;
    final direct = _parseInt(raw);
    if (direct != null) return AiQuota(remaining: direct);
    if (raw is String) {
      final t = raw.trim();
      return t.isEmpty ? null : AiQuota(rawText: t);
    }
    if (raw is Map) {
      var remaining = _firstInt(raw, const [
        'remaining',
        'left',
        'remain',
        'available',
        'balance',
        'pages',
        'count',
        'quota',
      ]);
      final limit = _firstInt(raw, const [
        'limit',
        'total',
        'max',
        'daily_limit',
      ]);
      final used = _firstInt(raw, const ['used', 'consumed']);
      if (remaining == null && limit != null && used != null) {
        remaining = (limit - used).clamp(0, limit);
      }
      if (remaining == null) {
        final free = _parseInt(raw['free']);
        final paid = _parseInt(raw['paid']);
        if (free != null || paid != null) {
          remaining = (free ?? 0) + (paid ?? 0);
        }
      }
      final summary = remaining == null && raw.isNotEmpty
          ? raw.entries.map((e) => '${e.key}:${e.value}').join(', ')
          : null;
      return AiQuota(
        remaining: remaining,
        limit: limit,
        used: used,
        rawText: summary,
      );
    }
    return null;
  }

  String? displayLabel() {
    if (remaining != null && limit != null) return '额度 $remaining/$limit';
    if (remaining != null) return '剩余额度 $remaining';
    if (rawText != null && rawText!.isNotEmpty) return '额度 $rawText';
    return null;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AiQuota &&
          runtimeType == other.runtimeType &&
          remaining == other.remaining &&
          limit == other.limit &&
          used == other.used &&
          rawText == other.rawText;

  @override
  int get hashCode => Object.hash(remaining, limit, used, rawText);
}

@immutable
class AiColorStyle {
  final String key;
  final String label;
  final String shortLabel;
  final String? description;

  const AiColorStyle({
    required this.key,
    required this.label,
    required this.shortLabel,
    this.description,
  });

  static AiColorStyle? fromRaw(Object? raw) {
    if (raw is! Map) return null;
    final key = _parseSafeStyleKey(raw['key']);
    if (key == null) return null;
    final label = _sanitizeFeedbackText(raw['label'] ?? raw['name']) ?? key;
    final shortLabel = _sanitizeFeedbackText(raw['short']) ?? label;
    final description = _sanitizeFeedbackText(
      raw['desc'] ?? raw['description'],
    );
    return AiColorStyle(
      key: key,
      label: label,
      shortLabel: shortLabel,
      description: description,
    );
  }

  static AiColorStyle fallbackForKey(String key) {
    final normalized = _parseSafeStyleKey(key) ?? 'default';
    if (normalized == 'lighting') {
      return const AiColorStyle(key: 'lighting', label: '光影', shortLabel: '光影');
    }
    if (normalized == 'default') {
      return const AiColorStyle(
        key: 'default',
        label: '厚涂（默认）',
        shortLabel: '厚涂',
      );
    }
    return AiColorStyle(
      key: normalized,
      label: normalized,
      shortLabel: normalized,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AiColorStyle &&
          runtimeType == other.runtimeType &&
          key == other.key &&
          label == other.label &&
          shortLabel == other.shortLabel &&
          description == other.description;

  @override
  int get hashCode => Object.hash(key, label, shortLabel, description);
}

@immutable
class AiFeatureStatus {
  final AiKind? kind;
  final bool ok;
  final AiTaskState state;
  final bool maint;
  final String? maintMessage;
  final AiQuota? quota;
  final int? total;
  final int? pages;
  final int? need;
  final int? needPages;
  final int? donePages;
  final int? coloredPages;
  final int? skipPages;
  final int? freeQuota;
  final int? paidQuota;
  final bool? eligible;
  final int? newAccountWait;
  final int? dailyGift;
  final int? refill;
  final int? ahead;
  final int? etaSeconds;
  final String? progress;
  final int? poolGot;
  final int? poolDays;
  final int? poolMine;
  final int? poolContributed;
  final bool poolFinished;
  final String? style;
  final List<AiColorStyle> styles;
  final String? message;
  final bool loading;
  final bool requesting;
  final String? error;

  const AiFeatureStatus({
    this.kind,
    this.ok = true,
    this.state = AiTaskState.idle,
    this.maint = false,
    this.maintMessage,
    this.quota,
    this.total,
    this.pages,
    this.need,
    this.needPages,
    this.donePages,
    this.coloredPages,
    this.skipPages,
    this.freeQuota,
    this.paidQuota,
    this.eligible,
    this.newAccountWait,
    this.dailyGift,
    this.refill,
    this.ahead,
    this.etaSeconds,
    this.progress,
    this.poolGot,
    this.poolDays,
    this.poolMine,
    this.poolContributed,
    this.poolFinished = false,
    this.style,
    this.styles = const <AiColorStyle>[],
    this.message,
    this.loading = false,
    this.requesting = false,
    this.error,
  });

  bool get isActiveTask =>
      state == AiTaskState.queued || state == AiTaskState.running;

  /// Whether the service is currently in maintenance mode, either via
  /// `state == 'maint'` or top-level `maint: 1/true` (which can coexist with
  /// `done`, `none`, `failed`, or `pool`).
  bool get isMaintenance => maint || state == AiTaskState.maint;

  /// Matches site `mtr.js` `isStyleLocked()` rule: style is locked once a
  /// color task is `done`, `running`, `queued`, `pool`, or `failed` with
  /// partial `done_pages > 0`.
  bool get isStyleLocked =>
      state == AiTaskState.done ||
      state == AiTaskState.running ||
      state == AiTaskState.queued ||
      state == AiTaskState.pool ||
      (state == AiTaskState.failed && (donePages ?? 0) > 0);

  bool get hasNewAccountWait => (newAccountWait ?? 0) > 0;

  /// Whether color submission is blocked due to account eligibility or new
  /// account waiting period without sufficient paid/exchanged quota.
  bool get isEligibilityBlocked {
    if (kind != AiKind.color) return false;
    final cost = requiredCost;
    final hasSufficientPaid =
        paidQuota != null &&
        paidQuota! > 0 &&
        (cost == null || paidQuota! >= cost);
    if (eligible == false && !hasSufficientPaid) {
      return true;
    }
    if (hasNewAccountWait && !hasSufficientQuota) {
      return true;
    }
    return false;
  }

  /// True when colorization completed with 0 colored pages and >0 skipped
  /// full-color/text-only pages (all original pages preserved).
  bool get isAllSkippedColor =>
      kind == AiKind.color &&
      state == AiTaskState.done &&
      coloredPages == 0 &&
      (skipPages ?? 0) > 0;

  /// Actually colored page count, falling back to [donePages] per `mtr.js`.
  int? get effectiveColoredPages => coloredPages ?? donePages;

  /// Resolves display metadata for [key] from server [styles] with safe
  /// fallback labels matching `mtr.js`.
  AiColorStyle styleInfoFor(String? key) {
    final target = _parseSafeStyleKey(key) ?? style ?? 'default';
    for (final item in styles) {
      if (item.key == target) return item;
    }
    if (styles.isNotEmpty) return styles.first;
    return AiColorStyle.fallbackForKey(target);
  }

  /// Resolves the active/default style key following `mtr.js` `setColorState`:
  /// locked tasks keep server [style]; unlocked tasks preserve [preferred] if
  /// still listed in [styles], else `'default'` if listed, else `styles[0].key`.
  String resolveDefaultStyleKey({String? preferred}) {
    if (isStyleLocked) {
      return style ?? 'default';
    }
    if (styles.isNotEmpty) {
      final cleanPreferred = _parseSafeStyleKey(preferred);
      if (cleanPreferred != null &&
          styles.any((AiColorStyle s) => s.key == cleanPreferred)) {
        return cleanPreferred;
      }
      if (styles.any((AiColorStyle s) => s.key == 'default')) {
        return 'default';
      }
      return styles.first.key;
    }
    final cleanPreferred = _parseSafeStyleKey(preferred);
    if (cleanPreferred != null) return cleanPreferred;
    return style ?? 'default';
  }

  /// Comic page count reported by the endpoint.
  ///
  /// For [AiKind.color] and [AiKind.translation], `total` is never treated as
  /// page count (in color responses `total` is the user's quota balance).
  /// When [kind] is `null` (legacy generic payloads), falls back to `total`.
  int? get pageCount {
    if (kind == AiKind.color || kind == AiKind.translation) {
      return (pages != null && pages! > 0) ? pages : null;
    }
    return pages ?? total;
  }

  /// Explicit consumption required to run this task, or `null` if unknown.
  ///
  /// [donePages] represents progress only and is never subtracted from cost.
  int? get requiredCost {
    switch (kind) {
      case AiKind.color:
        if (needPages != null && needPages! > 0) return needPages;
        if (pages != null && pages! > 0) return pages;
        return null;
      case AiKind.translation:
        if (pages != null && pages! > 0) return pages;
        if (need != null && need! > 0) return need;
        return null;
      case null:
        if (needPages != null && needPages! > 0) return needPages;
        if (need != null && need! >= 0) return need;
        if (pages != null && pages! > 0) return pages;
        if (total != null && total! > 0) return total;
        return null;
    }
  }

  bool get hasClearQuota => quota?.isKnown ?? false;

  bool get hasClearCost {
    final cost = requiredCost;
    if (cost == null) return false;
    return cost == 0
        ? (kind == null && need == 0 && (pageCount ?? 0) > 0)
        : cost > 0;
  }

  bool get hasSufficientQuota =>
      hasClearQuota && hasClearCost && quota!.remaining! >= requiredCost!;

  /// Explicit crowdfunding target pages when in [AiTaskState.pool] for color.
  /// Never guessed when missing from the server payload.
  int? get poolNeed =>
      (kind == AiKind.color &&
          state == AiTaskState.pool &&
          need != null &&
          need! > 0)
      ? need
      : null;

  /// Remaining pages needed to fill an active color crowdfunding pool, or
  /// `null` when required pool fields (`need` / `got`) are missing.
  int? get poolRemaining {
    final target = poolNeed;
    if (target == null || poolGot == null) return null;
    final rem = target - poolGot!;
    return rem <= 0 ? 0 : rem;
  }

  /// True when a color task is `none` or `failed` and the user has partial
  /// positive quota (`1 <= total < requiredCost`), matching site `mtr.js`
  /// crowdfunding initiation rules.
  bool get isColorPoolInitiation =>
      kind == AiKind.color &&
      (state == AiTaskState.none || state == AiTaskState.failed) &&
      hasClearQuota &&
      hasClearCost &&
      quota!.remaining! >= 1 &&
      quota!.remaining! < requiredCost!;

  /// Exact quota pages that an explicit manual color pool contribution (`pool=1`)
  /// will spend per site `mtr.js`, or `null` when unavailable/unclear.
  int? get colorPoolContributionCost {
    if (kind != AiKind.color || !hasClearQuota) return null;
    final balance = quota!.remaining!;
    if (balance < 1) return null;
    if (state == AiTaskState.pool) {
      final rem = poolRemaining;
      if (rem == null || rem <= 0) return null;
      return balance < rem ? balance : rem;
    }
    if (isColorPoolInitiation) {
      return balance;
    }
    return null;
  }

  /// Whether the color style is unambiguous before a pool contribution.
  bool get hasClearColorPoolStyle {
    if (kind != AiKind.color) return false;
    if (isStyleLocked) {
      if (style != null) return true;
      return styles.length <= 1;
    }
    return true;
  }

  /// Whether color pool contribution is blocked by account eligibility or
  /// new-account waiting period without sufficient paid-only quota.
  bool get isColorPoolEligibilityBlocked {
    if (kind != AiKind.color) return false;
    final cost = colorPoolContributionCost;
    final hasSufficientPaidOnly =
        paidQuota != null &&
        paidQuota! > 0 &&
        (freeQuota ?? 0) == 0 &&
        (cost == null || paidQuota! >= cost);
    if (eligible == false && !hasSufficientPaidOnly) {
      return true;
    }
    if (hasNewAccountWait && !hasSufficientPaidOnly) {
      return true;
    }
    return false;
  }

  /// Whether explicit manual color crowdfunding contribution (`pool=1`) is
  /// currently eligible based on server status (still requires active login,
  /// fresh non-expired snapshot, and explicit secondary confirmation).
  bool get canContributeColorPool =>
      kind == AiKind.color &&
      ok &&
      !isMaintenance &&
      !isColorPoolEligibilityBlocked &&
      hasClearColorPoolStyle &&
      (colorPoolContributionCost ?? 0) > 0 &&
      !loading &&
      !requesting;

  /// Strictly forbids normal full-book generation requests for error payloads
  /// (`ok: 0`), maintenance (`state == maint` or top-level `maint: 1/true`),
  /// eligibility/wait blocks, pool/crowdfund, unavailable, login, unclear
  /// quota/cost, or insufficient quota.
  bool get canRequest =>
      ok &&
      !isMaintenance &&
      !isEligibilityBlocked &&
      (state == AiTaskState.none || state == AiTaskState.failed) &&
      hasClearQuota &&
      hasClearCost &&
      hasSufficientQuota &&
      !loading &&
      !requesting;

  static AiFeatureStatus fromJson(Map<String, dynamic> json, {AiKind? kind}) {
    final map = _unwrapPayload(json);
    final hasExplicitOk = map.containsKey('ok') && map['ok'] != null;
    final okFalse = hasExplicitOk && _isFalsyFlag(map['ok']);
    final okTrue = hasExplicitOk && _isTruthyFlag(map['ok']);
    final loginFlag = _isTruthyFlag(map['login']);

    final rawErrText = _parseNonEmptyString(map['err'] ?? map['error']);
    final isNoLoginErr =
        rawErrText != null && rawErrText.toUpperCase() == 'NO_LOGIN';

    var parsedState = parseAiTaskState(map['state']);
    if ((okFalse && (loginFlag || isNoLoginErr)) ||
        (!okTrue &&
            parsedState == AiTaskState.idle &&
            (loginFlag || isNoLoginErr))) {
      parsedState = AiTaskState.login;
    }

    final parsedMaint =
        parsedState == AiTaskState.maint || _isTruthyFlag(map['maint']);
    if (parsedState == AiTaskState.idle && parsedMaint) {
      parsedState = AiTaskState.maint;
    }

    final sanitizedErr = _sanitizeFeedbackText(map['err'] ?? map['error']);
    final sanitizedMsg = _sanitizeFeedbackText(
      map['message'] ?? map['msg'] ?? map['reason'],
    );
    final sanitizedMaintMsg =
        _sanitizeFeedbackText(map['maint_msg']) ??
        (parsedState == AiTaskState.maint
            ? (sanitizedMsg ?? sanitizedErr)
            : null);

    final effectiveErr =
        (sanitizedErr != null && sanitizedErr.toUpperCase() == 'NO_LOGIN')
        ? null
        : sanitizedErr;
    final effectiveMsg =
        (sanitizedMsg != null && sanitizedMsg.toUpperCase() == 'NO_LOGIN')
        ? null
        : sanitizedMsg;

    final hasErrorPayload =
        okFalse ||
        (!okTrue && parsedState == AiTaskState.idle && effectiveErr != null);
    final isOk = !hasErrorPayload;

    if (hasErrorPayload && parsedState == AiTaskState.idle) {
      parsedState = AiTaskState.unavailable;
    }

    String? statusError;
    String? statusMessage;
    if (parsedState == AiTaskState.login) {
      statusError = null;
      statusMessage = effectiveErr ?? effectiveMsg;
    } else if (parsedState == AiTaskState.maint && !okFalse) {
      statusError = null;
      statusMessage =
          (effectiveMsg != null && effectiveMsg != sanitizedMaintMsg)
          ? effectiveMsg
          : null;
    } else if (hasErrorPayload) {
      statusError = effectiveErr ?? effectiveMsg ?? '请求失败，请稍后重试';
      statusMessage = (effectiveMsg != null && effectiveMsg != statusError)
          ? effectiveMsg
          : null;
    } else {
      statusError = null;
      final candidateMsg = effectiveMsg ?? effectiveErr;
      statusMessage =
          (candidateMsg != null && candidateMsg != sanitizedMaintMsg)
          ? candidateMsg
          : null;
    }

    // Site script semantics:
    // - translation: `quota` is balance (+ optional top-level `limit`), `pages`
    //   is required cost.
    // - color: `total` is balance (never page count), `need_pages > 0` else
    //   `pages` is required cost.
    final rawQuota = kind == AiKind.color ? map['total'] : map['quota'];
    var parsedQuota = AiQuota.fromRaw(rawQuota);
    if (kind == AiKind.translation &&
        parsedQuota != null &&
        parsedQuota.limit == null) {
      final topLimit = _parseInt(map['limit']);
      if (topLimit != null && topLimit > 0) {
        parsedQuota = AiQuota(
          remaining: parsedQuota.remaining,
          limit: topLimit,
          used: parsedQuota.used,
          rawText: parsedQuota.rawText,
        );
      }
    }

    final rawDonePages = _parseInt(map['done_pages'] ?? map['donePages']);
    final rawColoredPages = _parseInt(
      map['colored_pages'] ?? map['coloredPages'],
    );
    final rawSkipPages = _parseInt(map['skip_pages'] ?? map['skipPages']);
    final rawFreeQuota = _parseInt(map['free']);
    final rawPaidQuota = _parseInt(map['paid']);
    final parsedEligible = _parseOptionalBool(map['eligible']);
    final parsedNewAccountWait = _parseWaitFlag(map['new_account_wait']);
    final rawDailyGift = _parseInt(map['daily_gift'] ?? map['monthly_gift']);
    final rawRefill = _parseInt(map['refill']);
    final rawAhead = _parseInt(map['ahead']);
    final rawEta = _parseInt(map['eta']);
    final parsedProgress = _sanitizeFeedbackText(map['progress']);
    final rawPoolGot = _parseInt(map['got']);
    final rawDays = _parseInt(map['days']);
    final rawPoolDaysField = _parseInt(map['pool_days']);
    final parsedPoolDays = (rawDays != null && rawDays > 0)
        ? rawDays
        : ((rawPoolDaysField != null && rawPoolDaysField > 0)
              ? rawPoolDaysField
              : null);
    final rawPoolMine = _parseInt(map['mine']);
    final rawPoolContributed = _parseInt(map['contributed']);
    final parsedPoolFinished = _isTruthyFlag(map['finished']);
    final parsedStyle = _parseSafeStyleKey(map['style']);
    final parsedStyles = _parseColorStyles(map['styles']);

    return AiFeatureStatus(
      kind: kind,
      ok: isOk,
      state: parsedState,
      maint: parsedMaint,
      maintMessage: sanitizedMaintMsg,
      quota: parsedQuota,
      total: _parseInt(map['total']),
      pages: _parseInt(map['pages']),
      need: _parseInt(map['need']),
      needPages: _parseInt(map['need_pages'] ?? map['needPages']),
      donePages: (rawDonePages != null && rawDonePages >= 0)
          ? rawDonePages
          : null,
      coloredPages: (rawColoredPages != null && rawColoredPages >= 0)
          ? rawColoredPages
          : null,
      skipPages: (rawSkipPages != null && rawSkipPages >= 0)
          ? rawSkipPages
          : null,
      freeQuota: (rawFreeQuota != null && rawFreeQuota >= 0)
          ? rawFreeQuota
          : null,
      paidQuota: (rawPaidQuota != null && rawPaidQuota >= 0)
          ? rawPaidQuota
          : null,
      eligible: parsedEligible,
      newAccountWait: parsedNewAccountWait,
      dailyGift: (rawDailyGift != null && rawDailyGift > 0)
          ? rawDailyGift
          : null,
      refill: (rawRefill != null && rawRefill > 0) ? rawRefill : null,
      ahead: (rawAhead != null && rawAhead >= 0) ? rawAhead : null,
      etaSeconds: (rawEta != null && rawEta > 0) ? rawEta : null,
      progress: parsedProgress,
      poolGot: (rawPoolGot != null && rawPoolGot >= 0) ? rawPoolGot : null,
      poolDays: parsedPoolDays,
      poolMine: (rawPoolMine != null && rawPoolMine >= 0) ? rawPoolMine : null,
      poolContributed: (rawPoolContributed != null && rawPoolContributed > 0)
          ? rawPoolContributed
          : null,
      poolFinished: parsedPoolFinished,
      style: parsedStyle,
      styles: parsedStyles,
      message: statusMessage,
      error: statusError,
    );
  }

  AiFeatureStatus copyWith({
    AiKind? kind,
    bool? ok,
    AiTaskState? state,
    bool? maint,
    String? maintMessage,
    bool clearMaintMessage = false,
    AiQuota? quota,
    bool clearQuota = false,
    int? total,
    int? pages,
    int? need,
    int? needPages,
    int? donePages,
    int? coloredPages,
    int? skipPages,
    int? freeQuota,
    int? paidQuota,
    bool? eligible,
    int? newAccountWait,
    int? dailyGift,
    int? refill,
    int? ahead,
    int? etaSeconds,
    String? progress,
    int? poolGot,
    int? poolDays,
    int? poolMine,
    int? poolContributed,
    bool? poolFinished,
    String? style,
    List<AiColorStyle>? styles,
    String? message,
    bool clearMessage = false,
    bool? loading,
    bool? requesting,
    String? error,
    bool clearError = false,
  }) {
    return AiFeatureStatus(
      kind: kind ?? this.kind,
      ok: ok ?? this.ok,
      state: state ?? this.state,
      maint: maint ?? this.maint,
      maintMessage: clearMaintMessage
          ? null
          : (maintMessage ?? this.maintMessage),
      quota: clearQuota ? null : (quota ?? this.quota),
      total: total ?? this.total,
      pages: pages ?? this.pages,
      need: need ?? this.need,
      needPages: needPages ?? this.needPages,
      donePages: donePages ?? this.donePages,
      coloredPages: coloredPages ?? this.coloredPages,
      skipPages: skipPages ?? this.skipPages,
      freeQuota: freeQuota ?? this.freeQuota,
      paidQuota: paidQuota ?? this.paidQuota,
      eligible: eligible ?? this.eligible,
      newAccountWait: newAccountWait ?? this.newAccountWait,
      dailyGift: dailyGift ?? this.dailyGift,
      refill: refill ?? this.refill,
      ahead: ahead ?? this.ahead,
      etaSeconds: etaSeconds ?? this.etaSeconds,
      progress: progress ?? this.progress,
      poolGot: poolGot ?? this.poolGot,
      poolDays: poolDays ?? this.poolDays,
      poolMine: poolMine ?? this.poolMine,
      poolContributed: poolContributed ?? this.poolContributed,
      poolFinished: poolFinished ?? this.poolFinished,
      style: style ?? this.style,
      styles: styles ?? this.styles,
      message: clearMessage ? null : (message ?? this.message),
      loading: loading ?? this.loading,
      requesting: requesting ?? this.requesting,
      error: clearError ? null : (error ?? this.error),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AiFeatureStatus &&
          runtimeType == other.runtimeType &&
          kind == other.kind &&
          ok == other.ok &&
          state == other.state &&
          maint == other.maint &&
          maintMessage == other.maintMessage &&
          quota == other.quota &&
          total == other.total &&
          pages == other.pages &&
          need == other.need &&
          needPages == other.needPages &&
          donePages == other.donePages &&
          coloredPages == other.coloredPages &&
          skipPages == other.skipPages &&
          freeQuota == other.freeQuota &&
          paidQuota == other.paidQuota &&
          eligible == other.eligible &&
          newAccountWait == other.newAccountWait &&
          dailyGift == other.dailyGift &&
          refill == other.refill &&
          ahead == other.ahead &&
          etaSeconds == other.etaSeconds &&
          progress == other.progress &&
          poolGot == other.poolGot &&
          poolDays == other.poolDays &&
          poolMine == other.poolMine &&
          poolContributed == other.poolContributed &&
          poolFinished == other.poolFinished &&
          style == other.style &&
          listEquals(styles, other.styles) &&
          message == other.message &&
          loading == other.loading &&
          requesting == other.requesting &&
          error == other.error;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    kind,
    ok,
    state,
    maint,
    maintMessage,
    quota,
    total,
    pages,
    need,
    needPages,
    donePages,
    coloredPages,
    skipPages,
    freeQuota,
    paidQuota,
    eligible,
    newAccountWait,
    dailyGift,
    refill,
    ahead,
    etaSeconds,
    progress,
    poolGot,
    poolDays,
    poolMine,
    poolContributed,
    poolFinished,
    style,
    Object.hashAll(styles),
    message,
    loading,
    requesting,
    error,
  ]);
}

/// User-visible, sanitized summary explaining why AI colorized page(s) safely
/// fell back to the original image due to a URL security-policy failure.
@immutable
class AiColorCdnFallback {
  final List<String> untrustedHosts;
  final bool hasUnsafeUrl;
  final int blockedPages;
  final int totalColorPages;

  const AiColorCdnFallback({
    this.untrustedHosts = const <String>[],
    this.hasUnsafeUrl = false,
    this.blockedPages = 0,
    this.totalColorPages = 0,
  });

  bool get isAllBlocked =>
      totalColorPages > 0 && blockedPages >= totalColorPages;

  String displayMessage() {
    if (totalColorPages > 0 &&
        blockedPages > 0 &&
        blockedPages < totalColorPages) {
      return '部分上色图暂时无法显示（$blockedPages/$totalColorPages 页），对应页面已显示原图。';
    }
    return '上色图暂时无法显示，已自动显示原图。';
  }

  AiColorCdnFallback mergeRuntimeBlock(AiColorImageUrlCheck check) {
    final hosts = <String>{...untrustedHosts};
    var unsafe = hasUnsafeUrl;
    if (check.blockReason == AiColorImageBlockReason.untrustedCdnHost &&
        check.host != null &&
        check.host!.isNotEmpty) {
      hosts.add(check.host!);
    } else {
      unsafe = true;
    }
    final sorted = hosts.toList()..sort();
    return AiColorCdnFallback(
      untrustedHosts: List<String>.unmodifiable(sorted),
      hasUnsafeUrl: unsafe,
      blockedPages: blockedPages,
      totalColorPages: totalColorPages,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AiColorCdnFallback &&
          runtimeType == other.runtimeType &&
          listEquals(untrustedHosts, other.untrustedHosts) &&
          hasUnsafeUrl == other.hasUnsafeUrl &&
          blockedPages == other.blockedPages &&
          totalColorPages == other.totalColorPages;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(untrustedHosts),
    hasUnsafeUrl,
    blockedPages,
    totalColorPages,
  );
}

/// Failures of an existing result, never an indication to generate a new one.
enum AiPageFailure { colorLoad, colorBlocked, translationPaint }

/// Immutable snapshot of per-book AI translation and colorization state.
@immutable
class AiReaderState {
  final int aid;
  final bool translationAvailable;
  final bool translationEnabled;
  final bool colorEnabled;
  final bool simplified;
  final ContentConvertMode contentConvertMode;
  final double fontScale;
  final String selectedColorStyle;
  final AiFeatureStatus translationStatus;
  final AiFeatureStatus colorStatus;
  final Map<String, List<Map<String, dynamic>>> translationPages;
  final Map<String, String> colorPages;
  final bool loggedIn;
  final AiColorCdnFallback? colorCdnFallback;
  final String? siteHost;
  final DateTime? colorStatusFetchedAt;
  final Map<String, Set<AiPageFailure>> pageFailures;
  final Map<String, int> pageRetryVersions;
  final Set<String> retryingPages;
  final Object? _pageCacheScope;
  final void Function(AiPageImageProvider, Set<AiPageFailure>)? _onPageResult;
  final void Function(AiColorImageUrlCheck check)? _onColorCdnBlocked;

  const AiReaderState({
    required this.aid,
    this.translationAvailable = true,
    this.translationEnabled = false,
    this.colorEnabled = false,
    this.simplified = true,
    this.contentConvertMode = ContentConvertMode.off,
    this.fontScale = 1.0,
    this.selectedColorStyle = 'default',
    this.translationStatus = const AiFeatureStatus(kind: AiKind.translation),
    this.colorStatus = const AiFeatureStatus(kind: AiKind.color),
    this.translationPages = const <String, List<Map<String, dynamic>>>{},
    this.colorPages = const <String, String>{},
    this.loggedIn = false,
    this.colorCdnFallback,
    this.siteHost,
    this.colorStatusFetchedAt,
    this.pageFailures = const <String, Set<AiPageFailure>>{},
    this.pageRetryVersions = const <String, int>{},
    this.retryingPages = const <String>{},
    Object? pageCacheScope,
    void Function(AiPageImageProvider, Set<AiPageFailure>)? onPageResult,
    void Function(AiColorImageUrlCheck check)? onColorCdnBlocked,
  }) : _pageCacheScope = pageCacheScope,
       _onPageResult = onPageResult,
       _onColorCdnBlocked = onColorCdnBlocked;

  Set<AiPageFailure> failuresFor(String url) => <AiPageFailure>{
    for (final failure in pageFailures[url] ?? const <AiPageFailure>{})
      if (failure == AiPageFailure.translationPaint
          ? translationAvailable && translationEnabled
          : colorEnabled)
        failure,
  };

  bool get enabled =>
      (translationAvailable && translationEnabled) || colorEnabled;

  /// Effective color style key shown in UI: server locked style when locked,
  /// otherwise the user's selected (or default) style.
  String get activeColorStyle => colorStatus.isStyleLocked
      ? (colorStatus.style ?? 'default')
      : selectedColorStyle;

  /// Effective conversion direction applied to AI translation text.
  ///
  /// Only applies global `ccConvert` when its direction matches [simplified],
  /// so a user's manual script override is never reverted by an opposing global
  /// setting.
  ContentConvertMode get effectiveContentConvertMode {
    if (contentConvertMode == ContentConvertMode.s2t && !simplified) {
      return ContentConvertMode.s2t;
    }
    if (contentConvertMode == ContentConvertMode.t2s && simplified) {
      return ContentConvertMode.t2s;
    }
    return ContentConvertMode.off;
  }

  bool isEnabled(AiKind kind) => kind == AiKind.translation
      ? (translationAvailable && translationEnabled)
      : colorEnabled;

  AiFeatureStatus statusFor(AiKind kind) =>
      kind == AiKind.translation ? translationStatus : colorStatus;

  String? colorUrlFor(String url, {AiPageKeyFn? keyFn}) {
    if (!colorEnabled || colorPages.isEmpty) return null;
    return _lookupByKeyVariants(
      colorPages,
      _resolveLookupKey(url, keyFn ?? aiPageKey),
    );
  }

  List<Map<String, dynamic>>? translationBoxesFor(
    String url, {
    AiPageKeyFn? keyFn,
  }) {
    if (!translationAvailable ||
        !translationEnabled ||
        translationPages.isEmpty) {
      return null;
    }
    final boxes = _lookupByKeyVariants(
      translationPages,
      _resolveLookupKey(url, keyFn ?? aiPageKey),
    );
    return (boxes == null || boxes.isEmpty) ? null : boxes;
  }

  AiReaderState copyWith({
    int? aid,
    bool? translationAvailable,
    bool? translationEnabled,
    bool? colorEnabled,
    bool? simplified,
    ContentConvertMode? contentConvertMode,
    double? fontScale,
    String? selectedColorStyle,
    AiFeatureStatus? translationStatus,
    AiFeatureStatus? colorStatus,
    Map<String, List<Map<String, dynamic>>>? translationPages,
    Map<String, String>? colorPages,
    bool? loggedIn,
    AiColorCdnFallback? colorCdnFallback,
    bool clearColorCdnFallback = false,
    String? siteHost,
    DateTime? colorStatusFetchedAt,
    bool clearColorStatusFetchedAt = false,
    Map<String, Set<AiPageFailure>>? pageFailures,
    Map<String, int>? pageRetryVersions,
    Set<String>? retryingPages,
    void Function(AiColorImageUrlCheck check)? onColorCdnBlocked,
  }) {
    return AiReaderState(
      aid: aid ?? this.aid,
      translationAvailable: translationAvailable ?? this.translationAvailable,
      translationEnabled: translationEnabled ?? this.translationEnabled,
      colorEnabled: colorEnabled ?? this.colorEnabled,
      simplified: simplified ?? this.simplified,
      contentConvertMode: contentConvertMode ?? this.contentConvertMode,
      fontScale: fontScale ?? this.fontScale,
      selectedColorStyle: selectedColorStyle ?? this.selectedColorStyle,
      translationStatus: translationStatus ?? this.translationStatus,
      colorStatus: colorStatus ?? this.colorStatus,
      translationPages: translationPages ?? this.translationPages,
      colorPages: colorPages ?? this.colorPages,
      loggedIn: loggedIn ?? this.loggedIn,
      colorCdnFallback: clearColorCdnFallback
          ? null
          : (colorCdnFallback ?? this.colorCdnFallback),
      siteHost: siteHost ?? this.siteHost,
      colorStatusFetchedAt: clearColorStatusFetchedAt
          ? null
          : (colorStatusFetchedAt ?? this.colorStatusFetchedAt),
      pageFailures: pageFailures ?? this.pageFailures,
      pageRetryVersions: pageRetryVersions ?? this.pageRetryVersions,
      retryingPages: retryingPages ?? this.retryingPages,
      pageCacheScope: _pageCacheScope,
      onPageResult: _onPageResult,
      onColorCdnBlocked: onColorCdnBlocked ?? _onColorCdnBlocked,
    );
  }
}

const int defaultAiMaxPolls = 60;
const Duration defaultAiColorStatusMaxAge = Duration(minutes: 2);

@immutable
class _ColorPoolConfirmationSnapshot {
  final int aid;
  final String? siteHost;
  final int sessionEpoch;
  final int? sessionVersion;
  final account.AccountSessionToken? sessionToken;
  final int colorEpoch;
  final int snapshotId;
  final DateTime fetchedAt;
  final AiTaskState taskState;
  final int contributionCost;
  final int userQuota;
  final int? freeQuota;
  final int? paidQuota;
  final int? requiredCost;
  final int? donePages;
  final int? poolNeed;
  final int? poolGot;
  final int? poolMine;
  final bool isStyleLocked;
  final String? serverStyle;
  final String activeStyle;
  final String? styleToSend;

  const _ColorPoolConfirmationSnapshot({
    required this.aid,
    required this.siteHost,
    required this.sessionEpoch,
    required this.sessionVersion,
    required this.sessionToken,
    required this.colorEpoch,
    required this.snapshotId,
    required this.fetchedAt,
    required this.taskState,
    required this.contributionCost,
    required this.userQuota,
    required this.freeQuota,
    required this.paidQuota,
    required this.requiredCost,
    required this.donePages,
    required this.poolNeed,
    required this.poolGot,
    required this.poolMine,
    required this.isStyleLocked,
    required this.serverStyle,
    required this.activeStyle,
    required this.styleToSend,
  });
}

@immutable
class _AiRequestConfirmationSnapshot {
  final AiKind kind;
  final int aid;
  final String? siteHost;
  final int sessionEpoch;
  final int? sessionVersion;
  final account.AccountSessionToken? sessionToken;
  final int featureEpoch;
  final AiTaskState taskState;
  final int? requiredCost;
  final int? remainingQuota;
  final bool isStyleLocked;
  final String? serverStyle;
  final String activeColorStyle;
  final String? styleToSend;

  const _AiRequestConfirmationSnapshot({
    required this.kind,
    required this.aid,
    required this.siteHost,
    required this.sessionEpoch,
    required this.sessionVersion,
    required this.sessionToken,
    required this.featureEpoch,
    required this.taskState,
    required this.requiredCost,
    required this.remainingQuota,
    required this.isStyleLocked,
    required this.serverStyle,
    required this.activeColorStyle,
    required this.styleToSend,
  });
}

class _AiReaderController extends ChangeNotifier {
  final AiReaderClient Function(int aid) _clientFactory;
  final Duration _pollInterval;
  final int _maxPolls;
  final Duration _colorStatusMaxAge;
  final DateTime Function() _nowFn;
  final AiLoginLauncher _loginLauncher;
  final bool Function() _isLoggedInFn;
  final int Function()? _sessionVersionFn;
  final account.AccountSessionToken? Function()? _sessionTokenFn;
  final bool _enforceAccountSessionToken;
  final AiPageKeyFn _pageKeyFn;
  final ContentConvertMode Function() _contentConvertModeFn;
  final String Function() _siteHostFn;

  late AiReaderState _state;
  AiReaderClient? _client;
  bool? _manualSimplified;
  bool _disposed = false;
  AiColorCdnFallback? _runtimeColorCdnFallback;

  final Map<AiKind, Timer?> _timers = {
    AiKind.translation: null,
    AiKind.color: null,
  };
  final Map<AiKind, int> _epochs = {AiKind.translation: 0, AiKind.color: 0};
  final Map<AiKind, bool> _doneLoaded = {
    AiKind.translation: false,
    AiKind.color: false,
  };
  final Map<AiKind, int> _pollCounts = {AiKind.translation: 0, AiKind.color: 0};
  final Map<String, ImageAutoRetryScheduler> _pageAutoRetries =
      <String, ImageAutoRetryScheduler>{};
  int _lastColorPartialDone = 0;

  int _sessionEpoch = 0;
  int _workEpoch = 0;
  int? _observedSessionVersion;
  account.AccountSessionToken? _observedSessionToken;
  int _colorStatusSnapshotId = 0;
  DateTime? _colorStatusFetchedAt;
  int? _colorStatusAid;
  String? _colorStatusHost;
  int? _colorStatusSessionEpoch;
  bool _colorPoolRequestInFlight = false;
  bool isColorPoolConfirmDialogOpen = false;
  final Set<AiKind> _requestInFlight = <AiKind>{};
  bool isRequestConfirmDialogOpen = false;

  _AiReaderController({
    required int aid,
    required bool translationAvailable,
    required AiReaderClient Function(int aid) clientFactory,
    required Duration pollInterval,
    required int maxPolls,
    required Duration colorStatusMaxAge,
    required DateTime Function() nowFn,
    required AiLoginLauncher loginLauncher,
    required bool Function() isLoggedInFn,
    int Function()? sessionVersionFn,
    account.AccountSessionToken? Function()? sessionTokenFn,
    bool enforceAccountSessionToken = false,
    required AiPageKeyFn pageKeyFn,
    required ContentConvertMode Function() contentConvertModeFn,
    required String Function() siteHostFn,
  }) : _clientFactory = clientFactory,
       _pollInterval = pollInterval,
       _maxPolls = maxPolls < 1 ? 1 : maxPolls,
       _colorStatusMaxAge = colorStatusMaxAge > Duration.zero
           ? colorStatusMaxAge
           : defaultAiColorStatusMaxAge,
       _nowFn = nowFn,
       _loginLauncher = loginLauncher,
       _isLoggedInFn = isLoggedInFn,
       _sessionVersionFn = sessionVersionFn,
       _sessionTokenFn = sessionTokenFn,
       _enforceAccountSessionToken = enforceAccountSessionToken,
       _pageKeyFn = pageKeyFn,
       _contentConvertModeFn = contentConvertModeFn,
       _siteHostFn = siteHostFn {
    _observedSessionVersion = _sessionVersionFn?.call();
    _observedSessionToken = _sessionTokenFn?.call();
    _state = _initialState(
      aid: aid,
      translationAvailable: translationAvailable,
      loggedIn: isLoggedInFn(),
      convertMode: contentConvertModeFn(),
      siteHost: siteHostFn(),
      onColorCdnBlocked: _reportColorCdnBlocked,
    );
  }

  AiReaderState _initialState({
    required int aid,
    required bool translationAvailable,
    required bool loggedIn,
    required ContentConvertMode convertMode,
    required String siteHost,
    required void Function(AiColorImageUrlCheck check) onColorCdnBlocked,
  }) {
    return AiReaderState(
      aid: aid,
      translationAvailable: translationAvailable,
      simplified: _defaultSimplifiedForConvertMode(convertMode),
      contentConvertMode: convertMode,
      loggedIn: loggedIn,
      siteHost: siteHost,
      pageCacheScope: Object(),
      onPageResult: _reportPageResult,
      onColorCdnBlocked: onColorCdnBlocked,
    );
  }

  AiReaderState get state => _state;
  bool get isDisposed => _disposed;

  bool get isColorStatusExpired {
    final fetchedAt = _colorStatusFetchedAt;
    if (fetchedAt == null) return true;
    if (_colorStatusAid != _state.aid ||
        _colorStatusHost != _state.siteHost ||
        _colorStatusSessionEpoch != _sessionEpoch) {
      return true;
    }
    final age = _nowFn().difference(fetchedAt);
    return age.isNegative || age > _colorStatusMaxAge;
  }

  void _invalidateColorPoolSnapshot() {
    _colorStatusSnapshotId++;
    _colorStatusFetchedAt = null;
    _colorStatusAid = null;
    _colorStatusHost = null;
    _colorStatusSessionEpoch = null;
  }

  void _recordColorPoolSnapshot(DateTime fetchedAt) {
    _colorStatusSnapshotId++;
    _colorStatusFetchedAt = fetchedAt;
    _colorStatusAid = _state.aid;
    _colorStatusHost = _state.siteHost;
    _colorStatusSessionEpoch = _sessionEpoch;
  }

  void _emit(AiReaderState next, {bool deferNotify = false}) {
    if (_disposed) return;
    _state = next;
    if (deferNotify) {
      scheduleMicrotask(() {
        if (!_disposed) {
          notifyListeners();
        }
      });
      return;
    }
    notifyListeners();
  }

  AiReaderClient _ensureClient() => _client ??= _clientFactory(_state.aid);

  Future<Map<String, dynamic>> _sendRequest(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
    account.AccountSessionToken? expectedSession,
  }) {
    final client = _ensureClient();
    if (client is AiSessionAwareReaderClient) {
      return client.requestForSession(
        kind,
        style: style,
        pool: pool,
        expectedSession: expectedSession,
      );
    }
    return client.request(kind, style: style, pool: pool);
  }

  bool _isSessionTokenValid(
    account.AccountSessionToken? token, {
    required String? expectedSiteHost,
  }) {
    if (!_enforceAccountSessionToken) {
      return true;
    }
    if (token == null || !account.isCurrentSession(token)) {
      return false;
    }
    if (expectedSiteHost != null) {
      try {
        if (token.origin != account.normalizeHttpsOrigin(expectedSiteHost)) {
          return false;
        }
      } catch (_) {
        return false;
      }
    }
    return true;
  }

  bool _ensureWriteSessionFresh({
    required int expectedAid,
    required String? expectedSiteHost,
    required int expectedSessionEpoch,
    required int? expectedSessionVersion,
    required account.AccountSessionToken? expectedSessionToken,
  }) {
    final liveHost = _siteHostFn();
    if (_state.siteHost != liveHost || expectedSiteHost != liveHost) {
      resetForHostChange();
      return false;
    }
    final liveLoggedIn = _isLoggedInFn();
    final liveVersion = _sessionVersionFn?.call();
    final liveToken = _sessionTokenFn?.call();
    final sessionChanged =
        !liveLoggedIn ||
        liveVersion != _observedSessionVersion ||
        liveToken != _observedSessionToken ||
        liveVersion != expectedSessionVersion ||
        liveToken != expectedSessionToken ||
        !_isSessionTokenValid(
          expectedSessionToken,
          expectedSiteHost: liveHost,
        ) ||
        !_isSessionTokenValid(liveToken, expectedSiteHost: liveHost);
    if (!_state.loggedIn ||
        expectedAid != _state.aid ||
        expectedSessionEpoch != _sessionEpoch ||
        sessionChanged) {
      if (_state.loggedIn && sessionChanged) {
        resetForBook(_state.aid, force: true);
      }
      return false;
    }
    return true;
  }

  void _cancelTimer(AiKind kind) {
    _timers[kind]?.cancel();
    _timers[kind] = null;
  }

  int _bumpEpoch(AiKind kind) => _epochs[kind] = (_epochs[kind] ?? 0) + 1;

  bool _isStale(AiKind kind, int epoch) =>
      _disposed || (_epochs[kind] ?? 0) != epoch;

  bool _isWorkStale(int workEpoch) => _disposed || _workEpoch != workEpoch;

  /// True while a generation/payment/submission write is in flight for [kind].
  bool isWriteInFlightFor(AiKind kind) =>
      _requestInFlight.contains(kind) ||
      (kind == AiKind.color && _colorPoolRequestInFlight);

  bool get hasWriteInFlight =>
      _colorPoolRequestInFlight || _requestInFlight.isNotEmpty;

  bool _writeSessionStillValid({
    required int workEpoch,
    required int expectedAid,
    required String? expectedSiteHost,
    required int expectedSessionEpoch,
    required int? expectedSessionVersion,
    required account.AccountSessionToken? expectedSessionToken,
  }) {
    if (_isWorkStale(workEpoch)) return false;
    return _ensureWriteSessionFresh(
      expectedAid: expectedAid,
      expectedSiteHost: expectedSiteHost,
      expectedSessionEpoch: expectedSessionEpoch,
      expectedSessionVersion: expectedSessionVersion,
      expectedSessionToken: expectedSessionToken,
    );
  }

  void _emitWriteUnknown(AiKind kind, {required String error}) {
    if (_disposed) return;
    _cancelTimer(kind);
    var next = _withFeature(
      kind,
      status: _state
          .statusFor(kind)
          .copyWith(
            ok: false,
            state: AiTaskState.unknown,
            loading: false,
            requesting: false,
            error: error,
          ),
    );
    if (kind == AiKind.color) {
      _invalidateColorPoolSnapshot();
      next = next.copyWith(clearColorStatusFetchedAt: true);
    }
    _emit(next);
  }

  /// Stops a write flow when it became stale. Book/session changes and dispose
  /// are discarded silently; an in-work read epoch change still surfaces an
  /// explicit unknown outcome instead of a silent drop.
  bool _handleWriteStaleAfterPost(
    AiKind kind,
    int epoch,
    int workEpoch, {
    required String error,
  }) {
    if (_isWorkStale(workEpoch)) return true;
    if (!_isStale(kind, epoch)) return false;
    _emitWriteUnknown(kind, error: error);
    return true;
  }

  bool _abortWriteBeforePost(
    AiKind kind,
    int epoch,
    int workEpoch, {
    required String error,
  }) {
    if (_isWorkStale(workEpoch)) return true;
    if (!_isStale(kind, epoch)) return false;
    _cancelTimer(kind);
    var next = _withFeature(
      kind,
      status: _state
          .statusFor(kind)
          .copyWith(loading: false, requesting: false, error: error),
    );
    if (kind == AiKind.color) {
      _invalidateColorPoolSnapshot();
      next = next.copyWith(clearColorStatusFetchedAt: true);
    }
    _emit(next);
    return true;
  }

  void setTranslationAvailable(bool available, {bool deferNotify = false}) {
    if (_disposed || _state.translationAvailable == available) return;
    if (!available) {
      _cancelTimer(AiKind.translation);
      _bumpEpoch(AiKind.translation);
      _doneLoaded[AiKind.translation] = false;
      _pollCounts[AiKind.translation] = 0;
      _emit(
        _state.copyWith(
          translationAvailable: false,
          translationEnabled: false,
          translationStatus: const AiFeatureStatus(kind: AiKind.translation),
          translationPages: const <String, List<Map<String, dynamic>>>{},
        ),
        deferNotify: deferNotify,
      );
      return;
    }
    _emit(
      _state.copyWith(translationAvailable: true),
      deferNotify: deferNotify,
    );
  }

  void resetForBook(
    int newAid, {
    bool force = false,
    bool deferNotify = false,
  }) {
    if (_disposed || (!force && newAid == _state.aid)) return;
    _sessionEpoch++;
    _workEpoch++;
    _observedSessionVersion = _sessionVersionFn?.call();
    _observedSessionToken = _sessionTokenFn?.call();
    _invalidateColorPoolSnapshot();
    for (final kind in AiKind.values) {
      _cancelTimer(kind);
      _bumpEpoch(kind);
      _doneLoaded[kind] = false;
      _pollCounts[kind] = 0;
    }
    _lastColorPartialDone = 0;
    _runtimeColorCdnFallback = null;
    _client?.close();
    _client = null;
    final convertMode = _contentConvertModeFn();
    _emit(
      AiReaderState(
        aid: newAid,
        translationAvailable: _state.translationAvailable,
        simplified:
            _manualSimplified ?? _defaultSimplifiedForConvertMode(convertMode),
        contentConvertMode: convertMode,
        fontScale: _state.fontScale,
        loggedIn: _isLoggedInFn(),
        siteHost: _siteHostFn(),
        pageCacheScope: Object(),
        onPageResult: _reportPageResult,
        onColorCdnBlocked: _reportColorCdnBlocked,
      ),
      deferNotify: deferNotify,
    );
  }

  void resetForHostChange({bool deferNotify = false}) =>
      resetForBook(_state.aid, force: true, deferNotify: deferNotify);

  void syncContentConvertMode() {
    if (_disposed) return;
    final convertMode = _contentConvertModeFn();
    final nextSimplified =
        _manualSimplified ?? _defaultSimplifiedForConvertMode(convertMode);
    if (_state.contentConvertMode == convertMode &&
        _state.simplified == nextSimplified) {
      return;
    }
    _emit(
      _state.copyWith(
        contentConvertMode: convertMode,
        simplified: nextSimplified,
      ),
    );
  }

  void syncLoginState() {
    if (_disposed) return;
    final loggedIn = _isLoggedInFn();
    final wasLoggedIn = _state.loggedIn;
    final nextVersion = _sessionVersionFn?.call();
    final nextToken = _sessionTokenFn?.call();
    final versionChanged = nextVersion != _observedSessionVersion;
    final tokenChanged = nextToken != _observedSessionToken;
    final prevTokenInvalidated =
        _observedSessionToken != null &&
        !account.isCurrentSession(_observedSessionToken!);
    final sessionReplaced =
        wasLoggedIn &&
        loggedIn &&
        (versionChanged || tokenChanged || prevTokenInvalidated);
    _observedSessionVersion = nextVersion;
    _observedSessionToken = nextToken;
    if (wasLoggedIn && !loggedIn) {
      resetForBook(_state.aid, force: true);
      return;
    }
    if (sessionReplaced) {
      resetForBook(_state.aid, force: true);
      return;
    }
    if (loggedIn != wasLoggedIn) {
      _sessionEpoch++;
      _invalidateColorPoolSnapshot();
      _emit(
        _state.copyWith(loggedIn: loggedIn, clearColorStatusFetchedAt: true),
      );
    }
    if (loggedIn && !wasLoggedIn) {
      for (final kind in AiKind.values) {
        if (kind == AiKind.translation && !_state.translationAvailable)
          continue;
        if (!_state.isEnabled(kind)) continue;
        final st = _state.statusFor(kind);
        if (st.state == AiTaskState.login ||
            st.state == AiTaskState.none ||
            st.error != null) {
          unawaited(refresh(kind));
        }
      }
      if (!_state.colorEnabled &&
          (_state.colorStatus.state == AiTaskState.login ||
              _state.colorStatus.state == AiTaskState.pool)) {
        unawaited(refreshColorStatus());
      }
    }
  }

  void setSimplified(bool simplified) {
    if (_disposed) return;
    _manualSimplified = simplified;
    if (_state.simplified != simplified) {
      _emit(_state.copyWith(simplified: simplified));
    }
  }

  void setFontScale(double scale) {
    if (_disposed) return;
    final clamped = ((scale.clamp(0.6, 1.8)) * 10).roundToDouble() / 10;
    if (_state.fontScale != clamped) {
      _emit(_state.copyWith(fontScale: clamped));
    }
  }

  void setSelectedColorStyle(String styleKey) {
    if (_disposed) return;
    final status = _state.colorStatus;
    if (!_state.loggedIn || status.isStyleLocked || status.isMaintenance) {
      return;
    }
    final clean = _parseSafeStyleKey(styleKey);
    if (clean == null) return;
    if (status.styles.isNotEmpty &&
        !status.styles.any((AiColorStyle s) => s.key == clean)) {
      return;
    }
    if (_state.selectedColorStyle != clean) {
      _emit(_state.copyWith(selectedColorStyle: clean));
    }
  }

  /// Queries read-only AI status ONCE for disabled features (both AI
  /// translation when available and AI coloring) when the user actively opens
  /// the AI panel. Never fetches result payloads, never loads images, and
  /// never starts periodic polling timers.
  Future<void> inspectStatusOnPanelOpen() async {
    if (_disposed) return;
    final tasks = <Future<void>>[];
    if (_state.translationAvailable &&
        !_state.translationEnabled &&
        !isWriteInFlightFor(AiKind.translation) &&
        !_state.translationStatus.loading &&
        !_state.translationStatus.requesting) {
      tasks.add(refreshFeatureStatus(AiKind.translation));
    }
    if (!_state.colorEnabled &&
        !isWriteInFlightFor(AiKind.color) &&
        !_state.colorStatus.loading &&
        !_state.colorStatus.requesting) {
      tasks.add(refreshFeatureStatus(AiKind.color));
    }
    if (tasks.isNotEmpty) {
      await Future.wait<void>(tasks);
    }
  }

  /// Queries read-only AI color status ONCE when the user opens the AI panel
  /// while the AI color display switch is OFF.
  Future<void> inspectColorStatusOnPanelOpen() async {
    if (_disposed || _state.colorEnabled) return;
    if (isWriteInFlightFor(AiKind.color) ||
        _state.colorStatus.loading ||
        _state.colorStatus.requesting) {
      return;
    }
    await refreshFeatureStatus(AiKind.color);
  }

  /// Refreshes status for [kind]. When the feature display switch is OFF,
  /// performs a single read-only status query with zero result fetches and
  /// zero periodic polling.
  Future<void> refreshFeatureStatus(AiKind kind) async {
    if (_disposed) return;
    if (kind == AiKind.translation && !_state.translationAvailable) return;
    if (_state.isEnabled(kind)) {
      await refresh(kind);
      return;
    }
    if (isWriteInFlightFor(kind)) return;
    _cancelTimer(kind);
    final epoch = _bumpEpoch(kind);
    _pollCounts[kind] = 0;
    if (kind == AiKind.color) {
      _invalidateColorPoolSnapshot();
    }
    final next = _withFeature(
      kind,
      status: _state.statusFor(kind).copyWith(loading: true, clearError: true),
    );
    _emit(
      kind == AiKind.color
          ? next.copyWith(clearColorStatusFetchedAt: true)
          : next,
    );
    await _pollOnce(kind, epoch, allowDisabledReadOnly: true);
  }

  /// Refreshes AI color status. When color display is OFF, performs a single
  /// read-only `mcolor_status` query with zero result fetches and zero polling.
  Future<void> refreshColorStatus() => refreshFeatureStatus(AiKind.color);

  Future<void> setFeatureEnabled(AiKind kind, bool enabled) async {
    if (_disposed) return;
    if (kind == AiKind.translation && !_state.translationAvailable) return;
    if (isWriteInFlightFor(kind)) return;
    _cancelTimer(kind);
    final epoch = _bumpEpoch(kind);
    _pollCounts[kind] = 0;
    final current = _state.statusFor(kind);
    if (!enabled) {
      if (kind == AiKind.color) {
        _runtimeColorCdnFallback = null;
      }
      final next = _withFeature(
        kind,
        enabled: false,
        status: current.copyWith(
          loading: false,
          requesting: false,
          clearError: true,
        ),
      );
      _emit(
        kind == AiKind.color
            ? next.copyWith(clearColorCdnFallback: true)
            : next,
      );
      return;
    }
    if (kind == AiKind.color) {
      _runtimeColorCdnFallback = null;
    }
    final next = _withFeature(
      kind,
      enabled: true,
      status: current.copyWith(loading: true, clearError: true),
    );
    if (kind == AiKind.color) {
      final existingFallback = _evaluateColorPagesFallback(next.colorPages);
      _emit(
        next.copyWith(
          colorCdnFallback: existingFallback,
          clearColorCdnFallback: existingFallback == null,
        ),
      );
    } else {
      _emit(next);
    }
    await _pollOnce(kind, epoch);
  }

  Future<void> refresh(AiKind kind) async {
    if (_disposed || !_state.isEnabled(kind)) return;
    if (kind == AiKind.translation && !_state.translationAvailable) return;
    if (isWriteInFlightFor(kind)) return;
    _cancelTimer(kind);
    final epoch = _bumpEpoch(kind);
    _doneLoaded[kind] = false;
    _pollCounts[kind] = 0;
    if (kind == AiKind.color) {
      _runtimeColorCdnFallback = null;
      _invalidateColorPoolSnapshot();
    }
    final next = _withFeature(
      kind,
      status: _state.statusFor(kind).copyWith(loading: true, clearError: true),
    );
    _emit(
      kind == AiKind.color
          ? next.copyWith(
              clearColorCdnFallback: true,
              clearColorStatusFetchedAt: true,
            )
          : next,
    );
    await _pollOnce(kind, epoch);
  }

  Future<void> refreshEnabled() async {
    for (final kind in AiKind.values) {
      if (kind == AiKind.translation && !_state.translationAvailable) continue;
      if (_state.isEnabled(kind)) await refresh(kind);
    }
  }

  Future<void> refreshPanel() async {
    if (_disposed || hasWriteInFlight) return;
    if (_state.translationAvailable) {
      if (_state.translationEnabled) {
        await refresh(AiKind.translation);
      } else if (_state.translationStatus.state != AiTaskState.idle ||
          _state.translationStatus.error != null) {
        await refreshFeatureStatus(AiKind.translation);
      }
    }
    if (_state.colorEnabled) {
      await refresh(AiKind.color);
    } else if (_state.colorStatus.state != AiTaskState.idle ||
        _state.colorStatus.error != null) {
      await refreshFeatureStatus(AiKind.color);
    }
  }

  Future<bool> openLogin(BuildContext context) async {
    final ok = await _loginLauncher(context);
    if (_disposed) return false;
    final nextLoggedIn = ok || _isLoggedInFn();
    final nextVersion = _sessionVersionFn?.call();
    final nextToken = _sessionTokenFn?.call();
    final sessionChanged =
        nextVersion != _observedSessionVersion ||
        nextToken != _observedSessionToken;
    _observedSessionVersion = nextVersion;
    _observedSessionToken = nextToken;
    if (_state.loggedIn && !nextLoggedIn) {
      resetForBook(_state.aid, force: true);
    } else if (_state.loggedIn != nextLoggedIn || (ok && sessionChanged)) {
      _sessionEpoch++;
      _invalidateColorPoolSnapshot();
      _emit(
        _state.copyWith(
          loggedIn: nextLoggedIn,
          clearColorStatusFetchedAt: true,
        ),
      );
    }
    if (ok) {
      await refreshEnabled();
      if (!_disposed &&
          !_state.colorEnabled &&
          _state.colorStatus.state != AiTaskState.idle) {
        await refreshColorStatus();
      }
    }
    return ok;
  }

  void notifyColorPoolExpiredIfNeeded() {
    if (_disposed ||
        isWriteInFlightFor(AiKind.color) ||
        !isColorStatusExpired) {
      return;
    }
    if (!_state.loggedIn || _state.colorStatus.state == AiTaskState.idle) {
      return;
    }
    _invalidateColorPoolSnapshot();
    _emit(
      _withFeature(
        AiKind.color,
        status: _state.colorStatus.copyWith(error: '众筹状态已过期，请刷新状态后重新确认'),
      ).copyWith(clearColorStatusFetchedAt: true),
    );
  }

  ({
    String? liveHost,
    int? liveVersion,
    account.AccountSessionToken? liveToken,
  })?
  _captureValidatedSession() {
    final liveHost = _siteHostFn();
    if (_state.siteHost != liveHost) {
      resetForHostChange();
      return null;
    }
    final liveLoggedIn = _isLoggedInFn();
    final liveVersion = _sessionVersionFn?.call();
    final liveToken = _sessionTokenFn?.call();
    if (!_state.loggedIn ||
        !liveLoggedIn ||
        liveVersion != _observedSessionVersion ||
        liveToken != _observedSessionToken ||
        !_isSessionTokenValid(liveToken, expectedSiteHost: liveHost)) {
      if (_state.loggedIn) {
        resetForBook(_state.aid, force: true);
      }
      return null;
    }
    return (liveHost: liveHost, liveVersion: liveVersion, liveToken: liveToken);
  }

  Future<void> _submitWriteRequest({
    required AiKind kind,
    required int epoch,
    required int workEpoch,
    required int expectedAid,
    required String? expectedSiteHost,
    required int expectedSessionEpoch,
    required int? expectedSessionVersion,
    required account.AccountSessionToken? expectedSessionToken,
    required String? style,
    bool pool = false,
    bool allowDisabledColor = false,
    bool clearColorSnapshotCache = false,
    required String unknownOutcomeError,
    required String failureFallbackError,
    String? Function(AiFeatureStatus parsedResponse)? buildFeedbackMessage,
  }) async {
    try {
      final response = await _sendRequest(
        kind,
        style: style,
        pool: pool,
        expectedSession: expectedSessionToken,
      );
      if (!_writeSessionStillValid(
        workEpoch: workEpoch,
        expectedAid: expectedAid,
        expectedSiteHost: expectedSiteHost,
        expectedSessionEpoch: expectedSessionEpoch,
        expectedSessionVersion: expectedSessionVersion,
        expectedSessionToken: expectedSessionToken,
      )) {
        return;
      }
      if (_handleWriteStaleAfterPost(
        kind,
        epoch,
        workEpoch,
        error: unknownOutcomeError,
      )) {
        return;
      }
      final payload = _unwrapPayload(response);
      final parsedResponse = AiFeatureStatus.fromJson(response, kind: kind);
      final explicitState = parseAiTaskState(payload['state']);
      if (parsedResponse.state == AiTaskState.login) {
        if (!_isSessionTokenValid(
          expectedSessionToken,
          expectedSiteHost: expectedSiteHost,
        )) {
          resetForBook(_state.aid, force: true);
          return;
        }
        await _applyStatusJson(
          kind,
          response,
          epoch,
          allowDisabledReadOnly: allowDisabledColor,
        );
      } else if (!parsedResponse.ok || parsedResponse.error != null) {
        if (explicitState != AiTaskState.idle || parsedResponse.isMaintenance) {
          await _applyStatusJson(
            kind,
            response,
            epoch,
            allowDisabledReadOnly: allowDisabledColor,
          );
        } else {
          _cancelTimer(kind);
          if (clearColorSnapshotCache) {
            _invalidateColorPoolSnapshot();
          }
          _emit(
            _withFeature(
              kind,
              status: _state
                  .statusFor(kind)
                  .copyWith(
                    ok: false,
                    loading: false,
                    requesting: false,
                    error: parsedResponse.error ?? failureFallbackError,
                  ),
            ).copyWith(clearColorStatusFetchedAt: clearColorSnapshotCache),
          );
        }
      } else if (explicitState != AiTaskState.idle ||
          parsedResponse.isMaintenance) {
        final feedback = buildFeedbackMessage?.call(parsedResponse);
        await _applyStatusJson(
          kind,
          response,
          epoch,
          allowDisabledReadOnly: allowDisabledColor,
          feedbackMessage: feedback,
        );
      } else {
        _emit(
          _withFeature(
            kind,
            status: _state
                .statusFor(kind)
                .copyWith(
                  ok: false,
                  state: AiTaskState.unknown,
                  loading: true,
                  requesting: false,
                  clearError: true,
                ),
          ).copyWith(clearColorStatusFetchedAt: clearColorSnapshotCache),
        );
        await _pollOnce(kind, epoch, allowDisabledReadOnly: allowDisabledColor);
      }
    } catch (_) {
      if (!_writeSessionStillValid(
        workEpoch: workEpoch,
        expectedAid: expectedAid,
        expectedSiteHost: expectedSiteHost,
        expectedSessionEpoch: expectedSessionEpoch,
        expectedSessionVersion: expectedSessionVersion,
        expectedSessionToken: expectedSessionToken,
      )) {
        return;
      }
      _emitWriteUnknown(kind, error: unknownOutcomeError);
    }
  }

  /// Captures an immutable snapshot of the current fresh color crowdfunding
  /// status right before displaying the secondary confirmation dialog.
  _ColorPoolConfirmationSnapshot? captureColorPoolSnapshot() {
    if (_disposed || isWriteInFlightFor(AiKind.color)) return null;
    final session = _captureValidatedSession();
    if (session == null) return null;
    final status = _state.colorStatus;
    if (!status.canContributeColorPool) return null;
    if (isColorStatusExpired) return null;
    final fetchedAt = _colorStatusFetchedAt;
    final cost = status.colorPoolContributionCost;
    final quota = status.quota?.remaining;
    if (fetchedAt == null || cost == null || cost <= 0 || quota == null) {
      return null;
    }
    final activeStyle = _state.activeColorStyle;
    final styleToSend = status.isStyleLocked ? null : activeStyle;
    return _ColorPoolConfirmationSnapshot(
      aid: _state.aid,
      siteHost: session.liveHost,
      sessionEpoch: _sessionEpoch,
      sessionVersion: session.liveVersion,
      sessionToken: session.liveToken,
      colorEpoch: _epochs[AiKind.color] ?? 0,
      snapshotId: _colorStatusSnapshotId,
      fetchedAt: fetchedAt,
      taskState: status.state,
      contributionCost: cost,
      userQuota: quota,
      freeQuota: status.freeQuota,
      paidQuota: status.paidQuota,
      requiredCost: status.requiredCost,
      donePages: status.donePages,
      poolNeed: status.poolNeed,
      poolGot: status.poolGot,
      poolMine: status.poolMine,
      isStyleLocked: status.isStyleLocked,
      serverStyle: status.style,
      activeStyle: activeStyle,
      styleToSend: styleToSend,
    );
  }

  bool _matchesPoolConfirmationSnapshot(
    AiFeatureStatus fresh,
    _ColorPoolConfirmationSnapshot snapshot,
  ) {
    if (!fresh.canContributeColorPool) return false;
    if (fresh.state != snapshot.taskState) return false;
    if (fresh.colorPoolContributionCost != snapshot.contributionCost) {
      return false;
    }
    if (fresh.quota?.remaining != snapshot.userQuota) return false;
    if (fresh.freeQuota != snapshot.freeQuota ||
        fresh.paidQuota != snapshot.paidQuota) {
      return false;
    }
    if (fresh.isStyleLocked != snapshot.isStyleLocked) return false;
    if (snapshot.isStyleLocked) {
      if (fresh.style != snapshot.serverStyle) return false;
    } else {
      if (fresh.styles.isNotEmpty &&
          !fresh.styles.any(
            (AiColorStyle s) => s.key == snapshot.activeStyle,
          )) {
        return false;
      }
      if (fresh.resolveDefaultStyleKey(preferred: snapshot.activeStyle) !=
          snapshot.activeStyle) {
        return false;
      }
    }
    if (snapshot.taskState == AiTaskState.pool) {
      if (fresh.poolNeed != snapshot.poolNeed ||
          fresh.poolGot != snapshot.poolGot ||
          fresh.poolMine != snapshot.poolMine) {
        return false;
      }
    } else {
      if (fresh.requiredCost != snapshot.requiredCost ||
          fresh.donePages != snapshot.donePages) {
        return false;
      }
    }
    return true;
  }

  /// Sends an explicit manual AI color crowdfunding contribution (`pool=1`)
  /// ONLY after secondary user confirmation, strict local freshness/session
  /// checks, AND a live read-only `mcolor_status` re-verification right before
  /// POST. Stops without POST if re-verification fails or any key field
  /// (state, progress, balance, style, eligibility, or estimated cost) changed.
  /// Works whether the display switch is ON or OFF, never retries on timeout,
  /// and never starts polling or fetches results while the display switch is OFF.
  Future<void> contributeColorPool(
    _ColorPoolConfirmationSnapshot snapshot,
  ) async {
    if (_disposed || isWriteInFlightFor(AiKind.color)) return;
    final workEpoch = _workEpoch;

    if (!_ensureWriteSessionFresh(
      expectedAid: snapshot.aid,
      expectedSiteHost: snapshot.siteHost,
      expectedSessionEpoch: snapshot.sessionEpoch,
      expectedSessionVersion: snapshot.sessionVersion,
      expectedSessionToken: snapshot.sessionToken,
    )) {
      return;
    }

    final age = _nowFn().difference(snapshot.fetchedAt);
    if (age.isNegative || age > _colorStatusMaxAge) {
      _invalidateColorPoolSnapshot();
      _emit(
        _withFeature(
          AiKind.color,
          status: _state.colorStatus.copyWith(error: '众筹状态已过期，请刷新状态后重新确认'),
        ).copyWith(clearColorStatusFetchedAt: true),
      );
      return;
    }

    final current = _state.colorStatus;
    if (snapshot.colorEpoch != (_epochs[AiKind.color] ?? 0) ||
        snapshot.snapshotId != _colorStatusSnapshotId ||
        !current.canContributeColorPool ||
        current.state != snapshot.taskState ||
        current.colorPoolContributionCost != snapshot.contributionCost ||
        current.quota?.remaining != snapshot.userQuota ||
        _state.activeColorStyle != snapshot.activeStyle) {
      _emit(
        _withFeature(
          AiKind.color,
          status: current.copyWith(error: '众筹状态已变化，请刷新确认后再投入'),
        ),
      );
      return;
    }

    _colorPoolRequestInFlight = true;
    _cancelTimer(AiKind.color);
    final epoch = _bumpEpoch(AiKind.color);
    _pollCounts[AiKind.color] = 0;
    _invalidateColorPoolSnapshot();
    _emit(
      _withFeature(
        AiKind.color,
        status: current.copyWith(requesting: true, clearError: true),
      ).copyWith(clearColorStatusFetchedAt: true),
    );

    try {
      // Step 1: Read-only pre-POST verification of latest server progress,
      // balance, style, eligibility, and estimated cost. Never POST on failure
      // or mismatch.
      final Map<String, dynamic> verifiedJson;
      try {
        verifiedJson = await _ensureClient().status(AiKind.color);
      } catch (_) {
        if (_abortWriteBeforePost(
          AiKind.color,
          epoch,
          workEpoch,
          error: '众筹状态已变化，未提交投入，请刷新后重试',
        )) {
          return;
        }
        _cancelTimer(AiKind.color);
        _invalidateColorPoolSnapshot();
        _emit(
          _withFeature(
            AiKind.color,
            status: _state.colorStatus.copyWith(
              loading: false,
              requesting: false,
              error: '核对最新众筹状态失败，未提交投入，请刷新后重试',
            ),
          ).copyWith(clearColorStatusFetchedAt: true),
        );
        return;
      }

      if (_abortWriteBeforePost(
        AiKind.color,
        epoch,
        workEpoch,
        error: '众筹状态已变化，未提交投入，请刷新后重试',
      )) {
        return;
      }
      if (!_ensureWriteSessionFresh(
        expectedAid: snapshot.aid,
        expectedSiteHost: snapshot.siteHost,
        expectedSessionEpoch: snapshot.sessionEpoch,
        expectedSessionVersion: snapshot.sessionVersion,
        expectedSessionToken: snapshot.sessionToken,
      )) {
        return;
      }

      final verifiedStatus = AiFeatureStatus.fromJson(
        verifiedJson,
        kind: AiKind.color,
      );
      if (!_matchesPoolConfirmationSnapshot(verifiedStatus, snapshot)) {
        await _applyStatusJson(
          AiKind.color,
          verifiedJson,
          epoch,
          allowDisabledReadOnly: true,
        );
        if (_abortWriteBeforePost(
          AiKind.color,
          epoch,
          workEpoch,
          error: '众筹状态已变化，未提交投入，请刷新后重试',
        )) {
          return;
        }
        final latest = _state.colorStatus;
        if (latest.state != AiTaskState.login &&
            !latest.isMaintenance &&
            latest.error == null) {
          final mismatchMsg =
              (latest.state == AiTaskState.queued ||
                  latest.state == AiTaskState.running ||
                  latest.state == AiTaskState.done)
              ? '作品已进入队列或完成，已停止投入（未扣费）'
              : '众筹进度、余额、风格或预计投入已变化，已停止投入，请核对最新信息后重新确认';
          _emit(
            _withFeature(
              AiKind.color,
              status: latest.copyWith(error: mismatchMsg),
            ),
          );
        }
        return;
      }

      // Step 2: Verified unchanged -> issue single non-retried POST.
      await _submitWriteRequest(
        kind: AiKind.color,
        epoch: epoch,
        workEpoch: workEpoch,
        expectedAid: snapshot.aid,
        expectedSiteHost: snapshot.siteHost,
        expectedSessionEpoch: snapshot.sessionEpoch,
        expectedSessionVersion: snapshot.sessionVersion,
        expectedSessionToken: snapshot.sessionToken,
        style: snapshot.styleToSend,
        pool: true,
        allowDisabledColor: true,
        clearColorSnapshotCache: true,
        unknownOutcomeError: '投入结果未知，请刷新确认当前众筹状态',
        failureFallbackError: '投入众筹失败，请刷新确认当前状态',
        buildFeedbackMessage: (parsedResponse) {
          if (parsedResponse.state == AiTaskState.pool) {
            return parsedResponse.poolContributed != null
                ? '已投入 ${parsedResponse.poolContributed} 页至众筹上色'
                : '已提交众筹上色投入';
          }
          if (parsedResponse.state == AiTaskState.queued ||
              parsedResponse.state == AiTaskState.running ||
              parsedResponse.state == AiTaskState.done) {
            return parsedResponse.poolFinished
                ? '已凑满额度，已自动加入 AI 上色队列'
                : '已加入 AI 上色队列';
          }
          return null;
        },
      );
    } finally {
      _colorPoolRequestInFlight = false;
    }
  }

  /// Captures an immutable snapshot of the current AI generation request state
  /// and session right before displaying the confirmation dialog.
  _AiRequestConfirmationSnapshot? captureRequestSnapshot(AiKind kind) {
    if (_disposed || isWriteInFlightFor(kind)) return null;
    if (!_state.isEnabled(kind)) return null;
    if (kind == AiKind.translation && !_state.translationAvailable) return null;
    final session = _captureValidatedSession();
    if (session == null) return null;
    final status = _state.statusFor(kind);
    if (!status.canRequest) return null;
    final activeColorStyle = _state.activeColorStyle;
    final String? styleToSend = kind == AiKind.color
        ? (status.isStyleLocked ? null : activeColorStyle)
        : 'default';
    return _AiRequestConfirmationSnapshot(
      kind: kind,
      aid: _state.aid,
      siteHost: session.liveHost,
      sessionEpoch: _sessionEpoch,
      sessionVersion: session.liveVersion,
      sessionToken: session.liveToken,
      featureEpoch: _epochs[kind] ?? 0,
      taskState: status.state,
      requiredCost: status.requiredCost,
      remainingQuota: status.quota?.remaining,
      isStyleLocked: status.isStyleLocked,
      serverStyle: status.style,
      activeColorStyle: activeColorStyle,
      styleToSend: styleToSend,
    );
  }

  /// Sends a generation request ONLY after explicit confirmation and strict
  /// login/session/quota/state checks. Never auto-invoked.
  Future<void> requestFeature(_AiRequestConfirmationSnapshot snapshot) async {
    final kind = snapshot.kind;
    if (_disposed || isWriteInFlightFor(kind) || !_state.isEnabled(kind)) {
      return;
    }
    if (kind == AiKind.translation && !_state.translationAvailable) return;
    if (!_ensureWriteSessionFresh(
      expectedAid: snapshot.aid,
      expectedSiteHost: snapshot.siteHost,
      expectedSessionEpoch: snapshot.sessionEpoch,
      expectedSessionVersion: snapshot.sessionVersion,
      expectedSessionToken: snapshot.sessionToken,
    )) {
      return;
    }
    final current = _state.statusFor(kind);
    if (snapshot.featureEpoch != (_epochs[kind] ?? 0) ||
        !current.canRequest ||
        current.state != snapshot.taskState ||
        current.requiredCost != snapshot.requiredCost ||
        current.quota?.remaining != snapshot.remainingQuota ||
        (kind == AiKind.color &&
            (current.isStyleLocked != snapshot.isStyleLocked ||
                (snapshot.isStyleLocked
                    ? current.style != snapshot.serverStyle
                    : _state.activeColorStyle != snapshot.activeColorStyle)))) {
      return;
    }

    final workEpoch = _workEpoch;
    _requestInFlight.add(kind);
    _cancelTimer(kind);
    final epoch = _bumpEpoch(kind);
    _pollCounts[kind] = 0;
    if (kind == AiKind.color) {
      _invalidateColorPoolSnapshot();
    }
    _emit(
      _withFeature(
        kind,
        status: current.copyWith(requesting: true, clearError: true),
      ).copyWith(clearColorStatusFetchedAt: kind == AiKind.color),
    );
    try {
      await _submitWriteRequest(
        kind: kind,
        epoch: epoch,
        workEpoch: workEpoch,
        expectedAid: snapshot.aid,
        expectedSiteHost: snapshot.siteHost,
        expectedSessionEpoch: snapshot.sessionEpoch,
        expectedSessionVersion: snapshot.sessionVersion,
        expectedSessionToken: snapshot.sessionToken,
        style: snapshot.styleToSend,
        unknownOutcomeError: '提交结果未知，请刷新确认当前状态',
        failureFallbackError: '发起任务失败，请稍后重试',
      );
    } finally {
      _requestInFlight.remove(kind);
    }
  }

  Future<void> _pollOnce(
    AiKind kind,
    int epoch, {
    bool allowDisabledReadOnly = false,
  }) async {
    final canRun = _state.isEnabled(kind) || allowDisabledReadOnly;
    if (_isStale(kind, epoch) || !canRun) return;
    if (kind == AiKind.translation && !_state.translationAvailable) return;
    try {
      final json = await _ensureClient().status(kind);
      final stillCanRun = _state.isEnabled(kind) || allowDisabledReadOnly;
      if (_isStale(kind, epoch) || !stillCanRun) return;
      if (kind == AiKind.translation && !_state.translationAvailable) return;
      await _applyStatusJson(
        kind,
        json,
        epoch,
        allowDisabledReadOnly: allowDisabledReadOnly,
      );
    } catch (_) {
      final stillCanRun = _state.isEnabled(kind) || allowDisabledReadOnly;
      if (_isStale(kind, epoch) || !stillCanRun) return;
      _cancelTimer(kind);
      if (kind == AiKind.color) {
        _invalidateColorPoolSnapshot();
      }
      final current = _state.statusFor(kind);
      _emit(
        _withFeature(
          kind,
          status: current.copyWith(
            loading: false,
            requesting: false,
            error: current.state == AiTaskState.unknown
                ? '提交结果未知，请刷新确认当前状态'
                : '网络请求失败，请检查网络后重试',
          ),
        ).copyWith(clearColorStatusFetchedAt: kind == AiKind.color),
      );
    }
  }

  Future<void> _applyStatusJson(
    AiKind kind,
    Map<String, dynamic> json,
    int epoch, {
    bool allowDisabledReadOnly = false,
    String? feedbackMessage,
  }) async {
    final enabledNow = _state.isEnabled(kind);
    final canApply = enabledNow || allowDisabledReadOnly;
    if (_isStale(kind, epoch) || !canApply) return;
    if (kind == AiKind.translation && !_state.translationAvailable) return;

    var parsed = AiFeatureStatus.fromJson(json, kind: kind);
    if (feedbackMessage != null &&
        feedbackMessage.isNotEmpty &&
        (parsed.message == null || parsed.message!.isEmpty) &&
        parsed.error == null) {
      parsed = parsed.copyWith(message: feedbackMessage);
    }

    // Never merge/load embedded result payloads while the display switch is OFF.
    var next = !enabledNow
        ? _withFeature(kind, status: parsed)
        : _mergeEmbeddedPages(kind, json, _withFeature(kind, status: parsed));

    if (kind == AiKind.color) {
      final resolvedStyle = parsed.resolveDefaultStyleKey(
        preferred: _state.selectedColorStyle,
      );
      if (next.selectedColorStyle != resolvedStyle) {
        next = next.copyWith(selectedColorStyle: resolvedStyle);
      }
      if (parsed.ok && parsed.state != AiTaskState.login) {
        final fetchedAt = _nowFn();
        _recordColorPoolSnapshot(fetchedAt);
        next = next.copyWith(colorStatusFetchedAt: fetchedAt);
      } else {
        _invalidateColorPoolSnapshot();
        next = next.copyWith(clearColorStatusFetchedAt: true);
      }
    }
    _emit(next);

    // Hard guarantee: when the feature display switch is OFF, never fetch
    // results, never download images, and never start polling.
    if (!enabledNow) {
      _cancelTimer(kind);
      _pollCounts[kind] = 0;
      return;
    }

    if (parsed.state == AiTaskState.done) {
      _cancelTimer(kind);
      _pollCounts[kind] = 0;
      if (!(_doneLoaded[kind] ?? false)) {
        await _fetchResult(kind, epoch, markDone: true);
      }
      return;
    }

    final shouldFetchPartialColor =
        kind == AiKind.color &&
        parsed.ok &&
        parsed.state != AiTaskState.login &&
        (parsed.isStyleLocked || parsed.state == AiTaskState.maint) &&
        parsed.donePages != null &&
        parsed.donePages! > 0 &&
        parsed.donePages! > _lastColorPartialDone;
    if (shouldFetchPartialColor) {
      await _fetchResult(
        AiKind.color,
        epoch,
        markDone: false,
        partialDonePages: parsed.donePages!,
      );
    }

    if (parsed.isActiveTask) {
      if (!_isStale(kind, epoch) &&
          _state.isEnabled(kind) &&
          _state.statusFor(kind).isActiveTask) {
        _scheduleNextPoll(kind, epoch);
      }
      return;
    }

    _cancelTimer(kind);
    _pollCounts[kind] = 0;
  }

  Future<void> _fetchResult(
    AiKind kind,
    int epoch, {
    required bool markDone,
    int? partialDonePages,
  }) async {
    if (_isStale(kind, epoch) || !_state.isEnabled(kind)) return;
    if (kind == AiKind.translation && !_state.translationAvailable) return;
    try {
      final json = await _ensureClient().result(kind);
      if (_isStale(kind, epoch) || !_state.isEnabled(kind)) return;
      final resultStatus = AiFeatureStatus.fromJson(json, kind: kind);
      if (resultStatus.state == AiTaskState.login) {
        _cancelTimer(kind);
        _emit(_withFeature(kind, status: resultStatus));
        return;
      }
      if (!resultStatus.ok) {
        if (markDone) {
          _emit(
            _withFeature(
              kind,
              status: _state
                  .statusFor(kind)
                  .copyWith(error: resultStatus.error ?? '获取 AI 结果失败，请点击重试'),
            ),
          );
        }
        return;
      }
      if (kind == AiKind.translation) {
        final parsed = _parseTranslationPages(json, _pageKeyFn);
        if (markDone) _doneLoaded[AiKind.translation] = true;
        _emit(
          _state.copyWith(
            translationPages: Map.unmodifiable(parsed),
            translationStatus: _state.translationStatus.copyWith(
              clearError: true,
            ),
          ),
        );
      } else {
        final merged = <String, String>{
          ..._state.colorPages,
          ..._parseColorPages(json, _pageKeyFn),
        };
        if (markDone) _doneLoaded[AiKind.color] = true;
        final reportedDone = resultStatus.donePages ?? merged.length;
        final nextPartialDone =
            partialDonePages != null && partialDonePages > reportedDone
            ? partialDonePages
            : reportedDone;
        if (nextPartialDone > _lastColorPartialDone) {
          _lastColorPartialDone = nextPartialDone;
        }
        final fallback = _evaluateColorPagesFallback(merged);
        _emit(
          _state.copyWith(
            colorPages: Map.unmodifiable(merged),
            colorStatus: _state.colorStatus.copyWith(clearError: true),
            colorCdnFallback: fallback,
            clearColorCdnFallback: fallback == null,
          ),
        );
      }
    } on AiApiException catch (e) {
      if (_isStale(kind, epoch) || !_state.isEnabled(kind)) return;
      if (e.statusCode == 401 || e.statusCode == 403) {
        _cancelTimer(kind);
        _pollCounts[kind] = 0;
        _emit(
          _withFeature(
            kind,
            status: _state
                .statusFor(kind)
                .copyWith(
                  ok: false,
                  state: AiTaskState.login,
                  loading: false,
                  requesting: false,
                  message: '请先登录或重新登录后查看 AI 结果',
                  clearError: true,
                ),
          ),
        );
        return;
      }
      if (markDone) {
        _emit(
          _withFeature(
            kind,
            status: _state.statusFor(kind).copyWith(error: '获取 AI 结果失败，请点击重试'),
          ),
        );
      }
    } catch (_) {
      if (_isStale(kind, epoch) || !_state.isEnabled(kind)) return;
      if (markDone) {
        _emit(
          _withFeature(
            kind,
            status: _state.statusFor(kind).copyWith(error: '获取 AI 结果失败，请点击重试'),
          ),
        );
      }
    }
  }

  void _scheduleNextPoll(AiKind kind, int epoch) {
    _cancelTimer(kind);
    if (_isStale(kind, epoch) || !_state.isEnabled(kind)) return;
    if (kind == AiKind.translation && !_state.translationAvailable) return;
    final used = _pollCounts[kind] ?? 0;
    if (used >= _maxPolls) {
      _emit(
        _withFeature(
          kind,
          status: _state
              .statusFor(kind)
              .copyWith(
                loading: false,
                requesting: false,
                error: '任务仍在处理中，已暂停自动轮询，请手动刷新查看进度',
              ),
        ),
      );
      return;
    }
    _pollCounts[kind] = used + 1;
    _timers[kind] = Timer(_pollInterval, () {
      _timers[kind] = null;
      if (_isStale(kind, epoch) || !_state.isEnabled(kind)) return;
      unawaited(_pollOnce(kind, epoch));
    });
  }

  AiReaderState _mergeEmbeddedPages(
    AiKind kind,
    Map<String, dynamic> json,
    AiReaderState base,
  ) {
    final rawPages = _unwrapPayload(json)['pages'];
    if (kind == AiKind.translation && rawPages is List) {
      final parsed = _parseTranslationPages(json, _pageKeyFn);
      if (parsed.isNotEmpty) {
        return base.copyWith(translationPages: Map.unmodifiable(parsed));
      }
    } else if (kind == AiKind.color && rawPages is Map) {
      final parsed = _parseColorPages(json, _pageKeyFn);
      if (parsed.isNotEmpty) {
        final merged = <String, String>{...base.colorPages, ...parsed};
        final fallback = _evaluateColorPagesFallback(merged);
        return base.copyWith(
          colorPages: Map.unmodifiable(merged),
          colorCdnFallback: fallback,
          clearColorCdnFallback: fallback == null,
        );
      }
    }
    return base;
  }

  AiColorCdnFallback? _evaluateColorPagesFallback(Map<String, String> pages) {
    final siteHost = _siteHostFn();
    final untrustedHosts = <String>{};
    var hasUnsafeUrl = false;
    var blockedPages = 0;

    for (final url in pages.values) {
      final check = validateAiColorImageUrl(url, siteHost: siteHost);
      if (!check.allowed) {
        blockedPages++;
        if (check.blockReason == AiColorImageBlockReason.untrustedCdnHost &&
            check.host != null &&
            check.host!.isNotEmpty) {
          untrustedHosts.add(check.host!);
        } else {
          hasUnsafeUrl = true;
        }
      }
    }

    final runtime = _runtimeColorCdnFallback;
    if (runtime != null) {
      untrustedHosts.addAll(runtime.untrustedHosts);
      hasUnsafeUrl = hasUnsafeUrl || runtime.hasUnsafeUrl;
    }

    if (blockedPages == 0 && untrustedHosts.isEmpty && !hasUnsafeUrl) {
      return null;
    }
    final sortedHosts = untrustedHosts.toList()..sort();
    return AiColorCdnFallback(
      untrustedHosts: List<String>.unmodifiable(sortedHosts),
      hasUnsafeUrl: hasUnsafeUrl,
      blockedPages: blockedPages,
      totalColorPages: pages.length,
    );
  }

  void _reportPageResult(
    AiPageImageProvider provider,
    Set<AiPageFailure> failures,
  ) {
    // Image resolution can finish during a frame. Ignore obsolete page renders
    // (book/session/host, options, result, or retry changes) before notifying UI.
    scheduleMicrotask(() {
      if (_disposed ||
          provider !=
              AiPageImageProvider(
                url: provider.url,
                state: _state,
                scale: provider.scale,
                pageKeyFn: _pageKeyFn,
              )) {
        return;
      }
      final key = provider.url;
      final wasRetrying = _state.retryingPages.contains(key);
      if (!wasRetrying &&
          setEquals(
            failures,
            _state.pageFailures[key] ?? const <AiPageFailure>{},
          )) {
        return;
      }
      final next = Map<String, Set<AiPageFailure>>.of(_state.pageFailures);
      if (failures.isEmpty) {
        next.remove(key);
      } else {
        next[key] = Set<AiPageFailure>.unmodifiable(failures);
      }
      final retrying = Set<String>.of(_state.retryingPages)..remove(key);
      _emit(
        _state.copyWith(
          pageFailures: Map.unmodifiable(next),
          retryingPages: Set<String>.unmodifiable(retrying),
        ),
      );
      if (failures.contains(AiPageFailure.colorLoad) &&
          !failures.contains(AiPageFailure.colorBlocked) &&
          _state.colorEnabled &&
          !_disposed) {
        final expectedScope = _state._pageCacheScope;
        final scheduler = _pageAutoRetries.putIfAbsent(
          key,
          ImageAutoRetryScheduler.new,
        );
        scheduler.scheduleRetry(
          attemptKey: (expectedScope, provider._retryVersion),
          url: key,
          onRetry: () {
            if (_disposed ||
                !_state.colorEnabled ||
                !identical(_state._pageCacheScope, expectedScope)) {
              return;
            }
            _triggerPageRetry(key, manual: false);
          },
        );
      } else {
        _pageAutoRetries.remove(key)?.dispose();
      }
    });
  }

  void _resetPageAutoRetries() {
    for (final scheduler in _pageAutoRetries.values) {
      scheduler.dispose();
    }
    _pageAutoRetries.clear();
  }

  void _triggerPageRetry(String url, {required bool manual}) {
    if (_disposed || _state.retryingPages.contains(url)) return;
    final failures = _state.failuresFor(url);
    if (manual) {
      if (!failures.contains(AiPageFailure.colorLoad) &&
          !failures.contains(AiPageFailure.translationPaint)) {
        return;
      }
      _pageAutoRetries[url]?.reset();
    } else {
      if (!_state.colorEnabled ||
          !failures.contains(AiPageFailure.colorLoad) ||
          failures.contains(AiPageFailure.colorBlocked)) {
        return;
      }
    }
    // Only this page's image key changes. Reuse the existing result and normal
    // fetch/decode/paint path: no status polling, generation, or whole-book fetch.
    final versions = Map<String, int>.of(_state.pageRetryVersions)
      ..[url] = (_state.pageRetryVersions[url] ?? 0) + 1;
    final retrying = Set<String>.of(_state.retryingPages)..add(url);
    _emit(
      _state.copyWith(
        pageRetryVersions: Map.unmodifiable(versions),
        retryingPages: Set<String>.unmodifiable(retrying),
      ),
    );
  }

  void retryPage(String url) => _triggerPageRetry(url, manual: true);

  void _reportColorCdnBlocked(AiColorImageUrlCheck check) {
    if (_disposed || !_state.colorEnabled || check.allowed) {
      return;
    }
    final base = _runtimeColorCdnFallback ?? const AiColorCdnFallback();
    final mergedRuntime = base.mergeRuntimeBlock(check);
    if (mergedRuntime == _runtimeColorCdnFallback &&
        _state.colorCdnFallback != null) {
      return;
    }
    _runtimeColorCdnFallback = mergedRuntime;
    scheduleMicrotask(() {
      if (_disposed || !_state.colorEnabled) {
        return;
      }
      final nextFallback = _evaluateColorPagesFallback(_state.colorPages);
      if (nextFallback != _state.colorCdnFallback) {
        _emit(
          _state.copyWith(
            colorCdnFallback: nextFallback,
            clearColorCdnFallback: nextFallback == null,
          ),
        );
      }
    });
  }

  AiReaderState _withFeature(
    AiKind kind, {
    bool? enabled,
    AiFeatureStatus? status,
  }) {
    if (kind == AiKind.translation) {
      return _state.copyWith(
        translationEnabled: enabled ?? _state.translationEnabled,
        translationStatus: status ?? _state.translationStatus,
      );
    }
    return _state.copyWith(
      colorEnabled: enabled ?? _state.colorEnabled,
      colorStatus: status ?? _state.colorStatus,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _workEpoch++;
    _resetPageAutoRetries();
    for (final kind in AiKind.values) {
      _cancelTimer(kind);
      _bumpEpoch(kind);
    }
    _client?.close();
    _client = null;
    super.dispose();
  }
}

class _AiReaderInherited extends InheritedWidget {
  final AiReaderState state;
  final _AiReaderController controller;

  const _AiReaderInherited({
    required this.state,
    required this.controller,
    required super.child,
  });

  static _AiReaderController? controllerOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_AiReaderInherited>()?.controller;

  @override
  bool updateShouldNotify(_AiReaderInherited oldWidget) =>
      !identical(state, oldWidget.state) ||
      !identical(controller, oldWidget.controller);
}

/// Holds per-book on-demand AI translation/color state. Defaults to OFF with
/// zero network calls during normal reading; opening the AI panel queries
/// read-only color status once without fetching results or polling while the
/// color display switch is OFF. Polling runs only while enabled and active, and
/// stops on disable, book change (`aid`), or disposal.
class AiReaderScope extends StatefulWidget {
  final int aid;
  final Widget child;
  final bool translationAvailable;
  @visibleForTesting
  final AiReaderClient Function(int aid)? clientFactory;
  @visibleForTesting
  final Duration pollInterval;
  @visibleForTesting
  final int maxPolls;
  @visibleForTesting
  final Duration colorStatusMaxAge;
  @visibleForTesting
  final DateTime Function()? now;
  @visibleForTesting
  final AiLoginLauncher? loginLauncher;
  @visibleForTesting
  final bool Function()? isLoggedIn;
  @visibleForTesting
  final int Function()? sessionVersion;
  @visibleForTesting
  final account.AccountSessionToken? Function()? sessionToken;
  @visibleForTesting
  final AiPageKeyFn? pageKey;
  @visibleForTesting
  final ContentConvertMode Function()? contentConvertMode;
  @visibleForTesting
  final String? siteHost;

  const AiReaderScope({
    super.key,
    required this.aid,
    required this.child,
    this.translationAvailable = true,
    this.clientFactory,
    this.pollInterval = const Duration(seconds: 3),
    this.maxPolls = defaultAiMaxPolls,
    this.colorStatusMaxAge = defaultAiColorStatusMaxAge,
    this.now,
    this.loginLauncher,
    this.isLoggedIn,
    this.sessionVersion,
    this.sessionToken,
    this.pageKey,
    this.contentConvertMode,
    this.siteHost,
  });

  static AiReaderState? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AiReaderInherited>()?.state;

  @override
  State<AiReaderScope> createState() => _AiReaderScopeState();
}

class _AiReaderScopeState extends State<AiReaderScope> {
  late final _AiReaderController _controller;

  @override
  void initState() {
    super.initState();
    final String Function() siteHostFn = widget.siteHost != null
        ? () => widget.siteHost!
        : _currentSiteHostSafe;
    final useDefaultLoginState = widget.isLoggedIn == null;
    _controller = _AiReaderController(
      aid: widget.aid,
      translationAvailable: widget.translationAvailable,
      clientFactory:
          widget.clientFactory ??
          (int aid) => _AiApiAdapter(AiApi(host: siteHostFn(), aid: aid)),
      pollInterval: widget.pollInterval,
      maxPolls: widget.maxPolls,
      colorStatusMaxAge: widget.colorStatusMaxAge,
      nowFn: widget.now ?? DateTime.now,
      loginLauncher: widget.loginLauncher ?? loginDialog,
      isLoggedInFn: widget.isLoggedIn ?? () => loginState == LoginState.success,
      sessionVersionFn:
          widget.sessionVersion ??
          (useDefaultLoginState ? () => loginSessionVersion : null),
      sessionTokenFn:
          widget.sessionToken ??
          (useDefaultLoginState ? () => loginSessionToken : null),
      enforceAccountSessionToken:
          useDefaultLoginState || widget.sessionToken != null,
      pageKeyFn: widget.pageKey ?? aiPageKey,
      contentConvertModeFn:
          widget.contentConvertMode ?? () => currentContentConvertMode,
      siteHostFn: siteHostFn,
    );
    loginEvent.addListener(_onLoginChanged);
    hostEvent.addListener(_onHostChanged);
    contentConvertEvent.addListener(_onContentConvertChanged);
  }

  void _onLoginChanged() => _controller.syncLoginState();

  void _onHostChanged() => _controller.resetForHostChange();

  void _onContentConvertChanged() => _controller.syncContentConvertMode();

  @override
  void didUpdateWidget(covariant AiReaderScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.translationAvailable != widget.translationAvailable) {
      _controller.setTranslationAvailable(
        widget.translationAvailable,
        deferNotify: true,
      );
    }
    if (oldWidget.aid != widget.aid) {
      _controller.resetForBook(widget.aid, deferNotify: true);
    } else if (oldWidget.siteHost != widget.siteHost) {
      _controller.resetForHostChange(deferNotify: true);
    }
  }

  @override
  void dispose() {
    loginEvent.removeListener(_onLoginChanged);
    hostEvent.removeListener(_onHostChanged);
    contentConvertEvent.removeListener(_onContentConvertChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? child) => _AiReaderInherited(
        state: _controller.state,
        controller: _controller,
        child: child!,
      ),
      child: widget.child,
    );
  }
}

/// Icon button that opens the AI translation & color panel.
class AiReaderButton extends StatelessWidget {
  const AiReaderButton({super.key});

  static bool _isFeatureActiveJob(AiFeatureStatus status) {
    return status.loading ||
        status.requesting ||
        (status.isActiveTask && status.error == null);
  }

  static bool _isFeatureError(AiFeatureStatus status) {
    return status.error != null || status.state == AiTaskState.failed;
  }

  @override
  Widget build(BuildContext context) {
    final aiState = AiReaderScope.of(context);
    final enabled = aiState?.enabled ?? false;
    final translationAvailable = aiState?.translationAvailable ?? true;
    final hasColorCdnFallback =
        (aiState?.colorEnabled ?? false) && aiState?.colorCdnFallback != null;
    final translationStatus = aiState?.translationStatus;
    final colorStatus = aiState?.colorStatus;
    final hasActiveJob =
        (translationAvailable &&
            translationStatus != null &&
            _isFeatureActiveJob(translationStatus)) ||
        (colorStatus != null && _isFeatureActiveJob(colorStatus));
    final hasError =
        (translationAvailable &&
            translationStatus != null &&
            _isFeatureError(translationStatus)) ||
        (colorStatus != null && _isFeatureError(colorStatus));

    final theme = Theme.of(context);
    final foreground =
        IconTheme.of(context).color ??
        theme.appBarTheme.foregroundColor ??
        theme.colorScheme.onSurface;
    final isLightForeground = foreground.computeLuminance() > 0.5;
    final amberColor = isLightForeground
        ? Colors.amberAccent
        : Colors.amber.shade800;
    final errorColor = isLightForeground
        ? Colors.redAccent
        : Colors.red.shade700;
    final progressColor = isLightForeground
        ? Colors.cyanAccent
        : theme.colorScheme.primary;

    final baseTooltip = translationAvailable ? 'AI 翻译与上色' : 'AI 上色';
    final String tooltip;
    if (hasColorCdnFallback) {
      tooltip = '$baseTooltip（部分上色图无法显示，已显示原图）';
    } else if (hasActiveJob) {
      tooltip = '$baseTooltip（任务处理中）';
    } else if (hasError) {
      tooltip = '$baseTooltip（状态异常，点击查看）';
    } else {
      tooltip = baseTooltip;
    }

    final iconColor = hasColorCdnFallback ? amberColor : foreground;
    final showPill = enabled || hasColorCdnFallback;
    final pillColor = hasColorCdnFallback ? amberColor : foreground;

    Widget? badge;
    if (hasActiveJob) {
      badge = Container(
        key: const ValueKey<String>('ai_reader_button_progress_badge'),
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          color: progressColor,
          shape: BoxShape.circle,
          border: Border.all(
            color: isLightForeground ? Colors.black54 : Colors.white,
            width: 1,
          ),
        ),
      );
    } else if (hasColorCdnFallback) {
      badge = Container(
        key: const ValueKey<String>('ai_reader_button_fallback_badge'),
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          color: amberColor,
          shape: BoxShape.circle,
          border: Border.all(
            color: isLightForeground ? Colors.black54 : Colors.white,
            width: 1,
          ),
        ),
      );
    } else if (hasError) {
      badge = Container(
        key: const ValueKey<String>('ai_reader_button_error_badge'),
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          color: errorColor,
          shape: BoxShape.circle,
          border: Border.all(
            color: isLightForeground ? Colors.black54 : Colors.white,
            width: 1,
          ),
        ),
      );
    }

    return IconButton(
      tooltip: tooltip,
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      icon: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Container(
            key: showPill
                ? const ValueKey<String>('ai_reader_button_active_pill')
                : null,
            width: 34,
            height: 34,
            decoration: showPill
                ? BoxDecoration(
                    color: pillColor.withValues(alpha: 0.18),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: pillColor.withValues(alpha: 0.48),
                    ),
                  )
                : null,
            alignment: Alignment.center,
            child: Icon(Icons.auto_awesome, color: iconColor, size: 22),
          ),
          if (badge != null) Positioned(right: -1, top: -1, child: badge),
        ],
      ),
      onPressed: () {
        final controller = _AiReaderInherited.controllerOf(context);
        if (controller == null || controller.isDisposed) return;
        unawaited(controller.inspectStatusOnPanelOpen());
        showReaderDarkBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          builder: (_) => _AiReaderPanel(controller: controller),
        );
      },
    );
  }
}

class _AiReaderPanel extends StatelessWidget {
  final _AiReaderController controller;
  const _AiReaderPanel({required this.controller});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, Widget? _) {
        if (controller.isDisposed) return const SizedBox.shrink();
        final state = controller.state;
        final showHeaderRefresh =
            state.enabled ||
            (state.translationAvailable &&
                (state.translationStatus.state != AiTaskState.idle ||
                    state.translationStatus.error != null)) ||
            state.colorStatus.state != AiTaskState.idle ||
            state.colorStatus.error != null;
        return ReaderDarkSheetChrome(
          dragHandleKey: const ValueKey<String>('ai_reader_drag_handle'),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.8,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.auto_awesome,
                        color: Colors.white,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          state.translationAvailable ? 'AI 翻译与上色' : 'AI 上色',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (showHeaderRefresh)
                        IconButton(
                          tooltip: '刷新状态',
                          icon: const Icon(
                            Icons.refresh,
                            color: Colors.white70,
                            size: 20,
                          ),
                          onPressed: controller.hasWriteInFlight
                              ? null
                              : controller.refreshPanel,
                        ),
                      IconButton(
                        tooltip: '关闭',
                        icon: const Icon(
                          Icons.close,
                          color: Colors.white70,
                          size: 20,
                        ),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  const Divider(color: Colors.white24, height: 12),
                  if (state.translationAvailable) ...[
                    _buildFeatureCard(
                      context: context,
                      kind: AiKind.translation,
                      title: 'AI 翻译',
                      icon: Icons.translate,
                      enabled: state.translationEnabled,
                      status: state.translationStatus,
                      loadedCount: state.translationPages.length,
                      loggedIn: state.loggedIn,
                      extraControls: _buildTranslationOptions(state),
                    ),
                    const SizedBox(height: 10),
                  ],
                  _buildFeatureCard(
                    context: context,
                    kind: AiKind.color,
                    title: 'AI 上色',
                    icon: Icons.palette_outlined,
                    enabled: state.colorEnabled,
                    status: state.colorStatus,
                    loadedCount: state.colorPages.length,
                    loggedIn: state.loggedIn,
                    colorCdnFallback: state.colorEnabled
                        ? state.colorCdnFallback
                        : null,
                    titleBadge: _buildColorTitleBadge(state),
                    extraControls: _buildColorStyleSection(state),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget? _buildColorTitleBadge(AiReaderState state) {
    final status = state.colorStatus;
    if (!status.isStyleLocked) return null;
    if (status.styles.isEmpty && status.style == null) return null;
    final info = status.styleInfoFor(state.activeColorStyle);
    return Container(
      margin: const EdgeInsets.only(left: 6),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.white.withAlpha(24),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.white24),
      ),
      child: Text(
        info.shortLabel,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: Colors.white70, fontSize: 11),
      ),
    );
  }

  Widget _buildFeatureCard({
    required BuildContext context,
    required AiKind kind,
    required String title,
    required IconData icon,
    required bool enabled,
    required AiFeatureStatus status,
    required int loadedCount,
    required bool loggedIn,
    AiColorCdnFallback? colorCdnFallback,
    Widget? titleBadge,
    Widget? extraControls,
  }) {
    final metrics = _buildMetricsText(
      kind,
      status,
      loadedCount,
      enabled: enabled,
    );
    final writeBusy = controller.isWriteInFlightFor(kind);
    final showDetails =
        enabled ||
        status.state != AiTaskState.idle ||
        status.loading ||
        status.error != null;
    final maintNotice = status.isMaintenance
        ? (status.maintMessage ??
              (status.state == AiTaskState.done
                  ? '服务维护中，暂停发起新任务（已有结果照常可看）'
                  : '服务维护中，暂停发起新任务（已完成作品照常可看）'))
        : null;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withAlpha(14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: Colors.white, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    if (titleBadge != null) Flexible(child: titleBadge),
                  ],
                ),
              ),
              Switch(
                key: ValueKey<String>('ai_switch_${kind.name}'),
                value: enabled,
                onChanged: writeBusy
                    ? null
                    : (bool value) =>
                          unawaited(controller.setFeatureEnabled(kind, value)),
              ),
            ],
          ),
          if (showDetails) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Flexible(
                  child: Text(
                    '状态：${_taskStateLabel(status.state)}',
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                ),
                if (status.loading ||
                    status.requesting ||
                    (enabled &&
                        status.isActiveTask &&
                        status.error == null)) ...[
                  const SizedBox(width: 8),
                  const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ],
              ],
            ),
            if (maintNotice != null) ...[
              const SizedBox(height: 4),
              Text(
                maintNotice,
                style: const TextStyle(color: Colors.amberAccent, fontSize: 12),
              ),
            ],
            if (metrics.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                metrics,
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ],
            if (status.message != null &&
                status.message!.isNotEmpty &&
                status.message != maintNotice) ...[
              const SizedBox(height: 4),
              Text(
                status.message!,
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ],
            if (colorCdnFallback != null) ...[
              const SizedBox(height: 6),
              Container(
                key: const ValueKey<String>('ai_color_cdn_fallback_notice'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.amberAccent.withAlpha(24),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.amberAccent.withAlpha(110)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.warning_amber_rounded,
                        color: Colors.amberAccent,
                        size: 16,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        colorCdnFallback.displayMessage(),
                        style: const TextStyle(
                          color: Colors.amberAccent,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (status.error != null) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      status.error!,
                      style: const TextStyle(
                        color: Colors.orangeAccent,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: writeBusy
                        ? null
                        : enabled
                        ? () => controller.refresh(kind)
                        : () => controller.refreshFeatureStatus(kind),
                    child: Text(
                      status.isActiveTask || status.state == AiTaskState.unknown
                          ? '刷新状态'
                          : '重试',
                    ),
                  ),
                ],
              ),
            ],
            if (enabled || status.state != AiTaskState.idle)
              _buildFeatureAction(
                context,
                kind,
                title,
                status,
                loggedIn,
                enabled: enabled,
              ),
          ],
          if (extraControls != null) ...[
            const Divider(color: Colors.white12, height: 14),
            extraControls,
          ],
        ],
      ),
    );
  }

  Widget? _buildColorStyleSection(AiReaderState state) {
    final status = state.colorStatus;
    if (!state.colorEnabled && status.state == AiTaskState.idle) return null;
    if (status.state == AiTaskState.idle ||
        status.state == AiTaskState.unavailable ||
        status.state == AiTaskState.login) {
      return null;
    }
    final hasStyles = status.styles.isNotEmpty;
    final locked = status.isStyleLocked;
    if (!hasStyles && (!locked || status.style == null)) {
      return null;
    }

    final activeKey = state.activeColorStyle;
    final activeInfo = status.styleInfoFor(activeKey);
    final canPick =
        state.loggedIn &&
        !locked &&
        !status.isMaintenance &&
        !status.loading &&
        !status.requesting &&
        !controller.isWriteInFlightFor(AiKind.color);

    final String descText;
    if (locked) {
      if (status.state == AiTaskState.done) {
        descText = '此作品已采用「${activeInfo.shortLabel}」风格上色（固定单一风格）';
      } else if (status.state == AiTaskState.pool) {
        descText = '此众筹已锁定「${activeInfo.shortLabel}」风格';
      } else {
        descText = '任务已锁定「${activeInfo.shortLabel}」风格';
      }
    } else if (activeInfo.description != null &&
        activeInfo.description!.isNotEmpty) {
      descText = '${activeInfo.label}：${activeInfo.description}';
    } else {
      descText = '当前风格：${activeInfo.label}';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text(
              '上色风格',
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
            if (locked) ...[
              const SizedBox(width: 6),
              const Text(
                '已锁定',
                style: TextStyle(color: Colors.white54, fontSize: 11),
              ),
            ],
          ],
        ),
        if (hasStyles) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final styleItem in status.styles)
                ChoiceChip(
                  key: ValueKey<String>('ai_color_style_${styleItem.key}'),
                  label: Text(styleItem.label),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  selected: styleItem.key == activeKey,
                  onSelected: canPick
                      ? (_) => controller.setSelectedColorStyle(styleItem.key)
                      : null,
                ),
            ],
          ),
        ],
        const SizedBox(height: 4),
        Text(
          descText,
          style: const TextStyle(color: Colors.white60, fontSize: 12),
        ),
      ],
    );
  }

  Widget _buildFeatureAction(
    BuildContext context,
    AiKind kind,
    String title,
    AiFeatureStatus status,
    bool loggedIn, {
    required bool enabled,
  }) {
    if (status.loading || status.requesting) return const SizedBox.shrink();
    if (kind == AiKind.translation && status.state == AiTaskState.pool) {
      return const Padding(
        padding: EdgeInsets.only(top: 6),
        child: Text(
          '当前为众筹/拼单池状态，客户端不支持兑换或参与众筹。',
          style: TextStyle(color: Colors.white60, fontSize: 12),
        ),
      );
    }
    final needsLoginPrompt =
        status.state == AiTaskState.login ||
        (status.ok &&
            !status.isMaintenance &&
            !loggedIn &&
            ((enabled &&
                    (status.state == AiTaskState.none ||
                        status.state == AiTaskState.failed)) ||
                (kind == AiKind.color && status.state == AiTaskState.pool)));
    if (needsLoginPrompt) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                kind == AiKind.color && status.state == AiTaskState.pool
                    ? '请先登录后再参与众筹'
                    : '请先登录后再发起生成',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ),
            ElevatedButton(
              key: ValueKey<String>('ai_login_${kind.name}'),
              onPressed: () => unawaited(controller.openLogin(context)),
              child: const Text('去登录'),
            ),
          ],
        ),
      );
    }
    if (!status.ok || status.isMaintenance) return const SizedBox.shrink();

    if (!enabled && status.state == AiTaskState.done && status.error == null) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(
          '已有$title结果，开启上方开关即可查看。',
          style: const TextStyle(color: Colors.white60, fontSize: 12),
        ),
      );
    }

    if (kind == AiKind.color && status.state == AiTaskState.pool) {
      if (controller.isColorStatusExpired) {
        return _buildPoolExpiredRow('当前众筹状态已过期，请刷新后再投入。');
      }
      if (status.poolNeed == null ||
          status.poolGot == null ||
          !status.hasClearQuota ||
          !status.hasClearColorPoolStyle) {
        return const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text(
            '众筹进度、风格或额度信息不明确，暂不可投入。',
            style: TextStyle(color: Colors.amberAccent, fontSize: 12),
          ),
        );
      }
      if ((status.poolRemaining ?? 0) <= 0) {
        return _buildPoolExpiredRow('众筹目标已凑满，请刷新查看排队进度。');
      }
      if (status.isColorPoolEligibilityBlocked) {
        if (status.hasNewAccountWait) {
          final giftPart = status.dailyGift != null
              ? '每日 ${status.dailyGift} 页免费额度'
              : '每日免费额度';
          return Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '新注册账号次日登录可领$giftPart，暂不可投入众筹。',
              style: const TextStyle(color: Colors.amberAccent, fontSize: 12),
            ),
          );
        }
        return const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text(
            '当前账号暂未获得上色众筹资格，无法投入。',
            style: TextStyle(color: Colors.amberAccent, fontSize: 12),
          ),
        );
      }
      if ((status.quota?.remaining ?? 0) < 1) {
        return const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text(
            '当前可用上色额度为 0，暂不可投入众筹（不支持额度兑换）。',
            style: TextStyle(color: Colors.amberAccent, fontSize: 12),
          ),
        );
      }
      final cost = status.colorPoolContributionCost;
      if (!status.canContributeColorPool || cost == null || cost <= 0) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '仅投入本人现有额度，凑满后将自动加入上色排队（不支持兑换）。',
              style: TextStyle(color: Colors.white60, fontSize: 12),
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerRight,
              child: ElevatedButton(
                key: const ValueKey<String>('ai_pool_contribute_color'),
                onPressed: () =>
                    _confirmAndContributeColorPool(context, status),
                child: Text('投入众筹 $cost 页'),
              ),
            ),
          ],
        ),
      );
    }

    if (status.state == AiTaskState.none ||
        status.state == AiTaskState.failed) {
      if (status.hasNewAccountWait &&
          !status.hasSufficientQuota &&
          !(kind == AiKind.color && status.canContributeColorPool)) {
        final giftPart = status.dailyGift != null
            ? '每日 ${status.dailyGift} 页免费额度'
            : '每日免费额度';
        final detail = status.hasClearQuota && status.hasClearCost
            ? '（需要 ${status.requiredCost}，当前剩余 ${status.quota!.remaining}）'
            : '';
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            '新注册账号次日登录可领$giftPart$detail，暂不可发起生成。',
            style: const TextStyle(color: Colors.amberAccent, fontSize: 12),
          ),
        );
      }
      if (status.isEligibilityBlocked &&
          !(kind == AiKind.color && status.canContributeColorPool)) {
        return const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text(
            '当前账号暂未获得免费上色资格，无法发起生成。',
            style: TextStyle(color: Colors.amberAccent, fontSize: 12),
          ),
        );
      }
      if (!status.hasClearQuota || !status.hasClearCost) {
        if (!enabled) return const SizedBox.shrink();
        return const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text(
            '额度或消耗页数不明确，暂不支持发起生成。',
            style: TextStyle(color: Colors.amberAccent, fontSize: 12),
          ),
        );
      }
      if (!status.hasSufficientQuota) {
        if (kind == AiKind.color && status.isColorPoolInitiation) {
          if (controller.isColorStatusExpired) {
            return _buildPoolExpiredRow('当前上色状态已过期，请刷新后再发起众筹。');
          }
          if (status.isColorPoolEligibilityBlocked) {
            return const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                '当前账号暂未获得上色众筹资格，无法发起众筹。',
                style: TextStyle(color: Colors.amberAccent, fontSize: 12),
              ),
            );
          }
          final cost = status.colorPoolContributionCost;
          if (status.canContributeColorPool && cost != null && cost > 0) {
            return Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '剩余额度不足（需要 ${status.requiredCost}，剩余 ${status.quota!.remaining}），可手动投入本人 $cost 页额度发起众筹（${status.poolDays ?? 3} 天内凑满自动排队，不支持兑换）。',
                    style: const TextStyle(
                      color: Colors.amberAccent,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: ElevatedButton(
                      key: const ValueKey<String>('ai_pool_contribute_color'),
                      onPressed: () =>
                          _confirmAndContributeColorPool(context, status),
                      child: Text('发起众筹（投入 $cost 页）'),
                    ),
                  ),
                ],
              ),
            );
          }
        }
        final refillHint = kind == AiKind.translation && status.refill != null
            ? '（每日恢复 ${status.refill} 页）'
            : '';
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            '剩余额度不足（需要 ${status.requiredCost}，剩余 ${status.quota!.remaining}），无法发起生成。$refillHint',
            style: const TextStyle(color: Colors.amberAccent, fontSize: 12),
          ),
        );
      }
      if (!enabled) {
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            '当前额度充足，开启「$title」开关后可发起生成。',
            style: const TextStyle(color: Colors.white60, fontSize: 12),
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Align(
          alignment: Alignment.centerRight,
          child: ElevatedButton(
            key: ValueKey<String>('ai_request_${kind.name}'),
            onPressed: () => _confirmAndRequest(context, kind, title, status),
            child: Text('发起$title'),
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildPoolExpiredRow(String message) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              message,
              style: const TextStyle(color: Colors.amberAccent, fontSize: 12),
            ),
          ),
          TextButton(
            key: const ValueKey<String>('ai_pool_refresh_color'),
            onPressed: controller.isWriteInFlightFor(AiKind.color)
                ? null
                : controller.refreshColorStatus,
            child: const Text('刷新状态'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmAndContributeColorPool(
    BuildContext context,
    AiFeatureStatus status,
  ) async {
    if (controller.isDisposed || controller.isColorPoolConfirmDialogOpen) {
      return;
    }
    final snapshot = controller.captureColorPoolSnapshot();
    if (snapshot == null) {
      controller.notifyColorPoolExpiredIfNeeded();
      return;
    }

    final isExistingPool = status.state == AiTaskState.pool;
    final styleInfo = status.styleInfoFor(snapshot.activeStyle);
    final styleLabel =
        '${styleInfo.label}${status.isStyleLocked ? '（已锁定）' : ''}';
    final remaining = status.poolRemaining;
    final estimatedRemaining = (snapshot.userQuota - snapshot.contributionCost)
        .clamp(0, snapshot.userQuota);
    final willExhaustBalance = estimatedRemaining == 0;
    final quotaDetail = (status.freeQuota != null || status.paidQuota != null)
        ? '（免费 ${status.freeQuota ?? 0}+兑换 ${status.paidQuota ?? 0}）'
        : '';

    final summaryLines = <String>[
      '风格：$styleLabel',
      if (isExistingPool &&
          status.poolGot != null &&
          status.poolNeed != null &&
          remaining != null)
        '进度：${status.poolGot}/${status.poolNeed} 页（还差 $remaining 页'
            '${status.poolMine != null && status.poolMine! > 0 ? '，已投 ${status.poolMine} 页' : ''}）',
      if (!isExistingPool && status.requiredCost != null)
        '目标：共需 ${status.requiredCost} 页（${status.poolDays ?? 3} 天内凑满）',
      '当前余额：${snapshot.userQuota} 页$quotaDetail',
      '预计投入：${snapshot.contributionCost} 页',
      '预计剩余：$estimatedRemaining 页',
    ];

    controller.isColorPoolConfirmDialogOpen = true;
    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) {
          final theme = Theme.of(dialogContext);
          return AlertDialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 16,
            ),
            title: Text(isExistingPool ? '确认投入上色众筹' : '确认发起上色众筹'),
            content: SingleChildScrollView(
              key: const ValueKey<String>('ai_pool_confirm_scroll'),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(summaryLines.join('\n')),
                  if (willExhaustBalance) ...[
                    const SizedBox(height: 8),
                    Container(
                      key: const ValueKey<String>('ai_pool_exhaust_warning'),
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.amber.withAlpha(32),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: Colors.amber.withAlpha(140)),
                      ),
                      child: Text(
                        '提醒：本次将用尽当前全部可用上色额度（预计剩余 0 页）。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.brightness == Brightness.dark
                              ? Colors.amberAccent
                              : Colors.orange.shade900,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Text(
                    '• 提交前会自动核对最新进度，实际扣除额度以提交时为准\n'
                    '• 凑满目标后自动进入上色排队\n'
                    '• 投入后不支持兑换或退回，免费额度过期后不补发',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('取消'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('确认投入'),
              ),
            ],
          );
        },
      );
    } finally {
      controller.isColorPoolConfirmDialogOpen = false;
    }

    if (confirmed == true && !controller.isDisposed) {
      await controller.contributeColorPool(snapshot);
    }
  }

  Future<void> _confirmAndRequest(
    BuildContext context,
    AiKind kind,
    String title,
    AiFeatureStatus status,
  ) async {
    if (controller.isDisposed || controller.isRequestConfirmDialogOpen) return;
    final snapshot = controller.captureRequestSnapshot(kind);
    if (snapshot == null) return;
    final styleLine =
        (kind == AiKind.color &&
            (status.styles.isNotEmpty || status.style != null))
        ? '上色风格：${status.styleInfoFor(snapshot.activeColorStyle).label}'
              '${snapshot.isStyleLocked ? '（已锁定）' : ''}'
        : null;
    final lines = <String>[
      ?styleLine,
      if (status.pageCount != null) '漫画页数：${status.pageCount} 页',
      if (status.donePages != null && status.donePages! > 0)
        '已完成：${status.donePages} 页',
      '本次消耗：${snapshot.requiredCost!}',
      '当前剩余额度：${snapshot.remainingQuota!}',
      if (kind == AiKind.color &&
          (status.freeQuota != null || status.paidQuota != null))
        '额度明细：免费 ${status.freeQuota ?? 0} + 兑换 ${status.paidQuota ?? 0}',
      if (kind == AiKind.color) '注：原彩/纯字页自动保留原图，客户端不自动兑换额度。',
    ];
    controller.isRequestConfirmDialogOpen = true;
    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 16,
          ),
          title: Text('确认发起$title'),
          content: SingleChildScrollView(child: Text(lines.join('\n'))),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('确认发起'),
            ),
          ],
        ),
      );
    } finally {
      controller.isRequestConfirmDialogOpen = false;
    }
    if (confirmed == true && !controller.isDisposed) {
      await controller.requestFeature(snapshot);
    }
  }

  Widget _buildTranslationOptions(AiReaderState state) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text(
              '译文字体',
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
            ChoiceChip(
              label: const Text('简体'),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              selected: state.simplified,
              onSelected: (_) => controller.setSimplified(true),
            ),
            ChoiceChip(
              label: const Text('繁体'),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              selected: !state.simplified,
              onSelected: (_) => controller.setSimplified(false),
            ),
          ],
        ),
        Row(
          children: [
            const Flexible(
              flex: 0,
              child: Text(
                '字号缩放',
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ),
            Expanded(
              child: Slider(
                key: const ValueKey<String>('ai_font_scale_slider'),
                min: 0.6,
                max: 1.8,
                divisions: 12,
                value: state.fontScale.clamp(0.6, 1.8),
                onChanged: controller.setFontScale,
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 44),
              child: Text(
                '${(state.fontScale * 100).round()}%',
                textAlign: TextAlign.end,
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

String _taskStateLabel(AiTaskState state) {
  switch (state) {
    case AiTaskState.idle:
      return '未开启';
    case AiTaskState.none:
      return '未生成';
    case AiTaskState.login:
      return '需要登录';
    case AiTaskState.unavailable:
      return '暂不可用';
    case AiTaskState.queued:
      return '排队中';
    case AiTaskState.running:
      return '处理中';
    case AiTaskState.done:
      return '已完成';
    case AiTaskState.failed:
      return '生成失败';
    case AiTaskState.maint:
      return '维护中';
    case AiTaskState.pool:
      return '众筹池';
    case AiTaskState.unknown:
      return '未知状态';
  }
}

String _buildMetricsText(
  AiKind kind,
  AiFeatureStatus status,
  int loadedCount, {
  bool enabled = true,
}) {
  final parts = <String>[];
  if (kind == AiKind.color &&
      status.quota?.remaining != null &&
      (status.freeQuota != null || status.paidQuota != null)) {
    parts.add(
      '剩余额度 ${status.quota!.remaining}'
      '（免费 ${status.freeQuota ?? 0}+兑换 ${status.paidQuota ?? 0}）',
    );
  } else {
    final quotaLabel = status.quota?.displayLabel();
    if (quotaLabel != null) parts.add(quotaLabel);
  }

  final count = status.pageCount;
  if (kind == AiKind.color && status.state == AiTaskState.done) {
    if (status.isAllSkippedColor) {
      final totalLabel = count ?? status.skipPages!;
      parts.add('全书 $totalLabel 页为原彩/纯字，已保留原图');
    } else if ((status.skipPages ?? 0) > 0) {
      final colored = status.effectiveColoredPages ?? loadedCount;
      final totalLabel = count ?? (colored + status.skipPages!);
      parts.add('实色 $colored/$totalLabel 页');
      parts.add('${status.skipPages} 页原彩/纯字保留原图');
    } else if (status.donePages != null && count != null) {
      parts.add('进度 ${status.donePages}/$count 页');
    } else if (status.donePages != null) {
      parts.add('已完成 ${status.donePages} 页');
    } else if (count != null) {
      parts.add('总页数 $count 页');
    }
  } else {
    if (status.donePages != null && count != null) {
      parts.add('进度 ${status.donePages}/$count 页');
    } else if (status.donePages != null) {
      parts.add('已完成 ${status.donePages} 页');
    } else if (count != null) {
      parts.add('总页数 $count 页');
    }
  }

  if (status.state == AiTaskState.running &&
      status.progress != null &&
      status.progress!.isNotEmpty) {
    parts.add('进度 ${status.progress}');
  }
  if (status.state == AiTaskState.queued) {
    if (status.ahead != null && status.ahead! > 0) {
      parts.add('前方 ${status.ahead} 本');
    }
    if (status.etaSeconds != null && status.etaSeconds! > 0) {
      final mins = (status.etaSeconds! / 60).round().clamp(1, 999);
      parts.add('约 $mins 分钟');
    }
  }
  if (status.state == AiTaskState.pool &&
      status.poolGot != null &&
      status.need != null &&
      status.need! > 0) {
    parts.add('众筹 ${status.poolGot}/${status.need} 页');
    final rem = status.poolRemaining;
    if (rem != null) {
      parts.add('还差 $rem 页');
    }
    if (status.poolMine != null) {
      parts.add('已投 ${status.poolMine} 页');
    }
    if (status.poolDays != null) {
      parts.add('${status.poolDays} 天内凑满');
    }
  }

  final cost = status.requiredCost;
  if (cost != null &&
      (status.state == AiTaskState.none ||
          status.state == AiTaskState.failed)) {
    parts.add('需要消耗 $cost');
  }

  if (loadedCount > 0) {
    if (kind == AiKind.color) {
      if ((status.skipPages ?? 0) == 0 &&
          count != null &&
          status.state == AiTaskState.done &&
          loadedCount < count) {
        parts.add('已加载上色 $loadedCount/$count 页（缺页保留原图）');
      } else {
        parts.add('已加载上色 $loadedCount 页');
      }
    } else {
      if (count != null &&
          status.state == AiTaskState.done &&
          loadedCount < count) {
        parts.add('已加载译文 $loadedCount/$count 页（缺页保留原图）');
      } else {
        parts.add('已加载译文 $loadedCount 页');
      }
    }
  } else if (status.state == AiTaskState.done &&
      !status.loading &&
      status.error == null &&
      !status.isAllSkippedColor) {
    if (kind == AiKind.color && !enabled) {
      parts.add('开启开关后加载上色页');
    } else {
      parts.add(kind == AiKind.color ? '暂无可用上色页（已保留原图）' : '暂无可叠加译文（已保留原图）');
    }
  }
  return parts.join(' · ');
}

/// Compact per-page notice for failed existing AI results. Readers may place
/// this in a chrome-aware top dock; missing/unavailable results intentionally
/// have no notice. It never offers task generation or contribution actions.
class AiPageFailureNotice extends StatelessWidget {
  final String url;

  const AiPageFailureNotice({super.key, required this.url});

  static const Color surfaceColor = Color(0xE61C1D22);
  static const Color retryForegroundColor = Color(0xFFFFD54F);

  @override
  Widget build(BuildContext context) {
    final state = AiReaderScope.of(context);
    final failures = state?.failuresFor(url) ?? const <AiPageFailure>{};
    if (failures.isEmpty) return const SizedBox.shrink();
    final retryable =
        failures.contains(AiPageFailure.colorLoad) ||
        failures.contains(AiPageFailure.translationPaint);
    final retrying = state?.retryingPages.contains(url) ?? false;
    final message = failures.contains(AiPageFailure.colorBlocked)
        ? '上色图暂时无法显示，已显示原图'
        : failures.contains(AiPageFailure.colorLoad)
        ? '上色图加载失败，已显示原图'
        : '译文绘制失败，已显示可读页面';
    final controller = _AiReaderInherited.controllerOf(context);
    return Semantics(
      liveRegion: true,
      child: Material(
        color: surfaceColor,
        elevation: 4,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: Colors.white24),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: EdgeInsets.only(
            left: 12,
            right: retryable ? 4 : 12,
            top: 4,
            bottom: 4,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(
                Icons.warning_amber_rounded,
                color: retryForegroundColor,
                size: 16,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  message,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if (retryable) ...<Widget>[
                const SizedBox(width: 4),
                TextButton(
                  key: const ValueKey<String>('ai_page_failure_retry_button'),
                  style: TextButton.styleFrom(
                    foregroundColor: retryForegroundColor,
                    disabledForegroundColor: Colors.white54,
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    tapTargetSize: MaterialTapTargetSize.padded,
                    textStyle: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onPressed: retrying || controller == null
                      ? null
                      : () => controller.retryPage(url),
                  child: Text(retrying ? '重试中' : '重试'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// [ImageProvider] that loads an original or AI-colored page (falling back to
/// original on missing page or failure) and applies AI translation matched
/// against the original image URL via [renderAiTranslation].
class AiPageImageProvider extends ImageProvider<AiPageImageProvider> {
  final String url;
  final double scale;
  @visibleForTesting
  final AiCacheImageFn? cacheImageFn;
  @visibleForTesting
  final AiRenderTranslationFn? renderTranslationFn;
  @visibleForTesting
  final AiTextConverterFn? textConverterFn;

  final String? _colorUrl;
  final List<Map<String, dynamic>>? _boxes;
  final bool _effectiveSimplified;
  final double _effectiveFontScale;
  final ContentConvertMode _effectiveConvertMode;
  final String? _siteHost;
  final void Function(AiColorImageUrlCheck check)? _onColorCdnBlocked;
  final void Function(AiPageImageProvider, Set<AiPageFailure>)? _onPageResult;
  final Object? _pageCacheScope;
  final int _retryVersion;

  factory AiPageImageProvider({
    required String url,
    required AiReaderState state,
    double scale = 1.0,
    AiCacheImageFn? cacheImageFn,
    AiRenderTranslationFn? renderTranslationFn,
    AiTextConverterFn? textConverterFn,
    AiPageKeyFn? pageKeyFn,
    @visibleForTesting String? siteHost,
    @visibleForTesting
    void Function(AiColorImageUrlCheck check)? onColorCdnBlocked,
    @visibleForTesting
    void Function(AiPageImageProvider, Set<AiPageFailure>)? onPageResult,
  }) {
    final colorUrl = state.colorUrlFor(url, keyFn: pageKeyFn);
    final boxes = state.translationBoxesFor(url, keyFn: pageKeyFn);
    final hasBoxes = boxes != null && boxes.isNotEmpty;
    return AiPageImageProvider._(
      url: url,
      scale: scale,
      cacheImageFn: cacheImageFn,
      renderTranslationFn: renderTranslationFn,
      textConverterFn: textConverterFn,
      colorUrl: colorUrl,
      boxes: boxes,
      effectiveSimplified: hasBoxes ? state.simplified : false,
      effectiveFontScale: hasBoxes ? state.fontScale : 1.0,
      effectiveConvertMode: hasBoxes
          ? state.effectiveContentConvertMode
          : ContentConvertMode.off,
      siteHost: siteHost ?? state.siteHost,
      onColorCdnBlocked: onColorCdnBlocked ?? state._onColorCdnBlocked,
      onPageResult: onPageResult ?? state._onPageResult,
      pageCacheScope: state._pageCacheScope,
      retryVersion: state.pageRetryVersions[url] ?? 0,
    );
  }

  const AiPageImageProvider._({
    required this.url,
    required this.scale,
    required this.cacheImageFn,
    required this.renderTranslationFn,
    required this.textConverterFn,
    required String? colorUrl,
    required List<Map<String, dynamic>>? boxes,
    required bool effectiveSimplified,
    required double effectiveFontScale,
    required ContentConvertMode effectiveConvertMode,
    required String? siteHost,
    required void Function(AiColorImageUrlCheck check)? onColorCdnBlocked,
    required void Function(AiPageImageProvider, Set<AiPageFailure>)?
    onPageResult,
    required Object? pageCacheScope,
    required int retryVersion,
  }) : _colorUrl = colorUrl,
       _boxes = boxes,
       _effectiveSimplified = effectiveSimplified,
       _effectiveFontScale = effectiveFontScale,
       _effectiveConvertMode = effectiveConvertMode,
       _siteHost = siteHost,
       _onColorCdnBlocked = onColorCdnBlocked,
       _onPageResult = onPageResult,
       _pageCacheScope = pageCacheScope,
       _retryVersion = retryVersion;

  @override
  Future<AiPageImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<AiPageImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    AiPageImageProvider key,
    ImageDecoderCallback decode,
  ) {
    assert(key == this);
    return _AiImageStreamCompleter(
      load: () => _loadImageInfo(decode),
      onEvict: () => PaintingBinding.instance.imageCache.evict(key),
      informationCollector: () => <DiagnosticsNode>[
        ErrorDescription('Image provider: $this'),
      ],
    );
  }

  Future<ImageInfo> _loadImageInfo(ImageDecoderCallback decode) async {
    ui.Image? source;
    final failures = <AiPageFailure>{};
    final colorUrl = _colorUrl;
    if (colorUrl != null && colorUrl.isNotEmpty) {
      final urlCheck = validateAiColorImageUrl(
        colorUrl,
        siteHost: _siteHost ?? _currentSiteHostSafe(),
      );
      if (!urlCheck.allowed) {
        failures.add(AiPageFailure.colorBlocked);
        _onColorCdnBlocked?.call(urlCheck);
      } else {
        try {
          source = await _decodeImageFromUrl(
            urlCheck.normalizedUrl ?? colorUrl,
            decode,
            allowAiColorSource: true,
          );
        } on image_cache.ImageCacheException catch (e) {
          final securityFailure = classifyAiColorImageSecurityError(
            message: e.message,
            uri: e.uri,
          );
          if (securityFailure != null) {
            failures.add(AiPageFailure.colorBlocked);
            _onColorCdnBlocked?.call(securityFailure);
          } else {
            failures.add(AiPageFailure.colorLoad);
          }
          source = null;
        } catch (_) {
          failures.add(AiPageFailure.colorLoad);
          source = null;
        }
      }
    }
    try {
      source ??= await _decodeImageFromUrl(url, decode);
    } catch (_) {
      if (failures.isNotEmpty) {
        _onPageResult?.call(this, Set<AiPageFailure>.unmodifiable(failures));
      }
      rethrow;
    }

    final boxes = _boxes;
    if (boxes == null || boxes.isEmpty) {
      _onPageResult?.call(this, Set<AiPageFailure>.unmodifiable(failures));
      return ImageInfo(image: source, scale: scale);
    }

    try {
      final renderFn = renderTranslationFn;
      final ui.Image rendered;
      if (renderFn != null) {
        rendered = await renderFn(
          source,
          boxes,
          simplified: _effectiveSimplified,
          scale: _effectiveFontScale,
        );
      } else {
        final converter = _effectiveConvertMode == ContentConvertMode.off
            ? null
            : (textConverterFn ?? ccConvert);
        rendered = await renderAiTranslation(
          source,
          boxes,
          simplified: _effectiveSimplified,
          scale: _effectiveFontScale,
          textConverter: converter,
        );
      }
      if (!identical(rendered, source)) {
        source.dispose();
      }
      _onPageResult?.call(this, Set<AiPageFailure>.unmodifiable(failures));
      return ImageInfo(image: rendered, scale: scale);
    } catch (_) {
      failures.add(AiPageFailure.translationPaint);
      _onPageResult?.call(this, Set<AiPageFailure>.unmodifiable(failures));
      return ImageInfo(image: source, scale: scale);
    }
  }

  Future<ui.Image> _decodeImageFromUrl(
    String imageUrl,
    ImageDecoderCallback decode, {
    bool allowAiColorSource = false,
  }) async {
    final cached = cacheImageFn != null
        ? await cacheImageFn!(imageUrl)
        : allowAiColorSource
        ? await _defaultAiColorCacheImage(
            imageUrl,
            _siteHost ?? _currentSiteHostSafe(),
          )
        : await _defaultCacheImage(imageUrl);
    final file = File(cached.localPath);
    final lengthInBytes = await file.length();
    if (lengthInBytes == 0) {
      throw StateError('AI page image is empty and cannot be decoded.');
    }
    final buffer = await ui.ImmutableBuffer.fromFilePath(cached.localPath);
    final codec = await decode(buffer, getTargetSize: targetGalleryDecodeSize);
    try {
      final frame = await codec.getNextFrame();
      return frame.image;
    } finally {
      codec.dispose();
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other.runtimeType != runtimeType) return false;
    final typed = other as AiPageImageProvider;
    return url == typed.url &&
        scale == typed.scale &&
        _colorUrl == typed._colorUrl &&
        _effectiveSimplified == typed._effectiveSimplified &&
        _effectiveFontScale == typed._effectiveFontScale &&
        _effectiveConvertMode == typed._effectiveConvertMode &&
        identical(_pageCacheScope, typed._pageCacheScope) &&
        _retryVersion == typed._retryVersion &&
        _boxesListEquals(_boxes, typed._boxes);
  }

  @override
  int get hashCode => Object.hash(
    url,
    scale,
    _colorUrl,
    _effectiveSimplified,
    _effectiveFontScale,
    _effectiveConvertMode,
    identityHashCode(_pageCacheScope),
    _retryVersion,
    _boxesListHash(_boxes),
  );

  @override
  String toString() =>
      '${objectRuntimeType(this, 'AiPageImageProvider')}('
      'url: ${describeIdentity(url)}, color: ${_colorUrl != null}, '
      'boxes: ${_boxes?.length ?? 0}, convert: ${_effectiveConvertMode.name}, '
      'scale: $scale)';
}

class _AiImageStreamCompleter extends ImageStreamCompleter {
  _AiImageStreamCompleter({
    required Future<ImageInfo> Function() load,
    required VoidCallback onEvict,
    InformationCollector? informationCollector,
  }) {
    Future<ImageInfo>.sync(load).then<void>(
      setImage,
      onError: (Object error, StackTrace stack) {
        onEvict();
        reportError(
          context: ErrorDescription('resolving an AI page image'),
          exception: error,
          stack: stack,
          informationCollector: informationCollector,
          silent: true,
        );
      },
    );
  }
}

Future<CacheImageResult> _defaultCacheImage(String url) =>
    methods.cacheImage(url);

Future<CacheImageResult> _defaultAiColorCacheImage(
  String url,
  String siteHost,
) => image_cache.cacheImage(host: siteHost, url: url, allowAiColorSource: true);

Map<String, dynamic> _unwrapPayload(Map<String, dynamic> json) {
  if (!json.containsKey('state') && json['data'] is Map) {
    final inner = Map<String, dynamic>.from(json['data'] as Map);
    return <String, dynamic>{...json, ...inner};
  }
  return json;
}

Map<String, List<Map<String, dynamic>>> _parseTranslationPages(
  Map<String, dynamic> json,
  AiPageKeyFn keyFn,
) {
  final rawPages =
      json['pages'] ??
      (json['data'] is Map ? (json['data'] as Map)['pages'] : null);
  final out = <String, List<Map<String, dynamic>>>{};

  void addEntry(String rawPath, Object? rawBoxes) {
    if (rawPath.isEmpty || rawBoxes is! List) return;
    final boxes = <Map<String, dynamic>>[
      for (final box in rawBoxes)
        if (box is Map)
          Map<String, dynamic>.unmodifiable(Map<String, dynamic>.from(box)),
    ];
    final key = _resolveLookupKey(rawPath, keyFn);
    if (key.isNotEmpty) {
      out[key] = List<Map<String, dynamic>>.unmodifiable(boxes);
    }
  }

  if (rawPages is List) {
    for (final entry in rawPages) {
      if (entry is! Map) continue;
      addEntry(
        (entry['path'] ?? entry['page'])?.toString().trim() ?? '',
        entry['boxes'],
      );
    }
  } else if (rawPages is Map) {
    for (final entry in rawPages.entries) {
      final value = entry.value;
      addEntry(
        entry.key.toString().trim(),
        value is Map ? value['boxes'] : value,
      );
    }
  }
  return out;
}

Map<String, String> _parseColorPages(
  Map<String, dynamic> json,
  AiPageKeyFn keyFn,
) {
  final rawPages =
      json['pages'] ??
      (json['data'] is Map ? (json['data'] as Map)['pages'] : null);
  final out = <String, String>{};

  void addEntry(String rawPath, String? rawUrl) {
    if (rawPath.isEmpty || rawUrl == null || rawUrl.isEmpty) return;
    final key = _resolveLookupKey(rawPath, keyFn);
    final normalizedUrl = rawUrl.startsWith('//') ? 'https:$rawUrl' : rawUrl;
    if (key.isNotEmpty) out[key] = normalizedUrl;
  }

  if (rawPages is Map) {
    for (final entry in rawPages.entries) {
      final value = entry.value;
      final url = value is Map
          ? value['url']?.toString().trim()
          : (value is String ? value.trim() : null);
      addEntry(entry.key.toString().trim(), url);
    }
  } else if (rawPages is List) {
    for (final entry in rawPages) {
      if (entry is! Map) continue;
      addEntry(
        (entry['path'] ?? entry['page'])?.toString().trim() ?? '',
        entry['url']?.toString().trim(),
      );
    }
  }
  return out;
}

String _resolveLookupKey(String raw, AiPageKeyFn keyFn) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final normalized = keyFn(trimmed).trim();
  final candidate = normalized.isNotEmpty ? normalized : trimmed;
  return candidate.startsWith('/') ? candidate.substring(1) : candidate;
}

T? _lookupByKeyVariants<T>(Map<String, T> map, String key) {
  if (key.isEmpty) return null;
  return map[key] ??
      (key.startsWith('/') ? map[key.substring(1)] : map['/$key']);
}

int? _parseInt(Object? raw) {
  if (raw is int) return raw;
  if (raw is num) {
    if (!raw.isFinite || raw != raw.truncateToDouble()) return null;
    return raw.toInt();
  }
  if (raw is String) return int.tryParse(raw.trim());
  return null;
}

int? _firstInt(Map<dynamic, dynamic> map, List<String> keys) {
  for (final key in keys) {
    final value = _parseInt(map[key]);
    if (value != null) return value;
  }
  return null;
}

bool _isFalsyFlag(Object? raw) {
  if (raw == null) return false;
  if (raw is bool) return !raw;
  if (raw is num) return raw == 0;
  if (raw is String) {
    final lower = raw.trim().toLowerCase();
    return lower == '0' || lower == 'false';
  }
  return false;
}

bool _isTruthyFlag(Object? raw) {
  if (raw == null) return false;
  if (raw is bool) return raw;
  if (raw is num) return raw != 0;
  if (raw is String) {
    final lower = raw.trim().toLowerCase();
    return lower == '1' || lower == 'true';
  }
  return false;
}

bool? _parseOptionalBool(Object? raw) {
  if (raw == null) return null;
  if (_isTruthyFlag(raw)) return true;
  if (_isFalsyFlag(raw)) return false;
  return null;
}

int? _parseWaitFlag(Object? raw) {
  if (raw == null) return null;
  if (raw is bool) return raw ? 1 : 0;
  final parsed = _parseInt(raw);
  if (parsed != null) return parsed >= 0 ? parsed : 0;
  if (_isTruthyFlag(raw)) return 1;
  if (_isFalsyFlag(raw)) return 0;
  return null;
}

const int _maxStyleKeyLength = 64;

String? _parseSafeStyleKey(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.length > _maxStyleKeyLength) return null;
  for (var i = 0; i < trimmed.length; i++) {
    final code = trimmed.codeUnitAt(i);
    if (code < 0x20 || code == 0x7F) return null;
  }
  return trimmed;
}

List<AiColorStyle> _parseColorStyles(Object? raw) {
  if (raw is! List) return const <AiColorStyle>[];
  final seen = <String>{};
  final out = <AiColorStyle>[];
  for (final item in raw) {
    final parsed = AiColorStyle.fromRaw(item);
    if (parsed != null && seen.add(parsed.key)) {
      out.add(parsed);
    }
  }
  return out.isEmpty
      ? const <AiColorStyle>[]
      : List<AiColorStyle>.unmodifiable(out);
}

String? _parseNonEmptyString(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

const int _maxFeedbackTextLength = 160;
final RegExp _htmlDocPattern = RegExp(
  r'<!doctype|<html\b|<head\b|<body\b|<script\b|<style\b',
  caseSensitive: false,
);
final RegExp _sensitiveFeedbackPattern = RegExp(
  r'(?:^|[\s;])(?:set-cookie|cookie|authorization|bearer|phpsessid|wnacg_auth)\s*[:=]',
  caseSensitive: false,
);
final RegExp _htmlTagPattern = RegExp(r'<[^>]*>');
final RegExp _controlAndSpacePattern = RegExp(r'[\x00-\x1F\x7F\s]+');

String? _sanitizeFeedbackText(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  if (_htmlDocPattern.hasMatch(trimmed) ||
      _sensitiveFeedbackPattern.hasMatch(trimmed)) {
    return '服务返回异常，请稍后重试';
  }
  final stripped = trimmed
      .replaceAll(_htmlTagPattern, ' ')
      .replaceAll(_controlAndSpacePattern, ' ')
      .trim();
  if (stripped.isEmpty) {
    return '服务返回异常，请稍后重试';
  }
  if (stripped.length > _maxFeedbackTextLength) {
    return '${stripped.substring(0, _maxFeedbackTextLength)}…';
  }
  return stripped;
}

bool _boxesListEquals(
  List<Map<String, dynamic>>? a,
  List<Map<String, dynamic>>? b,
) {
  if (identical(a, b)) return true;
  final aEmpty = a == null || a.isEmpty;
  final bEmpty = b == null || b.isEmpty;
  if (aEmpty && bEmpty) return true;
  if (aEmpty || bEmpty || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!mapEquals(a[i], b[i])) return false;
  }
  return true;
}

int _boxesListHash(List<Map<String, dynamic>>? boxes) {
  if (boxes == null || boxes.isEmpty) return 0;
  return Object.hashAll(
    boxes.map(
      (Map<String, dynamic> b) => Object.hash(
        b['x'],
        b['y'],
        b['w'],
        b['h'],
        b['v'],
        b['skip'],
        b['zh'],
        b['zs'],
        b['c'],
        b.length,
      ),
    ),
  );
}
