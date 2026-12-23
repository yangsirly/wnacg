import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart'
    show
        recommendEnableSwitchKey,
        recommendManageSheetButtonKey,
        recommendRankedListKey;

/// Reveals a lazily built action/card in the recommendation list or its
/// management bottom sheet.
///
/// Keep [delta] signed: positive searches toward later items, while negative
/// searches back toward earlier actions from the current scroll position.
/// [fallback] is useful when [target] is intentionally absent; the fallback
/// still reveals the same lazy action section before an absence assertion.
Future<void> revealRecommendAction(
  WidgetTester tester,
  Finder target, {
  double delta = 240,
  Finder? fallback,
}) async {
  Finder effectiveTarget() =>
      target.evaluate().isNotEmpty ? target : (fallback ?? target);

  final sheetSwitch = find.byKey(recommendEnableSwitchKey);
  if (sheetSwitch.evaluate().isNotEmpty) {
    final revealTarget = effectiveTarget();
    if (revealTarget.evaluate().isEmpty) {
      final sheetScrollable = find.byType(Scrollable).last;
      try {
        await tester.scrollUntilVisible(
          revealTarget,
          200,
          scrollable: sheetScrollable,
          maxScrolls: 40,
        );
      } on StateError {
        Navigator.of(tester.element(sheetSwitch)).pop();
        await tester.pumpAndSettle();
      }
    }
    if (effectiveTarget().evaluate().isNotEmpty) {
      await tester.ensureVisible(effectiveTarget());
      await tester.pumpAndSettle();
      return;
    }
  }

  final revealTarget = effectiveTarget();
  if (revealTarget.evaluate().isEmpty &&
      find.byKey(recommendRankedListKey).evaluate().isNotEmpty) {
    final scrollable = find
        .descendant(
          of: find.byKey(recommendRankedListKey),
          matching: find.byType(Scrollable),
        )
        .first;
    try {
      await tester.scrollUntilVisible(
        revealTarget,
        delta,
        scrollable: scrollable,
        maxScrolls: 80,
      );
    } on StateError {
      final manageButton = find.byKey(recommendManageSheetButtonKey);
      if (manageButton.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          manageButton,
          -240,
          scrollable: scrollable,
          maxScrolls: 40,
        );
      }
      await tester.ensureVisible(manageButton);
      await tester.pumpAndSettle();
      await tester.tap(manageButton);
      await tester.pumpAndSettle();
      final sheetTarget = effectiveTarget();
      if (sheetTarget.evaluate().isEmpty) {
        final sheetScrollable = find.byType(Scrollable).last;
        await tester.scrollUntilVisible(
          sheetTarget,
          200,
          scrollable: sheetScrollable,
          maxScrolls: 40,
        );
      }
    }
  }

  final finalTarget = effectiveTarget();
  await tester.ensureVisible(finalTarget);
  await tester.pumpAndSettle();
}
