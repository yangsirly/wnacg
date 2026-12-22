import 'tag_engine.dart';

/// Precomputed actual-interest labels, excluding pool-wide metadata. No IO.
class TagExposurePlan {
  final TagPreferenceProfile profile;
  final Set<String> _ordered;
  final Set<String> _ubiquitous = <String>{};

  TagExposurePlan(this.profile, Iterable<Iterable<String>> labels)
      : _ordered = profile.orderedTags.map(profile.tagKey).toSet() {
    final rows = labels.map(_positive).toList(growable: false);
    if (rows.length < 4) return;
    final counts = <String, int>{};
    for (final row in rows) {
      for (final tag in row) {
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
    }
    for (final entry in counts.entries) {
      if (entry.value / rows.length >= 0.8) _ubiquitous.add(entry.key);
    }
  }

  List<String> _positive(Iterable<String> labels) {
    final keys = <String>{};
    for (final label in labels) {
      final key = profile.tagKey(label);
      final affinity = profile.affinityOf(label);
      if (key.isEmpty || profile.isExcluded(label) ||
          profile.isExcluded(key) || !affinity.isFinite || affinity < 0) {
        continue;
      }
      if (affinity > 0 || _ordered.contains(key)) keys.add(key);
    }
    return keys.toList(growable: false);
  }

  List<String> tags(Iterable<String> labels) => _positive(labels)
      .where((key) => !_ubiquitous.contains(key))
      .toList(growable: false);
}

/// Every actual label consumes exposure, never an alternate assigned route.
void recordTagExposure(List<String> tags, Map<String, int> exposure) {
  for (final tag in tags) {
    exposure[tag] = (exposure[tag] ?? 0) + 1;
  }
}

int maximumTagExposure(List<String> tags, Map<String, int> exposure) {
  var maximum = 0;
  for (final tag in tags) {
    final count = exposure[tag] ?? 0;
    if (count > maximum) maximum = count;
  }
  return maximum;
}

/// Lower rounds win. Exhaust themed alternatives before metadata-only fillers;
/// once capped, raise the ceiling one appearance at a time, without truncation.
int tagExposureRound(
  List<String> tags,
  Map<String, int> exposure,
  int? cap,
) {
  if (cap == null || cap <= 0) return 0;
  if (tags.isEmpty) return 0x3fffffff;
  final overflow = maximumTagExposure(tags, exposure) - cap + 1;
  return overflow > 0 ? overflow : 0;
}
