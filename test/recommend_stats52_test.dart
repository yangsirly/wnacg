import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/recommend/recommend_stats.dart';

void main() {
  test('is default off and ignores generated suggestions until enabled', () {
    final stats = RecommendStats();

    stats.observeSuggestions(const <int>[1, 2], generation: stats.generation);
    expect(stats.snapshot.enabled, isFalse);
    expect(stats.snapshot.exposures, 0);
    expect(stats.openSuggestion(1), isNull);

    stats.setEnabled(true);
    final generation = stats.generation;
    stats.observeSuggestions(const <int>[1, 1, 2], generation: generation);
    expect(stats.snapshot.exposures, 2);
    expect(stats.snapshot.openings, 0);
  });

  test('counts only one confirmed outcome per current recommendation path', () {
    final stats = RecommendStats();
    stats.setEnabled(true);
    stats.observeSuggestions(const <int>[42], generation: stats.generation);

    final attribution = stats.openSuggestion(42);
    expect(attribution, isNotNull);
    expect(stats.snapshot.openings, 1);
    expect(attribution!.confirmFavorite(workId: 42), isTrue);
    expect(attribution.confirmFavorite(workId: 42), isFalse);
    expect(attribution.confirmCompletion(workId: 42), isTrue);
    expect(attribution.confirmCompletion(workId: 42), isFalse);

    final snapshot = stats.snapshot;
    expect(snapshot.favorites, 1);
    expect(snapshot.completions, 1);
    expect(snapshot.openingRatio, 1.0);
    expect(snapshot.favoriteRatio, 1.0);
    expect(snapshot.completionRatio, 1.0);
  });

  test('rejects unobserved work and stale or closed attribution', () {
    final stats = RecommendStats();
    stats.setEnabled(true);
    stats.observeSuggestions(const <int>[7], generation: stats.generation);
    final attribution = stats.openSuggestion(7)!;

    attribution.close();
    expect(attribution.confirmFavorite(workId: 7), isFalse);
    expect(stats.openSuggestion(8), isNull);
    expect(stats.snapshot.openings, 1);

    stats.observeSuggestions(const <int>[8], generation: stats.generation);
    final second = stats.openSuggestion(8)!;
    stats.reset();
    expect(second.confirmCompletion(workId: 8), isFalse);
    expect(stats.snapshot.exposures, 0);
    expect(stats.snapshot.openings, 0);
  });

  test('scope change clears counts but keeps explicit opt-in', () {
    final stats = RecommendStats();
    stats.setEnabled(true);
    stats.setScope('host-a\u0000session-a\u0000default');
    stats.observeSuggestions(const <int>[1], generation: stats.generation);
    expect(stats.snapshot.exposures, 1);

    stats.setScope('host-b\u0000session-b\u0000default');
    expect(stats.snapshot.enabled, isTrue);
    expect(stats.snapshot.exposures, 0);
    expect(stats.snapshot.openings, 0);
  });

  test('filter hook excludes works before exposure attribution', () {
    final stats = RecommendStats();
    stats.setEnabled(true);
    stats.observeSuggestions(
      const <int>[1, 2, 3],
      generation: stats.generation,
      isAccepted: (workId) => workId.isOdd,
    );
    expect(stats.snapshot.exposures, 2);
    expect(stats.openSuggestion(2), isNull);
    expect(stats.openSuggestion(3), isNotNull);
  });

  test('old generation and memory cap do not backfill or evict for recounting', () {
    final stats = RecommendStats();
    stats.setEnabled(true);
    final oldGeneration = stats.generation;
    stats.reset();
    stats.observeSuggestions(const <int>[1], generation: oldGeneration);
    expect(stats.snapshot.exposures, 0);

    final generation = stats.generation;
    stats.observeSuggestions(
      List<int>.generate(maxRecommendStatsWorks + 20, (index) => index + 1),
      generation: generation,
    );
    expect(stats.snapshot.exposures, maxRecommendStatsWorks);
    expect(stats.snapshot.limitReached, isTrue);
  });
}
