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

class CloudSyncController extends CloudSyncScreenModel {
  CloudSyncController({
    required this.secrets,
    required this.local,
    required CloudSyncClock clock,
    required CloudSyncConnectivity connectivity,
    required this.loginReader,
    http.Client? httpClient,
    http.Client Function()? httpClientFactory,
    CloudSyncCryptoWorker? cryptoWorker,
    this.automatic = false,
  }) : _clock = clock,
       _httpClient = httpClient,
       _httpClientFactory = httpClientFactory,
       _cryptoWorker = cryptoWorker ?? const CloudSyncCryptoWorker(),
       scheduler = CloudSyncScheduler(clock: clock, connectivity: connectivity);

  final CloudSyncSecretStore secrets;
  final CloudSyncLocalStore local;
  final Future<CloudSyncLogin> Function() loginReader;
  final CloudSyncScheduler scheduler;
  final bool automatic;
  final CloudSyncClock _clock;
  final http.Client? _httpClient;
  final http.Client Function()? _httpClientFactory;
  final CloudSyncCryptoWorker _cryptoWorker;

  Timer? _timer;
  bool _flushing = false;
  Future<void> _applyLock = Future<void>.value();
  Uint8List? _dataKey;
  Uint8List _wrappedKey = Uint8List(0);
  Uint8List? _pendingDataKey;
  Uint8List _pendingWrappedKey = Uint8List(0);
  final Map<String, int> _revs = <String, int>{};
  final Map<String, int> _syncedAt = <String, int>{};
  final Map<String, String> _errors = <String, String>{};
  final Map<String, String> _digests = <String, String>{};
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
  bool busy = false;

  @override
  String? recoveryCode;

  @override
  bool needsRecoveryConfirm = false;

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
    final login = await loginReader();
    loggedIn = login.loggedIn;
    nicename = login.nicename;
    if (busy || _flushing) {
      notifyListeners();
      return;
    }
    final snapshot = await local.read();
    _readMeta(snapshot.properties[cloudSyncDeviceMetaKey]);
    await _readSecrets();
    if (automatic && enabled && !needsRecoveryConfirm) {
      _armWrites();
      _ensureTimer();
    }
    ready = true;
    _publishBuckets();
    notifyListeners();
  }

  @override
  Future<void> setServerUrl(String url) async {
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
    await _persistMeta();
    notifyListeners();
  }

  @override
  Future<void> setEnabled(bool value) async {
    error = null;
    if (!value) {
      enabled = false;
      _timer?.cancel();
      _timer = null;
      await _persistMeta();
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
        final remoteBuckets = await _withClient((client) async {
          await _ensureSession(client: client);
          return _probeCloudBuckets(client);
        });
        if (remoteBuckets.isNotEmpty) {
          _pendingDataKey = randomKey;
          _pendingWrappedKey = wrapped;
          error = _cloudKeyMismatchRandomMessage;
          message = null;
          return;
        }
        await secrets.write(cloudSyncDataKeyName, base64Encode(randomKey));
        await secrets.write(cloudSyncWrappedKeyName, base64Encode(wrapped));
        _dataKey = randomKey;
        _wrappedKey = wrapped;
        _clearPendingKey();
        recoveryCode = code;
        needsRecoveryConfirm = true;
        enabled = true;
        await _persistMeta();
      } catch (error) {
        message = null;
        this.error = await _handleError(error);
      } finally {
        busy = false;
        _publishBuckets();
        notifyListeners();
      }
      return;
    }
    enabled = true;
    await _persistMeta();
    if (!needsRecoveryConfirm) {
      _armWrites();
      _ensureTimer();
    }
    notifyListeners();
  }

  @override
  Future<void> enableWithRecoveryCode(String recoveryCode) async {
    await _guard(() async {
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
      if (_dataKey == null) {
        var reusedRemote = false;
        await _withClient((client) async {
          await _ensureSession(client: client);
          final remoteBuckets = await _probeCloudBuckets(client);
          if (remoteBuckets.isEmpty) {
            return;
          }
          final wrapped = await _peekWrappedKeyFromBuckets(remoteBuckets);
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
          if (unwrapped == null) {
            final candidateKey = generateDataKey();
            final candidateWrapped = await _cryptoWorker.wrapDataKeyWithSecret(
              dataKey: candidateKey,
              secret: trimmed,
            );
            _pendingDataKey = candidateKey;
            _pendingWrappedKey = candidateWrapped;
            throw const CloudSyncCryptoException(
              _cloudKeyMismatchPassphraseMessage,
            );
          }
          await secrets.write(cloudSyncDataKeyName, base64Encode(unwrapped));
          await secrets.write(cloudSyncWrappedKeyName, base64Encode(wrapped));
          _dataKey = unwrapped;
          _wrappedKey = wrapped;
          _clearPendingKey();
          this.recoveryCode = null;
          needsRecoveryConfirm = false;
          enabled = true;
          await _pullAll(uploadMerged: true, client: client);
          reusedRemote = true;
        });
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
      await secrets.write(cloudSyncDataKeyName, base64Encode(key));
      await secrets.write(cloudSyncWrappedKeyName, base64Encode(wrapped));
      _dataKey = key;
      _wrappedKey = wrapped;
      _clearPendingKey();
      this.recoveryCode = null;
      needsRecoveryConfirm = false;
      enabled = true;
      await _persistMeta();
      _armWrites();
      _ensureTimer();
      message = isFormattedRecoveryCode(trimmed)
          ? '已使用恢复码开启云同步'
          : '已使用自定义口令开启云同步';
    });
  }

  @override
  Future<void> confirmRecoverySaved() async {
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
    await _persistMeta();
    _armWrites();
    _ensureTimer();
    notifyListeners();
  }

  @override
  Future<void> restoreWithRecoveryCode(String code) async {
    await _guard(() async {
      await _withClient((client) async {
        await _ensureSession(client: client);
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
        if (key == null) {
          final cloudWrapped = await _wrappedKeyFromCloud(client: client);
          if (cloudWrapped.isNotEmpty) {
            wrapped = cloudWrapped;
          }
          if (wrapped.isEmpty) {
            throw const CloudSyncCryptoException('云端还没有可恢复的数据密钥');
          }
          key = await _cryptoWorker.unwrapDataKeyWithSecret(
            wrapped: wrapped,
            secret: trimmed,
          );
        }
        await secrets.write(cloudSyncDataKeyName, base64Encode(key));
        await secrets.write(cloudSyncWrappedKeyName, base64Encode(wrapped));
        _dataKey = key;
        _wrappedKey = wrapped;
        _clearPendingKey();
        needsRecoveryConfirm = false;
        recoveryCode = null;
        enabled = true;
        await _pullAll(uploadMerged: true, client: client);
      });
      message = isFormattedRecoveryCode(code.trim())
          ? '已用恢复码解开云端数据'
          : '已用自定义口令解开云端数据';
    });
  }

  @override
  Future<void> overwriteCloudWithCurrentKey() async {
    await _guard(() async {
      if (!loggedIn) {
        throw const CloudSyncProtocolException('请先登录 wnacg 官网');
      }
      validateCloudSyncBaseUrl(serverUrl);
      await _readSecrets();
      if (_dataKey == null && _pendingDataKey != null) {
        final key = _pendingDataKey!;
        final wrapped = _pendingWrappedKey;
        await secrets.write(cloudSyncDataKeyName, base64Encode(key));
        if (wrapped.isNotEmpty) {
          await secrets.write(cloudSyncWrappedKeyName, base64Encode(wrapped));
        }
        _dataKey = key;
        _wrappedKey = wrapped;
        _clearPendingKey();
        recoveryCode = null;
        needsRecoveryConfirm = false;
        enabled = true;
      }
      await _requireReadyConfig();
      await _withClient((client) async {
        await _ensureSession(client: client);
        final remoteBuckets = await _probeCloudBuckets(client);
        final snapshot = await local.read();
        final exported = exportCloudSyncBuckets(
          properties: snapshot.properties,
          history: snapshot.history,
          stamps: _stamps,
          nowMs: _clock.now().millisecondsSinceEpoch,
        );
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
        final sealedMap = await _cryptoWorker.sealDocuments(
          documents: toSeal,
          dataKey: _dataKey!,
          wrappedKey: _wrappedKey,
        );
        try {
          for (final input in toSeal) {
            final name = input.bucket;
            final prepared = sealedMap[name]!;
            var rev = remoteBuckets[name]?.rev ?? 0;
            var retries = 0;
            while (true) {
              try {
                final saved = await client.putBucket(
                  name: name,
                  ciphertext: prepared.ciphertext!,
                  ifMatch: rev,
                  ciphertextSha256: prepared.ciphertextSha256,
                  wireBodyBytes: prepared.wireBodyBytes,
                );
                _revs[name] = saved.rev;
                _syncedAt[name] = saved.updatedAt > 0
                    ? saved.updatedAt
                    : _clock.now().millisecondsSinceEpoch;
                _digests[name] = prepared.digest;
                _errors.remove(name);
                break;
              } on CloudSyncConflict catch (conflict) {
                if (retries >= cloudSyncConflictRetries) {
                  _errors[name] = '连续冲突已停止，本地修改还在';
                  throw const CloudSyncConflictExhausted('连续冲突已停止，本地修改还在');
                }
                retries++;
                rev = conflict.remote.rev;
              }
            }
          }
        } finally {
          await _persistMeta();
        }
      });
      _clearPendingKey();
      message = '已用当前口令/密钥覆盖云端数据';
    });
  }

  @override
  Future<void> showPairCode() async {
    await _guard(() async {
      await _requireKey();
      await _withClient((client) async {
        await _ensureSession(client: client);
        final code = await client.createPairCode();
        final blob = await _cryptoWorker.wrapDataKeyForPairCode(
          dataKey: _dataKey!,
          code: code,
        );
        await client.offerPairBlob(code: code, blob: blob);
        pairCode = code;
      });
      message = '请在另一台已登录官网的设备上输入这 6 位配对码';
    });
  }

  @override
  Future<void> joinWithPairCode(String code) async {
    await _guard(() async {
      await _withClient((client) async {
        await _ensureSession(client: client);
        final blob = await client.redeemPairCode(code);
        final key = await _cryptoWorker.unwrapDataKeyForPairCode(
          wrapped: blob,
          code: code.trim(),
        );
        _dataKey = key;
        _clearPendingKey();
        await secrets.write(cloudSyncDataKeyName, base64Encode(key));
        needsRecoveryConfirm = false;
        enabled = true;
        await _pullAll(uploadMerged: true, client: client);
      });
      message = '已通过配对码加入同步';
    });
  }

  @override
  Future<void> syncNow() async {
    await _guard(() async {
      await _requireReadyConfig();
      await _withClient((client) async {
        await _ensureSession(client: client);
        final snapshot = await local.read();
        final exported = exportCloudSyncBuckets(
          properties: snapshot.properties,
          history: snapshot.history,
          stamps: _stamps,
          nowMs: _clock.now().millisecondsSinceEpoch,
        );
        _stamps = exported.stamps;
        try {
          await _pushBucketsBatch(
            bucketNames: cloudSyncBucketNames,
            documents: exported.buckets,
            exportErrors: exported.bucketErrors,
            client: client,
            checkScheduler: true,
            clearDigestsBeforeSeal: false,
            isolateNonAuthErrors: false,
            reportScheduler: false,
          );
        } finally {
          await _persistMeta();
        }
      });
      message = '同步已完成';
    });
  }

  @override
  Future<void> restoreFromCloud() async {
    await _guard(() async {
      await _requireReadyConfig();
      await _withClient((client) async {
        await _ensureSession(client: client);
        await _pullAll(uploadMerged: true, client: client);
      });
      message = '已从云端合并到本机';
    });
  }

  @override
  Future<void> signOut() async {
    error = null;
    message = null;
    try {
      if (serverUrl.isNotEmpty &&
          await secrets.read(cloudSyncTokenName) != null) {
        await _withClient((client) => client.deleteSession());
      }
    } catch (_) {
      message = '云端会话没有删掉，本机同步凭证已清除';
    }
    await secrets.delete(cloudSyncTokenName);
    await secrets.delete(cloudSyncDataKeyName);
    await secrets.delete(cloudSyncWrappedKeyName);
    _dataKey = null;
    _wrappedKey = Uint8List(0);
    _clearPendingKey();
    _revs.clear();
    _digests.clear();
    _errors.clear();
    enabled = false;
    needsRecoveryConfirm = false;
    recoveryCode = null;
    pairCode = null;
    _timer?.cancel();
    _timer = null;
    message ??= '已退出并清除本机同步凭证';
    await _persistMeta();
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
    if (due.isEmpty) {
      return;
    }
    _flushing = true;
    var metaDirty = false;
    try {
      await _requireReadyConfig();
      await _withClient((client) async {
        await _ensureSession(client: client);
        final dueSet = due.toSet();
        final snapshot = await local.read(buckets: dueSet);
        final exported = exportCloudSyncBuckets(
          properties: snapshot.properties,
          history: snapshot.history,
          stamps: _stamps,
          nowMs: _clock.now().millisecondsSinceEpoch,
          bucketNames: dueSet,
        );
        _stamps = exported.stamps;
        metaDirty = true;
        await _pushBucketsBatch(
          bucketNames: due,
          documents: exported.buckets,
          exportErrors: exported.bucketErrors,
          client: client,
          checkScheduler: false,
          clearDigestsBeforeSeal: false,
          isolateNonAuthErrors: true,
          reportScheduler: true,
        );
      });
    } catch (error) {
      final message = await _handleError(error);
      for (final name in due) {
        scheduler.noteFailure(name);
        _errors[name] = message;
      }
      metaDirty = true;
    } finally {
      try {
        if (metaDirty) {
          await _persistMeta();
        }
      } finally {
        _flushing = false;
      }
    }
    _publishBuckets();
    notifyListeners();
  }

  Future<void> _guard(Future<void> Function() action) async {
    if (busy) {
      return;
    }
    busy = true;
    error = null;
    message = null;
    notifyListeners();
    try {
      await action();
      if (message != null) {
        error = null;
      }
    } catch (error) {
      message = null;
      this.error = await _handleError(error);
    } finally {
      busy = false;
      _publishBuckets();
      notifyListeners();
    }
  }

  Future<String> _handleError(Object error) async {
    if (_isAuthError(error)) {
      await secrets.delete(cloudSyncTokenName);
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

  Future<void> _ensureSession({CloudSyncClient? client}) async {
    final existing = await secrets.read(cloudSyncTokenName);
    if (existing != null && existing.isNotEmpty) {
      client?.cacheToken(existing);
      return;
    }
    final login = await loginReader();
    loggedIn = login.loggedIn;
    nicename = login.nicename;
    if (!login.loggedIn || login.origin == null || login.cookie == null) {
      throw const CloudSyncProtocolException('请先登录 wnacg 官网');
    }
    Future<CloudSyncSessionGrant> open(CloudSyncClient activeClient) {
      return activeClient.openSession(
        origin: login.origin!,
        cookie: login.cookie!,
      );
    }

    final grant = client != null ? await open(client) : await _withClient(open);
    client?.cacheToken(grant.token);
    await secrets.write(cloudSyncTokenName, grant.token);
  }

  Future<void> _pushBucketsBatch({
    required List<String> bucketNames,
    required Map<String, Map<String, Object?>> documents,
    required Map<String, String> exportErrors,
    required CloudSyncClient client,
    required bool checkScheduler,
    required bool clearDigestsBeforeSeal,
    required bool isolateNonAuthErrors,
    required bool reportScheduler,
  }) async {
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
      final doc = documents[name] ?? <String, Object?>{};
      if (cloudSyncBucketIsEmpty(name, doc)) {
        _errors.remove(name);
        if (reportScheduler) {
          scheduler.noteSuccess(name);
        }
        continue;
      }
      final rev = _revs[name] ?? 0;
      docsByBucket[name] = doc;
      toSeal.add(
        CloudSyncSealDocumentInput(
          bucket: name,
          document: doc,
          skipIfDigestMatches: rev > 0 ? _digests[name] : null,
        ),
      );
    }
    if (toSeal.isEmpty) {
      return;
    }

    final sealedMap = await _cryptoWorker.sealDocuments(
      documents: toSeal,
      dataKey: _dataKey!,
      wrappedKey: _wrappedKey,
    );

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

    Object? firstError;
    var stopRequested = false;
    var tokenDeleted = false;

    Future<void> runBucket(String name) async {
      try {
        await _uploadPreparedBucket(
          name,
          initialDocument: docsByBucket[name]!,
          initialSealed: sealedMap[name]!,
          client: client,
        );
        if (reportScheduler) {
          scheduler.noteSuccess(name);
        }
      } catch (error) {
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
              await secrets.delete(cloudSyncTokenName);
            }
          }
        } else {
          firstError ??= error;
          stopRequested = true;
        }
      }
    }

    await Future.wait(<Future<void>>[
      _runBoundedPool(
        otherUploads,
        concurrency: cloudSyncBucketUploadConcurrency,
        shouldStop: () => stopRequested,
        task: runBucket,
      ),
      _runBoundedPool(
        historyUploads,
        concurrency: cloudSyncHistoryUploadConcurrency,
        shouldStop: () => stopRequested,
        task: runBucket,
      ),
    ]);

    if (firstError != null) {
      throw firstError!;
    }
  }

  Future<void> _uploadPreparedBucket(
    String name, {
    required Map<String, Object?> initialDocument,
    required SealedCloudSyncDocument initialSealed,
    required CloudSyncClient client,
  }) async {
    var currentDocument = initialDocument;
    var prepared = initialSealed;
    var rev = _revs[name] ?? 0;
    var retries = 0;
    while (true) {
      try {
        final saved = await client.putBucket(
          name: name,
          ciphertext: prepared.ciphertext!,
          ifMatch: rev,
          ciphertextSha256: prepared.ciphertextSha256,
          wireBodyBytes: prepared.wireBodyBytes,
        );
        _revs[name] = saved.rev;
        _syncedAt[name] = saved.updatedAt > 0
            ? saved.updatedAt
            : _clock.now().millisecondsSinceEpoch;
        _digests[name] = prepared.digest;
        _errors.remove(name);
        return;
      } on CloudSyncConflict catch (conflict) {
        if (retries >= cloudSyncConflictRetries) {
          _errors[name] = '连续冲突已停止，本地修改还在';
          throw const CloudSyncConflictExhausted('连续冲突已停止，本地修改还在');
        }
        retries++;
        final remote = await _openDocument(name, conflict.remote.ciphertext);
        final merged = mergeCloudSyncBucket(name, currentDocument, remote);
        currentDocument = merged.document;
        rev = conflict.remote.rev;
        _revs[name] = rev;
        if (merged.viewLogCleanChanged) {
          viewLogCleanNotice = cloudSyncViewLogCleanNotice;
        }
        await _applyDocumentsSerialized(<String, Map<String, Object?>>{
          name: currentDocument,
        });
        prepared = await _cryptoWorker.sealDocument(
          bucket: name,
          document: currentDocument,
          dataKey: _dataKey!,
          wrappedKey: _wrappedKey,
        );
      }
    }
  }

  Future<void> _pullAll({
    required bool uploadMerged,
    CloudSyncClient? client,
  }) async {
    Future<void> run(CloudSyncClient activeClient) async {
      final snapshot = await local.read();
      final exported = exportCloudSyncBuckets(
        properties: snapshot.properties,
        history: snapshot.history,
        stamps: _stamps,
        nowMs: _clock.now().millisecondsSinceEpoch,
      );
      _stamps = exported.stamps;
      final merged = <String, Map<String, Object?>>{};
      var notice = false;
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
        Object? firstFetchError;
        var stopFetch = false;
        await _runBoundedPool(
          fetchBuckets,
          concurrency: cloudSyncBucketDownloadConcurrency,
          shouldStop: () => stopFetch,
          task: (name) async {
            try {
              final remoteBucket = await activeClient.getBucket(name);
              if (remoteBucket != null) {
                fetched[name] = remoteBucket;
              }
            } catch (error) {
              firstFetchError ??= error;
              stopFetch = true;
            }
          },
        );
        if (firstFetchError != null) {
          throw firstFetchError!;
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
        final uploadCandidates = <String>[];
        for (final input in openInputs) {
          final name = input.bucket;
          final opened = openedMap[name]!;
          if (_wrappedKey.isEmpty && opened.wrappedKey.isNotEmpty) {
            _wrappedKey = opened.wrappedKey;
            unawaited(
              secrets.write(
                cloudSyncWrappedKeyName,
                base64Encode(opened.wrappedKey),
              ),
            );
          }
          final remoteBucket = fetched[name]!;
          final localDoc = exported.buckets[name];
          final result = mergeCloudSyncBucket(name, localDoc, opened.document);
          merged[name] = result.document;
          _revs[name] = remoteBucket.rev;
          _digests[name] = opened.digest;
          if (remoteBucket.updatedAt > 0) {
            _syncedAt[name] = remoteBucket.updatedAt;
          }
          if (cloudSyncBucketIsEmpty(name, localDoc)) {
            _errors.remove(name);
          } else {
            uploadCandidates.add(name);
          }
          notice = notice || result.viewLogCleanChanged;
        }
        if (notice) {
          viewLogCleanNotice = cloudSyncViewLogCleanNotice;
        }
        if (merged.isNotEmpty) {
          await _applyDocumentsSerialized(merged, snapshot: snapshot);
        }
        if (uploadMerged && uploadCandidates.isNotEmpty) {
          await _pushBucketsBatch(
            bucketNames: uploadCandidates,
            documents: merged,
            exportErrors: const <String, String>{},
            client: activeClient,
            checkScheduler: true,
            clearDigestsBeforeSeal: false,
            isolateNonAuthErrors: false,
            reportScheduler: false,
          );
        }
      } finally {
        await _persistMeta();
      }
    }

    if (client != null) {
      await run(client);
    } else {
      await _withClient(run);
    }
  }

  void _clearPendingKey() {
    _pendingDataKey = null;
    _pendingWrappedKey = Uint8List(0);
  }

  Future<Map<String, CloudSyncRemoteBucket>> _probeCloudBuckets(
    CloudSyncClient client,
  ) async {
    final fetched = <String, CloudSyncRemoteBucket>{};
    Object? firstError;
    var stop = false;
    await _runBoundedPool(
      cloudSyncBucketNames,
      concurrency: cloudSyncBucketDownloadConcurrency,
      shouldStop: () => stop,
      task: (name) async {
        try {
          final remote = await client.getBucket(name);
          if (remote != null && remote.rev > 0) {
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

  Future<Uint8List> _peekWrappedKeyFromBuckets(
    Map<String, CloudSyncRemoteBucket> remoteBuckets,
  ) async {
    for (final name in cloudSyncBucketNames) {
      final remote = remoteBuckets[name];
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

  Future<Uint8List> _wrappedKeyFromCloud({CloudSyncClient? client}) async {
    Future<Uint8List> run(CloudSyncClient activeClient) async {
      for (final name in cloudSyncBucketNames) {
        final remote = await activeClient.getBucket(name);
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

    if (client != null) {
      return run(client);
    }
    return _withClient(run);
  }

  Future<Map<String, Object?>> _openDocument(
    String name,
    Uint8List ciphertext,
  ) async {
    final opened = await _cryptoWorker.openDocument(
      bucket: name,
      ciphertext: ciphertext,
      dataKey: _dataKey!,
    );
    if (_wrappedKey.isEmpty && opened.wrappedKey.isNotEmpty) {
      _wrappedKey = opened.wrappedKey;
      unawaited(
        secrets.write(cloudSyncWrappedKeyName, base64Encode(opened.wrappedKey)),
      );
    }
    return opened.document;
  }

  Future<void> _applyDocumentsSerialized(
    Map<String, Map<String, Object?>> documents, {
    CloudSyncLocalSnapshot? snapshot,
  }) {
    final previous = _applyLock;
    final completer = Completer<void>();
    _applyLock = completer.future;
    return previous.catchError((_) {}).then((_) async {
      try {
        await _applyDocuments(documents, snapshot: snapshot);
      } finally {
        completer.complete();
      }
    });
  }

  Future<void> _applyDocuments(
    Map<String, Map<String, Object?>> documents, {
    CloudSyncLocalSnapshot? snapshot,
  }) async {
    final current = snapshot ?? await local.read();
    final materialized = materializeCloudSyncBuckets(
      currentProperties: current.properties,
      buckets: documents,
      viewLogCleanNotice: viewLogCleanNotice,
    );
    if (materialized.properties.isNotEmpty) {
      await local.writeProperties(materialized.properties);
    }
    final history = materialized.history;
    if (history != null && history.isNotEmpty) {
      await local.writeHistory(history);
    }
  }

  Future<T> _withClient<T>(
    Future<T> Function(CloudSyncClient client) action,
  ) async {
    final createdHttpClient = _httpClient == null
        ? _httpClientFactory?.call()
        : null;
    final client = CloudSyncClient(
      baseUrl: serverUrl,
      httpClient: _httpClient ?? createdHttpClient,
      tokenReader: () => secrets.read(cloudSyncTokenName),
      cryptoRunner: _cryptoWorker.runner,
    );
    try {
      return await action(client);
    } finally {
      client.close();
      createdHttpClient?.close();
    }
  }

  Future<void> _readSecrets() async {
    final key = await secrets.read(cloudSyncDataKeyName);
    final wrapped = await secrets.read(cloudSyncWrappedKeyName);
    if (key != null && key.isNotEmpty) {
      _dataKey = Uint8List.fromList(base64Decode(key));
    }
    if (wrapped != null && wrapped.isNotEmpty) {
      _wrappedKey = Uint8List.fromList(base64Decode(wrapped));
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

  Future<void> _persistMeta() async {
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
    });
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
