import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/methods.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('offline preferences survive closing and reopening the database',
      (tester) async {
    final observedRequests = <String>[];
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _OfflineHttpOverrides((method, uri) {
      observedRequests.add('$method $uri');
    });

    final root = await Directory.systemTemp.createTemp('wnacg-offline-');
    try {
      await initStorage(root: root.path);
      expect(p.isWithin(root.path, dataDir.path), isTrue);
      expect(await methods.loadProperty(k: 'reader_direction'), isEmpty);
      await methods.saveProperty(k: 'reader_direction', v: 'rtl');
      await closeStorage();
      await initStorage(root: root.path);
      expect(p.isWithin(root.path, dataDir.path), isTrue);
      expect(await methods.loadProperty(k: 'reader_direction'), 'rtl');
      expect(observedRequests, isEmpty);
    } finally {
      await closeStorage();
      HttpOverrides.global = previousOverrides;
      await _deleteDirBestEffort(root);
    }
  });

  testWidgets(
      'offline startup settings persist across restarts without touching legacy files',
      (tester) async {
    final observedRequests = <String>[];
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _OfflineHttpOverrides((method, uri) {
      observedRequests.add('$method $uri');
    });

    final root = await Directory.systemTemp.createTemp('wnacg-offline-prefs-');
    try {
      final legacyFile = File(p.join(root.path, 'legacy_properties.db'));
      const legacyBytes = <int>[0x53, 0x51, 0x4C, 0x69, 0x74, 0x65];
      await legacyFile.writeAsBytes(legacyBytes, flush: true);

      await initStorage(root: root.path);
      expect(p.isWithin(root.path, dataDir.path), isTrue);

      await methods.saveProperty(k: 'theme.light', v: 'origin');
      await methods.saveProperty(k: 'host', v: 'https://www.cloudwn.shop');
      await methods.saveProperty(k: 'noReaderAnime', v: 'true');
      await methods.saveProperty(k: 'showViewedMark', v: 'true');
      await methods.saveProperty(
        k: 'pager_controller_mode',
        v: 'PagerControllerMode.pager',
      );

      await closeStorage();
      await initStorage(root: root.path);

      expect(await methods.loadProperty(k: 'theme.light'), 'origin');
      expect(
        await methods.loadProperty(k: 'host'),
        'https://www.cloudwn.shop',
      );
      expect(await methods.loadProperty(k: 'noReaderAnime'), 'true');
      expect(await methods.loadProperty(k: 'showViewedMark'), 'true');
      expect(
        await methods.loadProperty(k: 'pager_controller_mode'),
        'PagerControllerMode.pager',
      );
      expect(await legacyFile.exists(), isTrue);
      expect(await legacyFile.readAsBytes(), equals(legacyBytes));
      expect(observedRequests, isEmpty);
    } finally {
      await closeStorage();
      HttpOverrides.global = previousOverrides;
      await _deleteDirBestEffort(root);
    }
  });
}

Future<void> _deleteDirBestEffort(Directory dir) async {
  if (!await dir.exists()) return;
  try {
    await dir.delete(recursive: true);
  } catch (_) {
    // Best-effort cleanup for Windows file-handle release timing.
  }
}

class _OfflineHttpOverrides extends HttpOverrides {
  final void Function(String method, Uri uri) onRequest;

  _OfflineHttpOverrides(this.onRequest);

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return _OfflineHttpClient(onRequest);
  }
}

class _OfflineHttpClient implements HttpClient {
  final void Function(String method, Uri uri) onRequest;

  _OfflineHttpClient(this.onRequest);

  @override
  bool autoUncompress = true;

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  int? maxConnectionsPerHost;

  @override
  String? userAgent;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    onRequest(method, url);
    return Future<HttpClientRequest>.error(
      const SocketException('Offline test: connection refused'),
    );
  }

  @override
  Future<HttpClientRequest> open(
    String method,
    String host,
    int port,
    String path,
  ) {
    return openUrl(
      method,
      Uri(scheme: 'http', host: host, port: port, path: path),
    );
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);

  @override
  Future<HttpClientRequest> putUrl(Uri url) => openUrl('PUT', url);

  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => openUrl('DELETE', url);

  @override
  Future<HttpClientRequest> patchUrl(Uri url) => openUrl('PATCH', url);

  @override
  Future<HttpClientRequest> get(String host, int port, String path) =>
      open('GET', host, port, path);

  @override
  Future<HttpClientRequest> post(String host, int port, String path) =>
      open('POST', host, port, path);

  @override
  Future<HttpClientRequest> head(String host, int port, String path) =>
      open('HEAD', host, port, path);

  @override
  Future<HttpClientRequest> put(String host, int port, String path) =>
      open('PUT', host, port, path);

  @override
  Future<HttpClientRequest> delete(String host, int port, String path) =>
      open('DELETE', host, port, path);

  @override
  Future<HttpClientRequest> patch(String host, int port, String path) =>
      open('PATCH', host, port, path);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError(
      'Offline HttpClient does not support ${invocation.memberName}',
    );
  }
}
