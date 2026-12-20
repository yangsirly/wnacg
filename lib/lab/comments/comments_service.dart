import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/configs/host.dart' as host_config;

import 'comments_models.dart';
import 'comments_parser.dart';

/// Function signature for loading one page of comments.
typedef ComicCommentsPageFetcher = Future<ComicCommentsPage> Function({
  required int comicId,
  required int page,
  required CommentSort sort,
});

/// Strictly validated request target derived solely from `(comicId, page, sort)`.
/// Never accepts arbitrary URLs.
class CommentRequestSpec {
  final String path;
  final Map<String, String>? queryParameters;
  final bool isFragment;

  const CommentRequestSpec({
    required this.path,
    this.queryParameters,
    required this.isFragment,
  });
}

/// Resolves the active HTTPS site origin from [host_config], falling back to
/// [host_config.defaultSiteHost] if host config has not been initialized yet.
/// Rejects non-HTTPS origins or origins with paths/queries/credentials.
String resolveActiveCommentHost([String? hostOverride]) {
  if (hostOverride != null) {
    final normalized = host_config.normalizeValidHttpsHost(hostOverride);
    if (normalized == null) {
      throw const CommentLoadException(
        CommentErrorKind.invalidRequest,
        '站点地址无效，仅允许使用已配置的 HTTPS 站点来源',
      );
    }
    return normalized;
  }

  try {
    final normalized = host_config.normalizeValidHttpsHost(host_config.host);
    if (normalized != null) {
      return normalized;
    }
  } catch (_) {
    // LateInitializationError when host_config.initHost() hasn't run in tests.
  }
  return host_config.defaultSiteHost;
}

/// Builds a strictly validated relative site path and query parameters for the
/// official comic comments endpoints:
/// - Page 1 (`hot`): `/comment-index-aid-<comicId>.html`
/// - Pagination (`page >= 2`) or alternate sort: `/?ctl=comment&act=frag&aid=<comicId>&sort=<hot|new>&page=<page>`
CommentRequestSpec buildCommentRequestSpec({
  required int comicId,
  required int page,
  required CommentSort sort,
}) {
  if (comicId <= 0) {
    throw const CommentLoadException(
      CommentErrorKind.invalidRequest,
      '作品编号无效，无法加载评论',
    );
  }
  if (page < 1) {
    throw const CommentLoadException(
      CommentErrorKind.invalidRequest,
      '评论页码无效',
    );
  }

  if (page == 1 && sort == CommentSort.hot) {
    return CommentRequestSpec(
      path: '/comment-index-aid-$comicId.html',
      isFragment: false,
    );
  }

  return CommentRequestSpec(
    path: '/',
    queryParameters: <String, String>{
      'ctl': 'comment',
      'act': 'frag',
      'aid': '$comicId',
      'sort': sort.queryValue,
      'page': '$page',
    },
    isFragment: true,
  );
}

/// Fetches and parses one page of read-only comments using the existing
/// [site.siteGet] client strategy (strict HTTPS, same-origin redirects,
/// hard timeout, anonymous GET with no cookies and no arbitrary URLs).
Future<ComicCommentsPage> fetchComicCommentsPage({
  required int comicId,
  int page = 1,
  CommentSort sort = CommentSort.hot,
  String? hostOverride,
  http.Client? client,
}) async {
  final activeHost = resolveActiveCommentHost(hostOverride);
  final spec = buildCommentRequestSpec(
    comicId: comicId,
    page: page,
    sort: sort,
  );

  final site.SiteResponse response;
  try {
    response = await site.siteGet(
      host: activeHost,
      path: spec.path,
      queryParameters: spec.queryParameters,
      headers: <String, String>{
        'Referer': '$activeHost/comment-index-aid-$comicId.html',
      },
      client: client,
    );
  } on site.SiteChallengeException {
    throw const CommentLoadException(
      CommentErrorKind.challenge,
      '站点触发人机验证或访问挑战，暂无法加载评论，请稍后重试',
    );
  } on site.SiteTimeoutException {
    throw const CommentLoadException(
      CommentErrorKind.timeout,
      '加载评论超时，请检查网络或切换分流后重试',
    );
  } on site.SiteCrossOriginException {
    throw const CommentLoadException(
      CommentErrorKind.invalidRequest,
      '评论请求发生跨站跳转，已按安全策略拦截',
    );
  } on site.SiteHttpException catch (error) {
    throw _mapHttpError(error);
  } on SocketException {
    throw const CommentLoadException(
      CommentErrorKind.network,
      '无法连接站点，请检查网络或分流设置后重试',
    );
  } on http.ClientException {
    throw const CommentLoadException(
      CommentErrorKind.network,
      '网络请求失败，请稍后重试',
    );
  } on site.SiteException {
    throw const CommentLoadException(
      CommentErrorKind.network,
      '加载评论失败，请稍后重试',
    );
  }

  return parseCommentPageHtml(
    response.body,
    page: page,
    sort: sort,
    isFragment: spec.isFragment,
  );
}

CommentLoadException _mapHttpError(site.SiteHttpException error) {
  final code = error.statusCode;
  if (code == 401) {
    return CommentLoadException(
      CommentErrorKind.permissionRestricted,
      '当前评论区需要登录或存在权限限制，暂无法查看',
      statusCode: code,
    );
  }
  if (code == 403) {
    return CommentLoadException(
      CommentErrorKind.challenge,
      '站点限制访问或需要人机验证（HTTP 403），请稍后重试',
      statusCode: code,
    );
  }
  if (code == 404) {
    return CommentLoadException(
      CommentErrorKind.notFound,
      '未找到该作品的评论区或页面已失效',
      statusCode: code,
    );
  }
  if (code == 429 || code == 503) {
    return CommentLoadException(
      CommentErrorKind.challenge,
      '站点繁忙或触发临时验证（HTTP $code），请稍后重试',
      statusCode: code,
    );
  }
  return CommentLoadException(
    CommentErrorKind.network,
    '加载评论失败（HTTP $code），请稍后重试',
    statusCode: code,
  );
}
