import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart'
    show recommendRankedListKey;

/// Reveals a lazily built action/card in the recommendation list.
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
  final scrollable = find
      .descendant(
        of: find.byKey(recommendRankedListKey),
        matching: find.byType(Scrollable),
      )
      .first;
  final revealTarget = target.evaluate().isNotEmpty
      ? target
      : (fallback ?? target);
  if (revealTarget.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      revealTarget,
      delta,
      scrollable: scrollable,
      maxScrolls: 80,
    );
  }
  await tester.ensureVisible(revealTarget);
  await tester.pumpAndSettle();
}
