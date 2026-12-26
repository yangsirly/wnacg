import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';

ComicInfoResult _comicInfoResult() => const ComicInfoResult(
  comicInfo: ComicInfo(
    labels: <String>[],
    tags: <String>['保留标签'],
    description: '',
  ),
  uploader: Uploader(name: ''),
);

void main() {
  test(
    'deleted public details become missing tags only for 404 and 410',
    () async {
      final source = AccountOfficialFolderSource(
        comicInfoLoader: (id) async {
          if (id == 404) {
            throw const site.SiteHttpException('deleted', statusCode: 404);
          }
          if (id == 410) {
            throw const site.SiteHttpException('gone', statusCode: 410);
          }
          return _comicInfoResult();
        },
      );

      expect((await source.fetchComicMetadata(404)).tags, isEmpty);
      expect((await source.fetchComicMetadata(410)).tags, isEmpty);
      expect((await source.fetchComicMetadata(7)).tags, const <String>['保留标签']);
    },
  );

  test(
    'auth, throttling, challenge, parse, timeout, session, and cancel errors propagate',
    () async {
      final errors = <int, Object>{
        401: const site.SiteHttpException('unauthorized', statusCode: 401),
        403: const site.SiteHttpException('forbidden', statusCode: 403),
        429: const site.SiteHttpException('throttled', statusCode: 429),
        500: const site.SiteChallengeException('challenge'),
        501: const site.SiteTimeoutException('timeout'),
        502: const site.SiteParseException('parse'),
        503: const RecommendFolderSessionChangedException(),
        504: StateError('cancelled'),
      };
      final source = AccountOfficialFolderSource(
        comicInfoLoader: (id) async => throw errors[id]!,
      );

      for (final entry in errors.entries) {
        await expectLater(
          source.fetchComicMetadata(entry.key),
          throwsA(same(entry.value)),
        );
      }
    },
  );
}
