import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/comic_reader_override.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_wide_page.dart';
import 'package:wnacg/configs/two_page_single_cover.dart';
import 'package:wnacg/screens/components/reader_wide_page_layout.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Wide-page detection and single-page virtual slot mapping', () {
    test('detects wide pages using aspect ratio threshold', () {
      expect(isWidePageSize(const Size(1200, 1000)), isTrue);
      expect(isWidePageSize(const Size(1150, 1000)), isTrue);
      expect(isWidePageSize(const Size(1149, 1000)), isFalse);
      expect(isWidePageSize(const Size(800, 1200)), isFalse);
      expect(isWidePageSize(const Size(0, 1000)), isFalse);
      expect(isWidePageSize(const Size(1000, 0)), isFalse);
      expect(isWidePageSize(null), isFalse);
    });

    test('builds LTR virtual slots with left half before right half', () {
      final slots = buildSinglePageGallerySlots(
        pageCount: 3,
        widePages: const <int>{1},
        splitWidePages: true,
        direction: ReaderDirection.leftToRight,
        invertSplit: false,
      );

      expect(slots.length, 4);
      expect(slots[0].pageIndex, 0);
      expect(slots[0].half, WidePageHalf.full);
      expect(slots[1].pageIndex, 1);
      expect(slots[1].half, WidePageHalf.left);
      expect(slots[2].pageIndex, 1);
      expect(slots[2].half, WidePageHalf.right);
      expect(slots[3].pageIndex, 2);
      expect(slots[3].half, WidePageHalf.full);
    });

    test('builds RTL virtual slots with right half before left half', () {
      final slots = buildSinglePageGallerySlots(
        pageCount: 3,
        widePages: const <int>{1},
        splitWidePages: true,
        direction: ReaderDirection.rightToLeft,
        invertSplit: false,
      );

      expect(slots.length, 4);
      expect(slots[1].pageIndex, 1);
      expect(slots[1].half, WidePageHalf.right);
      expect(slots[2].pageIndex, 1);
      expect(slots[2].half, WidePageHalf.left);
    });

    test('invertSplit flips half order in both LTR and RTL', () {
      final ltrInverted = buildSinglePageGallerySlots(
        pageCount: 2,
        widePages: const <int>{0},
        splitWidePages: true,
        direction: ReaderDirection.leftToRight,
        invertSplit: true,
      );
      expect(ltrInverted[0].half, WidePageHalf.right);
      expect(ltrInverted[1].half, WidePageHalf.left);

      final rtlInverted = buildSinglePageGallerySlots(
        pageCount: 2,
        widePages: const <int>{0},
        splitWidePages: true,
        direction: ReaderDirection.rightToLeft,
        invertSplit: true,
      );
      expect(rtlInverted[0].half, WidePageHalf.left);
      expect(rtlInverted[1].half, WidePageHalf.right);
    });

    test('returns 1:1 slots when splitWidePages is false', () {
      final slots = buildSinglePageGallerySlots(
        pageCount: 3,
        widePages: const <int>{0, 1, 2},
        splitWidePages: false,
        direction: ReaderDirection.rightToLeft,
        invertSplit: false,
      );
      expect(slots.length, 3);
      for (var i = 0; i < 3; i++) {
        expect(slots[i].pageIndex, i);
        expect(slots[i].half, WidePageHalf.full);
      }
    });

    test('anchors canonical page index to the first slot of that page', () {
      final slots = buildSinglePageGallerySlots(
        pageCount: 4,
        widePages: const <int>{1},
        splitWidePages: true,
        direction: ReaderDirection.rightToLeft,
        invertSplit: false,
      );
      expect(gallerySlotIndexForCanonicalPage(slots, 0), 0);
      expect(gallerySlotIndexForCanonicalPage(slots, 1), 1);
      expect(
        gallerySlotIndexForCanonicalPage(
          slots,
          1,
          preferredHalf: WidePageHalf.left,
        ),
        2,
      );
      expect(gallerySlotIndexForCanonicalPage(slots, 2), 3);
      expect(gallerySlotIndexForCanonicalPage(slots, 3), 4);
    });

    test('labels split halves and gates portrait auto-rotation', () {
      expect(widePageHalfBadgeLabel(WidePageHalf.left), '跨页左半');
      expect(widePageHalfBadgeLabel(WidePageHalf.right), '跨页右半');
      expect(widePageHalfBadgeLabel(WidePageHalf.full), isNull);

      expect(
        shouldRotateWidePageInPortrait(
          rotateWidePages: true,
          splitWidePages: false,
          isWide: true,
          viewport: const Size(400, 800),
        ),
        isTrue,
      );
      // Disabled when split is active.
      expect(
        shouldRotateWidePageInPortrait(
          rotateWidePages: true,
          splitWidePages: true,
          isWide: true,
          viewport: const Size(400, 800),
        ),
        isFalse,
      );
      // Disabled in landscape viewport.
      expect(
        shouldRotateWidePageInPortrait(
          rotateWidePages: true,
          splitWidePages: false,
          isWide: true,
          viewport: const Size(800, 400),
        ),
        isFalse,
      );
      // Disabled for non-wide image.
      expect(
        shouldRotateWidePageInPortrait(
          rotateWidePages: true,
          splitWidePages: false,
          isWide: false,
          viewport: const Size(400, 800),
        ),
        isFalse,
      );
    });

    test('maps persisted wide-page flags onto ReaderWidePageMode with split precedence', () {
      expect(
        resolveReaderWidePageMode(
          splitWidePages: false,
          rotateWidePages: false,
        ),
        ReaderWidePageMode.keep,
      );
      expect(
        resolveReaderWidePageMode(
          splitWidePages: true,
          rotateWidePages: false,
        ),
        ReaderWidePageMode.split,
      );
      expect(
        resolveReaderWidePageMode(
          splitWidePages: false,
          rotateWidePages: true,
        ),
        ReaderWidePageMode.rotate,
      );
      // Legacy both-true config maps to split, matching shouldRotateWidePageInPortrait.
      expect(
        resolveReaderWidePageMode(
          splitWidePages: true,
          rotateWidePages: true,
        ),
        ReaderWidePageMode.split,
      );
    });

    test('normalizeSinglePageWideGalleryStamp ignores inactive flags', () {
      // When split is off and rotate is off, toggling invert or widePageCount causes zero churn.
      final keepBase = normalizeSinglePageWideGalleryStamp(
        splitWidePages: false,
        invertWideSplit: false,
        rotateWidePages: false,
        widePageCount: 0,
      );
      final keepInvertTrue = normalizeSinglePageWideGalleryStamp(
        splitWidePages: false,
        invertWideSplit: true,
        rotateWidePages: false,
        widePageCount: 5,
      );
      expect(keepInvertTrue, keepBase);

      // When split is on, toggling rotateWidePages causes zero churn, while invert changes stamp.
      final splitBase = normalizeSinglePageWideGalleryStamp(
        splitWidePages: true,
        invertWideSplit: false,
        rotateWidePages: false,
        widePageCount: 2,
      );
      final splitRotateTrue = normalizeSinglePageWideGalleryStamp(
        splitWidePages: true,
        invertWideSplit: false,
        rotateWidePages: true,
        widePageCount: 2,
      );
      final splitInvertTrue = normalizeSinglePageWideGalleryStamp(
        splitWidePages: true,
        invertWideSplit: true,
        rotateWidePages: false,
        widePageCount: 2,
      );
      expect(splitRotateTrue, splitBase);
      expect(splitInvertTrue, isNot(splitBase));

      // When rotate is on and split is off, toggling invert causes zero churn.
      final rotateBase = normalizeSinglePageWideGalleryStamp(
        splitWidePages: false,
        invertWideSplit: false,
        rotateWidePages: true,
        widePageCount: 2,
      );
      final rotateInvertTrue = normalizeSinglePageWideGalleryStamp(
        splitWidePages: false,
        invertWideSplit: true,
        rotateWidePages: true,
        widePageCount: 2,
      );
      expect(rotateInvertTrue, rotateBase);
    });
  });

  group('Two-page spread pairing with wide pages', () {
    test('promotes wide pages to solo spreads without single cover', () {
      // Pages: 0(N), 1(N), 2(W), 3(N), 4(N), 5(N)
      // Spreads: [0,1], [2], [3,4], [5]
      const wide = <int>{2};
      expect(twoPageSpreadCount(6, singleCover: false, widePages: wide), 4);
      expect(
        twoPageSpreadPages(0, 6, singleCover: false, widePages: wide),
        <int>[0, 1],
      );
      expect(
        twoPageSpreadPages(1, 6, singleCover: false, widePages: wide),
        <int>[2],
      );
      expect(
        twoPageSpreadPages(2, 6, singleCover: false, widePages: wide),
        <int>[3, 4],
      );
      expect(
        twoPageSpreadPages(3, 6, singleCover: false, widePages: wide),
        <int>[5],
      );

      expect(twoPageToSpread(0, 6, singleCover: false, widePages: wide), 0);
      expect(twoPageToSpread(1, 6, singleCover: false, widePages: wide), 0);
      expect(twoPageToSpread(2, 6, singleCover: false, widePages: wide), 1);
      expect(twoPageToSpread(3, 6, singleCover: false, widePages: wide), 2);
      expect(twoPageToSpread(5, 6, singleCover: false, widePages: wide), 3);
      expect(
        twoPageSpreadFirstPage(2, 6, singleCover: false, widePages: wide),
        3,
      );
    });

    test(
      'handles wide page interrupting an unpaired normal page with single cover',
      () {
        // Single cover: [0], then 1(N) before 2(W) -> [1], [2], [3,4]
        const wide = <int>{2};
        expect(twoPageSpreadCount(5, singleCover: true, widePages: wide), 4);
        expect(
          twoPageSpreadPages(0, 5, singleCover: true, widePages: wide),
          <int>[0],
        );
        expect(
          twoPageSpreadPages(1, 5, singleCover: true, widePages: wide),
          <int>[1],
        );
        expect(
          twoPageSpreadPages(2, 5, singleCover: true, widePages: wide),
          <int>[2],
        );
        expect(
          twoPageSpreadPages(3, 5, singleCover: true, widePages: wide),
          <int>[3, 4],
        );
      },
    );
  });

  group('Wide-page config persistence and per-comic overrides', () {
    Directory? tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wnacg_wide_page_test_');
      await initStorage(root: tempDir!.path);
      resetReaderWidePageConfigForTest();
      resetComicReaderOverridesForTest();
    });

    tearDown(() async {
      resetReaderWidePageConfigForTest();
      resetComicReaderOverridesForTest();
      await closeStorage();
      if (tempDir != null && tempDir!.existsSync()) {
        await tempDir!.delete(recursive: true);
      }
    });

    test('persists global wide-page flags and per-comic overrides', () async {
      await initReaderWidePageConfig();
      await initComicReaderOverrides();
      expect(readerSplitWidePages.value, isFalse);
      expect(readerInvertWidePageSplit.value, isFalse);
      expect(readerRotateWidePages.value, isFalse);

      await setReaderSplitWidePages(true);
      await setReaderInvertWidePageSplit(true);
      await setReaderRotateWidePages(true);

      resetReaderWidePageConfigForTest();
      await reloadReaderWidePageConfig();
      expect(readerSplitWidePages.value, isTrue);
      expect(readerInvertWidePageSplit.value, isTrue);
      expect(readerRotateWidePages.value, isTrue);

      await setComicReaderSplitWidePagesOverride(42, false);
      await setComicReaderInvertWidePageSplitOverride(42, false);
      await setComicReaderRotateWidePagesOverride(42, false);

      final effective = resolveReaderSettingsForComic(42);
      expect(effective.splitWidePages, isFalse);
      expect(effective.invertWidePageSplit, isFalse);
      expect(effective.rotateWidePages, isFalse);

      resetComicReaderOverridesForTest();
      await initComicReaderOverrides();
      final reloaded = resolveReaderSettingsForComic(42);
      expect(reloaded.splitWidePages, isFalse);
      expect(reloaded.invertWidePageSplit, isFalse);
      expect(reloaded.rotateWidePages, isFalse);

      await clearComicReaderOverride(42);
      final cleared = resolveReaderSettingsForComic(42);
      expect(cleared.splitWidePages, isTrue);
      expect(cleared.invertWidePageSplit, isTrue);
      expect(cleared.rotateWidePages, isTrue);
    });
  });
}
