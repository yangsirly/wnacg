import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/export_path_policy.dart';
import 'package:wnacg/screens/exporting_screen.dart';

void main() {
  group('Android export permission selection', () {
    test('never picks broad storage access when the version is unknown', () {
      expect(
        selectAndroidExportStoragePermission(0),
        AndroidExportStoragePermission.unknownVersion,
      );
      expect(
        selectAndroidExportStoragePermission(-1),
        AndroidExportStoragePermission.unknownVersion,
      );
      expect(
        selectAndroidExportStoragePermission(29),
        AndroidExportStoragePermission.legacyStorage,
      );
      expect(
        selectAndroidExportStoragePermission(30),
        AndroidExportStoragePermission.safScopedStorage,
      );
      expect(shouldUseAndroidSafExport(29), isFalse);
      expect(shouldUseAndroidSafExport(30), isTrue);
      expect(shouldUseAndroidSafExport(35), isTrue);
    });

    Future<(AndroidExportPermissionOutcome, List<String>)> runRequest({
      required int cachedSdkInt,
      required Future<int> Function() readSdkInt,
      AndroidExportPermissionStatus status =
          AndroidExportPermissionStatus.granted,
    }) async {
      final calls = <String>[];
      final outcome = await requestAndroidExportStoragePermission(
        cachedSdkInt: cachedSdkInt,
        readSdkInt: () {
          calls.add('read');
          return readSdkInt();
        },
        requestLegacyStorage: () async {
          calls.add('legacy');
          return status;
        },
        requestManageExternalStorage: () async {
          calls.add('manage');
          return status;
        },
      );
      return (outcome, calls);
    }

    test(
      'failed or zero version probe requests no permission at all',
      () async {
        final thrown = await runRequest(
          cachedSdkInt: 0,
          readSdkInt: () async => throw StateError('channel unavailable'),
        );
        expect(thrown.$1, AndroidExportPermissionOutcome.unknownVersion);
        expect(thrown.$2, <String>['read']);

        final zero = await runRequest(
          cachedSdkInt: 0,
          readSdkInt: () async => 0,
        );
        expect(zero.$1, AndroidExportPermissionOutcome.unknownVersion);
        expect(zero.$2, <String>['read']);
      },
    );

    test(
      'requests only the permission matching the detected version and distinguishes permanent denial',
      () async {
        final probed = await runRequest(
          cachedSdkInt: 0,
          readSdkInt: () async => 29,
        );
        expect(probed.$1, AndroidExportPermissionOutcome.granted);
        expect(probed.$2, <String>['read', 'legacy']);

        final cached = await runRequest(
          cachedSdkInt: 34,
          readSdkInt: () async => fail('cached version must not be re-probed'),
          status: AndroidExportPermissionStatus.denied,
        );
        expect(cached.$1, AndroidExportPermissionOutcome.granted);
        expect(
          cached.$2,
          isEmpty,
          reason: 'Android 11+ uses SAF and must never request broad storage',
        );

        final legacyPermDenied = await runRequest(
          cachedSdkInt: 29,
          readSdkInt: () async => fail('cached version must not be re-probed'),
          status: AndroidExportPermissionStatus.permanentlyDenied,
        );
        expect(
          legacyPermDenied.$1,
          AndroidExportPermissionOutcome.permanentlyDenied,
        );
        expect(legacyPermDenied.$2, <String>['legacy']);
      },
    );
  });

  group('Android SAF tree URI validation', () {
    test('accepts valid SAF tree URIs and rejects non-tree URIs', () {
      expect(
        isAndroidSafTreeUri(
          'content://com.android.externalstorage.documents/tree/primary%3ADownload%2Fwnacg',
        ),
        isTrue,
      );
      expect(
        isAndroidSafTreeUri(
          'content://com.android.externalstorage.documents/tree/1A2B-3C4D%3AComics',
        ),
        isTrue,
      );
      expect(isAndroidSafTreeUri(''), isFalse);
      expect(isAndroidSafTreeUri('/storage/emulated/0/Download'), isFalse);
      expect(
        isAndroidSafTreeUri(
          'content://com.android.externalstorage.documents/document/primary%3ADownload',
        ),
        isFalse,
      );
      expect(
        isAndroidSafTreeUri(
          ' content://com.android.externalstorage.documents/tree/primary%3ADownload',
        ),
        isFalse,
      );
    });

    test(
      'validateAndroidExportDirectory checks SAF tree URIs via callback',
      () async {
        const safUri =
            'content://com.android.externalstorage.documents/tree/primary%3ADownload%2Fwnacg';
        expect(
          await validateAndroidExportDirectory(
            safUri,
            checkSafTreeAccess: (_) async => true,
          ),
          ExportFolderValidationResult.valid,
        );
        expect(
          await validateAndroidExportDirectory(
            safUri,
            checkSafTreeAccess: (_) async => false,
          ),
          ExportFolderValidationResult.notFound,
        );
        expect(
          await validateAndroidExportDirectory(
            safUri,
            checkSafTreeAccess: (_) async => throw StateError('revoked'),
          ),
          ExportFolderValidationResult.invalidOrUnsafe,
        );
      },
    );
  });

  group('Android export folder path check', () {
    test('accepts shared storage roots and folders below them', () {
      for (final path in <String>[
        '/storage/emulated/0',
        '/storage/emulated/0/Download',
        '/storage/emulated/0/Download/wnacg/',
        '/sdcard/Documents',
        '/storage/self/primary/Download',
        '/storage/1A2B-3C4D',
        '/storage/1A2B-3C4D/Comics',
      ]) {
        expect(isAndroidExportDirectoryPath(path), isTrue, reason: path);
      }
    });

    test('rejects root, private, relative, traversal, and malformed paths', () {
      for (final path in <String>[
        '',
        '/',
        'Download',
        '/storage',
        '/storage/emulated',
        '/data/user/0/com.example/files',
        '/system/fonts',
        'content://com.android.externalstorage.documents/tree/primary%3ADownload',
        '/storage/emulated/0/../../data',
        '/storage/emulated/0/./Download',
        '/storage/emulated/0//Download',
        '/storage/emulated/0\\Download',
        ' /storage/emulated/0/Download',
        '/storage/emulated/0/Down\nload',
      ]) {
        expect(isAndroidExportDirectoryPath(path), isFalse, reason: path);
      }
    });

    test(
      'checks existence and resolved target with injected lookups',
      () async {
        var lookups = 0;
        Future<bool> exists(String _) async {
          lookups++;
          return true;
        }

        expect(
          await validateAndroidExportDirectory('/', directoryExists: exists),
          ExportFolderValidationResult.invalidOrUnsafe,
        );
        expect(lookups, 0, reason: 'unsafe syntax must not touch the disk');

        expect(
          await validateAndroidExportDirectory(
            '/storage/emulated/0/Missing',
            directoryExists: (_) async => false,
            resolveSymbolicLinks: (_) async => fail('must not resolve'),
          ),
          ExportFolderValidationResult.notFound,
        );
        expect(
          await validateAndroidExportDirectory(
            '/storage/emulated/0/Link',
            directoryExists: exists,
            resolveSymbolicLinks: (_) async => '/data/data/com.example',
          ),
          ExportFolderValidationResult.invalidOrUnsafe,
        );
        expect(
          await validateAndroidExportDirectory(
            '/storage/emulated/0/Download',
            directoryExists: (_) async => throw StateError('io failure'),
          ),
          ExportFolderValidationResult.invalidOrUnsafe,
        );
        expect(
          await validateAndroidExportDirectory(
            '/sdcard/Download',
            directoryExists: exists,
            resolveSymbolicLinks: (_) async => '/storage/emulated/0/Download',
          ),
          ExportFolderValidationResult.valid,
        );
      },
    );
  });

  group('Desktop export folder path check', () {
    test('accepts absolute folders, drive roots, and SAF pass-through', () {
      for (final path in <String>[
        r'C:\Users\me\Exports',
        r'E:\',
        'D:/Comics',
        '/home/me/Exports',
        r'\\server\share\Exports',
        'content://com.android.externalstorage.documents/tree/primary%3ADownload',
      ]) {
        expect(isSafeNonAndroidExportPath(path), isTrue, reason: path);
      }
    });

    test('rejects empty, root, relative, drive-relative, and traversal', () {
      for (final path in <String>[
        '',
        ' ',
        '/',
        r'\',
        'C:',
        'Exports',
        r'C:\Users\..\Windows',
        '/home/me/../../etc',
        '/home/me/Ex\tports',
      ]) {
        expect(isSafeNonAndroidExportPath(path), isFalse, reason: path);
      }
    });
  });

  group('ExportingScreen folder check messages', () {
    test(
      'maps each rejection to a plain message and passes safe folders',
      () async {
        expect(
          await describeUnsafeExportFolder('/', isAndroid: true),
          contains('无法直接写入'),
        );
        expect(
          await describeUnsafeExportFolder(
            '/storage/emulated/0/Missing',
            isAndroid: true,
            directoryExists: (_) async => false,
          ),
          contains('不存在'),
        );
        expect(
          await describeUnsafeExportFolder(
            '/storage/emulated/0/Download',
            isAndroid: true,
            directoryExists: (_) async => true,
            resolveSymbolicLinks: (path) async => path,
          ),
          isNull,
        );
        expect(
          await describeUnsafeExportFolder('Exports', isAndroid: false),
          contains('无效'),
        );
        expect(
          await describeUnsafeExportFolder(
            r'C:\Users\me\Exports',
            isAndroid: false,
          ),
          isNull,
        );
      },
    );
  });
}
