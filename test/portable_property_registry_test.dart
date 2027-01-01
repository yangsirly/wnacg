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
      'imageCacheMaxMb',
      'lab_reading_stats_enabled_v1',
      'androidDisplayMode',
      'appOrientation',
      'dragRegionLock',
      'readerOrientation',
      'search_exclusion_templates_v1',
    };
    const expectedSyncOnlyKeys = <String>{
      'recommend_tombstones_v1',
      'cloud_sync_device_meta_v1',
      'lab_shared_reading_lists_meta_v1',
    };

    test('registry counts and shared key coverage match specification', () {
      expect(deviceLocalUpdateKeys, {
        'app_update.cached_release',
        'app_update.last_prompted_version',
        'app_update.auto_check',
        'app_update.last_checked_at',
        'app_update.ignored_version',
      });
      expect(
        deviceLocalUpdateKeys.intersection(cloudSyncSettingsKeys),
        isEmpty,
      );
      expect(
        deviceLocalUpdateKeys.intersection(deviceLocalBackupPropertyKeys),
        isEmpty,
      );
      expect(portableSettingsKeys.length, 68);
      expect(portableThemeKeys.length, 4);
      expect(portableThemeKeys, contains(portableThemeModeKey));
      expect(deviceLocalBackupPropertyKeys, expectedDeviceLocalKeys);
      expect(portableSettingsKeys, contains(numericSearchSourcePropertyKey));
      expect(portableSettingsKeys, contains('appearance.pure_black_dark_mode'));
      expect(
        portableSettingsKeys,
        containsAll(<String>[
          'full_screen_show_battery',
          'full_screen_show_clock',
          'pagedAutoTurnInterval',
          'readerAutoMarginTrimPaged',
          'readerEinkFlashColor',
          'readerEinkFlashDurationMs',
          'readerEinkFlashEnabled',
          'readerEinkFlashInterval',
          'readerFilterCustomEnabled',
          'readerFilterCustomRed',
          'readerFilterCustomGreen',
          'readerFilterCustomBlue',
          'readerFilterCustomAlpha',
          'readerFilterCustomBlendMode',
          'readerInvertWidePageSplit',
          'readerLandscapeZoom',
          'readerNavigatePan',
          'readerRotateWidePages',
          'readerScaleType',
          'readerShowChapterTransition',
          'readerSplitWidePages',
          'readerTapZoneInvert',
          'readerTapZonePreset',
          'readerTapZoneShowOverlayOnStart',
          'readerZoomStart',
          'webtoonAutoScrollSpeed',
          'webtoonPageGap',
          'webtoonScrollHideToolbar',
        ]),
      );
      expect(cloudSyncSettingsKeys, same(portableSettingsKeys));
      expect(cloudSyncReadablePropertyKeys.length, 84);
      expect(localBackupAllowedPropertyKeys.length, 88);
      expect(
        localBackupAllowedPropertyKeys,
        contains(portableDiscoveryStateKey),
      );
    });

    test(
      'recommend schema key sets stay identical across RecommendStore, portable registry, and local backup',
      () {
        expect(localBackupRecommendV1RootKeys, same(recommendSchemaV1RootKeys));
        expect(localBackupRecommendV2RootKeys, same(recommendSchemaV2RootKeys));
        expect(
          localBackupRecommendV2StyleKeys,
          same(recommendSchemaV2StyleKeys),
        );
        expect(recommendSchemaV1RootKeys, contains('imp'));
        expect(recommendSchemaV2StyleKeys, contains('imp'));
      },
    );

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
        portableRecommendTombstonesKey,
        cloudSyncDeviceMetaKey,
        cloudSyncListsMetaKey,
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
