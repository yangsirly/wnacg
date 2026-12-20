import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';

List<String> _exclusions(int count) => List.generate(count, (i) => 'saved-$i');

void main() {
  test(
    'preserves every saved exclusion at cap and skips new unique entries',
    () {
      final saved = _exclusions(maxRecommendExcludedTags);
      final current = RecommendImportedTags.normalized(
        orderedTags: const [],
        excludedTags: saved,
      );

      final merged = current.merge(
        newOrderedTags: const [],
        newExcludedTags: const ['newly-excluded'],
      );
      expect(merged.tags.excludedTags, saved);
      expect(merged.skippedNewExclusions, 1);
    },
  );

  test(
    'fills the last slot without counting canonical duplicates as overflow',
    () {
      final saved = _exclusions(maxRecommendExcludedTags - 1);
      final current = RecommendImportedTags.normalized(
        orderedTags: const [],
        excludedTags: saved,
      );

      final merged = current.merge(
        newOrderedTags: const [],
        newExcludedTags: const [' SAVED-0 ', 'Fresh Tag', ' fresh   tag '],
      );
      expect(merged.tags.excludedTags, [...saved, 'Fresh Tag']);
      expect(merged.skippedNewExclusions, 0);

      final overflow = current.merge(
        newOrderedTags: const [],
        newExcludedTags: const [
          ' SAVED-0 ',
          'Fresh Tag',
          ' fresh   tag ',
          'Extra Tag',
          ' EXTRA  TAG ',
        ],
      );
      expect(overflow.tags.excludedTags, [...saved, 'Fresh Tag']);
      expect(overflow.skippedNewExclusions, 1);
    },
  );

  test(
    'only admitted exclusions win over priorities; new priority order stays',
    () {
      final saved = _exclusions(maxRecommendExcludedTags - 1);
      final previousPriorities = [
        'Overflow',
        'Admitted',
        for (var i = 0; i < maxRecommendOrderedTags - 2; i++) 'priority-$i',
      ];
      final current = RecommendImportedTags.normalized(
        orderedTags: previousPriorities,
        excludedTags: saved,
      );
      final merged = current.merge(
        newOrderedTags: const [' SAVED-0 ', 'First New', 'Second New'],
        newExcludedTags: const ['ADMITTED', 'OVERFLOW'],
      );

      expect(merged.tags.excludedTags, [...saved, 'ADMITTED']);
      expect(merged.skippedNewExclusions, 1);
      expect(merged.tags.orderedTags, [
        'First New',
        'Second New',
        'Overflow',
        for (var i = 0; i < maxRecommendOrderedTags - 3; i++) 'priority-$i',
      ]);
      expect(merged.tags.orderedTags.length, maxRecommendOrderedTags);
      expect(current.orderedTags, previousPriorities);
    },
  );

  test(
    'normalized enforces case- and whitespace-insensitive exclusion priority beyond cap without raising limits',
    () {
      final overLimitExcluded = <String>[
        ..._exclusions(maxRecommendExcludedTags),
        'GURO',
        '  N T R  ',
      ];
      final normalized = RecommendImportedTags.normalized(
        orderedTags: const <String>['  guro ', 'n t r', '纯爱', '奇幻'],
        excludedTags: overLimitExcluded,
      );

      expect(normalized.excludedTags.length, maxRecommendExcludedTags);
      expect(normalized.excludedTags, _exclusions(maxRecommendExcludedTags));
      expect(normalized.orderedTags, const <String>['纯爱', '奇幻']);
    },
  );

  test(
    'planImport reports exact over-limit counts and conflicts deterministically in merge and replace without mutating current',
    () {
      final saved = _exclusions(10);
      final current = RecommendImportedTags.normalized(
        orderedTags: const <String>['纯爱'],
        excludedTags: saved,
      );
      final incomingExcluded = <String>[
        for (var i = 0; i < maxRecommendExcludedTags + 4; i++) 'new-exc-$i',
        'GURO',
      ];
      final incomingOrdered = <String>[
        '  guro ',
        'SAVED-0',
        for (var i = 0; i < maxRecommendOrderedTags + 2; i++) 'new-ord-$i',
      ];

      final mergePlan1 = current.planImport(
        newOrderedTags: incomingOrdered,
        newExcludedTags: incomingExcluded,
        replace: false,
      );
      final mergePlan2 = current.planImport(
        newOrderedTags: incomingOrdered,
        newExcludedTags: incomingExcluded,
        replace: false,
      );
      expect(mergePlan1.tags, equals(mergePlan2.tags));
      expect(mergePlan1.tags.excludedTags.length, maxRecommendExcludedTags);
      expect(mergePlan1.tags.excludedTags.take(10).toList(), equals(saved));
      expect(mergePlan1.skippedExcludedCount, 15);
      expect(mergePlan1.tags.orderedTags.length, maxRecommendOrderedTags);
      expect(mergePlan1.tags.orderedTags, isNot(contains('guro')));
      expect(mergePlan1.tags.orderedTags, isNot(contains('SAVED-0')));
      expect(mergePlan1.conflictDroppedOrderedCount, 2);
      expect(mergePlan1.skippedOrderedCount, 3);

      final replacePlan = current.planImport(
        newOrderedTags: incomingOrdered,
        newExcludedTags: incomingExcluded,
        replace: true,
      );
      expect(replacePlan.tags.excludedTags.length, maxRecommendExcludedTags);
      expect(
        replacePlan.tags.excludedTags,
        equals(incomingExcluded.sublist(0, maxRecommendExcludedTags)),
      );
      expect(replacePlan.skippedExcludedCount, 5);
      expect(replacePlan.tags.orderedTags.length, maxRecommendOrderedTags);
      expect(replacePlan.tags.orderedTags, isNot(contains('guro')));
      expect(replacePlan.tags.orderedTags.first, 'SAVED-0');
      expect(replacePlan.conflictDroppedOrderedCount, 1);
      expect(replacePlan.skippedOrderedCount, 3);

      expect(current.excludedTags, equals(saved));
      expect(current.orderedTags, equals(const <String>['纯爱']));
    },
  );
}
