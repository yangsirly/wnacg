import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/jm_id_lookup.dart';
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/config_reload.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/numeric_search_source.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/search_exclusion_templates.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/comic_detail_tag_chip.dart';
import 'package:wnacg/screens/components/search_exclusion_template_sheet.dart';
import 'package:wnacg/screens/download_info_screen.dart';
import 'package:wnacg/screens/search_screen.dart';

class _InMemoryKvStore implements RecommendKvStore {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<String> read(String key) async => _values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }
}

http.Response _htmlResponse(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: const {'content-type': 'text/html; charset=utf-8'},
);

String _searchListHtml(List<({int id, String title})> items) {
  final buffer = StringBuffer()
    ..writeln('<!doctype html><html><body>')
    ..writeln('<div class="gallary_wrap"><ul class="cc">');
  for (final item in items) {
    buffer.writeln('''
  <li class="li gallary_item"><div class="pic_box">
    <a href="/photos-index-aid-${item.id}.html" title="${item.title}">
      <img src="https://t4.cdn.example.test/data/t/${item.id}/cover.webp" />
    </a>
  </div></li>''');
  }
  buffer
    ..writeln('</ul></div>')
    ..writeln(
      '<div class="f_left paginator"><span class="thispage">1</span></div>',
    )
    ..writeln('</body></html>');
  return buffer.toString();
}

const String _detailWithTagsHtml = '''
<!doctype html><html><body>
  <div class="uwconn">
    <label>分類：同人誌</label>
    <a class="tagshow" href="/albums-index-tag-NTR.html">NTR</a>
    <a class="tagshow" href="/albums-index-tag-%E7%94%9F%E8%82%89.html">生肉</a>
    <p>簡介：測試作品</p>
  </div>
  <div class="uwuinfo"><p>測試作者</p></div>
</body></html>''';

Future<void> _settleWithIo(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
  }
  await tester.pumpAndSettle();
}

void main() {
  group('SearchExclusionTemplate local store', () {
    late Directory tempDir;

    setUp(() async {
      await Directory('build').create(recursive: true);
      tempDir = await Directory('build').createTemp('wnacg_excl_tpl_unit_');
      await initStorage(root: tempDir.path);
      resetSearchExclusionTemplatesForTest();
    });

    tearDown(() async {
      resetSearchExclusionTemplatesForTest();
      await closeStorage();
      if (tempDir.existsSync()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test('parses valid JSON, skips blank names/IDs, and deduplicates tags', () {
      final parsed = parseSearchExclusionTemplates(
        jsonEncode(<Object?>[
          <String, Object?>{
            'id': 'tpl_1',
            'name': '  日常避雷  ',
            'tags': <String>['-NTR', 'ntr', '  重口  ', '""', ''],
            'updatedAtMs': 1700000000000,
          },
          <String, Object?>{
            'id': 'tpl_1',
            'name': '重复ID应忽略',
            'tags': <String>['生肉'],
            'updatedAtMs': 1700000000001,
          },
          <String, Object?>{
            'id': 'tpl_blank_name',
            'name': '   ',
            'tags': <String>['生肉'],
          },
          'not-a-map',
        ]),
      );

      expect(parsed, hasLength(1));
      expect(parsed.first.id, 'tpl_1');
      expect(parsed.first.name, '日常避雷');
      expect(parsed.first.tags, const <String>['NTR', '重口']);
      expect(parsed.first.updatedAtMs, 1700000000000);
      expect(parseSearchExclusionTemplates('not valid json'), isEmpty);
    });

    test(
      'supports create, update, addTag, delete, persistence across restart, and local backup reload',
      () async {
        expect(
          localBackupAllowedPropertyKeys.contains(
            searchExclusionTemplatesPropertyKey,
          ),
          isTrue,
        );
        expect(
          portableSettingsKeys.contains(searchExclusionTemplatesPropertyKey),
          isFalse,
        );

        expect(
          await createSearchExclusionTemplate(
            name: '   ',
            tags: const <String>['NTR'],
          ),
          isNull,
        );

        final created = await createSearchExclusionTemplate(
          name: '  日常避雷  ',
          tags: const <String>['-NTR', 'ntr', '重口'],
          now: DateTime.fromMillisecondsSinceEpoch(1000),
        );
        expect(created, isNotNull);
        expect(created!.name, '日常避雷');
        expect(created.tags, const <String>['NTR', '重口']);
        expect(created.updatedAtMs, 1000);

        final added = await addTagToSearchExclusionTemplate(
          id: created.id,
          tag: '  生肉 ',
          now: DateTime.fromMillisecondsSinceEpoch(2000),
        );
        expect(added.status, AddTagToTemplateStatus.added);
        expect(added.template!.tags, const <String>['NTR', '重口', '生肉']);
        expect(added.template!.updatedAtMs, 2000);

        final duplicate = await addTagToSearchExclusionTemplate(
          id: created.id,
          tag: 'ntr',
        );
        expect(duplicate.status, AddTagToTemplateStatus.alreadyExists);

        final updated = await updateSearchExclusionTemplate(
          id: created.id,
          name: '核心避雷',
          tags: const <String>['重口', '生肉', '重口'],
          now: DateTime.fromMillisecondsSinceEpoch(3000),
        );
        expect(updated, isNotNull);
        expect(updated!.name, '核心避雷');
        expect(updated.tags, const <String>['重口', '生肉']);
        expect(updated.updatedAtMs, 3000);

        // Restart storage and reload from SQLite properties.
        await closeStorage();
        resetSearchExclusionTemplatesForTest();
        expect(searchExclusionTemplates, isEmpty);

        await initStorage(root: tempDir.path);
        final reloaded = await initSearchExclusionTemplates();
        expect(reloaded, hasLength(1));
        expect(reloaded.first.name, '核心避雷');
        expect(reloaded.first.tags, const <String>['重口', '生肉']);

        // Simulate local backup restore followed by reloadRestoredConfigs().
        final restoredJson = jsonEncode(<Map<String, Object?>>[
          <String, Object?>{
            'id': 'restored_tpl',
            'name': '备份恢复模板',
            'tags': <String>['全彩', '无修正'],
            'updatedAtMs': 4000,
          },
        ]);
        await applyBackup(
          history: const <StorageBackupHistoryEntry>[],
          properties: <String, String>{
            searchExclusionTemplatesPropertyKey: restoredJson,
          },
        );
        await reloadRestoredConfigs(
          reloadPreferences: true,
          reloadDiscover: false,
          reloadRecommend: false,
        );
        expect(searchExclusionTemplates, hasLength(1));
        expect(searchExclusionTemplates.first.id, 'restored_tpl');
        expect(searchExclusionTemplates.first.name, '备份恢复模板');
        expect(searchExclusionTemplates.first.tags, const <String>[
          '全彩',
          '无修正',
        ]);

        // Delete template and restore it via restoreSearchExclusionTemplate.
        final deletedSnapshot = searchExclusionTemplates.first;
        expect(await deleteSearchExclusionTemplate('restored_tpl'), isTrue);
        expect(searchExclusionTemplates, isEmpty);
        expect(await deleteSearchExclusionTemplate('missing'), isFalse);

        final restored = await restoreSearchExclusionTemplate(
          deletedSnapshot,
          index: 0,
        );
        expect(restored, isNotNull);
        expect(restored!.id, 'restored_tpl');
        expect(restored.name, '备份恢复模板');
        expect(restored.tags, const <String>['全彩', '无修正']);
        expect(restored.updatedAtMs, 4000);
        expect(searchExclusionTemplates, hasLength(1));

        // Restoring an already-existing id is a no-op (no duplicates).
        final duplicateRestore = await restoreSearchExclusionTemplate(
          deletedSnapshot,
        );
        expect(duplicateRestore?.id, 'restored_tpl');
        expect(searchExclusionTemplates, hasLength(1));

        // Blank id or name is rejected.
        expect(
          await restoreSearchExclusionTemplate(
            const SearchExclusionTemplate(
              id: '   ',
              name: '无效',
              tags: <String>['NTR'],
              updatedAtMs: 0,
            ),
          ),
          isNull,
        );

        // Clean up.
        expect(await deleteSearchExclusionTemplate('restored_tpl'), isTrue);
        expect(searchExclusionTemplates, isEmpty);
      },
    );
  });

  group('SearchScreen exclusion templates widget behavior', () {
    late Directory tempDir;

    setUp(() async {
      await Directory('build').create(recursive: true);
      tempDir = await Directory('build').createTemp('wnacg_excl_tpl_widget_');
      await initStorage(root: tempDir.path);
      resetSearchExclusionTemplatesForTest();
      await creatorWatchController.load();
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.pager.toString(),
      );
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initTheme();
      await writeProperty(
        numericSearchSourcePropertyKey,
        NumericSearchSource.both.toString(),
      );
      await initNumericSearchSource();
      await host_config.initHost();
      configureJmIdLookupForTest(
        resolver: ({String? author, required String title}) async => null,
        loadProperty: (_) async => '',
        saveProperty: (_, _) async {},
      );
    });

    tearDown(() async {
      resetJmIdLookupForTest();
      resetSearchExclusionTemplatesForTest();
      site.setSiteHttpClient(null);
      site.closeSiteHttpClient();
      cache.resetImageCacheForTest();
      await closeStorage();
      if (tempDir.existsSync()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets(
      'works with Lab Recommend disabled: save active exclusions, apply template locally with 0 extra requests, undo, and manage templates',
      (tester) async {
        var requestCount = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            requestCount++;
            return _htmlResponse(
              _searchListHtml(const [
                (id: 201, title: '[汉化] 纯爱日常'),
                (id: 202, title: '[重口] 标题命中作品'),
                (id: 203, title: '缓存标签命中作品'),
                (id: 204, title: '[生肉] 日语原版'),
              ]),
            );
          }),
        );

        final tagCache = ComicTagCache(kv: _InMemoryKvStore());
        final disabledRecommend = TagRecommendController(
          store: RecommendStore(kv: _InMemoryKvStore()),
        );
        late final SearchExclusionTemplate preset;
        await tester.runAsync(() async {
          await tagCache.putMetadataBatch(host_config.host, const <
            int,
            ({List<String> tags, int? pageCount, int? favoriteCount})
          >{
            203: (tags: <String>['NTR'], pageCount: null, favoriteCount: null),
          });
          await disabledRecommend.ensureOptInLoaded();
          preset = (await createSearchExclusionTemplate(
            name: '日常避雷',
            tags: const <String>['重口', 'NTR'],
          ))!;
        });
        expect(disabledRecommend.isEnabled, isFalse);

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '同人志',
              tagCache: tagCache,
              recommendController: disabledRecommend,
            ),
          ),
        );
        await _settleWithIo(tester);

        expect(requestCount, 1);
        expect(find.text('[汉化] 纯爱日常'), findsOneWidget);
        expect(find.text('[重口] 标题命中作品'), findsOneWidget);
        expect(find.text('缓存标签命中作品'), findsOneWidget);

        // Open exclusion bar via AppBar filter icon.
        await tester.tap(find.byKey(searchExclusionFilterActionKey));
        await tester.pumpAndSettle();

        expect(find.byKey(searchExclusionChipBarKey), findsOneWidget);
        expect(find.byKey(searchExclusionTemplateStripKey), findsOneWidget);
        expect(find.text('排除模板'), findsOneWidget);
        expect(find.text('日常避雷 (2)'), findsOneWidget);
        expect(find.byKey(searchExclusionManageTemplatesKey), findsOneWidget);
        expect(find.byKey(searchExclusionMenuButtonKey), findsOneWidget);
        // Redundant 套用偏好排除 chip is never rendered on Row 1.
        expect(
          find.byKey(searchExclusionImportPreferencesChipKey),
          findsNothing,
        );
        // Secondary actions live inside the 模板与偏好 menu, not directly on Row 1.
        expect(find.byKey(searchExclusionSaveTemplateChipKey), findsNothing);
        expect(
          find.byKey(searchExclusionSaveToPreferencesChipKey),
          findsNothing,
        );

        // Tap template chip -> merges tags, filters locally with 0 extra requests, enables 撤销.
        await tester.tap(
          find.byKey(
            ValueKey<String>('SEARCH_EXCLUSION_TEMPLATE_CHIP_${preset.id}'),
          ),
        );
        await tester.pumpAndSettle();

        expect(requestCount, 1);
        expect(find.text('-重口'), findsOneWidget);
        expect(find.text('-NTR'), findsOneWidget);
        expect(find.text('[重口] 标题命中作品'), findsNothing);
        expect(find.text('缓存标签命中作品'), findsNothing);
        expect(find.text('[汉化] 纯爱日常'), findsOneWidget);
        expect(find.text('已隐藏 2 项'), findsOneWidget);
        expect(find.byKey(searchExclusionUndoKey), findsOneWidget);

        // Open 模板与偏好 menu and tap 存为模板 to save active exclusions under a new name.
        await tester.tap(find.byKey(searchExclusionMenuButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(searchExclusionSaveTemplateChipKey), findsOneWidget);
        expect(find.text('保存为本地快捷模板'), findsOneWidget);
        expect(
          find.byKey(searchExclusionSaveToPreferencesChipKey),
          findsNothing,
        );
        await tester.tap(find.byKey(searchExclusionSaveTemplateChipKey));
        await tester.pumpAndSettle();
        expect(find.byKey(saveExclusionTemplateDialogKey), findsOneWidget);
        await tester.enterText(
          find.byKey(saveExclusionTemplateNameInputKey),
          '自定义组合',
        );
        await tester.tap(find.byKey(saveExclusionTemplateConfirmKey));
        await _settleWithIo(tester);

        expect(find.text('自定义组合 (2)'), findsOneWidget);
        expect(searchExclusionTemplates.length, 2);

        // Tap 撤销 to restore empty exclusions without refetching.
        await tester.tap(find.byKey(searchExclusionUndoKey));
        await tester.pumpAndSettle();
        expect(requestCount, 1);
        expect(find.text('[重口] 标题命中作品'), findsOneWidget);
        expect(find.text('缓存标签命中作品'), findsOneWidget);

        // Tap 管理 to open management sheet: create, rename/edit tags, delete.
        await tester.tap(find.byKey(searchExclusionManageTemplatesKey));
        await tester.pumpAndSettle();
        expect(find.byKey(manageExclusionTemplatesSheetKey), findsOneWidget);

        // Create a new template from the management sheet.
        await tester.tap(find.byKey(manageExclusionTemplatesCreateButtonKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(editExclusionTemplateNameInputKey),
          '无生肉',
        );
        await tester.enterText(
          find.byKey(editExclusionTemplateTagInputKey),
          '生肉, 机翻',
        );
        await tester.tap(find.byKey(editExclusionTemplateAddTagButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(editExclusionTemplateSaveButtonKey));
        await _settleWithIo(tester);

        final rawTemplate = searchExclusionTemplates.firstWhere(
          (t) => t.name == '无生肉',
        );
        expect(rawTemplate.tags, const <String>['生肉', '机翻']);

        // Let the create confirmation SnackBar dismiss before tapping the bottom row.
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();

        // Edit the created template (rename + remove one tag).
        await tester.tap(
          find.byKey(
            ValueKey<String>(
              'MANAGE_EXCLUSION_TEMPLATE_EDIT_${rawTemplate.id}',
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(editExclusionTemplateNameInputKey),
          '仅汉化',
        );
        await tester.tap(
          find.descendant(
            of: find.byKey(
              const ValueKey<String>('EDIT_EXCLUSION_TEMPLATE_TAG_机翻'),
            ),
            matching: find.byIcon(Icons.close),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(editExclusionTemplateSaveButtonKey));
        await _settleWithIo(tester);

        final renamed = searchExclusionTemplates.firstWhere(
          (t) => t.id == rawTemplate.id,
        );
        expect(renamed.name, '仅汉化');
        expect(renamed.tags, const <String>['生肉']);

        // Delete the original preset from the management sheet:
        // 1) Canceling the confirmation dialog keeps the template intact.
        final deletePresetBtn = find.byKey(
          ValueKey<String>('MANAGE_EXCLUSION_TEMPLATE_DELETE_${preset.id}'),
        );
        await tester.tap(deletePresetBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(deleteExclusionTemplateConfirmDialogKey),
          findsOneWidget,
        );
        expect(find.textContaining('日常避雷'), findsWidgets);
        expect(find.textContaining('共 2 个标签'), findsOneWidget);
        await tester.tap(find.byKey(deleteExclusionTemplateCancelButtonKey));
        await tester.pumpAndSettle();
        expect(searchExclusionTemplates.any((t) => t.id == preset.id), isTrue);

        // 2) Confirming deletes the template and shows a snackbar with 撤销.
        await tester.tap(deletePresetBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(deleteExclusionTemplateConfirmButtonKey));
        await _settleWithIo(tester);
        expect(searchExclusionTemplates.any((t) => t.id == preset.id), isFalse);
        expect(find.text('已删除模板「日常避雷」'), findsOneWidget);

        // 3) Tapping 撤销 restores the deleted template with its original tags.
        await tester.tap(
          find.descendant(of: find.byType(SnackBar), matching: find.text('撤销')),
        );
        await _settleWithIo(tester);
        final restoredPreset = searchExclusionTemplates.firstWhere(
          (t) => t.id == preset.id,
        );
        expect(restoredPreset.name, '日常避雷');
        expect(restoredPreset.tags, const <String>['重口', 'NTR']);

        // 4) Delete and confirm again to verify final removal.
        await tester.tap(deletePresetBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(deleteExclusionTemplateConfirmButtonKey));
        await _settleWithIo(tester);
        expect(searchExclusionTemplates.any((t) => t.id == preset.id), isFalse);

        // Close sheet and verify SearchScreen reflects the updates.
        Navigator.of(
          tester.element(find.byKey(manageExclusionTemplatesSheetKey)),
        ).pop();
        await tester.pumpAndSettle();
        expect(find.text('仅汉化 (1)'), findsOneWidget);
        expect(find.text('日常避雷 (2)'), findsNothing);
      },
    );

    testWidgets(
      'hides empty template strip and groups template/preference actions into 模板与偏好 menu when Lab Recommend is enabled',
      (tester) async {
        site.setSiteHttpClient(
          MockClient(
            (_) async => _htmlResponse(
              _searchListHtml(const [(id: 301, title: '[汉化] 普通作品')]),
            ),
          ),
        );

        final kv = _InMemoryKvStore();
        final store = RecommendStore(kv: kv);
        final recommendController = TagRecommendController(store: store);
        await tester.runAsync(() async {
          await recommendController.setEnabled(true);
          await recommendController.applyImportedTags(
            orderedTags: const <String>[],
            excludedTags: const <String>['重口'],
          );
        });

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '同人志 -NTR',
              recommendController: recommendController,
            ),
          ),
        );
        await _settleWithIo(tester);

        // Zero saved templates -> template strip is completely hidden.
        expect(find.byKey(searchExclusionTemplateStripKey), findsNothing);
        expect(find.text('暂无模板'), findsNothing);
        // Redundant 套用偏好排除 chip is removed from Row 1.
        expect(
          find.byKey(searchExclusionImportPreferencesChipKey),
          findsNothing,
        );
        expect(find.textContaining('套用偏好排除'), findsNothing);
        expect(find.byKey(searchExclusionMenuButtonKey), findsOneWidget);

        // Open 模板与偏好 overflow menu to reach secondary actions and passive status.
        await tester.tap(find.byKey(searchExclusionMenuButtonKey));
        await tester.pumpAndSettle();

        expect(find.byKey(searchExclusionSaveTemplateChipKey), findsOneWidget);
        expect(find.text('保存为本地快捷模板'), findsOneWidget);
        expect(
          find.byKey(searchExclusionSaveToPreferencesChipKey),
          findsOneWidget,
        );
        expect(find.text('全局隐藏，自动生效'), findsOneWidget);
        expect(
          find.byKey(searchExclusionManageTemplatesMenuItemKey),
          findsOneWidget,
        );
        expect(find.text('已自动套用 1 条阅读偏好'), findsOneWidget);
        expect(
          find.byKey(searchExclusionAdjustPreferencesMenuItemKey),
          findsOneWidget,
        );
        expect(find.text('调整偏好'), findsOneWidget);
      },
    );

    testWidgets(
      'ComicInfoScreen tag long-press shows 加入排除模板 and adds to existing or new template',
      (tester) async {
        site.setSiteHttpClient(
          MockClient((_) async => _htmlResponse(_detailWithTagsHtml)),
        );

        late final SearchExclusionTemplate existing;
        await tester.runAsync(() async {
          existing = (await createSearchExclusionTemplate(
            name: '日常避雷',
            tags: const <String>['重口'],
          ))!;
        });

        await tester.pumpWidget(
          const MaterialApp(
            home: ComicInfoScreen(
              ComicSimple(id: 501, cover: '', title: '测试详情作品', favouriteId: 0),
            ),
          ),
        );
        await _settleWithIo(tester);

        final ntrTag = find.widgetWithText(ComicDetailTagChip, 'NTR');
        expect(ntrTag, findsOneWidget);
        await tester.longPress(ntrTag);
        await tester.pumpAndSettle();

        expect(find.byKey(comicDetailTagSheetAddTemplateKey), findsOneWidget);
        await tester.tap(find.byKey(comicDetailTagSheetAddTemplateKey));
        await _settleWithIo(tester);

        expect(find.byKey(addTagToTemplateDialogKey), findsOneWidget);
        expect(find.text('日常避雷 (1)'), findsOneWidget);

        // Tap existing template to add NTR.
        await tester.tap(
          find.byKey(
            ValueKey<String>('ADD_TAG_TO_TEMPLATE_OPTION_${existing.id}'),
          ),
        );
        await _settleWithIo(tester);

        expect(find.text('已将「NTR」加入模板「日常避雷」'), findsOneWidget);
        final updated = searchExclusionTemplates.firstWhere(
          (t) => t.id == existing.id,
        );
        expect(updated.tags, const <String>['重口', 'NTR']);

        // Long-press second tag and create a new template inline.
        final rawTag = find.widgetWithText(ComicDetailTagChip, '生肉');
        await tester.longPress(rawTag);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(comicDetailTagSheetAddTemplateKey));
        await _settleWithIo(tester);

        await tester.enterText(
          find.byKey(addTagToTemplateNewNameInputKey),
          '语言过滤',
        );
        await tester.tap(find.byKey(addTagToTemplateCreateButtonKey));
        await _settleWithIo(tester);

        expect(find.text('已新建模板「语言过滤」并加入「生肉」'), findsOneWidget);
        final created = searchExclusionTemplates.firstWhere(
          (t) => t.name == '语言过滤',
        );
        expect(created.tags, const <String>['生肉']);
      },
    );

    testWidgets(
      'DownloadInfoScreen tag long-press shows 加入排除模板 and saves tag locally',
      (tester) async {
        final busy = ValueNotifier<bool>(false);
        addTearDown(busy.dispose);

        final dto = ComicDownloadDto(
          host: 'https://offline.invalid',
          id: 9001,
          title: '离线漫画详情测试',
          cover: '',
          status: downloads_backend.downloadStatusSuccess,
          coverDownload: false,
          fetchedInfo: true,
          fetchPage: true,
          pageCount: 10,
          pageDown: 10,
          deleting: false,
          coverPath: '',
        );
        final info = ComicDownloadInfoDto(
          host: 'https://offline.invalid',
          id: 9001,
          title: '离线漫画详情测试',
          cover: '',
          status: downloads_backend.downloadStatusSuccess,
          coverDownload: false,
          pageCount: 10,
          pageDown: 10,
          deleting: false,
          labels: const <String>['同人誌'],
          tags: const <String>['纯爱'],
          description: '离线测试简介',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: DownloadInfoScreen(
              dto,
              downloadBusyForTest: busy,
              loadDownloadInfoForTest: (_) async => info,
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        final tagFinder = find.widgetWithText(ComicDetailTagChip, '纯爱');
        await tester.ensureVisible(tagFinder);
        await tester.pump();
        await tester.longPress(tagFinder);
        await tester.pumpAndSettle();

        expect(find.byKey(comicDetailTagSheetAddTemplateKey), findsOneWidget);
        await tester.tap(find.byKey(comicDetailTagSheetAddTemplateKey));
        await _settleWithIo(tester);

        expect(find.byKey(addTagToTemplateDialogKey), findsOneWidget);
        await tester.enterText(
          find.byKey(addTagToTemplateNewNameInputKey),
          '离线模板',
        );
        await tester.tap(find.byKey(addTagToTemplateCreateButtonKey));
        await _settleWithIo(tester);

        expect(find.text('已新建模板「离线模板」并加入「纯爱」'), findsOneWidget);
        expect(
          searchExclusionTemplates.any(
            (t) => t.name == '离线模板' && t.tags.contains('纯爱'),
          ),
          isTrue,
        );
      },
    );
  });
}
