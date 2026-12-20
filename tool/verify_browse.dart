// Pure Dart live browse verification CLI for lib/backend/site.dart.
// Network access is disabled unless --live is passed explicitly.

import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';

const String _targetHost = 'https://www.wnacg.buzz';
const String _categoryId = '5';
const String _searchKeyword = '合集';
const List<String> _rankTypes = <String>['day', 'week', 'month'];
const int _maxDetailProbes = 5;
const int _maxHttpRequests = 16;

class VerifyEmptyListException implements Exception {
  const VerifyEmptyListException();
}

class VerifyPageMismatchException implements Exception {
  const VerifyPageMismatchException();
}

class VerifyDuplicateIdException implements Exception {
  const VerifyDuplicateIdException();
}

class VerifyInvalidComicException implements Exception {
  const VerifyInvalidComicException();
}

class VerifyIdOverlapException implements Exception {
  const VerifyIdOverlapException();
}

class VerifyNoTaggedComicException implements Exception {
  const VerifyNoTaggedComicException();
}

class VerifyPrerequisiteException implements Exception {
  const VerifyPrerequisiteException();
}

class VerifyRequestLimitException implements Exception {
  const VerifyRequestLimitException();
}

class VerifyConcurrencyException implements Exception {
  const VerifyConcurrencyException();
}

class VerifyUsageException implements Exception {
  const VerifyUsageException();
}

class _BoundedSerialClient extends http.BaseClient {
  _BoundedSerialClient({required this.maxRequests});

  final int maxRequests;
  final http.Client _inner = http.Client();
  int _requestCount = 0;
  bool _inFlight = false;

  int get requestCount => _requestCount;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_inFlight) {
      throw const VerifyConcurrencyException();
    }
    if (_requestCount >= maxRequests) {
      throw const VerifyRequestLimitException();
    }
    _inFlight = true;
    _requestCount++;
    try {
      return await _inner.send(request);
    } finally {
      _inFlight = false;
    }
  }

  @override
  void close() {
    _inner.close();
    super.close();
  }
}

class _ListStats {
  const _ListStats({
    required this.page,
    required this.maxPage,
    required this.count,
    required this.uniqueIds,
    required this.dupIds,
    required this.validIds,
    required this.validTitles,
    required this.validCovers,
  });

  final int page;
  final int maxPage;
  final int count;
  final int uniqueIds;
  final int dupIds;
  final int validIds;
  final int validTitles;
  final int validCovers;

  String toMetrics() {
    return 'page=$page max_page=$maxPage count=$count unique_ids=$uniqueIds '
        'dup_ids=$dupIds valid_titles=$validTitles valid_covers=$validCovers';
  }
}

class _TaggedComicPick {
  const _TaggedComicPick({
    required this.comicId,
    required this.tag,
  });

  final int comicId;
  final String tag;
}

class _Runner {
  int passed = 0;
  int failed = 0;
  bool aborted = false;

  void recordPass(String stage, String metrics) {
    passed++;
    stdout.writeln('[stage] $stage status=PASS $metrics');
  }

  void recordFail(String stage, Object error, {String? metrics}) {
    failed++;
    final prefix = metrics == null || metrics.isEmpty ? '' : '$metrics ';
    stdout.writeln('[stage] $stage status=FAIL $prefix${_formatError(error)}');
  }

  Future<FetchComicResult?> runListStage({
    required String stage,
    required int expectedPage,
    int minMaxPage = 1,
    int? sourceComicId,
    required Future<FetchComicResult> Function() action,
  }) async {
    if (aborted) {
      recordFail(stage, const VerifyPrerequisiteException());
      return null;
    }

    final FetchComicResult result;
    try {
      result = await action();
    } on Object catch (e) {
      if (e is site.SiteChallengeException ||
          e is VerifyRequestLimitException) {
        aborted = true;
      }
      recordFail(stage, e);
      return null;
    }

    final stats = _inspectList(result);
    final sourceSuffix = sourceComicId == null
        ? ''
        : ' source_in_p1='
            '${result.comics.any((c) => c.id == sourceComicId) ? 1 : 0}';
    final metrics = '${stats.toMetrics()}$sourceSuffix';

    try {
      _validateList(
        stats,
        expectedPage: expectedPage,
        minMaxPage: minMaxPage,
      );
      recordPass(stage, metrics);
    } on Object catch (e) {
      recordFail(stage, e, metrics: metrics);
    }
    return stats.count > 0 ? result : null;
  }

  Future<_TaggedComicPick?> runDetailWithTagStage({
    required List<int> candidateIds,
    required http.Client client,
  }) async {
    const stage = 'detail_with_tag';
    if (aborted || candidateIds.isEmpty) {
      recordFail(stage, const VerifyPrerequisiteException());
      return null;
    }

    var probes = 0;
    for (final comicId in candidateIds) {
      if (probes >= _maxDetailProbes) {
        break;
      }
      probes++;
      final ComicInfoResult info;
      try {
        info = await site.comicInfo(
          host: _targetHost,
          id: comicId,
          client: client,
        );
      } on Object catch (e) {
        if (e is site.SiteChallengeException ||
            e is VerifyRequestLimitException) {
          aborted = true;
        }
        recordFail(stage, e, metrics: 'probes=$probes');
        return null;
      }

      String? firstTag;
      for (final rawTag in info.comicInfo.tags) {
        final trimmed = rawTag.trim();
        if (trimmed.isNotEmpty) {
          firstTag = trimmed;
          break;
        }
      }

      if (firstTag != null) {
        final hasUploader = info.uploader.name.trim().isEmpty ? 0 : 1;
        recordPass(
          stage,
          'probes=$probes tags=${info.comicInfo.tags.length} '
          'labels=${info.comicInfo.labels.length} '
          'desc_len=${info.comicInfo.description.length} '
          'has_uploader=$hasUploader',
        );
        return _TaggedComicPick(comicId: comicId, tag: firstTag);
      }
    }

    recordFail(
      stage,
      const VerifyNoTaggedComicException(),
      metrics: 'probes=$probes tags=0',
    );
    return null;
  }
}

Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln('Usage: dart run tool/verify_browse.dart --live');
    return;
  }
  if (args.isEmpty) {
    stderr.writeln('[guard] status=SKIP live=0');
    stderr.writeln('Usage: dart run tool/verify_browse.dart --live');
    exitCode = 2;
    return;
  }
  if (args.length != 1 || args.first != '--live') {
    stderr.writeln(
      '[guard] status=FAIL error=${const VerifyUsageException().runtimeType}',
    );
    stderr.writeln('Usage: dart run tool/verify_browse.dart --live');
    exitCode = 2;
    return;
  }

  final client = _BoundedSerialClient(maxRequests: _maxHttpRequests);
  final runner = _Runner();

  try {
    final category5 = await runner.runListStage(
      stage: 'category_5',
      expectedPage: 1,
      action: () => site.fetchComic(
        host: _targetHost,
        filterName: 'cate',
        filterValue: _categoryId,
        pageNumber: 1,
        client: client,
      ),
    );

    final rankResults = <String, FetchComicResult?>{};
    for (final rankType in _rankTypes) {
      rankResults[rankType] = await runner.runListStage(
        stage: 'rank_$rankType',
        expectedPage: 1,
        action: () => site.rankComic(
          host: _targetHost,
          query: rankType,
          pageNumber: 1,
          client: client,
        ),
      );
    }

    _verifyRankOverlap(
      runner,
      day: rankResults['day'],
      week: rankResults['week'],
      month: rankResults['month'],
    );

    final searchP1 = await runner.runListStage(
      stage: 'search_p1',
      expectedPage: 1,
      minMaxPage: 2,
      action: () => site.searchComic(
        host: _targetHost,
        query: _searchKeyword,
        pageNumber: 1,
        client: client,
      ),
    );

    final searchP2 = await runner.runListStage(
      stage: 'search_p2',
      expectedPage: 2,
      minMaxPage: 2,
      action: () => site.searchComic(
        host: _targetHost,
        query: _searchKeyword,
        pageNumber: 2,
        client: client,
      ),
    );

    _verifySearchOverlap(runner, page1: searchP1, page2: searchP2);

    final candidateIds = _collectCandidateIds(<FetchComicResult?>[
      category5,
      searchP1,
      rankResults['day'],
      rankResults['week'],
      rankResults['month'],
    ]);

    final picked = await runner.runDetailWithTagStage(
      candidateIds: candidateIds,
      client: client,
    );

    if (picked == null) {
      runner.recordFail('tag_list', const VerifyPrerequisiteException());
    } else {
      await runner.runListStage(
        stage: 'tag_list',
        expectedPage: 1,
        sourceComicId: picked.comicId,
        action: () => site.fetchComic(
          host: _targetHost,
          filterName: 'tag',
          filterValue: picked.tag,
          pageNumber: 1,
          client: client,
        ),
      );
    }
  } finally {
    client.close();
  }

  final summaryStatus = runner.failed == 0 ? 'PASS' : 'FAIL';
  stdout.writeln(
    '[summary] status=$summaryStatus stages_passed=${runner.passed} '
    'stages_failed=${runner.failed} requests=${client.requestCount} '
    'max_requests=$_maxHttpRequests',
  );
  if (runner.failed > 0) {
    exitCode = 1;
  }
}

void _verifyRankOverlap(
  _Runner runner, {
  required FetchComicResult? day,
  required FetchComicResult? week,
  required FetchComicResult? month,
}) {
  const stage = 'rank_overlap';
  if (day == null || week == null || month == null) {
    runner.recordFail(stage, const VerifyPrerequisiteException());
    return;
  }

  final dayIds = _idSet(day);
  final weekIds = _idSet(week);
  final monthIds = _idSet(month);
  final dayWeek = dayIds.intersection(weekIds).length;
  final weekMonth = weekIds.intersection(monthIds).length;
  final dayMonth = dayIds.intersection(monthIds).length;
  final allSame =
      _sameIdSet(dayIds, weekIds) && _sameIdSet(weekIds, monthIds);
  final metrics =
      'day_week=$dayWeek week_month=$weekMonth day_month=$dayMonth '
      'all_same=${allSame ? 1 : 0}';

  if (allSame) {
    runner.recordFail(stage, const VerifyIdOverlapException(), metrics: metrics);
  } else {
    runner.recordPass(stage, metrics);
  }
}

void _verifySearchOverlap(
  _Runner runner, {
  required FetchComicResult? page1,
  required FetchComicResult? page2,
}) {
  const stage = 'search_overlap';
  if (page1 == null || page2 == null) {
    runner.recordFail(stage, const VerifyPrerequisiteException());
    return;
  }

  final p1Ids = _idSet(page1);
  final p2Ids = _idSet(page2);
  final overlap = p1Ids.intersection(p2Ids).length;
  final metrics =
      'overlap=$overlap p1_count=${p1Ids.length} p2_count=${p2Ids.length}';

  if (overlap > 0) {
    runner.recordFail(stage, const VerifyIdOverlapException(), metrics: metrics);
  } else {
    runner.recordPass(stage, metrics);
  }
}

_ListStats _inspectList(FetchComicResult result) {
  final ids = <int>{};
  var dupIds = 0;
  var validIds = 0;
  var validTitles = 0;
  var validCovers = 0;

  for (final comic in result.comics) {
    if (comic.id > 0) {
      validIds++;
    }
    if (!ids.add(comic.id)) {
      dupIds++;
    }
    if (comic.title.trim().isNotEmpty) {
      validTitles++;
    }
    if (_isValidCoverUrl(comic.cover)) {
      validCovers++;
    }
  }

  return _ListStats(
    page: result.currentPage,
    maxPage: result.maxPage,
    count: result.comics.length,
    uniqueIds: ids.length,
    dupIds: dupIds,
    validIds: validIds,
    validTitles: validTitles,
    validCovers: validCovers,
  );
}

void _validateList(
  _ListStats stats, {
  required int expectedPage,
  required int minMaxPage,
}) {
  if (stats.count == 0) {
    throw const VerifyEmptyListException();
  }
  if (stats.page != expectedPage ||
      stats.maxPage < stats.page ||
      stats.maxPage < minMaxPage) {
    throw const VerifyPageMismatchException();
  }
  if (stats.dupIds > 0) {
    throw const VerifyDuplicateIdException();
  }
  if (stats.validIds != stats.count ||
      stats.validTitles != stats.count ||
      stats.validCovers != stats.count) {
    throw const VerifyInvalidComicException();
  }
}

List<int> _collectCandidateIds(List<FetchComicResult?> sources) {
  final seen = <int>{};
  final result = <int>[];
  for (final source in sources) {
    if (source == null) {
      continue;
    }
    for (final comic in source.comics) {
      if (comic.id > 0 && seen.add(comic.id)) {
        result.add(comic.id);
      }
    }
  }
  return result;
}

Set<int> _idSet(FetchComicResult result) {
  return result.comics.map((comic) => comic.id).toSet();
}

bool _sameIdSet(Set<int> a, Set<int> b) {
  return a.length == b.length && a.containsAll(b);
}

bool _isValidCoverUrl(String cover) {
  final trimmed = cover.trim();
  if (trimmed.isEmpty) {
    return false;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null) {
    return false;
  }
  return uri.scheme == 'https' && uri.host.isNotEmpty && uri.path.isNotEmpty;
}

String _formatError(Object error) {
  if (error is site.SiteHttpException) {
    return 'error=${error.runtimeType} http_status=${error.statusCode}';
  }
  return 'error=${error.runtimeType}';
}
