import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_client.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_crypto.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_crypto_worker.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_model.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_scheduler.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_store.dart';

const int cloudSyncBucketUploadConcurrency = 2;
const int cloudSyncHistoryUploadConcurrency = 1;
const int cloudSyncBucketDownloadConcurrency = 4;

const String _cloudKeyMismatchPassphraseMessage =
    '云端已存在其他密钥加密的数据（口令或恢复码不正确），已阻止上传以避免数据分裂。请重新输入原口令/恢复码，或确认用当前新口令覆盖云端全部旧数据。';
const String _cloudKeyMismatchRandomMessage =
    '云端已存在其他密钥加密的数据，已阻止生成新密钥上传以避免数据分裂。请输入原口令/恢复码恢复，或确认用当前新密钥覆盖云端全部旧数据。';
const String _missingCloudWrappedKeyMessage =
    '云端还没有可恢复的数据密钥，请确认是否已完成过首次云备份，或切换过站点分流/官网账号';
const String _missingLocalWrappedKeyUploadMessage =
    '本机尚未获取到云端密钥包裹，已阻止上传以防数据无法恢复；请先在原设备完成首次云同步，或重新设置口令/恢复码';

class CloudSyncController extends CloudSyncScreenModel {
  CloudSyncController({
    required this.secrets,
    required this.local,
    required CloudSyncClock clock,
    required CloudSyncConnectivity connectivity,
    required this.loginReader,
    this.accountScopeProvider,
    http.Client? httpClient,
    http.Client Function()? httpClientFactory,
    CloudSyncCryptoWorker? cryptoWorker,
    this.automatic = false,
    this.autoPullInterval = const Duration(minutes: 5),
  }) : _clock = clock,
       _httpClient = httpClient,
       _httpClientFactory = httpClientFactory,
       _cryptoWorker = cryptoWorker ?? const CloudSyncCryptoWorker(),
       scheduler = CloudSyncScheduler(clock: clock, connectivity: connectivity);

  final CloudSyncSecretStore secrets;
  final CloudSyncLocalStore local;
  final Future<CloudSyncLogin> Function() loginReader;
  final String? Function()? accountScopeProvider;
  final CloudSyncScheduler scheduler;
  final bool automatic;
  final Duration autoPullInterval;
  final CloudSyncClock _clock;
  final http.Client? _httpClient;
  final http.Client Function()? _httpClientFactory;
  final CloudSyncCryptoWorker _cryptoWorker;

  Timer? _timer;
  DateTime? _lastAutoPullAt;
  bool _flushing = false;
  int _sessionEpoch = 0;
  String? _activeScope;
  Future<void> _applyLock = Future<void>.value();
  Uint8List? _dataKey;
  Uint8List _wrappedKey = Uint8List(0);
  Uint8List? _pendingDataKey;
  Uint8List _pendingWrappedKey = Uint8List(0);
  String? _pendingRecoveryCode;
  final Map<String, int> _revs = <String, int>{};
  final Map<String, int> _syncedAt = <String, int>{};
  final Map<String, String> _errors = <String, String>{};
  final Map<String, String> _digests = <String, String>{};
  final Map<String, int> _clearedAt = <String, int>{};
  CloudSyncStampBook _stamps = const CloudSyncStampBook();

  @override
  bool ready = false;

  @override
  bool loggedIn = false;

  @override
  String? nicename;

  @override
  String serverUrl = '';

  @override
  bool enabled = false;

  @override
  bool get hasLocalKey => _dataKey != null;

  @override
  bool busy = false;

  @override
  String? recoveryCode;

  @override
  bool needsRecoveryConfirm = false;

  @override
  bool get canOverwriteCloud =>
      !needsRecoveryConfirm && (enabled || _pendingDataKey != null);

  @override
  String? message;

  @override
  String? error;

  @override
  String? viewLogCleanNotice;

  @override
  String? pairCode;

  @override
  List<CloudSyncBucketStatus> buckets = _emptyBuckets();

  @override
  Future<void> load() async {
    final capturedEpoch = _sessionEpoch;
    final login = await loginReader();
    if (_sessionEpoch != capturedEpoch) {
      return;
    }
    final nextScope = _resolveScopeForLogin(login);
    if (_activeScope != nextScope) {
      _resetInMemoryState(nextScope: nextScope);
    }
    loggedIn = login.loggedIn;
    nicename = login.nicename;
    if (busy || _flushing) {
      notifyListeners();
      return;
    }
    if (accountScopeProvider != null && (!loggedIn || _activeScope == null)) {
      _timer?.cancel();
      _timer = null;
      scheduler.reset();
      enabled = false;
      ready = true;
      _publishBuckets();
      notifyListeners();
      return;
    }
    await _completeSessionBootstrap(capturedEpoch);
  }

  /// Marks [buckets] dirty after a local storage commit so background sync
  /// uploads only the affected buckets after the scheduler debounce window.
  void noteLocalWrite(Iterable<String> buckets) {
    if (!enabled || needsRecoveryConfirm || !loggedIn) {
      return;
    }
    if (accountScopeProvider != null &&
        _normalizeScope(accountScopeProvider!()) == null) {
      return;
    }
    final now = _clock.now();
    var noted = false;
    for (final bucket in buckets) {
      if (cloudSyncBucketNames.contains(bucket)) {
        scheduler.noteWrite(bucket, at: now);
        noted = true;
      }
    }
    if (noted) {
      _ensureTimer();
    }
  }

  /// Cancels pending timers, stops in-flight uploads for the outgoing account,
  /// clears in-memory sync state, and reloads sync state for the incoming
  /// account scope (if signed in).
  Future<void> handleAccountSessionChanged({
    String? previousScope,
    String? nextScope,
  }) async {
    _sessionEpoch++;
    final normalizedNext = _normalizeScope(nextScope);
    _resetInMemoryState(nextScope: normalizedNext);
    if (normalizedNext == null) {
      loggedIn = false;
      nicename = null;
      ready = true;
      _publishBuckets();
      notifyListeners();
      return;
    }
    final capturedEpoch = _sessionEpoch;
    final login = await loginReader();
    if (_sessionEpoch != capturedEpoch) {
      return;
    }
    loggedIn = login.loggedIn;
    nicename = login.nicename;
    final resolvedScope = _resolveScopeForLogin(login) ?? normalizedNext;
    _activeScope = resolvedScope;
    await _completeSessionBootstrap(capturedEpoch);
  }

  Future<void> _completeSessionBootstrap(int capturedEpoch) async {
    final deviceMeta = await local.readDeviceMeta();
    if (_sessionEpoch != capturedEpoch) {
      return;
    }
    _readMeta(deviceMeta);
    await _readSecrets(scope: _activeScope);
    if (_sessionEpoch != capturedEpoch) {
      return;
    }
    if (automatic && enabled && !needsRecoveryConfirm && loggedIn) {
      _armWrites();
      _ensureTimer();
    }
    ready = true;
    _publishBuckets();
    notifyListeners();
  }

  @override
  Future<void> setServerUrl(String url) async {
    final capturedEpoch = _sessionEpoch;
    final capturedScope = _captureAccountScope();
    final trimmed = url.trim();
    try {
      if (trimmed.isNotEmpty) {
        validateCloudSyncBaseUrl(trimmed);
      }
    } on CloudSyncUrlException catch (error) {
      message = null;
      this.error = error.message;
      notifyListeners();
      return;
    }
    serverUrl = trimmed;
    error = null;
    await _persistMeta(
      expectedEpoch: capturedEpoch,
      expectedScope: capturedScope,
    );
    if (_sessionEpoch != capturedEpoch) {
      return;
    }
    notifyListeners();
  }

  @override
  Future<void> setEnabled(bool value) async {
    final capturedEpoch = _sessionEpoch;
    final capturedScope = _captureAccountScope();
    error = null;
    if (!value) {
      enabled = false;
      _timer?.cancel();
      _timer = null;
      await _persistMeta(
        expectedEpoch: capturedEpoch,
        expectedScope: capturedScope,
      );
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      notifyListeners();
      return;
    }
    if (!loggedIn) {
      message = null;
      error = '请先登录 wnacg 官网，再开启云同步';
      notifyListeners();
      return;
    }
    try {
      validateCloudSyncBaseUrl(serverUrl);
    } on CloudSyncUrlException catch (error) {
      message = null;
      this.error = error.message;
      notifyListeners();
      return;
    }
    await _readSecrets();
    if (_sessionEpoch != capturedEpoch) {
      return;
    }
    if (_dataKey == null) {
      if (busy) {
        return;
      }
      busy = true;
      message = null;
      notifyListeners();
      try {
        final randomKey = generateDataKey();
        final code = generateRecoveryCode();
        final wrapped = await _cryptoWorker.wrapDataKeyWithSecret(
          dataKey: randomKey,
          secret: code,
        );
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        final remoteBuckets = await _withClient((client) async {
          await _ensureSession(client: client, expectedEpoch: capturedEpoch);
          if (_sessionEpoch != capturedEpoch) {
            return const <String, CloudSyncRemoteBucket>{};
          }
          return _probeCloudBuckets(client);
        });
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        if (remoteBuckets.isNotEmpty) {
          _pendingDataKey = randomKey;
          _pendingWrappedKey = wrapped;
          _pendingRecoveryCode = code;
          error = _cloudKeyMismatchRandomMessage;
          message = null;
          return;
        }
        await _commitActiveKey(
          dataKey: randomKey,
          wrappedKey: wrapped,
          recoveryCode: code,
          needsRecoveryConfirm: true,
          expectedEpoch: capturedEpoch,
        );
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        await _persistMeta(
          expectedEpoch: capturedEpoch,
          expectedScope: capturedScope,
        );
      } catch (error) {
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        message = null;
        this.error = await _handleError(error, expectedEpoch: capturedEpoch);
      } finally {
        if (_sessionEpoch == capturedEpoch) {
          busy = false;
          _publishBuckets();
          notifyListeners();
        }
      }
      return;
    }
    enabled = true;
    await _persistMeta(
      expectedEpoch: capturedEpoch,
      expectedScope: capturedScope,
    );
    if (_sessionEpoch != capturedEpoch) {
      return;
    }
    if (!needsRecoveryConfirm) {
      _armWrites();
      _ensureTimer();
    }
    notifyListeners();
  }

  @override
  Future<void> enableWithRecoveryCode(String recoveryCode) async {
    await _guard((capturedEpoch, capturedScope) async {
      if (!loggedIn) {
        throw const CloudSyncProtocolException('请先登录 wnacg 官网，再开启云同步');
      }
      validateCloudSyncBaseUrl(serverUrl);
      final trimmed = recoveryCode.trim();
      if (!isFormattedRecoveryCode(trimmed) &&
          trimmed.runes.length < cloudSyncPassphraseMinLength) {
        throw const CloudSyncCryptoException(
          '自定义口令至少需要 $cloudSyncPassphraseMinLength 位',
        );
      }
      await _readSecrets();
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      if (_dataKey == null) {
        var reusedRemote = false;
        await _withClient((client) async {
          await _ensureSession(client: client, expectedEpoch: capturedEpoch);
          if (_sessionEpoch != capturedEpoch) {
            return;
          }
          final remoteBuckets = await _probeCloudBuckets(client);
          if (_sessionEpoch != capturedEpoch || remoteBuckets.isEmpty) {
            return;
          }
          final wrapped = await _peekWrappedKeyFromBuckets(remoteBuckets);
          if (_sessionEpoch != capturedEpoch) {
            return;
          }
          Uint8List? unwrapped;
          if (wrapped.isNotEmpty) {
            try {
              unwrapped = await _cryptoWorker.unwrapDataKeyWithSecret(
                wrapped: wrapped,
                secret: trimmed,
              );
            } on CloudSyncCryptoException {
              unwrapped = null;
            }
          }
          if (_sessionEpoch != capturedEpoch) {
            return;
          }
          if (unwrapped == null) {
            final candidateKey = generateDataKey();
            final candidateWrapped = await _cryptoWorker.wrapDataKeyWithSecret(
              dataKey: candidateKey,
              secret: trimmed,
            );
            if (_sessionEpoch != capturedEpoch) {
              return;
            }
            _pendingDataKey = candidateKey;
            _pendingWrappedKey = candidateWrapped;
            _pendingRecoveryCode = null;
            throw const CloudSyncCryptoException(
              _cloudKeyMismatchPassphraseMessage,
            );
          }
          await _commitActiveKey(
            dataKey: unwrapped,
            wrappedKey: wrapped,
            expectedEpoch: capturedEpoch,
          );
          if (_sessionEpoch != capturedEpoch) {
            return;
          }
          await _pullAll(
            uploadMerged: true,
            client: client,
            prefetchedRemoteBuckets: remoteBuckets,
            expectedEpoch: capturedEpoch,
            expectedScope: capturedScope,
          );
          if (_sessionEpoch != capturedEpoch) {
            return;
          }
          reusedRemote = true;
        });
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        if (reusedRemote) {
          _armWrites();
          _ensureTimer();
          message = isFormattedRecoveryCode(trimmed)
              ? '已自动复用云端密钥并合并同步'
              : '已用自定义口令解开云端数据并合并同步';
          return;
        }
      }
      final key = _dataKey ?? generateDataKey();
      final wrapped = await _cryptoWorker.wrapDataKeyWithSecret(
        dataKey: key,
        secret: trimmed,
      );
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      await _commitActiveKey(
        dataKey: key,
        wrappedKey: wrapped,
        expectedEpoch: capturedEpoch,
      );
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      await _persistMeta(
        expectedEpoch: capturedEpoch,
        expectedScope: capturedScope,
      );
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      _armWrites();
      _ensureTimer();
      message = isFormattedRecoveryCode(trimmed)
          ? '已使用恢复码开启云同步'
          : '已使用自定义口令开启云同步';
    });
  }

  @override
  Future<void> confirmRecoverySaved() async {
    final capturedEpoch = _sessionEpoch;
    final capturedScope = _captureAccountScope();
    if (recoveryCode == null && _dataKey == null) {
      message = null;
      error = '还没有恢复码';
      notifyListeners();
      return;
    }
    recoveryCode = null;
    needsRecoveryConfirm = false;
    error = null;
    message = '恢复码已确认。之后日常同步不会再询问。';
    await _persistMeta(
      expectedEpoch: capturedEpoch,
      expectedScope: capturedScope,
    );
    if (_sessionEpoch != capturedEpoch) {
      return;
    }
    _armWrites();
    _ensureTimer();
    notifyListeners();
  }

  @override
  Future<void> restoreWithRecoveryCode(String code) async {
    await _guard((capturedEpoch, capturedScope) async {
      await _withClient((client) async {
        await _ensureSession(client: client, expectedEpoch: capturedEpoch);
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        final trimmed = code.trim();
        var wrapped = _wrappedKey;
        Uint8List? key;
        if (wrapped.isNotEmpty) {
          try {
            key = await _cryptoWorker.unwrapDataKeyWithSecret(
              wrapped: wrapped,
              secret: trimmed,
            );
          } on CloudSyncCryptoException {
            key = null;
          }
        }
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        if (key == null) {
          final cloudWrapped = await _wrappedKeyFromCloud(client: client);
          if (_sessionEpoch != capturedEpoch) {
            return;
          }
          if (cloudWrapped.isNotEmpty) {
            wrapped = cloudWrapped;
          }
          if (wrapped.isEmpty) {
            throw const CloudSyncCryptoException(
              _missingCloudWrappedKeyMessage,
            );
          }
          key = await _cryptoWorker.unwrapDataKeyWithSecret(
            wrapped: wrapped,
            secret: trimmed,
          );
        }
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        await _commitActiveKey(
          dataKey: key,
          wrappedKey: wrapped,
          expectedEpoch: capturedEpoch,
        );
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        await _pullAll(
          uploadMerged: true,
          client: client,
          expectedEpoch: capturedEpoch,
          expectedScope: capturedScope,
        );
      });
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      message = isFormattedRecoveryCode(code.trim())
          ? '已用恢复码解开云端数据'
          : '已用自定义口令解开云端数据';
    });
  }

  @override
  Future<void> overwriteCloudWithCurrentKey() async {
    await _guard((capturedEpoch, capturedScope) async {
      if (!loggedIn) {
        throw const CloudSyncProtocolException('请先登录 wnacg 官网');
      }
      validateCloudSyncBaseUrl(serverUrl);
      await _readSecrets();
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      String? pendingRandomRecoveryCode;
      if (_dataKey == null && _pendingDataKey != null) {
        final key = _pendingDataKey!;
        final wrapped = _pendingWrappedKey;
        pendingRandomRecoveryCode = _pendingRecoveryCode;
        await _commitActiveKey(
          dataKey: key,
          wrappedKey: wrapped,
          recoveryCode: pendingRandomRecoveryCode,
          needsRecoveryConfirm: pendingRandomRecoveryCode != null,
          expectedEpoch: capturedEpoch,
        );
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
      }
      if (pendingRandomRecoveryCode == null) {
        await _requireReadyConfig();
      } else {
        await _requireKey();
      }
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      await _withClient((client) async {
        await _ensureSession(client: client, expectedEpoch: capturedEpoch);
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        final remoteBuckets = await _probeCloudBuckets(client);
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        final snapshot = await local.read();
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        final exported = exportCloudSyncBuckets(
          properties: snapshot.properties,
          history: snapshot.history,
          stamps: _stamps,
          nowMs: _clock.now().millisecondsSinceEpoch,
        );
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        _stamps = exported.stamps;
        final toSeal = <CloudSyncSealDocumentInput>[];
        for (final name in cloudSyncBucketNames) {
          final localDoc = exported.buckets[name];
          final hasLocal =
              exported.bucketErrors[name] == null &&
              !cloudSyncBucketIsEmpty(name, localDoc);
          final hasRemote = (remoteBuckets[name]?.rev ?? 0) > 0;
          if (hasLocal) {
            toSeal.add(
              CloudSyncSealDocumentInput(bucket: name, document: localDoc!),
            );
          } else if (hasRemote) {
            final emptyDoc = (localDoc != null && localDoc.isNotEmpty)
                ? localDoc
                : _emptyBucketDocument(name);
            toSeal.add(
              CloudSyncSealDocumentInput(bucket: name, document: emptyDoc),
            );
          }
        }
        if (toSeal.isNotEmpty) {
          await _ensureWrappedKeyForUpload(
            client: client,
            expectedEpoch: capturedEpoch,
            prefetchedRemoteBuckets: remoteBuckets,
          );
          if (_sessionEpoch != capturedEpoch) {
            return;
          }
        }
        final sealedMap = await _cryptoWorker.sealDocuments(
          documents: toSeal,
          dataKey: _dataKey!,
          wrappedKey: _wrappedKey,
        );
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        final historyUploads = <String>[];
        final otherUploads = <String>[];
        for (final input in toSeal) {
          if (input.bucket == 'history') {
            historyUploads.add(input.bucket);
          } else {
            otherUploads.add(input.bucket);
          }
        }

        Object? firstError;
        var stopRequested = false;

        Future<bool> uploadBucket(String name) async {
          if (_sessionEpoch != capturedEpoch) {
            return false;
          }
          try {
            await _putBucketWithConflictRetry(
              name: name,
              client: client,
              initialSealed: sealedMap[name]!,
              initialRev: remoteBuckets[name]?.rev ?? 0,
              expectedEpoch: capturedEpoch,
              onConflict: (conflict, currentPrepared) =>
                  (rev: conflict.remote.rev, prepared: currentPrepared),
            );
            return _sessionEpoch == capturedEpoch;
          } catch (error) {
            if (_sessionEpoch != capturedEpoch) {
              return false;
            }
            _errors[name] = _describeError(error);
            firstError ??= error;
            stopRequested = true;
            return false;
          }
        }

        final hasCoupledRecommend =
            otherUploads.contains('recommend_folder') &&
            otherUploads.contains('recommend');
        final Completer<bool>? recommendFolderDone = hasCoupledRecommend
            ? Completer<bool>()
            : null;
        if (hasCoupledRecommend) {
          otherUploads.remove('recommend_folder');
          otherUploads.remove('recommend');
          otherUploads.insert(0, 'recommend_folder');
          otherUploads.add('recommend');
        }

        try {
          await Future.wait(<Future<void>>[
            _runBoundedPool(
              otherUploads,
              concurrency: cloudSyncBucketUploadConcurrency,
              shouldStop: () => stopRequested || _sessionEpoch != capturedEpoch,
              task: (name) async {
                if (name == 'recommend_folder' && recommendFolderDone != null) {
                  var ok = false;
                  try {
                    ok = await uploadBucket(name);
                  } finally {
                    if (!recommendFolderDone.isCompleted) {
                      recommendFolderDone.complete(ok);
                    }
                  }
                  return;
                }
                if (name == 'recommend' && recommendFolderDone != null) {
                  final folderOk = await recommendFolderDone.future;
                  if (!folderOk ||
                      stopRequested ||
                      _sessionEpoch != capturedEpoch) {
                    return;
                  }
                }
                await uploadBucket(name);
              },
            ),
            _runBoundedPool(
              historyUploads,
              concurrency: cloudSyncHistoryUploadConcurrency,
              shouldStop: () => stopRequested || _sessionEpoch != capturedEpoch,
              task: (name) async {
                await uploadBucket(name);
              },
            ),
          ]);
          if (_sessionEpoch != capturedEpoch) {
            return;
          }
          if (firstError != null) {
            throw firstError!;
          }
        } finally {
          if (recommendFolderDone != null && !recommendFolderDone.isCompleted) {
            recommendFolderDone.complete(false);
          }
          await _persistMeta(
            expectedEpoch: capturedEpoch,
            expectedScope: capturedScope,
          );
        }
      });
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      _clearPendingKey();
      message = '已用当前口令/密钥覆盖云端数据';
    });
  }

  @override
  Future<void> showPairCode() async {
    await _guard((capturedEpoch, _) async {
      await _requireKey();
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      await _withClient((client) async {
        await _ensureSession(client: client, expectedEpoch: capturedEpoch);
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        final code = await client.createPairCode();
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        final blob = await _cryptoWorker.wrapDataKeyForPairCode(
          dataKey: _dataKey!,
          code: code,
        );
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        await client.offerPairBlob(code: code, blob: blob);
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        pairCode = code;
      });
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      message = '请在另一台已登录官网的设备上输入这 6 位配对码';
    });
  }

  @override
  Future<void> joinWithPairCode(String code) async {
    await _guard((capturedEpoch, capturedScope) async {
      await _withClient((client) async {
        await _ensureSession(client: client, expectedEpoch: capturedEpoch);
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        final blob = await client.redeemPairCode(code);
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        final key = await _cryptoWorker.unwrapDataKeyForPairCode(
          wrapped: blob,
          code: code.trim(),
        );
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        await _commitActiveKey(
          dataKey: key,
          wrappedKey: Uint8List(0),
          expectedEpoch: capturedEpoch,
        );
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        final remoteBuckets = await _fetchRemoteBuckets(client);
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        final cloudWrapped = await _peekWrappedKeyFromBuckets(remoteBuckets);
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        if (cloudWrapped.isNotEmpty) {
          _wrappedKey = cloudWrapped;
          await secrets.write(
            _secretKey(cloudSyncWrappedKeyName),
            base64Encode(cloudWrapped),
          );
          if (_sessionEpoch != capturedEpoch) {
            return;
          }
        }
        await _pullAll(
          uploadMerged: true,
          client: client,
          prefetchedRemoteBuckets: remoteBuckets,
          expectedEpoch: capturedEpoch,
          expectedScope: capturedScope,
        );
      });
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      message = '已通过配对码加入同步';
    });
  }

  @override
  Future<void> syncNow() async {
    await _guard((capturedEpoch, capturedScope) async {
      await _requireReadyConfig();
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      await _withClient((client) async {
        await _ensureSession(client: client, expectedEpoch: capturedEpoch);
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        final snapshot = await local.read();
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        final exported = exportCloudSyncBuckets(
          properties: snapshot.properties,
          history: snapshot.history,
          stamps: _stamps,
          nowMs: _clock.now().millisecondsSinceEpoch,
        );
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        _stamps = exported.stamps;
        final workingDocs = <String, Map<String, Object?>>{
          for (final entry in exported.buckets.entries) entry.key: entry.value,
        };
        try {
          final pullResult = await _pullBucketsIfNewer(
            bucketNames: cloudSyncBucketNames,
            documents: workingDocs,
            exportErrors: exported.bucketErrors,
            client: client,
            snapshot: snapshot,
            expectedEpoch: capturedEpoch,
            expectedScope: capturedScope,
          );
          if (_sessionEpoch != capturedEpoch) {
            return;
          }
          _lastAutoPullAt = _clock.now();
          final skipPush = <String>{
            ...pullResult.failedBuckets,
            ...pullResult.deferredBuckets,
          };
          final pushBuckets = skipPush.isEmpty
              ? cloudSyncBucketNames
              : cloudSyncBucketNames
                    .where((name) => !skipPush.contains(name))
                    .toList(growable: false);
          Object? pushError;
          if (pushBuckets.isNotEmpty) {
            try {
              await _pushBucketsBatch(
                snapshot: snapshot,
                bucketNames: pushBuckets,
                documents: workingDocs,
                exportErrors: exported.bucketErrors,
                client: client,
                checkScheduler: true,
                clearDigestsBeforeSeal: false,
                isolateNonAuthErrors: false,
                reportScheduler: false,
                expectedEpoch: capturedEpoch,
                expectedScope: capturedScope,
              );
            } catch (error) {
              pushError = error;
            }
          }
          if (_sessionEpoch != capturedEpoch) {
            return;
          }
          if (pullResult.firstError != null) {
            throw pullResult.firstError!;
          }
          if (pushError != null) {
            throw pushError;
          }
        } finally {
          await _persistMeta(
            expectedEpoch: capturedEpoch,
            expectedScope: capturedScope,
          );
        }
      });
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      message = '同步已完成';
    });
  }

  @override
  Future<void> restoreFromCloud() async {
    await _guard((capturedEpoch, capturedScope) async {
      await _requireReadyConfig();
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      await _withClient((client) async {
        await _ensureSession(client: client, expectedEpoch: capturedEpoch);
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        await _pullAll(
          uploadMerged: true,
          client: client,
          expectedEpoch: capturedEpoch,
          expectedScope: capturedScope,
        );
      });
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      message = '已从云端合并到本机';
    });
  }

  @override
  Future<void> signOut() async {
    final capturedEpoch = _sessionEpoch;
    final capturedScope = _captureAccountScope();
    error = null;
    message = null;
    try {
      if (serverUrl.isNotEmpty &&
          await secrets.read(_secretKey(cloudSyncTokenName)) != null) {
        await _withClient((client) => client.deleteSession());
      }
    } catch (_) {
      message = '云端会话没有删掉，本机同步凭证已清除';
    }
    if (_sessionEpoch != capturedEpoch) {
      return;
    }
    await secrets.delete(_secretKey(cloudSyncTokenName));
    await secrets.delete(_secretKey(cloudSyncDataKeyName));
    await secrets.delete(_secretKey(cloudSyncWrappedKeyName));
    if (_sessionEpoch != capturedEpoch) {
      return;
    }
    _dataKey = null;
    _wrappedKey = Uint8List(0);
    _clearPendingKey();
    _revs.clear();
    _digests.clear();
    _clearedAt.clear();
    _errors.clear();
    _lastAutoPullAt = null;
    enabled = false;
    needsRecoveryConfirm = false;
    recoveryCode = null;
    pairCode = null;
    _timer?.cancel();
    _timer = null;
    message ??= '已退出并清除本机同步凭证';
    await _persistMeta(
      expectedEpoch: capturedEpoch,
      expectedScope: capturedScope,
    );
    if (_sessionEpoch != capturedEpoch) {
      return;
    }
    _publishBuckets();
    notifyListeners();
  }

  @override
  Future<void> copyText(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    error = null;
    message = '已复制';
    notifyListeners();
  }

  Future<void> flushAutomatic() async {
    if (!enabled || needsRecoveryConfirm || busy || _flushing) {
      return;
    }
    final due = scheduler.dueBuckets();
    final now = _clock.now();
    final autoPullDue =
        !scheduler.readerSilent &&
        (_lastAutoPullAt == null
            ? due.isEmpty
            : now.difference(_lastAutoPullAt!) >= autoPullInterval);
    if (due.isEmpty && !autoPullDue) {
      return;
    }
    final capturedEpoch = _sessionEpoch;
    final capturedScope = _captureAccountScope();
    _flushing = true;
    var metaDirty = false;
    try {
      await _requireReadyConfig();
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      await _withClient((client) async {
        await _ensureSession(client: client, expectedEpoch: capturedEpoch);
        if (_sessionEpoch != capturedEpoch) {
          return;
        }
        if (due.isNotEmpty) {
          final readBuckets = _expandCoupledRecommendBuckets(due).toSet();
          final snapshot = await local.read(buckets: readBuckets);
          if (_sessionEpoch != capturedEpoch) {
            return;
          }
          final exported = exportCloudSyncBuckets(
            properties: snapshot.properties,
            history: snapshot.history,
            stamps: _stamps,
            nowMs: _clock.now().millisecondsSinceEpoch,
            bucketNames: readBuckets,
          );
          if (_sessionEpoch != capturedEpoch) {
            return;
          }
          _stamps = exported.stamps;
          metaDirty = true;
          final workingDocs = <String, Map<String, Object?>>{
            for (final entry in exported.buckets.entries)
              entry.key: entry.value,
          };
          final pullResult = await _pullBucketsIfNewer(
            bucketNames: due,
            documents: workingDocs,
            exportErrors: exported.bucketErrors,
            client: client,
            snapshot: snapshot,
            expectedEpoch: capturedEpoch,
            expectedScope: capturedScope,
          );
          if (_sessionEpoch != capturedEpoch) {
            return;
          }
          for (final failed in pullResult.failedBuckets) {
            scheduler.noteFailure(failed);
          }
          final skipPush = <String>{
            ...pullResult.failedBuckets,
            ...pullResult.deferredBuckets,
          };
          final pushBuckets = skipPush.isEmpty
              ? due
              : due
                    .where((name) => !skipPush.contains(name))
                    .toList(growable: false);
          if (pushBuckets.isNotEmpty) {
            await _pushBucketsBatch(
              snapshot: snapshot,
              bucketNames: pushBuckets,
              documents: workingDocs,
              exportErrors: exported.bucketErrors,
              client: client,
              checkScheduler: false,
              clearDigestsBeforeSeal: false,
              isolateNonAuthErrors: true,
              reportScheduler: true,
              expectedEpoch: capturedEpoch,
              expectedScope: capturedScope,
            );
          }
        }
        if (autoPullDue && _sessionEpoch == capturedEpoch) {
          final dueSet = due.toSet();
          final pullCandidates = <String>[
            for (final name in cloudSyncBucketNames)
              if (!dueSet.contains(name) && scheduler.allowsUpload(name)) name,
          ];
          if (pullCandidates.isNotEmpty) {
            final changed = await _pullIdleRemoteBuckets(
              bucketNames: pullCandidates,
              client: client,
              expectedEpoch: capturedEpoch,
              expectedScope: capturedScope,
            );
            if (changed) {
              metaDirty = true;
            }
          }
          if (_sessionEpoch == capturedEpoch) {
            _lastAutoPullAt = _clock.now();
          }
        }
      });
    } catch (error) {
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      final message = await _handleError(error, expectedEpoch: capturedEpoch);
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      for (final name in due) {
        scheduler.noteFailure(name);
        _errors[name] = message;
      }
      if (due.isNotEmpty) {
        metaDirty = true;
      }
    } finally {
      try {
        if (metaDirty && _sessionEpoch == capturedEpoch) {
          await _persistMeta(
            expectedEpoch: capturedEpoch,
            expectedScope: capturedScope,
          );
        }
      } finally {
        if (_sessionEpoch == capturedEpoch) {
          _flushing = false;
        }
      }
    }
    if (_sessionEpoch != capturedEpoch) {
      return;
    }
    _publishBuckets();
    notifyListeners();
  }

  String? _captureAccountScope() {
    final provider = accountScopeProvider;
    if (provider != null) {
      return _normalizeScope(provider()) ?? '';
    }
    return _normalizeScope(_activeScope);
  }

  List<String> _expandCoupledRecommendBuckets(Iterable<String> names) {
    final out = <String>[];
    final seen = <String>{};
    for (final name in names) {
      if (seen.add(name)) {
        out.add(name);
      }
    }
    if (seen.contains('recommend') && !seen.contains('recommend_folder')) {
      out.add('recommend_folder');
    } else if (seen.contains('recommend_folder') &&
        !seen.contains('recommend')) {
      out.add('recommend');
    }
    return out;
  }

  Future<void> _guard(
    Future<void> Function(int expectedEpoch, String? expectedScope) action,
  ) async {
    if (busy) {
      return;
    }
    final capturedEpoch = _sessionEpoch;
    final capturedScope = _captureAccountScope();
    busy = true;
    error = null;
    message = null;
    notifyListeners();
    try {
      await action(capturedEpoch, capturedScope);
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      if (message != null) {
        error = null;
      }
    } catch (error) {
      if (_sessionEpoch != capturedEpoch) {
        return;
      }
      message = null;
      this.error = await _handleError(error, expectedEpoch: capturedEpoch);
    } finally {
      if (_sessionEpoch == capturedEpoch) {
        busy = false;
        _publishBuckets();
        notifyListeners();
      }
    }
  }

  Future<String> _handleError(Object error, {int? expectedEpoch}) async {
    if (_isAuthError(error) &&
        (expectedEpoch == null || _sessionEpoch == expectedEpoch)) {
      await secrets.delete(_secretKey(cloudSyncTokenName));
    }
    return _describeError(error);
  }

  bool _isAuthError(Object error) {
    return error is CloudSyncProtocolException &&
        (error.statusCode == 401 || error.statusCode == 403);
  }

  String _describeError(Object error) {
    if (error is CloudSyncUrlException) {
      return error.message;
    }
    if (error is CloudSyncCryptoException) {
      return error.message;
    }
    if (error is CloudSyncProtocolException) {
      return error.message;
    }
    if (error is CloudSyncBucketException) {
      return error.message;
    }
    if (error is CloudSyncConflictExhausted) {
      return error.message;
    }
    return '同步没有完成';
  }

  Future<void> _requireReadyConfig() async {
    if (!loggedIn) {
      throw const CloudSyncProtocolException('请先登录 wnacg 官网');
    }
    validateCloudSyncBaseUrl(serverUrl);
    await _requireKey();
    if (needsRecoveryConfirm) {
      throw const CloudSyncProtocolException('请先确认已经保存恢复码');
    }
  }

  Future<void> _requireKey() async {
    await _readSecrets();
    if (_dataKey == null) {
      throw const CloudSyncCryptoException('本机还没有数据密钥，请先开启同步或输入恢复码');
    }
  }

  Future<void> _ensureSession({
    CloudSyncClient? client,
    int? expectedEpoch,
  }) async {
    if (expectedEpoch != null && _sessionEpoch != expectedEpoch) {
      return;
    }
    final currentScope = _normalizeScope(accountScopeProvider?.call());
    if (accountScopeProvider != null && currentScope == null) {
      throw const CloudSyncProtocolException('请先登录 wnacg 官网');
    }
    final effectiveScope = currentScope ?? _activeScope;
    final scopeChanged =
        currentScope != null &&
        _activeScope != null &&
        currentScope != _activeScope;
    if (scopeChanged) {
      await handleAccountSessionChanged(
        previousScope: _activeScope,
        nextScope: currentScope,
      );
      if (expectedEpoch == null) {
        throw const CloudSyncProtocolException('账号已切换，请重新同步');
      }
      return;
    }
    final existing = await secrets.read(
      _secretKey(cloudSyncTokenName, scope: effectiveScope),
    );
    if (expectedEpoch != null && _sessionEpoch != expectedEpoch) {
      return;
    }
    if (existing != null && existing.isNotEmpty) {
      client?.cacheToken(existing);
      return;
    }
    final login = await loginReader();
    if (expectedEpoch != null && _sessionEpoch != expectedEpoch) {
      return;
    }
    final loginScope = _resolveScopeForLogin(login);
    if (loginScope != null &&
        _activeScope != null &&
        loginScope != _activeScope) {
      await handleAccountSessionChanged(
        previousScope: _activeScope,
        nextScope: loginScope,
      );
      if (expectedEpoch == null) {
        throw const CloudSyncProtocolException('账号已切换，请重新同步');
      }
      return;
    }
    loggedIn = login.loggedIn;
    nicename = login.nicename;
    if (!login.loggedIn ||
        login.origin == null ||
        login.cookie == null ||
        (accountScopeProvider != null && loginScope == null)) {
      throw const CloudSyncProtocolException('请先登录 wnacg 官网');
    }
    _activeScope = loginScope;
    Future<CloudSyncSessionGrant> open(CloudSyncClient activeClient) {
      return activeClient.openSession(
        origin: login.origin!,
        cookie: login.cookie!,
      );
    }

    final grant = client != null ? await open(client) : await _withClient(open);
    if (expectedEpoch != null && _sessionEpoch != expectedEpoch) {
      return;
    }
    client?.cacheToken(grant.token);
    await secrets.write(
      _secretKey(cloudSyncTokenName, scope: loginScope),
      grant.token,
    );
  }

  Future<void> _pushBucketsBatch({
    required CloudSyncLocalSnapshot snapshot,
    required List<String> bucketNames,
    required Map<String, Map<String, Object?>> documents,
    required Map<String, String> exportErrors,
    required CloudSyncClient client,
    required bool checkScheduler,
    required bool clearDigestsBeforeSeal,
    required bool isolateNonAuthErrors,
    required bool reportScheduler,
    required int expectedEpoch,
    String? expectedScope,
  }) async {
    if (_sessionEpoch != expectedEpoch) {
      return;
    }
    final toSeal = <CloudSyncSealDocumentInput>[];
    final docsByBucket = <String, Map<String, Object?>>{};
    for (final name in bucketNames) {
      if (checkScheduler && !scheduler.allowsUpload(name)) {
        _errors[name] = '等待 Wi-Fi 且电量充足后再同步';
        continue;
      }
      if (clearDigestsBeforeSeal) {
        _digests.remove(name);
      }
      final exportError = exportErrors[name];
      if (exportError != null) {
        _errors[name] = exportError;
        if (reportScheduler) {
          scheduler.noteSuccess(name);
        }
        continue;
      }
      final rawDoc = documents[name] ?? <String, Object?>{};
      final rev = _revs[name] ?? 0;
      final isEmpty = cloudSyncBucketIsEmpty(name, rawDoc);
      // Only an explicit clear marker (`cleared: true` with `clearedAt`) may
      // clear remote recommend data. A missing key, bare empty string, or
      // empty disabled shell without an explicit clear marker must never
      // synthesize a remote clear and overwrite cloud preferences.
      final hasExplicitClear =
          rawDoc['cleared'] == true &&
          rawDoc['clearedAt'] is int &&
          (rawDoc['clearedAt'] as int) > 0;
      final unconfirmedEmptyRecommend =
          (name == 'recommend' || name == 'recommend_folder') &&
          !hasExplicitClear;
      if (isEmpty && (rev <= 0 || unconfirmedEmptyRecommend)) {
        _clearedAt.remove(name);
        _errors.remove(name);
        if (reportScheduler) {
          scheduler.noteSuccess(name);
        }
        continue;
      }
      final Map<String, Object?> doc;
      if (isEmpty) {
        final clearedAt =
            rawDoc['cleared'] == true &&
                rawDoc['clearedAt'] is int &&
                (rawDoc['clearedAt'] as int) > 0
            ? rawDoc['clearedAt'] as int
            : (_clearedAt[name] ??= _clock.now().millisecondsSinceEpoch);
        doc = <String, Object?>{
          ...rawDoc,
          'cleared': true,
          'clearedAt': clearedAt,
        };
      } else {
        _clearedAt.remove(name);
        doc = rawDoc;
      }
      docsByBucket[name] = doc;
      toSeal.add(
        CloudSyncSealDocumentInput(
          bucket: name,
          document: doc,
          skipIfDigestMatches: rev > 0 ? _digests[name] : null,
        ),
      );
    }
    if (toSeal.isEmpty || _sessionEpoch != expectedEpoch) {
      return;
    }

    await _ensureWrappedKeyForUpload(
      client: client,
      expectedEpoch: expectedEpoch,
    );
    if (_sessionEpoch != expectedEpoch) {
      return;
    }

    final sealedMap = await _cryptoWorker.sealDocuments(
      documents: toSeal,
      dataKey: _dataKey!,
      wrappedKey: _wrappedKey,
    );
    if (_sessionEpoch != expectedEpoch) {
      return;
    }

    final toUpload = <String>[];
    for (final input in toSeal) {
      final prepared = sealedMap[input.bucket]!;
      if (prepared.skippedUnchanged) {
        _errors.remove(input.bucket);
        if (reportScheduler) {
          scheduler.noteSuccess(input.bucket);
        }
      } else {
        toUpload.add(input.bucket);
      }
    }
    if (toUpload.isEmpty) {
      return;
    }

    final historyUploads = <String>[];
    final otherUploads = <String>[];
    for (final name in toUpload) {
      if (name == 'history') {
        historyUploads.add(name);
      } else {
        otherUploads.add(name);
      }
    }

    final hasCoupledRecommend =
        otherUploads.contains('recommend_folder') &&
        otherUploads.contains('recommend');
    final Completer<bool>? recommendFolderDone = hasCoupledRecommend
        ? Completer<bool>()
        : null;
    if (hasCoupledRecommend) {
      otherUploads.remove('recommend_folder');
      otherUploads.remove('recommend');
      otherUploads.insert(0, 'recommend_folder');
      otherUploads.add('recommend');
    }

    Object? firstError;
    var stopRequested = false;
    var tokenDeleted = false;

    Future<bool> runBucket(String name) async {
      if (_sessionEpoch != expectedEpoch) {
        return false;
      }
      try {
        await _uploadPreparedBucket(
          name,
          initialDocument: docsByBucket[name]!,
          initialSealed: sealedMap[name]!,
          client: client,
          expectedEpoch: expectedEpoch,
          expectedScope: expectedScope,
        );
        if (_sessionEpoch != expectedEpoch) {
          return false;
        }
        if (reportScheduler) {
          scheduler.noteSuccess(name);
        }
        return true;
      } catch (error) {
        if (_sessionEpoch != expectedEpoch) {
          return false;
        }
        final described = _describeError(error);
        _errors[name] = described;
        if (isolateNonAuthErrors) {
          if (reportScheduler) {
            scheduler.noteFailure(name);
          }
          if (_isAuthError(error)) {
            stopRequested = true;
            if (!tokenDeleted) {
              tokenDeleted = true;
              await secrets.delete(_secretKey(cloudSyncTokenName));
            }
          }
        } else {
          firstError ??= error;
          stopRequested = true;
        }
        return false;
      }
    }

    try {
      await Future.wait(<Future<void>>[
        _runBoundedPool(
          otherUploads,
          concurrency: cloudSyncBucketUploadConcurrency,
          shouldStop: () => stopRequested || _sessionEpoch != expectedEpoch,
          task: (name) async {
            if (name == 'recommend_folder' && recommendFolderDone != null) {
              var ok = false;
              try {
                ok = await runBucket(name);
              } finally {
                if (!recommendFolderDone.isCompleted) {
                  recommendFolderDone.complete(ok);
                }
              }
              return;
            }
            if (name == 'recommend' && recommendFolderDone != null) {
              final folderOk = await recommendFolderDone.future;
              if (!folderOk ||
                  stopRequested ||
                  _sessionEpoch != expectedEpoch) {
                return;
              }
            }
            await runBucket(name);
          },
        ),
        _runBoundedPool(
          historyUploads,
          concurrency: cloudSyncHistoryUploadConcurrency,
          shouldStop: () => stopRequested || _sessionEpoch != expectedEpoch,
          task: (name) async {
            await runBucket(name);
          },
        ),
      ]);
    } finally {
      if (recommendFolderDone != null && !recommendFolderDone.isCompleted) {
        recommendFolderDone.complete(false);
      }
    }

    if (_sessionEpoch != expectedEpoch) {
      return;
    }
    if (firstError != null) {
      throw firstError!;
    }
  }

  Future<void> _putBucketWithConflictRetry({
    required String name,
    required CloudSyncClient client,
    required SealedCloudSyncDocument initialSealed,
    required int initialRev,
    required int expectedEpoch,
    required FutureOr<({int rev, SealedCloudSyncDocument prepared})?> Function(
      CloudSyncConflict conflict,
      SealedCloudSyncDocument currentPrepared,
    )
    onConflict,
  }) async {
    var prepared = initialSealed;
    var rev = initialRev;
    var retries = 0;
    while (true) {
      if (_sessionEpoch != expectedEpoch) {
        return;
      }
      try {
        final saved = await client.putBucket(
          name: name,
          ciphertext: prepared.ciphertext!,
          ifMatch: rev,
          ciphertextSha256: prepared.ciphertextSha256,
          wireBodyBytes: prepared.wireBodyBytes,
        );
        if (_sessionEpoch != expectedEpoch) {
          return;
        }
        _revs[name] = saved.rev;
        _syncedAt[name] = saved.updatedAt > 0
            ? saved.updatedAt
            : _clock.now().millisecondsSinceEpoch;
        _digests[name] = prepared.digest;
        _errors.remove(name);
        return;
      } on CloudSyncConflict catch (conflict) {
        if (_sessionEpoch != expectedEpoch) {
          return;
        }
        if (retries >= cloudSyncConflictRetries) {
          _errors[name] = '连续冲突已停止，本地修改还在';
          throw const CloudSyncConflictExhausted('连续冲突已停止，本地修改还在');
        }
        retries++;
        final next = await onConflict(conflict, prepared);
        if (next == null || _sessionEpoch != expectedEpoch) {
          return;
        }
        rev = next.rev;
        prepared = next.prepared;
      }
    }
  }

  Future<void> _uploadPreparedBucket(
    String name, {
    required Map<String, Object?> initialDocument,
    required SealedCloudSyncDocument initialSealed,
    required CloudSyncClient client,
    required int expectedEpoch,
    String? expectedScope,
  }) async {
    var currentDocument = initialDocument;
    await _putBucketWithConflictRetry(
      name: name,
      client: client,
      initialSealed: initialSealed,
      initialRev: _revs[name] ?? 0,
      expectedEpoch: expectedEpoch,
      onConflict: (conflict, _) async {
        final remote = await _openDocument(
          name,
          conflict.remote.ciphertext,
          expectedEpoch: expectedEpoch,
        );
        if (_sessionEpoch != expectedEpoch) {
          return null;
        }
        final merged = mergeCloudSyncBucket(name, currentDocument, remote);
        currentDocument = merged.document;
        final rev = conflict.remote.rev;
        final applied = await _applyDocumentsSerialized(
          <String, Map<String, Object?>>{name: currentDocument},
          expectedEpoch: expectedEpoch,
          expectedScope: expectedScope,
        );
        if (applied == null || _sessionEpoch != expectedEpoch) {
          return null;
        }
        if (!(applied.hasUnmatchedWholeFolder &&
            (name == 'recommend' || name == 'recommend_folder'))) {
          _revs[name] = rev;
        }
        if (merged.viewLogCleanChanged) {
          viewLogCleanNotice = cloudSyncViewLogCleanNotice;
        }
        await _ensureWrappedKeyForUpload(
          client: client,
          expectedEpoch: expectedEpoch,
        );
        if (_sessionEpoch != expectedEpoch) {
          return null;
        }
        final nextPrepared = await _cryptoWorker.sealDocument(
          bucket: name,
          document: currentDocument,
          dataKey: _dataKey!,
          wrappedKey: _wrappedKey,
        );
        if (_sessionEpoch != expectedEpoch) {
          return null;
        }
        return (rev: rev, prepared: nextPrepared);
      },
    );
  }

  Future<
    ({
      bool pulledAny,
      Set<String> failedBuckets,
      Set<String> deferredBuckets,
      Object? firstError,
    })
  >
  _pullBucketsIfNewer({
    required List<String> bucketNames,
    required Map<String, Map<String, Object?>> documents,
    required Map<String, String> exportErrors,
    required CloudSyncClient client,
    required CloudSyncLocalSnapshot snapshot,
    required int expectedEpoch,
    String? expectedScope,
  }) async {
    final expanded = _expandCoupledRecommendBuckets(bucketNames);
    final fetchBuckets = <String>[
      for (final name in expanded)
        if (!exportErrors.containsKey(name)) name,
    ];
    if (fetchBuckets.isEmpty || _sessionEpoch != expectedEpoch) {
      return (
        pulledAny: false,
        failedBuckets: const <String>{},
        deferredBuckets: const <String>{},
        firstError: null,
      );
    }
    final fetched = <String, CloudSyncRemoteBucket>{};
    final failedBuckets = <String>{};
    Object? firstError;
    var stop = false;
    await _runBoundedPool(
      fetchBuckets,
      concurrency: cloudSyncBucketDownloadConcurrency,
      shouldStop: () => stop || _sessionEpoch != expectedEpoch,
      task: (name) async {
        try {
          final remote = await client.getBucket(name);
          if (_sessionEpoch != expectedEpoch) {
            return;
          }
          if (remote != null) {
            fetched[name] = remote;
          }
        } catch (error) {
          if (_sessionEpoch != expectedEpoch) {
            return;
          }
          _errors[name] = _describeError(error);
          failedBuckets.add(name);
          firstError ??= error;
          if (_isAuthError(error)) {
            stop = true;
          }
        }
      },
    );
    if (_sessionEpoch != expectedEpoch) {
      return (
        pulledAny: false,
        failedBuckets: failedBuckets,
        deferredBuckets: const <String>{},
        firstError: null,
      );
    }
    if (firstError != null && _isAuthError(firstError!)) {
      throw firstError!;
    }
    final openBucketSet = <String>{};
    for (final name in fetchBuckets) {
      if (failedBuckets.contains(name)) {
        continue;
      }
      final remoteBucket = fetched[name];
      if (remoteBucket == null) {
        continue;
      }
      final localRev = _revs[name] ?? 0;
      // A saved revision alone is not proof the local preferences survived.
      // Treat both a missing key and a bare empty string without an explicit
      // clear marker as recoverable, while respecting explicit clears.
      final localDoc = documents[name];
      final hasExplicitRecommendClear =
          localDoc != null &&
          localDoc['cleared'] == true &&
          localDoc['clearedAt'] is int &&
          (localDoc['clearedAt'] as int) > 0;
      final rawRecommend = snapshot.properties[cloudSyncRecommendKey];
      final localRecommendMissingOrBareEmpty =
          rawRecommend == null || rawRecommend.trim().isEmpty;
      final recoverMissing =
          name == 'recommend' &&
          remoteBucket.rev == localRev &&
          localRecommendMissingOrBareEmpty &&
          !hasExplicitRecommendClear &&
          cloudSyncBucketIsEmpty(name, localDoc);
      if (remoteBucket.rev > localRev || recoverMissing) {
        openBucketSet.add(name);
      }
    }
    if ((openBucketSet.contains('recommend') ||
            openBucketSet.contains('recommend_folder')) &&
        !failedBuckets.contains('recommend') &&
        !failedBuckets.contains('recommend_folder')) {
      if (fetched.containsKey('recommend')) {
        openBucketSet.add('recommend');
      }
      if (fetched.containsKey('recommend_folder')) {
        openBucketSet.add('recommend_folder');
      }
    }
    final openInputs = <CloudSyncOpenDocumentInput>[
      for (final name in fetchBuckets)
        if (openBucketSet.contains(name))
          CloudSyncOpenDocumentInput(
            bucket: name,
            ciphertext: fetched[name]!.ciphertext,
          ),
    ];
    if (openInputs.isEmpty) {
      return (
        pulledAny: false,
        failedBuckets: failedBuckets,
        deferredBuckets: const <String>{},
        firstError: firstError,
      );
    }
    final openedMap = await _cryptoWorker.openDocuments(
      documents: openInputs,
      dataKey: _dataKey!,
    );
    if (_sessionEpoch != expectedEpoch) {
      return (
        pulledAny: false,
        failedBuckets: failedBuckets,
        deferredBuckets: const <String>{},
        firstError: null,
      );
    }
    final applied = await _mergeAndApplyOpenedBuckets(
      openInputs: openInputs,
      openedMap: openedMap,
      fetched: fetched,
      localDocuments: documents,
      snapshot: snapshot,
      updateLocalDocuments: true,
      expectedEpoch: expectedEpoch,
      expectedScope: expectedScope,
    );
    final deferredBuckets = applied.hasUnmatchedWholeFolder
        ? const <String>{'recommend', 'recommend_folder'}
        : const <String>{};
    return (
      pulledAny: applied.merged.isNotEmpty,
      failedBuckets: failedBuckets,
      deferredBuckets: deferredBuckets,
      firstError: firstError,
    );
  }

  Future<bool> _pullIdleRemoteBuckets({
    required List<String> bucketNames,
    required CloudSyncClient client,
    required int expectedEpoch,
    String? expectedScope,
  }) async {
    final fetchNames = _expandCoupledRecommendBuckets(bucketNames);
    final fetched = await _fetchRemoteBuckets(client, bucketNames: fetchNames);
    if (_sessionEpoch != expectedEpoch) {
      return false;
    }
    final changedNames = <String>[];
    for (final name in fetchNames) {
      final remoteBucket = fetched[name];
      if (remoteBucket == null) {
        continue;
      }
      if (remoteBucket.rev > (_revs[name] ?? 0)) {
        changedNames.add(name);
      }
    }
    if (changedNames.isEmpty) {
      return false;
    }
    if (changedNames.contains('recommend') &&
        !changedNames.contains('recommend_folder') &&
        fetched.containsKey('recommend_folder')) {
      changedNames.add('recommend_folder');
    } else if (changedNames.contains('recommend_folder') &&
        !changedNames.contains('recommend') &&
        fetched.containsKey('recommend')) {
      changedNames.add('recommend');
    }
    final changedSet = changedNames.toSet();
    final snapshot = await local.read(buckets: changedSet);
    if (_sessionEpoch != expectedEpoch) {
      return false;
    }
    final exported = exportCloudSyncBuckets(
      properties: snapshot.properties,
      history: snapshot.history,
      stamps: _stamps,
      nowMs: _clock.now().millisecondsSinceEpoch,
      bucketNames: changedSet,
    );
    if (_sessionEpoch != expectedEpoch) {
      return false;
    }
    _stamps = exported.stamps;
    final openInputs = <CloudSyncOpenDocumentInput>[
      for (final name in changedNames)
        if (!exported.bucketErrors.containsKey(name))
          CloudSyncOpenDocumentInput(
            bucket: name,
            ciphertext: fetched[name]!.ciphertext,
          ),
    ];
    if (openInputs.isEmpty) {
      return false;
    }
    final openedMap = await _cryptoWorker.openDocuments(
      documents: openInputs,
      dataKey: _dataKey!,
    );
    if (_sessionEpoch != expectedEpoch) {
      return false;
    }
    final applied = await _mergeAndApplyOpenedBuckets(
      openInputs: openInputs,
      openedMap: openedMap,
      fetched: fetched,
      localDocuments: exported.buckets,
      snapshot: snapshot,
      collectNonEmptyLocalBuckets: true,
      expectedEpoch: expectedEpoch,
      expectedScope: expectedScope,
    );
    if (_sessionEpoch != expectedEpoch) {
      return false;
    }
    final pulledMerged = applied.merged;
    final pushBackCandidates = applied.nonEmptyLocalBuckets;
    if (pushBackCandidates.isNotEmpty) {
      await _pushBucketsBatch(
        snapshot: snapshot,
        bucketNames: pushBackCandidates,
        documents: pulledMerged,
        exportErrors: const <String, String>{},
        client: client,
        checkScheduler: false,
        clearDigestsBeforeSeal: false,
        isolateNonAuthErrors: true,
        reportScheduler: false,
        expectedEpoch: expectedEpoch,
        expectedScope: expectedScope,
      );
    }
    return pulledMerged.isNotEmpty;
  }

  Future<void> _pullAll({
    required bool uploadMerged,
    required int expectedEpoch,
    String? expectedScope,
    CloudSyncClient? client,
    Map<String, CloudSyncRemoteBucket>? prefetchedRemoteBuckets,
  }) async {
    Future<void> run(CloudSyncClient activeClient) async {
      if (_sessionEpoch != expectedEpoch) {
        return;
      }
      final snapshot = await local.read();
      if (_sessionEpoch != expectedEpoch) {
        return;
      }
      final exported = exportCloudSyncBuckets(
        properties: snapshot.properties,
        history: snapshot.history,
        stamps: _stamps,
        nowMs: _clock.now().millisecondsSinceEpoch,
      );
      if (_sessionEpoch != expectedEpoch) {
        return;
      }
      _stamps = exported.stamps;
      try {
        final fetchBuckets = <String>[];
        for (final name in cloudSyncBucketNames) {
          final exportError = exported.bucketErrors[name];
          if (exportError != null) {
            _errors[name] = exportError;
            continue;
          }
          fetchBuckets.add(name);
        }

        final fetched = <String, CloudSyncRemoteBucket>{};
        if (prefetchedRemoteBuckets != null) {
          for (final name in fetchBuckets) {
            final remoteBucket = prefetchedRemoteBuckets[name];
            if (remoteBucket != null) {
              fetched[name] = remoteBucket;
            }
          }
        } else {
          fetched.addAll(
            await _fetchRemoteBuckets(activeClient, bucketNames: fetchBuckets),
          );
        }
        if (_sessionEpoch != expectedEpoch) {
          return;
        }

        final openInputs = <CloudSyncOpenDocumentInput>[
          for (final name in fetchBuckets)
            if (fetched.containsKey(name))
              CloudSyncOpenDocumentInput(
                bucket: name,
                ciphertext: fetched[name]!.ciphertext,
              ),
        ];
        final openedMap = await _cryptoWorker.openDocuments(
          documents: openInputs,
          dataKey: _dataKey!,
        );
        if (_sessionEpoch != expectedEpoch) {
          return;
        }
        final applied = await _mergeAndApplyOpenedBuckets(
          openInputs: openInputs,
          openedMap: openedMap,
          fetched: fetched,
          localDocuments: exported.buckets,
          snapshot: snapshot,
          clearErrorsOnlyWhenLocalEmpty: true,
          collectNonEmptyLocalBuckets: true,
          expectedEpoch: expectedEpoch,
          expectedScope: expectedScope,
        );
        if (_sessionEpoch != expectedEpoch) {
          return;
        }
        final merged = applied.merged;
        final uploadCandidates = applied.nonEmptyLocalBuckets;
        if (uploadMerged && uploadCandidates.isNotEmpty) {
          await _pushBucketsBatch(
            snapshot: snapshot,
            bucketNames: uploadCandidates,
            documents: merged,
            exportErrors: const <String, String>{},
            client: activeClient,
            checkScheduler: true,
            clearDigestsBeforeSeal: false,
            isolateNonAuthErrors: false,
            reportScheduler: false,
            expectedEpoch: expectedEpoch,
            expectedScope: expectedScope,
          );
        }
      } finally {
        await _persistMeta(
          expectedEpoch: expectedEpoch,
          expectedScope: expectedScope,
        );
      }
    }

    if (client != null) {
      await run(client);
    } else {
      await _withClient(run);
    }
  }

  Future<void> _commitActiveKey({
    required Uint8List dataKey,
    required Uint8List wrappedKey,
    required int expectedEpoch,
    String? recoveryCode,
    bool needsRecoveryConfirm = false,
  }) async {
    if (_sessionEpoch != expectedEpoch) {
      return;
    }
    await secrets.write(
      _secretKey(cloudSyncDataKeyName),
      base64Encode(dataKey),
    );
    if (_sessionEpoch != expectedEpoch) {
      return;
    }
    if (wrappedKey.isNotEmpty) {
      await secrets.write(
        _secretKey(cloudSyncWrappedKeyName),
        base64Encode(wrappedKey),
      );
      if (_sessionEpoch != expectedEpoch) {
        return;
      }
    } else {
      await secrets.delete(_secretKey(cloudSyncWrappedKeyName));
      if (_sessionEpoch != expectedEpoch) {
        return;
      }
    }
    _dataKey = dataKey;
    _wrappedKey = wrappedKey;
    _clearPendingKey();
    this.recoveryCode = recoveryCode;
    this.needsRecoveryConfirm = needsRecoveryConfirm;
    enabled = true;
  }

  void _clearPendingKey() {
    _pendingDataKey = null;
    _pendingWrappedKey = Uint8List(0);
    _pendingRecoveryCode = null;
  }

  Future<Map<String, CloudSyncRemoteBucket>> _fetchRemoteBuckets(
    CloudSyncClient client, {
    List<String> bucketNames = cloudSyncBucketNames,
    bool requirePositiveRev = false,
  }) async {
    final fetched = <String, CloudSyncRemoteBucket>{};
    Object? firstError;
    var stop = false;
    await _runBoundedPool(
      bucketNames,
      concurrency: cloudSyncBucketDownloadConcurrency,
      shouldStop: () => stop,
      task: (name) async {
        try {
          final remote = await client.getBucket(name);
          if (remote != null && (!requirePositiveRev || remote.rev > 0)) {
            fetched[name] = remote;
          }
        } catch (error) {
          firstError ??= error;
          stop = true;
        }
      },
    );
    if (firstError != null) {
      throw firstError!;
    }
    return fetched;
  }

  Future<Map<String, CloudSyncRemoteBucket>> _probeCloudBuckets(
    CloudSyncClient client,
  ) {
    return _fetchRemoteBuckets(client, requirePositiveRev: true);
  }

  Future<Uint8List> _peekFirstWrappedKey(
    FutureOr<CloudSyncRemoteBucket?> Function(String name) loadBucket,
  ) async {
    for (final name in cloudSyncBucketNames) {
      final remote = await loadBucket(name);
      if (remote == null) {
        continue;
      }
      try {
        final raw = await _cryptoWorker.peekWrappedKey(remote.ciphertext);
        if (raw.isNotEmpty) {
          return raw;
        }
      } on CloudSyncCryptoException {
        continue;
      }
    }
    return Uint8List(0);
  }

  Future<Uint8List> _peekWrappedKeyFromBuckets(
    Map<String, CloudSyncRemoteBucket> remoteBuckets,
  ) {
    return _peekFirstWrappedKey((name) => remoteBuckets[name]);
  }

  Future<Uint8List> _wrappedKeyFromCloud({CloudSyncClient? client}) async {
    Future<Uint8List> run(CloudSyncClient activeClient) {
      return _peekFirstWrappedKey(activeClient.getBucket);
    }

    if (client != null) {
      return run(client);
    }
    return _withClient(run);
  }

  Future<void> _ensureWrappedKeyForUpload({
    required CloudSyncClient client,
    required int expectedEpoch,
    Map<String, CloudSyncRemoteBucket>? prefetchedRemoteBuckets,
  }) async {
    if (_sessionEpoch != expectedEpoch || _wrappedKey.isNotEmpty) {
      return;
    }
    final cloudWrapped = prefetchedRemoteBuckets != null
        ? await _peekWrappedKeyFromBuckets(prefetchedRemoteBuckets)
        : await _wrappedKeyFromCloud(client: client);
    if (_sessionEpoch != expectedEpoch) {
      return;
    }
    if (cloudWrapped.isNotEmpty) {
      _wrappedKey = cloudWrapped;
      await secrets.write(
        _secretKey(cloudSyncWrappedKeyName),
        base64Encode(cloudWrapped),
      );
      return;
    }
    throw const CloudSyncCryptoException(_missingLocalWrappedKeyUploadMessage);
  }

  void _adoptWrappedKey(Uint8List wrappedKey, {int? expectedEpoch}) {
    if (expectedEpoch != null && _sessionEpoch != expectedEpoch) {
      return;
    }
    if (_wrappedKey.isEmpty && wrappedKey.isNotEmpty) {
      _wrappedKey = wrappedKey;
      unawaited(
        secrets.write(
          _secretKey(cloudSyncWrappedKeyName),
          base64Encode(wrappedKey),
        ),
      );
    }
  }

  Future<
    ({
      Map<String, Map<String, Object?>> merged,
      List<String> nonEmptyLocalBuckets,
      bool hasUnmatchedWholeFolder,
    })
  >
  _mergeAndApplyOpenedBuckets({
    required List<CloudSyncOpenDocumentInput> openInputs,
    required Map<String, OpenedCloudSyncDocument> openedMap,
    required Map<String, CloudSyncRemoteBucket> fetched,
    required Map<String, Map<String, Object?>> localDocuments,
    required CloudSyncLocalSnapshot snapshot,
    required int expectedEpoch,
    String? expectedScope,
    bool updateLocalDocuments = false,
    bool clearErrorsOnlyWhenLocalEmpty = false,
    bool collectNonEmptyLocalBuckets = false,
  }) async {
    if (_sessionEpoch != expectedEpoch) {
      return (
        merged: const <String, Map<String, Object?>>{},
        nonEmptyLocalBuckets: const <String>[],
        hasUnmatchedWholeFolder: false,
      );
    }
    final merged = <String, Map<String, Object?>>{};
    final mergeResults = <String, CloudSyncMergeResult>{};
    var notice = false;
    for (final input in openInputs) {
      final name = input.bucket;
      final opened = openedMap[name]!;
      _adoptWrappedKey(opened.wrappedKey, expectedEpoch: expectedEpoch);
      final localDoc = localDocuments[name];
      final result = mergeCloudSyncBucket(name, localDoc, opened.document);
      mergeResults[name] = result;
      merged[name] = result.document;
      notice = notice || result.viewLogCleanChanged;
    }
    CloudSyncMaterialized? appliedMaterialized;
    if (merged.isNotEmpty) {
      appliedMaterialized = await _applyDocumentsSerialized(
        merged,
        snapshot: snapshot,
        expectedEpoch: expectedEpoch,
        expectedScope: expectedScope,
      );
    }
    if (_sessionEpoch != expectedEpoch ||
        (merged.isNotEmpty && appliedMaterialized == null)) {
      return (
        merged: const <String, Map<String, Object?>>{},
        nonEmptyLocalBuckets: const <String>[],
        hasUnmatchedWholeFolder: false,
      );
    }
    final hasUnmatchedWholeFolder =
        appliedMaterialized?.hasUnmatchedWholeFolder ?? false;
    final nonEmptyLocalBuckets = <String>[];
    for (final input in openInputs) {
      final name = input.bucket;
      if (hasUnmatchedWholeFolder &&
          (name == 'recommend' || name == 'recommend_folder')) {
        continue;
      }
      final opened = openedMap[name]!;
      final remoteBucket = fetched[name]!;
      final localDoc = localDocuments[name];
      final result = mergeResults[name]!;
      if (updateLocalDocuments) {
        localDocuments[name] = result.document;
      }
      _revs[name] = remoteBucket.rev;
      _digests[name] = opened.digest;
      if (remoteBucket.updatedAt > 0) {
        _syncedAt[name] = remoteBucket.updatedAt;
      }
      if (clearErrorsOnlyWhenLocalEmpty) {
        if (cloudSyncBucketIsEmpty(name, localDoc)) {
          _errors.remove(name);
        } else if (collectNonEmptyLocalBuckets) {
          nonEmptyLocalBuckets.add(name);
        }
      } else {
        _errors.remove(name);
        if (collectNonEmptyLocalBuckets &&
            !cloudSyncBucketIsEmpty(name, localDoc)) {
          nonEmptyLocalBuckets.add(name);
        }
      }
    }
    if (notice) {
      viewLogCleanNotice = cloudSyncViewLogCleanNotice;
    }
    if (hasUnmatchedWholeFolder) {
      _lastAutoPullAt = null;
      if (automatic && enabled && !needsRecoveryConfirm && loggedIn) {
        _ensureTimer();
      }
    }
    return (
      merged: merged,
      nonEmptyLocalBuckets: nonEmptyLocalBuckets,
      hasUnmatchedWholeFolder: hasUnmatchedWholeFolder,
    );
  }

  Future<Map<String, Object?>> _openDocument(
    String name,
    Uint8List ciphertext, {
    int? expectedEpoch,
  }) async {
    final opened = await _cryptoWorker.openDocument(
      bucket: name,
      ciphertext: ciphertext,
      dataKey: _dataKey!,
    );
    _adoptWrappedKey(opened.wrappedKey, expectedEpoch: expectedEpoch);
    return opened.document;
  }

  Future<CloudSyncMaterialized?> _applyDocumentsSerialized(
    Map<String, Map<String, Object?>> documents, {
    required int expectedEpoch,
    String? expectedScope,
    CloudSyncLocalSnapshot? snapshot,
  }) {
    final previous = _applyLock;
    final completer = Completer<void>();
    _applyLock = completer.future;
    return previous.catchError((_) {}).then((_) async {
      try {
        return await _applyDocuments(
          documents,
          snapshot: snapshot,
          expectedEpoch: expectedEpoch,
          expectedScope: expectedScope,
        );
      } finally {
        completer.complete();
      }
    });
  }

  Future<CloudSyncMaterialized?> _applyDocuments(
    Map<String, Map<String, Object?>> documents, {
    required int expectedEpoch,
    String? expectedScope,
    CloudSyncLocalSnapshot? snapshot,
  }) async {
    if (_sessionEpoch != expectedEpoch) {
      return null;
    }
    final current = snapshot ?? await local.read();
    if (_sessionEpoch != expectedEpoch) {
      return null;
    }
    final materialized = materializeCloudSyncBuckets(
      currentProperties: current.properties,
      buckets: documents,
      viewLogCleanNotice: viewLogCleanNotice,
    );
    if (materialized.properties.isNotEmpty) {
      // A slow pull must not clear votes written after its original snapshot.
      if (materialized.properties[cloudSyncRecommendKey] == '') {
        final latest = await local.read(buckets: const {'recommend'});
        for (final key in const [
          cloudSyncRecommendKey,
          cloudSyncRecommendTombstonesKey,
        ]) {
          if (latest.properties[key] != current.properties[key]) {
            throw const CloudSyncBucketException('同步期间阅读偏好已变化，请重新同步');
          }
        }
      }
      if (_sessionEpoch != expectedEpoch) {
        return null;
      }
      await local.writeProperties(
        materialized.properties,
        expectedAccountScope: expectedScope,
      );
    }
    final history = materialized.history;
    if (history != null && history.isNotEmpty) {
      if (_sessionEpoch != expectedEpoch) {
        return null;
      }
      await local.writeHistory(history, expectedAccountScope: expectedScope);
    }
    return materialized;
  }

  Future<T> _withClient<T>(
    Future<T> Function(CloudSyncClient client) action,
  ) async {
    final capturedScope =
        _normalizeScope(accountScopeProvider?.call()) ?? _activeScope;
    final createdHttpClient = _httpClient == null
        ? _httpClientFactory?.call()
        : null;
    final client = CloudSyncClient(
      baseUrl: serverUrl,
      httpClient: _httpClient ?? createdHttpClient,
      tokenReader: () =>
          secrets.read(_secretKey(cloudSyncTokenName, scope: capturedScope)),
      cryptoRunner: _cryptoWorker.runner,
    );
    try {
      return await action(client);
    } finally {
      client.close();
      createdHttpClient?.close();
    }
  }

  String? _normalizeScope(String? scope) {
    final trimmed = scope?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return null;
    }
    return trimmed;
  }

  String? _resolveScopeForLogin(CloudSyncLogin login) {
    if (!login.loggedIn) {
      return null;
    }
    return _normalizeScope(login.accountScope) ??
        _normalizeScope(accountScopeProvider?.call());
  }

  String _secretKey(String name, {String? scope}) {
    return cloudSyncScopedSecretSuffix(
      name,
      accountScope: scope ?? _activeScope,
    );
  }

  void _resetInMemoryState({required String? nextScope}) {
    _timer?.cancel();
    _timer = null;
    scheduler.reset();
    _activeScope = nextScope;
    _dataKey = null;
    _wrappedKey = Uint8List(0);
    _clearPendingKey();
    _revs.clear();
    _syncedAt.clear();
    _errors.clear();
    _digests.clear();
    _clearedAt.clear();
    _lastAutoPullAt = null;
    _stamps = const CloudSyncStampBook();
    serverUrl = '';
    enabled = false;
    needsRecoveryConfirm = false;
    recoveryCode = null;
    pairCode = null;
    viewLogCleanNotice = null;
    busy = false;
    _flushing = false;
    message = null;
    error = null;
  }

  Future<void> _migrateLegacySecretsIfNeeded(String scope) async {
    final scopedDataKey = await secrets.read(
      _secretKey(cloudSyncDataKeyName, scope: scope),
    );
    final scopedWrappedKey = await secrets.read(
      _secretKey(cloudSyncWrappedKeyName, scope: scope),
    );
    final scopedToken = await secrets.read(
      _secretKey(cloudSyncTokenName, scope: scope),
    );
    if ((scopedDataKey != null && scopedDataKey.isNotEmpty) ||
        (scopedWrappedKey != null && scopedWrappedKey.isNotEmpty) ||
        (scopedToken != null && scopedToken.isNotEmpty)) {
      return;
    }
    final legacyDataKey = await secrets.read(cloudSyncDataKeyName);
    final legacyWrappedKey = await secrets.read(cloudSyncWrappedKeyName);
    final legacyToken = await secrets.read(cloudSyncTokenName);
    final hasAnyLegacy =
        (legacyDataKey != null && legacyDataKey.isNotEmpty) ||
        (legacyWrappedKey != null && legacyWrappedKey.isNotEmpty) ||
        (legacyToken != null && legacyToken.isNotEmpty);
    if (!hasAnyLegacy) {
      return;
    }
    if (legacyDataKey != null && legacyDataKey.isNotEmpty) {
      await secrets.write(
        _secretKey(cloudSyncDataKeyName, scope: scope),
        legacyDataKey,
      );
      await secrets.delete(cloudSyncDataKeyName);
    }
    if (legacyWrappedKey != null && legacyWrappedKey.isNotEmpty) {
      await secrets.write(
        _secretKey(cloudSyncWrappedKeyName, scope: scope),
        legacyWrappedKey,
      );
      await secrets.delete(cloudSyncWrappedKeyName);
    }
    if (legacyToken != null && legacyToken.isNotEmpty) {
      await secrets.write(
        _secretKey(cloudSyncTokenName, scope: scope),
        legacyToken,
      );
      await secrets.delete(cloudSyncTokenName);
    }
  }

  Future<void> _readSecrets({String? scope}) async {
    final effectiveScope = _normalizeScope(scope ?? _activeScope);
    if (effectiveScope != null) {
      await _migrateLegacySecretsIfNeeded(effectiveScope);
    }
    final key = await secrets.read(
      _secretKey(cloudSyncDataKeyName, scope: effectiveScope),
    );
    final wrapped = await secrets.read(
      _secretKey(cloudSyncWrappedKeyName, scope: effectiveScope),
    );
    if (key != null && key.isNotEmpty) {
      _dataKey = Uint8List.fromList(base64Decode(key));
    } else {
      _dataKey = null;
    }
    if (wrapped != null && wrapped.isNotEmpty) {
      _wrappedKey = Uint8List.fromList(base64Decode(wrapped));
    } else {
      _wrappedKey = Uint8List(0);
    }
  }

  void _readMeta(String? raw) {
    final meta = decodeCloudSyncMeta(raw);
    serverUrl = _string(meta['serverUrl']);
    enabled = meta['enabled'] == true;
    needsRecoveryConfirm = meta['recoveryConfirmed'] == false && enabled;
    if (meta['recoveryConfirmed'] == true) {
      needsRecoveryConfirm = false;
    }
    viewLogCleanNotice = _string(meta['viewLogCleanNotice']).isEmpty
        ? null
        : _string(meta['viewLogCleanNotice']);
    _stamps = CloudSyncStampBook.fromMeta(meta);
    _revs
      ..clear()
      ..addAll(_intMap(meta['revs']));
    _syncedAt
      ..clear()
      ..addAll(_intMap(meta['syncedAt']));
    _errors
      ..clear()
      ..addAll(_stringMap(meta['errors']));
    _digests
      ..clear()
      ..addAll(_stringMap(meta['digests']));
  }

  Future<void> _persistMeta({
    required int expectedEpoch,
    String? expectedScope,
  }) async {
    if (_sessionEpoch != expectedEpoch) {
      return;
    }
    final meta = <String, Object?>{
      'v': 1,
      'serverUrl': serverUrl,
      'enabled': enabled,
      'recoveryConfirmed': enabled && !needsRecoveryConfirm,
      'viewLogCleanNotice': viewLogCleanNotice ?? '',
      'revs': _revs,
      'syncedAt': _syncedAt,
      'errors': _errors,
      'digests': _digests,
      ..._stamps.toMetaFields(),
    };
    await local.writeProperties(<String, String>{
      cloudSyncDeviceMetaKey: jsonEncode(meta),
    }, expectedAccountScope: expectedScope);
  }

  void _armWrites() {
    final now = _clock.now();
    for (final name in cloudSyncBucketNames) {
      scheduler.noteWrite(name, at: now);
    }
  }

  void _ensureTimer() {
    if (!automatic || _timer != null) {
      return;
    }
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(flushAutomatic());
    });
  }

  void _publishBuckets() {
    buckets = <CloudSyncBucketStatus>[
      for (final name in cloudSyncBucketNames)
        CloudSyncBucketStatus(
          name: name,
          label: cloudSyncBucketLabels[name] ?? name,
          state: _errors.containsKey(name) ? 'error' : 'idle',
          detail: _errors[name] ?? (_syncedAt[name] == null ? '尚未同步' : '已同步'),
          syncedAtMs: _syncedAt[name],
        ),
    ];
  }
}

class CloudSyncConflictExhausted implements Exception {
  const CloudSyncConflictExhausted(this.message);

  final String message;

  @override
  String toString() => message;
}

Map<String, Object?> _emptyBucketDocument(String name) {
  switch (name) {
    case 'settings':
      return const <String, Object?>{'v': 1, 'keys': <String, Object?>{}};
    case 'themes':
      return const <String, Object?>{
        'v': 1,
        'light': '',
        'dark': '',
        'customs': '',
      };
    case 'recommend':
      return const <String, Object?>{
        'v': 1,
        'enabled': false,
        'styles': <String, Object?>{},
      };
    case 'recommend_folder':
      return const <String, Object?>{'v': 1, 'styles': <String, Object?>{}};
    case 'lists':
      return const <String, Object?>{'v': 1, 'lists': <Object?>[]};
    case 'shelf':
      return const <String, Object?>{'v': 1, 'items': <String, Object?>{}};
    case 'history':
      return const <String, Object?>{'v': 1, 'items': <Object?>[]};
    case 'discover':
      return const <String, Object?>{'v': 1};
    default:
      return const <String, Object?>{'v': 1};
  }
}

List<CloudSyncBucketStatus> _emptyBuckets() {
  return <CloudSyncBucketStatus>[
    for (final name in cloudSyncBucketNames)
      CloudSyncBucketStatus(
        name: name,
        label: cloudSyncBucketLabels[name] ?? name,
        state: 'idle',
        detail: '尚未同步',
      ),
  ];
}

String _string(Object? value) => value is String ? value : '';

Map<String, int> _intMap(Object? raw) {
  if (raw is! Map) {
    return <String, int>{};
  }
  final out = <String, int>{};
  for (final entry in raw.entries) {
    final value = entry.value;
    if (value is int) {
      out[entry.key.toString()] = value;
    }
  }
  return out;
}

Map<String, String> _stringMap(Object? raw) {
  if (raw is! Map) {
    return <String, String>{};
  }
  final out = <String, String>{};
  for (final entry in raw.entries) {
    final value = entry.value;
    if (value is String && value.isNotEmpty) {
      out[entry.key.toString()] = value;
    }
  }
  return out;
}

Future<void> _runBoundedPool<T>(
  List<T> items, {
  required int concurrency,
  required bool Function() shouldStop,
  required Future<void> Function(T item) task,
}) async {
  if (items.isEmpty) {
    return;
  }
  var nextIndex = 0;
  final workerCount = concurrency < items.length ? concurrency : items.length;

  Future<void> worker() async {
    while (true) {
      if (shouldStop()) {
        return;
      }
      final index = nextIndex;
      if (index >= items.length) {
        return;
      }
      nextIndex++;
      await task(items[index]);
    }
  }

  await Future.wait(<Future<void>>[
    for (var i = 0; i < workerCount; i++) worker(),
  ]);
}
