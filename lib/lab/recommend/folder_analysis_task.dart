// Persistent, privacy-safe local state for recoverable asynchronous official
// folder analysis tasks.
//
// Boundary:
// - This coordinates an in-process async task that survives leaving the
//   recommend screen and persists checkpoints so work can resume after
//   reopening the page or restarting the app.
// - It is NOT an Android OS-level persistent foreground/background service;
//   the OS may still suspend or terminate the process while backgrounded.
// - Never stores account names, cookies, credentials, URLs, or web page HTML.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show HandshakeException, HttpException, SocketException;

import 'package:http/http.dart' show ClientException;
import 'package:sqflite/sqflite.dart' show DatabaseException;
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/serial_async_queue.dart';

import 'recommend_models.dart';
import 'recommend_repository.dart' show AccountOfficialFolderSource;
import 'recommend_request_governor.dart'
    show
        RecommendGovernorBudgetExhaustedException,
        RecommendGovernorCancelledException,
        RecommendGovernorCircuitOpenException;
import 'recommend_retry_after.dart' show folderAnalysisRetryAfter;
import 'recommend_store.dart';
import 'whole_folder_scan.dart' show WholeFolderTagLookupCancelledException;

export 'recommend_retry_after.dart' show folderAnalysisRetryAfter;

/// Raised when the user tries to read official folders without an active login.
class RecommendFolderNotLoggedInException implements Exception {
  const RecommendFolderNotLoggedInException();

  @override
  String toString() => '请先登录官网账号后再选择收藏夹生成本地快照';
}

/// Raised when login state, account, or host changed while an explicit folder
/// request was in flight, preventing cross-account data leakage.
class RecommendFolderSessionChangedException implements Exception {
  const RecommendFolderSessionChangedException();

  @override
  String toString() => '登录状态或分流已变更，已中止本次收藏夹读取';
}

/// Independent SQLite `properties` key for recoverable folder analysis task
/// state. Isolated from `lab_tag_recommend_v1` and `lab_folder_tags_v52`.
const String labFolderAnalysisTaskPropertyKey = 'lab_folder_analysis_task_v1';

/// Derives the per-account `properties` KV key for [FolderAnalysisTaskStore].
///
/// Uses the SHA-256 digest of [verifiedAccountScope] when logged in and falls
/// back to the isolated guest key when logged out.
String folderAnalysisTaskStorageKeyForScope(String? verifiedAccountScope) {
  final scopeId = recommendAccountScopeId(verifiedAccountScope);
  if (scopeId == recommendGuestAccountScope) {
    return labFolderAnalysisTaskPropertyKey;
  }
  return '${labFolderAnalysisTaskPropertyKey}_$scopeId';
}

const int _taskSchemaVersion = 1;
const int _taskPayloadByteLimit = 16 * 1024;
const int _maxTaskIdLength = 64;
const int _maxStyleIdLength = 64;
const int _maxFailureReasonLength = 160;

/// Execution stage of a recoverable folder analysis task.
enum FolderAnalysisStage {
  idle,
  queued,
  scanningPages,
  awaitingLargeTagConfirmation,
  fetchingTags,
  committing,
  completed,
  cancelled,
  failed,
}

/// Categorized failure class surfaced visibly in the UI.
enum FolderAnalysisFailureKind {
  none,
  loginExpired,
  network,
  unrecoverable,
  cancelled,
}

/// Scope mode chosen when starting a folder analysis task.
enum FolderAnalysisScopeMode {
  wholeFolder,
  latestWorks,
  singlePage,
  batchUpTo5,
}

/// Immutable, non-sensitive persisted snapshot of a folder analysis task.
class FolderAnalysisTaskState {
  final String taskId;
  final String styleId;
  final int folderId;
  final String folderName;
  final FolderAnalysisScopeMode mode;
  final int? maxBooks;
  final bool fetchMissingTags;
  final int startPage;
  final int? maxPages;
  final bool appendToExisting;
  final FolderAnalysisStage stage;
  final int completedCount;
  final int totalCount;
  final int pagesDone;
  final int maxPage;
  final int tagsDone;
  final int tagsTotal;
  final int matchedTaggedCount;
  final int fetchedTagCount;
  final int missingTagCount;
  final bool cancelled;
  final FolderAnalysisFailureKind failureKind;
  final String failureReason;
  final bool? largeTagConfirmed;
  final int startedAtMs;
  final int updatedAtMs;

  const FolderAnalysisTaskState({
    required this.taskId,
    required this.styleId,
    required this.folderId,
    required this.folderName,
    this.mode = FolderAnalysisScopeMode.wholeFolder,
    this.maxBooks,
    this.fetchMissingTags = true,
    this.startPage = 1,
    this.maxPages,
    this.appendToExisting = false,
    required this.stage,
    this.completedCount = 0,
    this.totalCount = 0,
    this.pagesDone = 0,
    this.maxPage = 0,
    this.tagsDone = 0,
    this.tagsTotal = 0,
    this.matchedTaggedCount = 0,
    this.fetchedTagCount = 0,
    this.missingTagCount = 0,
    this.cancelled = false,
    this.failureKind = FolderAnalysisFailureKind.none,
    this.failureReason = '',
    this.largeTagConfirmed,
    required this.startedAtMs,
    required this.updatedAtMs,
  });

  bool get isActive =>
      stage == FolderAnalysisStage.queued ||
      stage == FolderAnalysisStage.scanningPages ||
      stage == FolderAnalysisStage.fetchingTags ||
      stage == FolderAnalysisStage.committing;

  bool get isAwaitingConfirmation =>
      stage == FolderAnalysisStage.awaitingLargeTagConfirmation;

  bool get isUnfinished => isActive || isAwaitingConfirmation;

  String get stageLabel {
    switch (stage) {
      case FolderAnalysisStage.idle:
        return '空闲';
      case FolderAnalysisStage.queued:
        return '排队启动';
      case FolderAnalysisStage.scanningPages:
        return '读取列表';
      case FolderAnalysisStage.awaitingLargeTagConfirmation:
        return '等待确认补充标签';
      case FolderAnalysisStage.fetchingTags:
        return '补充官网标签';
      case FolderAnalysisStage.committing:
        return '保存结果';
      case FolderAnalysisStage.completed:
        return '已完成';
      case FolderAnalysisStage.cancelled:
        return '已取消';
      case FolderAnalysisStage.failed:
        return '分析失败';
    }
  }

  FolderAnalysisTaskState copyWith({
    FolderAnalysisStage? stage,
    int? completedCount,
    int? totalCount,
    int? pagesDone,
    int? maxPage,
    int? tagsDone,
    int? tagsTotal,
    int? matchedTaggedCount,
    int? fetchedTagCount,
    int? missingTagCount,
    bool? cancelled,
    FolderAnalysisFailureKind? failureKind,
    String? failureReason,
    bool? largeTagConfirmed,
    bool clearLargeTagConfirmed = false,
    int? updatedAtMs,
  }) {
    return FolderAnalysisTaskState(
      taskId: taskId,
      styleId: styleId,
      folderId: folderId,
      folderName: folderName,
      mode: mode,
      maxBooks: maxBooks,
      fetchMissingTags: fetchMissingTags,
      startPage: startPage,
      maxPages: maxPages,
      appendToExisting: appendToExisting,
      stage: stage ?? this.stage,
      completedCount: completedCount ?? this.completedCount,
      totalCount: totalCount ?? this.totalCount,
      pagesDone: pagesDone ?? this.pagesDone,
      maxPage: maxPage ?? this.maxPage,
      tagsDone: tagsDone ?? this.tagsDone,
      tagsTotal: tagsTotal ?? this.tagsTotal,
      matchedTaggedCount: matchedTaggedCount ?? this.matchedTaggedCount,
      fetchedTagCount: fetchedTagCount ?? this.fetchedTagCount,
      missingTagCount: missingTagCount ?? this.missingTagCount,
      cancelled: cancelled ?? this.cancelled,
      failureKind: failureKind ?? this.failureKind,
      failureReason: failureReason ?? this.failureReason,
      largeTagConfirmed: clearLargeTagConfirmed
          ? null
          : (largeTagConfirmed ?? this.largeTagConfirmed),
      startedAtMs: startedAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'v': _taskSchemaVersion,
    'id': taskId,
    'sid': styleId,
    'fid': folderId,
    'fname': sanitizeRecommendFolderName(folderName, folderId: folderId),
    'mode': mode.name,
    if (maxBooks != null) 'lim': maxBooks,
    'ft': fetchMissingTags,
    'sp': startPage,
    if (maxPages != null) 'mpcap': maxPages,
    'app': appendToExisting,
    'stage': stage.name,
    'done': completedCount < 0 ? 0 : completedCount,
    'total': totalCount < 0 ? 0 : totalCount,
    'pdone': pagesDone < 0 ? 0 : pagesDone,
    'mp': maxPage < 0 ? 0 : maxPage,
    'tdone': tagsDone < 0 ? 0 : tagsDone,
    'ttotal': tagsTotal < 0 ? 0 : tagsTotal,
    'matched': matchedTaggedCount < 0 ? 0 : matchedTaggedCount,
    'ftc': fetchedTagCount < 0 ? 0 : fetchedTagCount,
    'miss': missingTagCount < 0 ? 0 : missingTagCount,
    'cx': cancelled,
    'fk': failureKind.name,
    if (failureReason.isNotEmpty)
      'fr': sanitizeFolderAnalysisFailureReason(failureReason),
    if (largeTagConfirmed != null) 'ltc': largeTagConfirmed,
    'sat': startedAtMs,
    'at': updatedAtMs,
  };

  static FolderAnalysisTaskState? fromJson(Object? decoded) {
    if (decoded is! Map || decoded['v'] != _taskSchemaVersion) {
      return null;
    }
    final id = decoded['id'];
    final sid = decoded['sid'];
    final fid = decoded['fid'];
    final fname = decoded['fname'];
    final modeName = decoded['mode'];
    final stageName = decoded['stage'];
    final fkName = decoded['fk'];
    final sat = decoded['sat'];
    final at = decoded['at'];
    if (id is! String ||
        id.isEmpty ||
        id.length > _maxTaskIdLength ||
        sid is! String ||
        sid.isEmpty ||
        sid.length > _maxStyleIdLength ||
        fid is! int ||
        fid < 0 ||
        fname is! String ||
        modeName is! String ||
        stageName is! String ||
        fkName is! String ||
        sat is! int ||
        sat < 0 ||
        at is! int ||
        at < 0) {
      return null;
    }
    final mode = _enumByName(FolderAnalysisScopeMode.values, modeName);
    final stage = _enumByName(FolderAnalysisStage.values, stageName);
    final fk = _enumByName(FolderAnalysisFailureKind.values, fkName);
    if (mode == null || stage == null || fk == null) {
      return null;
    }
    final rawLim = decoded['lim'];
    final lim = rawLim is int && rawLim >= 1 && rawLim <= maxWholeFolderWorks
        ? rawLim
        : null;
    final rawMpCap = decoded['mpcap'];
    final mpCap = rawMpCap is int && rawMpCap >= 1 && rawMpCap <= 5
        ? rawMpCap
        : null;
    final rawSp = decoded['sp'];
    final sp = rawSp is int && rawSp >= 1 ? rawSp : 1;
    final rawFt = decoded['ft'];
    final rawApp = decoded['app'];
    final rawCx = decoded['cx'];
    final rawLtc = decoded['ltc'];
    final rawFr = decoded['fr'];
    return FolderAnalysisTaskState(
      taskId: id,
      styleId: sid,
      folderId: fid,
      folderName: sanitizeRecommendFolderName(fname, folderId: fid),
      mode: mode,
      maxBooks: lim,
      fetchMissingTags: rawFt is bool ? rawFt : true,
      startPage: sp,
      maxPages: mpCap,
      appendToExisting: rawApp is bool ? rawApp : false,
      stage: stage,
      completedCount: _nonNegInt(decoded['done']),
      totalCount: _nonNegInt(decoded['total']),
      pagesDone: _nonNegInt(decoded['pdone']),
      maxPage: _nonNegInt(decoded['mp']),
      tagsDone: _nonNegInt(decoded['tdone']),
      tagsTotal: _nonNegInt(decoded['ttotal']),
      matchedTaggedCount: _nonNegInt(decoded['matched']),
      fetchedTagCount: _nonNegInt(decoded['ftc']),
      missingTagCount: _nonNegInt(decoded['miss']),
      cancelled: rawCx is bool ? rawCx : false,
      failureKind: fk,
      failureReason: rawFr is String
          ? sanitizeFolderAnalysisFailureReason(rawFr)
          : '',
      largeTagConfirmed: rawLtc is bool ? rawLtc : null,
      startedAtMs: sat,
      updatedAtMs: at,
    );
  }
}

int _nonNegInt(Object? raw) => raw is int && raw >= 0 ? raw : 0;

T? _enumByName<T extends Enum>(List<T> values, String name) {
  for (final value in values) {
    if (value.name == name) return value;
  }
  return null;
}

final RegExp _unsafeReasonPattern = RegExp(
  r'https?://|www\.|cookie|token|password|authorization|<[^>]*>|[\x00-\x1F\x7F]+',
  caseSensitive: false,
);

/// Strips control chars and refuses to persist anything resembling URLs,
/// credentials, cookies, or HTML markup.
String sanitizeFolderAnalysisFailureReason(String raw) {
  if (_unsafeReasonPattern.hasMatch(raw)) {
    return '分析过程中发生异常，请重试';
  }
  final trimmed = raw.trim();
  if (trimmed.length <= _maxFailureReasonLength) {
    return trimmed;
  }
  return trimmed.substring(0, _maxFailureReasonLength);
}

/// Maximum total attempts (initial attempt + retries) for a single read-only
/// folder page or comic tag request during folder analysis.
const int folderAnalysisMaxRequestAttempts = 3;

/// Base backoff delay before the first retry of a transient request failure.
const Duration folderAnalysisBaseRetryDelay = Duration(milliseconds: 500);

/// Hard upper bound for a single backoff wait (including server Retry-After).
const Duration folderAnalysisMaxRetryDelay = Duration(seconds: 8);

/// Maximum automatic task-level retries after HTTP 429 / governor rate-limit
/// cooldown during async folder analysis.
const int folderAnalysisMaxRateLimitAutoRetries = 3;

/// Base exponential backoff delay for task-level HTTP 429 auto-retry.
const Duration folderAnalysisRateLimitBaseDelay = Duration(seconds: 5);

/// Hard upper bound for a single task-level HTTP 429 cooldown wait.
const Duration folderAnalysisMaxRateLimitAutoRetryDelay = Duration(minutes: 2);

/// Returns whether [error] represents an upstream rate limit (HTTP 429 or a
/// rate-limited governor circuit breaker).
bool isRateLimitedFolderAnalysisError(Object error) {
  if (error is RecommendGovernorCircuitOpenException) {
    return error.isRateLimited;
  }
  if (error is site.SiteHttpException) {
    return error.statusCode == 429;
  }
  if (error is account.AccountException) {
    return error.statusCode == 429;
  }
  return false;
}

/// Computes the task-level cooldown wait before auto-retrying after a 429,
/// honoring the larger of exponential backoff, server `Retry-After`, and the
/// governor's remaining cooldown (clamped to [maxDelay]).
Duration computeFolderAnalysisRateLimitWait({
  required int failedAttempt,
  Duration? retryAfter,
  Duration? governorRemaining,
  Duration baseDelay = folderAnalysisRateLimitBaseDelay,
  Duration maxDelay = folderAnalysisMaxRateLimitAutoRetryDelay,
}) {
  final safeBase = baseDelay.isNegative ? Duration.zero : baseDelay;
  final safeMax = maxDelay.isNegative ? Duration.zero : maxDelay;
  final shift = failedAttempt <= 1 ? 0 : (failedAttempt - 1).clamp(0, 10);
  var wait = Duration(milliseconds: safeBase.inMilliseconds << shift);
  if (retryAfter != null && retryAfter > wait) {
    wait = retryAfter;
  }
  if (governorRemaining != null && governorRemaining > wait) {
    wait = governorRemaining;
  }
  if (wait > safeMax) {
    wait = safeMax;
  }
  return wait;
}

/// Granularity used when polling cancellation during backoff waits.
const Duration _backoffPollStep = Duration(milliseconds: 100);

/// Returns whether [error] is a transient, read-only retryable failure
/// (transport errors, timeouts, or HTTP 5xx).
///
/// Never retries HTTP 429 (which trips the shared governor cooldown), open
/// governor circuits, auth/session changes, anti-bot challenges, cross-origin
/// redirects, parse/format errors, 4xx, storage errors, cancellation, or state
/// errors.
bool isRetryableFolderAnalysisError(Object error) {
  if (error is RecommendFolderNotLoggedInException ||
      error is RecommendFolderSessionChangedException ||
      error is WholeFolderTagLookupCancelledException ||
      error is RecommendStorageException ||
      error is RecommendGovernorCircuitOpenException ||
      error is RecommendGovernorCancelledException ||
      error is RecommendGovernorBudgetExhaustedException ||
      error is account.AccountRequestCancelledException ||
      error is account.AccountSessionChangedException ||
      error is account.AccountStorageException ||
      error is DatabaseException ||
      error is FormatException ||
      error is StateError ||
      error is site.SiteChallengeException ||
      error is site.SiteCrossOriginException ||
      error is site.SiteParseException) {
    return false;
  }
  if (error is site.SiteHttpException) {
    return error.statusCode >= 500;
  }
  if (error is account.AccountException) {
    if (error.kind == account.AccountErrorKind.noLogin ||
        error.kind == account.AccountErrorKind.crossOriginBlocked ||
        error.kind == account.AccountErrorKind.unsupportedRoute ||
        error.kind == account.AccountErrorKind.invalidResponse ||
        error.kind == account.AccountErrorKind.invalidHost ||
        error.stage == account.AccountFailureStage.challengeOrBlocked) {
      return false;
    }
    final status = error.statusCode;
    if (status != null) {
      return status >= 500;
    }
    return error.kind == account.AccountErrorKind.network &&
        error.stage == account.AccountFailureStage.networkError;
  }
  if (error is SocketException ||
      error is HttpException ||
      error is HandshakeException ||
      error is TimeoutException ||
      error is ClientException) {
    return true;
  }
  return false;
}

/// Computes the bounded exponential backoff delay for retry [attempt] (1-based:
/// `1` is the wait after the first failed attempt). Respects [retryAfter] when
/// it exceeds the computed backoff, while capping the wait at [maxDelay].
Duration computeFolderAnalysisRetryDelay({
  required int attempt,
  Duration? retryAfter,
  Duration baseDelay = folderAnalysisBaseRetryDelay,
  Duration maxDelay = folderAnalysisMaxRetryDelay,
}) {
  if (maxDelay <= Duration.zero) {
    return Duration.zero;
  }
  final safeAttempt = attempt < 1 ? 1 : attempt;
  final factor = safeAttempt >= 10 ? 512 : (1 << (safeAttempt - 1));
  final backoffMs = baseDelay.inMilliseconds * factor;
  var delay = backoffMs <= 0
      ? Duration.zero
      : Duration(milliseconds: backoffMs);
  if (retryAfter != null && retryAfter > delay) {
    delay = retryAfter;
  }
  if (delay > maxDelay) {
    return maxDelay;
  }
  return delay;
}

Future<void> _cancellableBackoffSleep(
  Duration delay,
  bool Function() isCancelled,
) async {
  var remaining = delay;
  while (remaining > Duration.zero) {
    if (isCancelled()) return;
    final step = remaining > _backoffPollStep ? _backoffPollStep : remaining;
    await Future<void>.delayed(step);
    remaining -= step;
  }
}

/// Runs a read-only [action] with bounded retry/backoff on transient errors.
///
/// Checks [isCancelled] before each attempt and during backoff waits. When
/// cancelled during backoff, invokes [onCancelled] (if supplied) so callers can
/// surface their own cancellation exception, or rethrows the last error.
Future<T> runWithFolderAnalysisRetry<T>(
  Future<T> Function() action, {
  required bool Function() isCancelled,
  void Function()? onCancelled,
  bool Function()? shouldStopRetrying,
  int maxAttempts = folderAnalysisMaxRequestAttempts,
  Duration baseDelay = folderAnalysisBaseRetryDelay,
  Duration maxDelay = folderAnalysisMaxRetryDelay,
  Future<void> Function(Duration delay, bool Function() isCancelled)? sleep,
}) async {
  final effectiveMax = maxAttempts < 1 ? 1 : maxAttempts;
  final sleepFn = sleep ?? _cancellableBackoffSleep;
  for (var attempt = 1; ; attempt++) {
    if (isCancelled()) {
      onCancelled?.call();
      throw StateError('folder analysis cancelled');
    }
    try {
      return await action();
    } catch (error) {
      if (isCancelled()) {
        onCancelled?.call();
        rethrow;
      }
      if (attempt >= effectiveMax ||
          (shouldStopRetrying != null && shouldStopRetrying()) ||
          !isRetryableFolderAnalysisError(error)) {
        rethrow;
      }
      final delay = computeFolderAnalysisRetryDelay(
        attempt: attempt,
        retryAfter: folderAnalysisRetryAfter(error),
        baseDelay: baseDelay,
        maxDelay: maxDelay,
      );
      if (delay > Duration.zero) {
        await sleepFn(delay, isCancelled);
      }
      if (isCancelled()) {
        onCancelled?.call();
        rethrow;
      }
    }
  }
}

/// Maps an arbitrary thrown object to a categorized failure kind and a safe,
/// user-visible Chinese message without exposing raw response bodies or
/// credentials.
({FolderAnalysisFailureKind kind, String reason}) classifyFolderAnalysisFailure(
  Object error, {
  FolderAnalysisStage? stage,
}) {
  final text = error.toString();
  final lower = text.toLowerCase();

  if (error is RecommendGovernorCancelledException) {
    return (kind: FolderAnalysisFailureKind.cancelled, reason: '已取消分析');
  }
  if (error is RecommendGovernorCircuitOpenException) {
    final retryAfter = error.retryAfter;
    final waitHint = retryAfter != null && retryAfter.inSeconds > 0
        ? '（约 ${retryAfter.inSeconds} 秒后可继续）'
        : '';
    if (error.isSiteBlocked) {
      return (
        kind: FolderAnalysisFailureKind.network,
        reason: '官网触发验证或暂时限制访问，已暂停请求并保留进度$waitHint，请稍后继续分析',
      );
    }
    if (error.isTransientFailure) {
      return (
        kind: FolderAnalysisFailureKind.network,
        reason: '当前分流响应异常，已暂停请求并保留进度$waitHint，请稍后继续分析',
      );
    }
    return (
      kind: FolderAnalysisFailureKind.network,
      reason: '官网限流冷却中，已暂停请求并保留进度$waitHint，请稍后继续分析',
    );
  }
  if (error is account.AccountRequestCancelledException) {
    return (kind: FolderAnalysisFailureKind.cancelled, reason: '已取消分析');
  }
  if (error is account.AccountSessionChangedException) {
    return (
      kind: FolderAnalysisFailureKind.loginExpired,
      reason: '登录状态或分流已变更，已中止本次分析',
    );
  }
  if (error is account.AccountStorageException) {
    return (
      kind: FolderAnalysisFailureKind.unrecoverable,
      reason: '本机会话存储异常，已保护原数据并中止分析',
    );
  }
  if (error is account.AccountException) {
    if (error.kind == account.AccountErrorKind.noLogin) {
      return (
        kind: FolderAnalysisFailureKind.loginExpired,
        reason: '登录已失效或无访问权限，请重新登录后继续',
      );
    }
    if (error.statusCode == 429) {
      return (
        kind: FolderAnalysisFailureKind.network,
        reason: '请求过于频繁（HTTP 429），请稍后继续分析',
      );
    }
    final status = error.statusCode;
    if (status != null && status >= 500) {
      return (
        kind: FolderAnalysisFailureKind.network,
        reason: '官网服务暂时不可用（HTTP $status），请稍后重试',
      );
    }
    if (error.stage == account.AccountFailureStage.challengeOrBlocked) {
      return (
        kind: FolderAnalysisFailureKind.network,
        reason: '官网触发验证或暂时限制访问，已保留进度，请稍后重试',
      );
    }
    if (error.kind == account.AccountErrorKind.crossOriginBlocked) {
      return (
        kind: FolderAnalysisFailureKind.network,
        reason: '官网分流地址跳转异常，已保留进度，请稍后重试',
      );
    }
    if (error.kind == account.AccountErrorKind.network) {
      return (
        kind: FolderAnalysisFailureKind.network,
        reason: '网络连接异常或超时，已保留进度，可稍后继续',
      );
    }
    return (
      kind: FolderAnalysisFailureKind.unrecoverable,
      reason: '收藏夹响应异常，已中止本次分析',
    );
  }

  if (error is site.SiteHttpException) {
    final code = error.statusCode;
    if (code == 401 || code == 403) {
      return (
        kind: FolderAnalysisFailureKind.loginExpired,
        reason: '登录已失效或无访问权限（HTTP $code），请重新登录后继续',
      );
    }
    if (code == 429) {
      return (
        kind: FolderAnalysisFailureKind.network,
        reason: '请求过于频繁（HTTP 429），请稍后继续分析',
      );
    }
    if (code >= 500) {
      return (
        kind: FolderAnalysisFailureKind.network,
        reason: '官网服务暂时不可用（HTTP $code），请稍后重试',
      );
    }
    return (
      kind: FolderAnalysisFailureKind.unrecoverable,
      reason: '官网返回异常状态（HTTP $code），已中止本次分析',
    );
  }

  if (error is site.SiteChallengeException) {
    return (
      kind: FolderAnalysisFailureKind.network,
      reason: '官网触发验证或暂时限制访问，已保留进度，请稍后重试',
    );
  }
  if (error is site.SiteCrossOriginException) {
    return (
      kind: FolderAnalysisFailureKind.network,
      reason: '官网分流地址跳转异常，已保留进度，请稍后重试',
    );
  }
  if (error is site.SiteParseException) {
    return (
      kind: FolderAnalysisFailureKind.network,
      reason: '官网页面解析异常，已保留进度，可稍后重试',
    );
  }
  if (error is SocketException ||
      error is HttpException ||
      error is HandshakeException ||
      error is TimeoutException ||
      error is ClientException) {
    return (
      kind: FolderAnalysisFailureKind.network,
      reason: '网络连接异常或超时，已保留进度，可稍后继续',
    );
  }

  if (error is RecommendFolderNotLoggedInException) {
    return (
      kind: FolderAnalysisFailureKind.loginExpired,
      reason: '请先登录官网账号后再分析收藏夹',
    );
  }
  if (error is RecommendFolderSessionChangedException) {
    return (
      kind: FolderAnalysisFailureKind.loginExpired,
      reason: '登录状态或分流已变更，已中止本次分析',
    );
  }
  if (error is WholeFolderTagLookupCancelledException) {
    return (kind: FolderAnalysisFailureKind.cancelled, reason: '已取消分析');
  }
  if (error is RecommendStorageException || error is DatabaseException) {
    return (
      kind: FolderAnalysisFailureKind.unrecoverable,
      reason: '本地存储数据异常，已保护原数据并中止分析',
    );
  }
  if (error is FormatException) {
    if (text.contains('异常空页')) {
      return (
        kind: FolderAnalysisFailureKind.unrecoverable,
        reason: '收藏夹返回异常空页，已中止分析',
      );
    }
    if (text.contains('重复页')) {
      return (
        kind: FolderAnalysisFailureKind.unrecoverable,
        reason: '收藏夹分页出现重复页，已中止分析',
      );
    }
    if (text.contains('安全上限')) {
      return (
        kind: FolderAnalysisFailureKind.unrecoverable,
        reason: '收藏夹数据超过安全上限，已中止分析',
      );
    }
    if (text.contains('页码与请求不一致')) {
      return (
        kind: FolderAnalysisFailureKind.unrecoverable,
        reason: '收藏夹返回页码与请求不一致，已中止分析',
      );
    }
    return (
      kind: FolderAnalysisFailureKind.unrecoverable,
      reason: '收藏夹数据格式异常，已中止分析',
    );
  }
  if (error is StateError) {
    if (text.contains('安全上限') || text.contains('maxWholeFolderWorks')) {
      return (
        kind: FolderAnalysisFailureKind.unrecoverable,
        reason: '收藏夹作品数量超过安全上限（$maxWholeFolderWorks），未保存截断结果',
      );
    }
    if (text.contains('风格')) {
      return (
        kind: FolderAnalysisFailureKind.unrecoverable,
        reason: '偏好风格已切换，已中止本次分析',
      );
    }
    if (text.contains('开启')) {
      return (
        kind: FolderAnalysisFailureKind.unrecoverable,
        reason: '请先开启本地阅读偏好',
      );
    }
    if (text.contains('正在清除')) {
      return (
        kind: FolderAnalysisFailureKind.unrecoverable,
        reason: '正在清除收藏夹分析，请稍候重试',
      );
    }
  }
  if (lower.contains('socket') ||
      lower.contains('timeout') ||
      lower.contains('connection') ||
      lower.contains('network') ||
      lower.contains('failed host lookup')) {
    return (
      kind: FolderAnalysisFailureKind.network,
      reason: '网络连接异常，已保留进度，可稍后继续',
    );
  }
  if (lower.contains('not logged in') || lower.contains('登录')) {
    return (
      kind: FolderAnalysisFailureKind.loginExpired,
      reason: '登录已失效或未登录，请重新登录后继续',
    );
  }
  if (stage == FolderAnalysisStage.fetchingTags) {
    return (
      kind: FolderAnalysisFailureKind.network,
      reason: '补充官网标签时发生临时异常，已保留进度，可稍后重试',
    );
  }
  return (
    kind: FolderAnalysisFailureKind.unrecoverable,
    reason: '分析遇到不可恢复错误，已保留已完成进度，请检查后重试',
  );
}

/// Serialized KV store for [FolderAnalysisTaskState].
///
/// Reuses the app's existing `properties` table via [RecommendKvStore] with
/// zero additional dependencies, scoped by hashed verified account identity.
class FolderAnalysisTaskStore {
  final RecommendKvStore _kv;
  final String? Function()? _scopeProvider;
  final SerialAsyncQueue _queue = SerialAsyncQueue();

  FolderAnalysisTaskStore({
    RecommendKvStore? kv,
    String? Function()? scopeProvider,
  }) : _kv = kv ?? const StorageRecommendKvStore(),
       _scopeProvider = scopeProvider;

  /// Active account-scoped `properties` KV key.
  String get currentStorageKey =>
      folderAnalysisTaskStorageKeyForScope(_scopeProvider?.call());

  Future<FolderAnalysisTaskState?> load() => _queue.run(() async {
    final raw = await _kv.read(currentStorageKey);
    if (raw.isEmpty || raw.length > _taskPayloadByteLimit) {
      return null;
    }
    try {
      return FolderAnalysisTaskState.fromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  });

  Future<void> save(FolderAnalysisTaskState state) => _queue.run(() async {
    final payload = jsonEncode(state.toJson());
    if (utf8.encode(payload).length > _taskPayloadByteLimit) {
      return;
    }
    await _kv.write(currentStorageKey, payload);
  });

  Future<void> clear() => _queue.run(() async {
    await _kv.write(currentStorageKey, '');
  });

  /// Clears the persisted folder analysis task for an explicit account [scope]
  /// without reading the live ambient session scope.
  Future<void> clearScope(String? scope) => _queue.run(() async {
    await _kv.write(folderAnalysisTaskStorageKeyForScope(scope), '');
  });
}

String? _defaultFolderAnalysisAccountScope() =>
    const AccountOfficialFolderSource().verifiedFolderTagCheckpointScope;

/// Default singleton store backed by `storage.readProperty` / `writeProperty`
/// and scoped by the active verified account session.
final FolderAnalysisTaskStore folderAnalysisTaskStore = FolderAnalysisTaskStore(
  scopeProvider: _defaultFolderAnalysisAccountScope,
);
