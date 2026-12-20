import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/site.dart';
import 'package:wnacg/basic/entities.dart';

const _liveHost = 'https://www.wnacg.buzz';
const _sampleAid = 413056;
const _redirectCodes = <int>{301, 302, 303, 307, 308};

class _VerifyError implements Exception {
  final String code;
  const _VerifyError(this.code);
}

Future<void> main(List<String> args) async {
  final live = args.contains('--live');
  final dirs = args.where((a) => !a.startsWith('-')).toList();
  if (args.any((a) => a.startsWith('-') && a != '--live') || dirs.length > 1 || (!live && dirs.isEmpty)) {
    stderr.writeln('Usage: dart run tool/verify_guest.dart [samples_dir] [--live]');
    exitCode = 2;
    return;
  }
  final baseUri = normalizeSiteHost(_liveHost);
  var stage = 'init';
  try {
    if (dirs.isNotEmpty) { _verifyOffline(dirs.first, baseUri, (s) => stage = s); }
    if (live) { await _verifyLive(baseUri, (s) => stage = s); }
  } catch (e) {
    final err = e is _VerifyError ? e.code : (e is SiteHttpException ? 'SiteHttpException(${e.statusCode})' : '${e.runtimeType}');
    stderr.writeln('FAIL stage=$stage error=$err');
    exitCode = 1;
  }
}

void _verifyOffline(String dir, Uri baseUri, void Function(String) onStage) {
  FetchComicResult readList(String stage, String file, int page) {
    onStage(stage);
    return parseComicListHtml(_readSample(dir, file), baseUri: baseUri, pageNumber: page);
  }
  final p1 = readList('offline_p1', 'www.wnacg.buzz.html', 1);
  _check(p1.comics.length == 20, 'p1_count');
  final p20 = readList('offline_p20', 'albums-index-page-20.html', 20);
  _check(p20.comics.length == 20 && p20.maxPage >= 21, 'p20_invalid');
  final p21 = readList('offline_p21', 'albums-index-page-21.html', 21);
  _check(p21.comics.length == 20 && p21.maxPage >= 21, 'p21_invalid');
  onStage('offline_dedup');
  final paged = [...p1.comics, ...p20.comics, ...p21.comics];
  final uniqueIds = paged.map((c) => c.id).toSet();
  _check(uniqueIds.length == 60, 'duplicate_ids');
  _check(paged.every((c) => c.id > 0 && _isHttpsImg(c.cover, baseUri)), 'invalid_cover');
  final rank = readList('offline_rank', 'albums-favorite_ranking.html', 1);
  _check(rank.comics.isNotEmpty && rank.comics.map((c) => c.id).toSet().length == rank.comics.length, 'rank_invalid');
  _check(rank.comics.every((c) => c.id > 0 && _isHttpsImg(c.cover, baseUri)), 'rank_cover');
  onStage('offline_detail');
  final detailHtml = _readSample(dir, 'photos-index-aid-$_sampleAid.html');
  final info = parseComicInfoHtml(detailHtml, baseUri: baseUri);
  _check(_hasInfo(info), 'detail_empty');
  onStage('offline_chapters');
  final chapters = parseComicChaptersHtml(detailHtml, comicId: _sampleAid, baseUri: baseUri);
  _check(chapters.comics.map((c) => c.id).toSet().length == chapters.comics.length, 'chapters_dup');
  _check(chapters.comics.every((c) => c.id > 0 && c.id != _sampleAid && (c.cover.isEmpty || _isHttpsImg(c.cover, baseUri))), 'chapters_invalid');
  onStage('offline_pages');
  final pages = parseComicPagesScript(_readSample(dir, 'item.txt'), baseUri: baseUri);
  _check(pages.pages.isNotEmpty && _isHttpsImg(pages.pages.first.url, baseUri), 'first_img_invalid');
  _check(pages.pages.every((pg) => _isHttpsImg(pg.url, baseUri)), 'page_img_invalid');
  stdout.writeln(
    'offline: PASS p1=${p1.comics.length} p20=${p20.comics.length} p21=${p21.comics.length} '
    'unique=${uniqueIds.length} rank=${rank.comics.length} labels=${info.comicInfo.labels.length} '
    'tags=${info.comicInfo.tags.length} uploader=${info.uploader.name.isNotEmpty ? 1 : 0} '
    'chapters=${chapters.comics.length} pages=${pages.pages.length}',
  );
}

Future<void> _verifyLive(Uri baseUri, void Function(String) onStage) async {
  final client = http.Client();
  try {
    onStage('live_list');
    final list = await fetchComic(host: _liveHost, filterName: '', filterValue: '', pageNumber: 1, client: client);
    _check(list.comics.isNotEmpty, 'live_list_empty');
    onStage('live_info');
    final info = await comicInfo(host: _liveHost, id: list.comics.first.id, client: client);
    _check(_hasInfo(info), 'live_info_empty');
    onStage('live_pages');
    final pages = await comicPages(host: _liveHost, id: list.comics.first.id, client: client);
    _check(pages.pages.isNotEmpty && _isHttpsImg(pages.pages.first.url, baseUri), 'live_first_img_invalid');
    onStage('live_image');
    final status = await _checkFirstImage(pages.pages.first.url, baseUri: baseUri, client: client);
    stdout.writeln('live: PASS list=${list.comics.length} labels=${info.comicInfo.labels.length} tags=${info.comicInfo.tags.length} pages=${pages.pages.length} imgStatus=$status');
  } finally {
    client.close();
  }
}

Future<int> _checkFirstImage(String url, {required Uri baseUri, required http.Client client}) async {
  var uri = Uri.parse(url);
  for (var hop = 0; hop <= 2; hop++) {
    _check(uri.scheme == 'https' && uri.host.isNotEmpty && uri.userInfo.isEmpty, 'img_non_https');
    final req = http.Request('GET', uri)..followRedirects = false..maxRedirects = 0..headers.addAll({'User-Agent': defaultSiteUserAgent, 'Referer': '${baseUri.origin}/', 'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8'});
    final res = await client.send(req).timeout(defaultSiteTimeout);
    await res.stream.listen((_) {}, onError: (_) {}).cancel();
    if (_redirectCodes.contains(res.statusCode)) {
      final rawLoc = res.headers['location']?.trim() ?? '';
      final loc = rawLoc.isEmpty ? null : Uri.tryParse(rawLoc);
      if (loc == null || hop >= 2) { throw const _VerifyError('img_bad_redirect'); }
      uri = uri.resolveUri(loc);
      continue;
    }
    _check(res.statusCode == 200, 'img_http_${res.statusCode}');
    final ct = (res.headers['content-type'] ?? '').split(';').first.trim().toLowerCase();
    _check(ct.startsWith('image/') && ct != 'image/svg+xml', 'img_non_image_type');
    return res.statusCode;
  }
  throw const _VerifyError('img_redirect_limit');
}

String _readSample(String dir, String name) {
  final file = File(p.join(dir, name));
  _check(file.existsSync(), 'missing_sample');
  return utf8.decode(file.readAsBytesSync(), allowMalformed: true);
}

bool _hasInfo(ComicInfoResult r) => r.comicInfo.labels.isNotEmpty || r.comicInfo.tags.isNotEmpty || r.comicInfo.description.isNotEmpty || r.uploader.name.isNotEmpty;
bool _isHttpsImg(String url, Uri baseUri) => Uri.tryParse(url)?.scheme == 'https' && normalizeSiteImageUrl(url, baseUri: baseUri) == url;
void _check(bool ok, String code) { if (!ok) { throw _VerifyError(code); } }
