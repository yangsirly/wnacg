import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/configs/numeric_search_source.dart';
import 'package:wnacg/lab/discover/creator_watch.dart'
    show creatorWatchStorageKeyForScope;
import 'package:wnacg/lab/discover/discover_models.dart' show DiscoverSource;
import 'package:wnacg/lab/discover/discover_store.dart'
    show DiscoverRuleRepository;
import 'package:wnacg/lab/recommend/discovery_state_store.dart'
    show discoveryStateStorageKeyForScope;
import 'package:wnacg/lab/recommend/recommend_store.dart'
    show recommendStorageKeyForScope;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('portable property registry allowlist deltas', () {
    const expectedDeviceLocalKeys = <String>{
      'androidDisplayMode',
      'appOrientation',
      'dragRegionLock',
    };
    const expectedSyncOnlyKeys = <String>{
      'cloud_sync_device_meta_v1',
      'lab_shared_reading_lists_meta_v1',
      'lab_discovery_state_v1',
    };

    test('registry counts and shared key coverage match specification', () {
      expect(portableSettingsKeys.length, 48);
      expect(portableThemeKeys.length, 3);
      expect(deviceLocalBackupPropertyKeys, expectedDeviceLocalKeys);
      expect(portableSettingsKeys, contains(numericSearchSourcePropertyKey));
      expect(
        portableSettingsKeys,
        containsAll(<String>[
          'readerAutoMarginTrimPaged',
          'readerInvertWidePageSplit',
          'readerRotateWidePages',
          'readerScaleType',
          'readerSplitWidePages',
          'readerTapZoneInvert',
          'readerTapZonePreset',
          'readerTapZoneShowOverlayOnStart',
          'readerZoomStart',
        ]),
      );
      expect(cloudSyncSettingsKeys, same(portableSettingsKeys));
      expect(cloudSyncReadablePropertyKeys.length, 61);
      expect(localBackupAllowedPropertyKeys.length, 61);
    });

    test('exact delta between cloud sync and local backup allowlists', () {
      expect(
        localBackupAllowedPropertyKeys,
        contains(numericSearchSourcePropertyKey),
      );
      expect(
        cloudSyncReadablePropertyKeys,
        contains(numericSearchSourcePropertyKey),
      );

      expect(
        localBackupAllowedPropertyKeys.difference(
          cloudSyncReadablePropertyKeys,
        ),
        expectedDeviceLocalKeys,
      );
      expect(
        cloudSyncReadablePropertyKeys.difference(
          localBackupAllowedPropertyKeys,
        ),
        expectedSyncOnlyKeys,
      );

      expect(
        localBackupAllowedPropertyKeys.intersection(expectedSyncOnlyKeys),
        isEmpty,
      );
      expect(
        cloudSyncReadablePropertyKeys.intersection(expectedDeviceLocalKeys),
        isEmpty,
      );
    });

    test(
      'account-scoped key resolver and physicalToLogical map cover all 5 lab keys',
      () {
        const scopedLogicalKeys = <String>[
          portableRecommendKey,
          portableDiscoverUpdatesKey,
          portableDiscoverRankKey,
          portableCreatorWatchKey,
          portableDiscoveryStateKey,
          numericSearchSourcePropertyKey,
        ];

        // Guest scope keeps unscoped keys.
        for (final key in scopedLogicalKeys) {
          expect(physicalPropertyKeyForLogical(key), key);
          expect(cloudSyncPhysicalPropertyKeyForLogical(key), key);
        }

        const scope = 'user_42';
        expect(
          physicalPropertyKeyForLogical(
            portableRecommendKey,
            accountScope: scope,
          ),
          recommendStorageKeyForScope(scope),
        );
        expect(
          physicalPropertyKeyForLogical(
            portableDiscoverUpdatesKey,
            accountScope: scope,
          ),
          DiscoverRuleRepository.storageKeyFor(
            DiscoverSource.updates,
            accountScope: scope,
          ),
        );
        expect(
          physicalPropertyKeyForLogical(
            portableDiscoverRankKey,
            accountScope: scope,
          ),
          DiscoverRuleRepository.storageKeyFor(
            DiscoverSource.rank,
            accountScope: scope,
          ),
        );
        expect(
          physicalPropertyKeyForLogical(
            portableCreatorWatchKey,
            accountScope: scope,
          ),
          creatorWatchStorageKeyForScope(scope),
        );
        expect(
          physicalPropertyKeyForLogical(
            portableDiscoveryStateKey,
            accountScope: scope,
          ),
          discoveryStateStorageKeyForScope(scope),
        );
        expect(
          physicalPropertyKeyForLogical(
            numericSearchSourcePropertyKey,
            accountScope: scope,
          ),
          numericSearchSourcePropertyKey,
        );

        final mapped = physicalToLogicalPropertyKeyMap(
          scopedLogicalKeys,
          accountScope: scope,
        );
        expect(mapped.length, scopedLogicalKeys.length);
        for (final key in scopedLogicalKeys) {
          final physical = physicalPropertyKeyForLogical(
            key,
            accountScope: scope,
          );
          expect(
            cloudSyncPhysicalPropertyKeyForLogical(key, accountScope: scope),
            physical,
          );
          expect(mapped[physical], key);
        }
      },
    );
  });

  group('LocalBackupEngine portable key behavior', () {
    late Directory root;
    const engine = LocalBackupEngine();

    setUp(() async {
      root = await Directory.systemTemp.createTemp('wnacg-registry-backup-');
      await storage.initStorage(root: root.path);
    });

    tearDown(() async {
      await storage.closeStorage();
      if (root.existsSync()) {
        await root.delete(recursive: true);
      }
    });

    test(
      'exports and restores numeric_search_source and device-local keys while excluding sync-only keys',
      () async {
        await storage.writeProperty(
          numericSearchSourcePropertyKey,
          'NumericSearchSource.jmOnly',
        );
        await storage.writeProperty('androidDisplayMode', '120hz');
        await storage.writeProperty('appOrientation', 'portrait');
        await storage.writeProperty('dragRegionLock', 'true');
        await storage.writeProperty(cloudSyncDeviceMetaKey, '{"v":1}');
        await storage.writeProperty(cloudSyncListsMetaKey, '{"v":1}');
        await storage.writeProperty(cloudSyncDiscoveryStateKey, '{"v":1}');

        final bytes = await engine.exportBackup(
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.localPreferences,
          },
        );
        final decoded = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
        final exported = (decoded['properties'] as Map).cast<String, String>();

        expect(
          exported[numericSearchSourcePropertyKey],
          'NumericSearchSource.jmOnly',
        );
        expect(exported['androidDisplayMode'], '120hz');
        expect(exported['appOrientation'], 'portrait');
        expect(exported['dragRegionLock'], 'true');
        expect(exported.containsKey(cloudSyncDeviceMetaKey), isFalse);
        expect(exported.containsKey(cloudSyncListsMetaKey), isFalse);
        expect(exported.containsKey(cloudSyncDiscoveryStateKey), isFalse);

        await storage.writeProperty(
          numericSearchSourcePropertyKey,
          'NumericSearchSource.wnacgOnly',
        );
        final preview = await engine.previewBackup(bytes);
        await engine.restoreBackup(
          preview,
          confirmed: true,
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.localPreferences,
          },
        );
        expect(
          await storage.readProperty(numericSearchSourcePropertyKey),
          'NumericSearchSource.jmOnly',
        );
      },
    );

    test('previewBackup rejects sync-only metadata keys', () async {
      for (final syncOnlyKey in const <String>[
        cloudSyncDeviceMetaKey,
        cloudSyncListsMetaKey,
        cloudSyncDiscoveryStateKey,
      ]) {
        final raw = utf8.encode(
          jsonEncode(<String, Object?>{
            'format': 'wnacg-local-backup',
            'v': localBackupFormatVersion,
            'createdAt': 1700000000000,
            'history': const <Object?>[],
            'properties': <String, String>{syncOnlyKey: '{"v":1}'},
          }),
        );
        await expectLater(
          engine.previewBackup(raw),
          throwsA(isA<FormatException>()),
          reason: 'local backup must reject sync-only key $syncOnlyKey',
        );
      }
    });
  });
}
