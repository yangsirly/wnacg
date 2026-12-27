import 'dart:io';

import 'package:flutter/foundation.dart'
    show FlutterError, FlutterErrorDetails, PlatformDispatcher;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/diagnostic_log.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('wnacg_diag_log_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('redactDiagnosticText', () {
    test(
      'strips cookies, auth headers, bearer tokens, passwords, secrets, URLs, query strings, HTML bodies, comic titles, and filesystem paths',
      () {
        const raw =
            'Request failed:\n'
            'Cookie: PHPSESSID=abc123secret; wnacg_auth=xyz999\n'
            'Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig\n'
            'password=mySuperPassword secret=topSecret token=tok_42 '
            '{"passphrase":"myCustomPassphrase","sync_key":"sk_live_987","recoveryCode":"ABCD-1234-EFGH"} '
            'url https://user:pass@www.wnacg.buzz/photos-index-aid-123.html?sig=secret#frag '
            'relative /photos-view-id-99.html?auth=12345 '
            'title="机密漫画标题" 《测试漫画作品名》 「私密标题」 '
            r'paths /data/user/0/com.example.wnacg/app_flutter/dart_v1/wnacg.db '
            r'/Users/alice/Documents/secret.txt C:\Users\alice\wnacg\backup.json '
            '<!DOCTYPE html><html><body>private html content</body></html>';

        final redacted = redactDiagnosticText(raw);

        expect(redacted, isNot(contains('abc123secret')));
        expect(redacted, isNot(contains('xyz999')));
        expect(redacted, isNot(contains('eyJhbGciOiJIUzI1NiJ9')));
        expect(redacted, isNot(contains('mySuperPassword')));
        expect(redacted, isNot(contains('topSecret')));
        expect(redacted, isNot(contains('tok_42')));
        expect(redacted, isNot(contains('myCustomPassphrase')));
        expect(redacted, isNot(contains('sk_live_987')));
        expect(redacted, isNot(contains('ABCD-1234-EFGH')));
        expect(redacted, isNot(contains('wnacg.buzz')));
        expect(redacted, isNot(contains('user:pass')));
        expect(redacted, isNot(contains('auth=12345')));
        expect(redacted, isNot(contains('机密漫画标题')));
        expect(redacted, isNot(contains('测试漫画作品名')));
        expect(redacted, isNot(contains('私密标题')));
        expect(redacted, isNot(contains('/data/user/0/')));
        expect(redacted, isNot(contains('/Users/alice/')));
        expect(redacted, isNot(contains(r'C:\Users\alice\')));
        expect(redacted, isNot(contains('private html content')));
        expect(redacted, contains('[redacted]'));
        expect(redacted, contains('[redacted-url]'));
        expect(redacted, contains('[redacted-path]'));
        expect(redacted, contains('[redacted-title]'));
        expect(redacted, contains('[redacted-html]'));
      },
    );

    test(
      'redacts non-Bearer auth headers, multi-value cookies, standalone cookie keys, JSON headers, and failed host lookups',
      () {
        const raw =
            'Authorization: Basic dXNlcjpzZWNyZXQ=\n'
            'Authorization: Token tok_custom_999\n'
            'Cookie: PHPSESSID=sess_a; cf_clearance=cf_val_b; ipb_member_id=12345; ipb_pass_hash=hash_c; igneous=ign_d\n'
            'Set-Cookie: sid=set_e; HttpOnly; Secure\n'
            'standalone ipb_member_id=67890 ipb_pass_hash=hash_f igneous=ign_g cf_clearance=cf_val_h\n'
            '{"authorization":"Basic ZGVtbzpzZWNyZXQ=","cookie":"cf_clearance=cf_json","other":"safe"}\n'
            "SocketException: Failed host lookup: 'sync.example.invalid' (OS Error: No address associated with hostname)\n"
            'SocketException: Failed host lookup: "api.example.invalid"\n'
            'SocketException: Failed host lookup: bare.example.invalid';

        final redacted = redactDiagnosticText(raw);

        expect(redacted, isNot(contains('dXNlcjpzZWNyZXQ=')));
        expect(redacted, isNot(contains('tok_custom_999')));
        expect(redacted, isNot(contains('sess_a')));
        expect(redacted, isNot(contains('cf_val_b')));
        expect(redacted, isNot(contains('12345')));
        expect(redacted, isNot(contains('hash_c')));
        expect(redacted, isNot(contains('ign_d')));
        expect(redacted, isNot(contains('set_e')));
        expect(redacted, isNot(contains('67890')));
        expect(redacted, isNot(contains('hash_f')));
        expect(redacted, isNot(contains('ign_g')));
        expect(redacted, isNot(contains('cf_val_h')));
        expect(redacted, isNot(contains('ZGVtbzpzZWNyZXQ=')));
        expect(redacted, isNot(contains('cf_json')));
        expect(redacted, isNot(contains('sync.example.invalid')));
        expect(redacted, isNot(contains('api.example.invalid')));
        expect(redacted, isNot(contains('bare.example.invalid')));

        expect(redacted, contains('Authorization: [redacted]'));
        expect(redacted, contains('Cookie: [redacted]'));
        expect(redacted, contains('Set-Cookie: [redacted]'));
        expect(redacted, contains('"other":"safe"'));
        expect(redacted, contains('Failed host lookup: [redacted-host]'));
      },
    );
  });

  group('DiagnosticLogStore', () {
    test(
      'buffers pre-storage errors and flushes them after attachStorage',
      () async {
        final store = DiagnosticLogStore(
          now: () => DateTime.utc(2026, 12, 26, 10, 0, 0),
          versionProvider: () => 'v1.5.1',
          platformProvider: () => 'android',
        );

        expect(store.isStorageAttached, isFalse);
        store.recordError(
          StateError('Pre-storage error with token=abc123'),
          StackTrace.fromString('#0 main (/Users/dev/app/lib/main.dart:12:5)'),
          source: 'flutter',
          contextLabel: 'during startup',
        );
        expect(store.entryCount, 1);
        expect(store.exportText(), contains('Pre-storage error'));
        expect(store.exportText(), isNot(contains('abc123')));
        expect(store.exportText(), isNot(contains('/Users/dev/')));

        await store.attachStorage(directory: tempDir);
        expect(store.isStorageAttached, isTrue);
        expect(store.entryCount, 1);

        final logFile = File(p.join(tempDir.path, diagnosticLogFileName));
        expect(await logFile.exists(), isTrue);
        final diskContent = await logFile.readAsString();
        expect(diskContent, contains('version=v1.5.1 platform=android'));
        expect(diskContent, contains('type: StateError'));
        expect(diskContent, contains('context: during startup'));
        expect(diskContent, isNot(contains('abc123')));

        // Reloading a new store from the same directory restores persisted logs.
        final reloaded = DiagnosticLogStore(
          versionProvider: () => 'v1.5.1',
          platformProvider: () => 'android',
        );
        await reloaded.attachStorage(directory: tempDir);
        expect(reloaded.entryCount, 1);
        expect(reloaded.exportText(), contains('Pre-storage error'));
      },
    );

    test('enforces maxEntries and maxBytes ring buffer bounds', () async {
      final countBounded = DiagnosticLogStore(
        maxEntries: 5,
        maxBytes: diagnosticLogMaxBytes,
        versionProvider: () => 'v1.5.1',
        platformProvider: () => 'android',
      );
      await countBounded.attachStorage(directory: tempDir);
      for (var i = 1; i <= 8; i++) {
        countBounded.recordError(StateError('err-$i'), null);
      }
      await countBounded.flush();

      expect(countBounded.entryCount, 5);
      final exported = countBounded.exportText();
      expect(exported, isNot(contains('err-1')));
      expect(exported, isNot(contains('err-3')));
      expect(exported, contains('err-4'));
      expect(exported, contains('err-8'));

      // Enforce byte bound as well.
      final byteDir = await Directory(
        p.join(tempDir.path, 'byte_bound'),
      ).create();
      final byteBounded = DiagnosticLogStore(
        maxEntries: 100,
        maxBytes: 600,
        versionProvider: () => 'v1.5.1',
        platformProvider: () => 'android',
      );
      await byteBounded.attachStorage(directory: byteDir);
      for (var i = 1; i <= 10; i++) {
        byteBounded.recordError(StateError('payload-$i ${'x' * 120}'), null);
      }
      await byteBounded.flush();

      final file = File(p.join(byteDir.path, diagnosticLogFileName));
      expect(await file.exists(), isTrue);
      expect(await file.length(), lessThanOrEqualTo(600));
      expect(byteBounded.entryCount, lessThan(10));
      expect(byteBounded.exportText(), contains('payload-10'));
    });

    test('clear removes in-memory entries and deletes disk file', () async {
      final store = DiagnosticLogStore(
        versionProvider: () => 'v1.5.1',
        platformProvider: () => 'android',
      );
      await store.attachStorage(directory: tempDir);
      store.recordError(StateError('temporary failure'), null);
      await store.flush();
      final file = File(p.join(tempDir.path, diagnosticLogFileName));
      expect(await file.exists(), isTrue);

      await store.clear();
      expect(store.entryCount, 0);
      expect(store.exportText(), isEmpty);
      expect(await file.exists(), isFalse);
    });

    test('swallows disk I/O errors without throwing', () async {
      // Create a regular file where a directory is expected so writing inside
      // it fails with FileSystemException.
      final blockingFile = File(p.join(tempDir.path, 'not_a_dir'));
      await blockingFile.writeAsString('occupied');

      final store = DiagnosticLogStore(
        versionProvider: () => 'v1.5.1',
        platformProvider: () => 'android',
      );
      await store.attachStorage(directory: Directory(blockingFile.path));
      expect(
        () => store.recordError(StateError('must not crash'), null),
        returnsNormally,
      );
      await expectLater(store.flush(), completes);
      expect(store.entryCount, 1);
    });

    test(
      'installDiagnosticErrorHandlers records Flutter and platform errors',
      () {
        final originalFlutterHandler = FlutterError.onError;
        final originalPlatformHandler = PlatformDispatcher.instance.onError;
        addTearDown(() {
          FlutterError.onError = originalFlutterHandler;
          PlatformDispatcher.instance.onError = originalPlatformHandler;
          resetDiagnosticErrorHandlersStateForTest();
        });

        var flutterForwarded = 0;
        var platformForwarded = 0;
        FlutterError.onError = (_) {
          flutterForwarded++;
        };
        PlatformDispatcher.instance.onError = (_, _) {
          platformForwarded++;
          return true;
        };

        final store = DiagnosticLogStore(
          versionProvider: () => 'v1.5.1',
          platformProvider: () => 'android',
        );
        installDiagnosticErrorHandlers(
          store: store,
          forceReinstallForTest: true,
        );

        FlutterError.onError!(
          FlutterErrorDetails(
            exception: StateError('flutter boom password=secret'),
            stack: StackTrace.current,
          ),
        );
        final handled = PlatformDispatcher.instance.onError!(
          ArgumentError('platform boom cookie=sid'),
          StackTrace.current,
        );

        expect(handled, isTrue);
        expect(flutterForwarded, 1);
        expect(platformForwarded, 1);
        expect(store.entryCount, 2);
        expect(store.exportText(), contains('flutter boom'));
        expect(store.exportText(), contains('platform boom'));
        expect(store.exportText(), isNot(contains('secret')));
        expect(store.exportText(), isNot(contains('sid')));
      },
    );
  });
}
