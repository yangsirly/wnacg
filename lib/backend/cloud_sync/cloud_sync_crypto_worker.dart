import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_crypto.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_envelope.dart';

/// Executes a top-level crypto or gzip task, defaulting to a background isolate.
typedef CloudSyncCryptoTaskRunner =
    Future<R> Function<Q, R>(R Function(Q message) callback, Q message);

/// Default production runner using [Isolate.run] to keep heavy pure-Dart
/// encryption, gzip, JSON, and PBKDF2 work off the UI isolate.
Future<R> cloudSyncIsolateCryptoRunner<Q, R>(
  R Function(Q message) callback,
  Q message,
) {
  return Isolate.run(() => callback(message));
}

/// Synchronous inline runner for deterministic unit tests.
Future<R> cloudSyncInlineCryptoRunner<Q, R>(
  R Function(Q message) callback,
  Q message,
) async {
  return callback(message);
}

class SealedCloudSyncDocument {
  const SealedCloudSyncDocument({
    required this.digest,
    this.ciphertext,
    this.ciphertextSha256,
    this.wireBodyBytes,
  });

  final String digest;
  final Uint8List? ciphertext;
  final String? ciphertextSha256;
  final Uint8List? wireBodyBytes;

  bool get skippedUnchanged => ciphertext == null;
}

/// Encodes a sealed bucket ciphertext into its SHA-256 digest and UTF-8 JSON
/// wire payload (`{"sha256": ..., "ciphertext": ...}`).
({String sha256, Uint8List wireBodyBytes}) encodeCloudSyncBucketWireBody(
  Uint8List ciphertext,
) {
  final digest = sha256.convert(ciphertext).toString();
  final wireBodyBytes = utf8.encode(
    jsonEncode(<String, Object?>{
      'sha256': digest,
      'ciphertext': base64Encode(ciphertext),
    }),
  );
  return (sha256: digest, wireBodyBytes: wireBodyBytes);
}

class OpenedCloudSyncDocument {
  const OpenedCloudSyncDocument({
    required this.document,
    required this.wrappedKey,
    required this.digest,
  });

  final Map<String, Object?> document;
  final Uint8List wrappedKey;
  final String digest;
}

class CloudSyncSealDocumentInput {
  const CloudSyncSealDocumentInput({
    required this.bucket,
    required this.document,
    this.skipIfDigestMatches,
  });

  final String bucket;
  final Map<String, Object?> document;
  final String? skipIfDigestMatches;
}

class CloudSyncOpenDocumentInput {
  const CloudSyncOpenDocumentInput({
    required this.bucket,
    required this.ciphertext,
  });

  final String bucket;
  final Uint8List ciphertext;
}

/// Async worker that offloads cloud sync envelope, JSON/SHA-256, wrapped-key
/// peeking, and PBKDF2 pairing operations to background isolates while
/// preserving [CloudSyncCryptoException] types and wire formats.
class CloudSyncCryptoWorker {
  const CloudSyncCryptoWorker({
    CloudSyncCryptoTaskRunner runner = cloudSyncIsolateCryptoRunner,
  }) : _runner = runner;

  const CloudSyncCryptoWorker.inline() : _runner = cloudSyncInlineCryptoRunner;

  final CloudSyncCryptoTaskRunner _runner;

  CloudSyncCryptoTaskRunner get runner => _runner;

  Future<SealedCloudSyncDocument> sealDocument({
    required String bucket,
    required Map<String, Object?> document,
    required Uint8List dataKey,
    Uint8List? wrappedKey,
    String? skipIfDigestMatches,
  }) async {
    final result = await _runner(
      _sealDocumentTask,
      _SealDocumentRequest(
        bucket: bucket,
        document: document,
        dataKey: TransferableTypedData.fromList(<TypedData>[dataKey]),
        wrappedKey: wrappedKey == null
            ? null
            : TransferableTypedData.fromList(<TypedData>[wrappedKey]),
        skipIfDigestMatches: skipIfDigestMatches,
      ),
    );
    return SealedCloudSyncDocument(
      digest: result.digest,
      ciphertext: result.ciphertext?.materialize().asUint8List(),
      ciphertextSha256: result.ciphertextSha256,
      wireBodyBytes: result.wireBodyBytes?.materialize().asUint8List(),
    );
  }

  Future<OpenedCloudSyncDocument> openDocument({
    required String bucket,
    required Uint8List ciphertext,
    required Uint8List dataKey,
  }) async {
    final result = await _runner(
      _openDocumentTask,
      _OpenEnvelopeRequest(
        bucket: bucket,
        gzipped: TransferableTypedData.fromList(<TypedData>[ciphertext]),
        dataKey: TransferableTypedData.fromList(<TypedData>[dataKey]),
      ),
    );
    return OpenedCloudSyncDocument(
      document: result.document,
      wrappedKey: result.wrappedKey.materialize().asUint8List(),
      digest: result.digest,
    );
  }

  Future<Map<String, SealedCloudSyncDocument>> sealDocuments({
    required List<CloudSyncSealDocumentInput> documents,
    required Uint8List dataKey,
    Uint8List? wrappedKey,
  }) async {
    if (documents.isEmpty) {
      return const <String, SealedCloudSyncDocument>{};
    }
    final results = await _runner(
      _sealDocumentsBatchTask,
      _SealDocumentsBatchRequest(
        items: <_SealDocumentBatchItem>[
          for (final item in documents)
            _SealDocumentBatchItem(
              bucket: item.bucket,
              document: item.document,
              skipIfDigestMatches: item.skipIfDigestMatches,
            ),
        ],
        dataKey: TransferableTypedData.fromList(<TypedData>[dataKey]),
        wrappedKey: wrappedKey == null
            ? null
            : TransferableTypedData.fromList(<TypedData>[wrappedKey]),
      ),
    );
    return <String, SealedCloudSyncDocument>{
      for (final item in results)
        item.bucket: SealedCloudSyncDocument(
          digest: item.digest,
          ciphertext: item.ciphertext?.materialize().asUint8List(),
          ciphertextSha256: item.ciphertextSha256,
          wireBodyBytes: item.wireBodyBytes?.materialize().asUint8List(),
        ),
    };
  }

  Future<Map<String, OpenedCloudSyncDocument>> openDocuments({
    required List<CloudSyncOpenDocumentInput> documents,
    required Uint8List dataKey,
  }) async {
    if (documents.isEmpty) {
      return const <String, OpenedCloudSyncDocument>{};
    }
    final results = await _runner(
      _openDocumentsBatchTask,
      _OpenDocumentsBatchRequest(
        items: <_OpenDocumentBatchItem>[
          for (final item in documents)
            _OpenDocumentBatchItem(
              bucket: item.bucket,
              gzipped: TransferableTypedData.fromList(<TypedData>[
                item.ciphertext,
              ]),
            ),
        ],
        dataKey: TransferableTypedData.fromList(<TypedData>[dataKey]),
      ),
    );
    return <String, OpenedCloudSyncDocument>{
      for (final item in results)
        item.bucket: OpenedCloudSyncDocument(
          document: item.document,
          wrappedKey: item.wrappedKey.materialize().asUint8List(),
          digest: item.digest,
        ),
    };
  }

  Future<Uint8List> peekWrappedKey(Uint8List gzipped) async {
    final result = await _runner(
      _peekWrappedKeyTask,
      TransferableTypedData.fromList(<TypedData>[gzipped]),
    );
    return result.materialize().asUint8List();
  }

  Future<Uint8List> wrapDataKeyForPairCode({
    required Uint8List dataKey,
    required String code,
  }) async {
    final result = await _runner(
      _wrapPairCodeTask,
      _PairCodeRequest(
        bytes: TransferableTypedData.fromList(<TypedData>[dataKey]),
        code: code,
      ),
    );
    return result.materialize().asUint8List();
  }

  Future<Uint8List> unwrapDataKeyForPairCode({
    required Uint8List wrapped,
    required String code,
  }) async {
    final result = await _runner(
      _unwrapPairCodeTask,
      _PairCodeRequest(
        bytes: TransferableTypedData.fromList(<TypedData>[wrapped]),
        code: code,
      ),
    );
    return result.materialize().asUint8List();
  }

  Future<Uint8List> wrapDataKeyWithSecret({
    required Uint8List dataKey,
    required String secret,
  }) async {
    final result = await _runner(
      _wrapDataKeyTask,
      _PairCodeRequest(
        bytes: TransferableTypedData.fromList(<TypedData>[dataKey]),
        code: secret,
      ),
    );
    return result.materialize().asUint8List();
  }

  Future<Uint8List> unwrapDataKeyWithSecret({
    required Uint8List wrapped,
    required String secret,
  }) async {
    final result = await _runner(
      _unwrapDataKeyTask,
      _PairCodeRequest(
        bytes: TransferableTypedData.fromList(<TypedData>[wrapped]),
        code: secret,
      ),
    );
    return result.materialize().asUint8List();
  }
}

class _OpenEnvelopeRequest {
  const _OpenEnvelopeRequest({
    required this.bucket,
    required this.gzipped,
    required this.dataKey,
  });

  final String bucket;
  final TransferableTypedData gzipped;
  final TransferableTypedData dataKey;
}

class _SealDocumentRequest {
  const _SealDocumentRequest({
    required this.bucket,
    required this.document,
    required this.dataKey,
    this.wrappedKey,
    this.skipIfDigestMatches,
  });

  final String bucket;
  final Map<String, Object?> document;
  final TransferableTypedData dataKey;
  final TransferableTypedData? wrappedKey;
  final String? skipIfDigestMatches;
}

class _SealDocumentResponse {
  const _SealDocumentResponse({
    required this.digest,
    this.ciphertext,
    this.ciphertextSha256,
    this.wireBodyBytes,
  });

  final String digest;
  final TransferableTypedData? ciphertext;
  final String? ciphertextSha256;
  final TransferableTypedData? wireBodyBytes;
}

class _OpenDocumentResponse {
  const _OpenDocumentResponse({
    required this.document,
    required this.wrappedKey,
    required this.digest,
  });

  final Map<String, Object?> document;
  final TransferableTypedData wrappedKey;
  final String digest;
}

class _PairCodeRequest {
  const _PairCodeRequest({required this.bytes, required this.code});

  final TransferableTypedData bytes;
  final String code;
}

class _SealDocumentBatchItem {
  const _SealDocumentBatchItem({
    required this.bucket,
    required this.document,
    this.skipIfDigestMatches,
  });

  final String bucket;
  final Map<String, Object?> document;
  final String? skipIfDigestMatches;
}

class _SealDocumentsBatchRequest {
  const _SealDocumentsBatchRequest({
    required this.items,
    required this.dataKey,
    this.wrappedKey,
  });

  final List<_SealDocumentBatchItem> items;
  final TransferableTypedData dataKey;
  final TransferableTypedData? wrappedKey;
}

class _SealDocumentBatchResponseItem {
  const _SealDocumentBatchResponseItem({
    required this.bucket,
    required this.digest,
    this.ciphertext,
    this.ciphertextSha256,
    this.wireBodyBytes,
  });

  final String bucket;
  final String digest;
  final TransferableTypedData? ciphertext;
  final String? ciphertextSha256;
  final TransferableTypedData? wireBodyBytes;
}

class _OpenDocumentBatchItem {
  const _OpenDocumentBatchItem({required this.bucket, required this.gzipped});

  final String bucket;
  final TransferableTypedData gzipped;
}

class _OpenDocumentsBatchRequest {
  const _OpenDocumentsBatchRequest({
    required this.items,
    required this.dataKey,
  });

  final List<_OpenDocumentBatchItem> items;
  final TransferableTypedData dataKey;
}

class _OpenDocumentBatchResponseItem {
  const _OpenDocumentBatchResponseItem({
    required this.bucket,
    required this.document,
    required this.wrappedKey,
    required this.digest,
  });

  final String bucket;
  final Map<String, Object?> document;
  final TransferableTypedData wrappedKey;
  final String digest;
}

_SealDocumentResponse _sealDocumentTask(_SealDocumentRequest request) {
  final plain = utf8.encode(jsonEncode(request.document));
  final digest = sha256.convert(plain).toString();
  if (request.skipIfDigestMatches != null &&
      digest == request.skipIfDigestMatches) {
    return _SealDocumentResponse(digest: digest);
  }
  final sealed = sealCloudSyncEnvelope(
    bucket: request.bucket,
    plaintext: plain,
    dataKey: request.dataKey.materialize().asUint8List(),
    wrappedKey: request.wrappedKey?.materialize().asUint8List(),
  );
  final wire = encodeCloudSyncBucketWireBody(sealed);
  return _SealDocumentResponse(
    digest: digest,
    ciphertext: TransferableTypedData.fromList(<TypedData>[sealed]),
    ciphertextSha256: wire.sha256,
    wireBodyBytes: TransferableTypedData.fromList(<TypedData>[
      wire.wireBodyBytes,
    ]),
  );
}

_OpenDocumentResponse _openDocumentTask(_OpenEnvelopeRequest request) {
  final opened = openCloudSyncEnvelope(
    bucket: request.bucket,
    gzipped: request.gzipped.materialize().asUint8List(),
    dataKey: request.dataKey.materialize().asUint8List(),
  );
  final digest = sha256.convert(opened.plaintext).toString();
  final decoded = jsonDecode(utf8.decode(opened.plaintext));
  if (decoded is! Map) {
    throw const CloudSyncCryptoException('密文已被篡改或密钥不正确');
  }
  return _OpenDocumentResponse(
    document: <String, Object?>{
      for (final entry in decoded.entries) entry.key.toString(): entry.value,
    },
    wrappedKey: TransferableTypedData.fromList(<TypedData>[opened.wrappedKey]),
    digest: digest,
  );
}

TransferableTypedData _peekWrappedKeyTask(TransferableTypedData gzipped) {
  final raw = peekCloudSyncWrappedKey(gzipped.materialize().asUint8List());
  return TransferableTypedData.fromList(<TypedData>[raw]);
}

TransferableTypedData _wrapPairCodeTask(_PairCodeRequest request) {
  final wrapped = wrapDataKeyForPairCode(
    dataKey: request.bytes.materialize().asUint8List(),
    code: request.code,
  );
  return TransferableTypedData.fromList(<TypedData>[wrapped]);
}

TransferableTypedData _unwrapPairCodeTask(_PairCodeRequest request) {
  final key = unwrapDataKeyForPairCode(
    wrapped: request.bytes.materialize().asUint8List(),
    code: request.code,
  );
  return TransferableTypedData.fromList(<TypedData>[key]);
}

TransferableTypedData _wrapDataKeyTask(_PairCodeRequest request) {
  final wrapped = wrapDataKey(
    dataKey: request.bytes.materialize().asUint8List(),
    recoveryCode: request.code,
  );
  return TransferableTypedData.fromList(<TypedData>[wrapped]);
}

TransferableTypedData _unwrapDataKeyTask(_PairCodeRequest request) {
  final key = unwrapDataKey(
    wrapped: request.bytes.materialize().asUint8List(),
    recoveryCode: request.code,
  );
  return TransferableTypedData.fromList(<TypedData>[key]);
}

List<_SealDocumentBatchResponseItem> _sealDocumentsBatchTask(
  _SealDocumentsBatchRequest request,
) {
  final dataKey = request.dataKey.materialize().asUint8List();
  final wrappedKey = request.wrappedKey?.materialize().asUint8List();
  final results = <_SealDocumentBatchResponseItem>[];
  for (final item in request.items) {
    final plain = utf8.encode(jsonEncode(item.document));
    final digest = sha256.convert(plain).toString();
    if (item.skipIfDigestMatches != null &&
        digest == item.skipIfDigestMatches) {
      results.add(
        _SealDocumentBatchResponseItem(bucket: item.bucket, digest: digest),
      );
      continue;
    }
    final sealed = sealCloudSyncEnvelope(
      bucket: item.bucket,
      plaintext: plain,
      dataKey: dataKey,
      wrappedKey: wrappedKey,
    );
    final wire = encodeCloudSyncBucketWireBody(sealed);
    results.add(
      _SealDocumentBatchResponseItem(
        bucket: item.bucket,
        digest: digest,
        ciphertext: TransferableTypedData.fromList(<TypedData>[sealed]),
        ciphertextSha256: wire.sha256,
        wireBodyBytes: TransferableTypedData.fromList(<TypedData>[
          wire.wireBodyBytes,
        ]),
      ),
    );
  }
  return results;
}

List<_OpenDocumentBatchResponseItem> _openDocumentsBatchTask(
  _OpenDocumentsBatchRequest request,
) {
  final dataKey = request.dataKey.materialize().asUint8List();
  final results = <_OpenDocumentBatchResponseItem>[];
  for (final item in request.items) {
    final opened = openCloudSyncEnvelope(
      bucket: item.bucket,
      gzipped: item.gzipped.materialize().asUint8List(),
      dataKey: dataKey,
    );
    final digest = sha256.convert(opened.plaintext).toString();
    final decoded = jsonDecode(utf8.decode(opened.plaintext));
    if (decoded is! Map) {
      throw const CloudSyncCryptoException('密文已被篡改或密钥不正确');
    }
    results.add(
      _OpenDocumentBatchResponseItem(
        bucket: item.bucket,
        document: <String, Object?>{
          for (final entry in decoded.entries)
            entry.key.toString(): entry.value,
        },
        wrappedKey: TransferableTypedData.fromList(<TypedData>[
          opened.wrappedKey,
        ]),
        digest: digest,
      ),
    );
  }
  return results;
}
