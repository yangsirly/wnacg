import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/backend/convert.dart';
import 'package:wnacg/backend/favorite_import/credential_store.dart';
import 'package:wnacg/backend/favorite_import/eh_favorites.dart';
import 'package:wnacg/backend/favorite_import/import_checkpoint.dart';
import 'package:wnacg/backend/favorite_import/import_runner.dart';
import 'package:wnacg/backend/favorite_import/pica_client.dart';
import 'package:wnacg/backend/site.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/screens/components/streaming_progress_card.dart';
import 'package:wnacg/lab/share/reading_lists_screen.dart';
import 'package:wnacg/screens/batch_favorite_screen.dart';
import 'package:wnacg/screens/eh_cookie_login_screen.dart';

const Key favoriteImportScreenKey = Key('FAVORITE_IMPORT_SCREEN');
const Key ehOpenWebViewLoginKey = Key('EH_OPEN_WEBVIEW_LOGIN');
const Key ehOpenManualCookieKey = Key('EH_OPEN_MANUAL_COOKIE');
const Key favoriteImportSavedSessionCardKey = Key(
  'FAVORITE_IMPORT_SAVED_SESSION_CARD',
);
const Key favoriteImportPostSaveBannerKey = Key(
  'FAVORITE_IMPORT_POST_SAVE_BANNER',
);
const Key favoriteImportClearRecordsKey = Key('FAVORITE_IMPORT_CLEAR_RECORDS');
const Key favoriteImportSelectAllReviewFirstKey = Key(
  'FAVORITE_IMPORT_SELECT_ALL_REVIEW_FIRST',
);
const Key favoriteImportClearAllReviewKey = Key(
  'FAVORITE_IMPORT_CLEAR_ALL_REVIEW',
);

/// Pulls PicACG or E-Hentai favorites, matches them on WNACG, and saves the
/// accepted works into a local reading list. It does not write cloud favorites.
class FavoriteImportScreen extends StatefulWidget {
  const FavoriteImportScreen({
    super.key,
    this.store,
    this.credentials,
    this.lists,
    this.search,
    this.richSearch,
    this.fold,
    this.picaClient,
    this.ehClient,
    this.wait,
    this.onOpenReadingList,
    this.onImportCloudFavorites,
  });

  final ImportCheckpointStore? store;
  final ExternalCredentialStore? credentials;
  final ReadingListStore? lists;
  final ImportSearch? search;
  final ImportRichSearch? richSearch;
  final String Function(String text)? fold;
  final PicaClient? picaClient;
  final EhFavoritesClient? ehClient;
  final Future<void> Function(Duration delay)? wait;
  final Future<void> Function(BuildContext context, String listName)?
  onOpenReadingList;
  final Future<void> Function(
    BuildContext context,
    String listName,
    List<ReadingListWorkEntry> works,
  )?
  onImportCloudFavorites;

  @override
  State<FavoriteImportScreen> createState() => _FavoriteImportScreenState();
}

enum _ImportAction { none, pull, match, retry, save, forget }

enum _ImportPhaseFilter { all, pending, review, problem, ready }

class _FavoriteImportScreenState extends State<FavoriteImportScreen> {
  final TextEditingController _email = TextEditingController();
  final TextEditingController _password = TextEditingController();
  final TextEditingController _listName = TextEditingController(text: '外部收藏');

  late final ImportCheckpointStore _store =
      widget.store ??
      ImportCheckpointStore(read: readProperty, write: writeProperty);
  late final ExternalCredentialStore _credentials =
      widget.credentials ?? ExternalCredentialStore();
  late final ReadingListStore _lists =
      widget.lists ?? ReadingListStore.instance;

  static const int _maxPullPagesPerRun = 200;
  static const int _matchCheckpointSaveInterval = 5;

  String _source = 'pica';
  ImportCheckpoint? _checkpoint;
  String? _error;
  var _restoring = true;
  var _activeAction = _ImportAction.none;
  var _cancel = false;
  var _clearEpoch = 0;
  var _phaseFilter = _ImportPhaseFilter.all;
  int _matchCompleted = 0;
  int _matchTotal = 0;
  String _matchCurrentTitle = '';
  int? _pullCurrentPage;
  int? _retryingIndex;
  String _retryingQuery = '';
  int? _lastRetriedIndex;
  DateTime? _lastSingleRetryAt;
  bool _hasPicaSession = false;
  bool _hasEhSession = false;
  bool _showPicaLoginForm = false;
  bool _showEhLoginActions = false;
  ({
    String source,
    String listName,
    int addedCount,
    List<ReadingListWorkEntry> works,
  })?
  _lastSaveSummary;
  String Function(String text)? _fold;

  bool get _busy => _activeAction != _ImportAction.none;

  ImportCheckpoint? get _activeCheckpoint {
    final current = _checkpoint;
    if (current == null || current.source != _source) {
      return null;
    }
    return current;
  }

  @override
  void initState() {
    super.initState();
    _fold = widget.fold;
    unawaited(_restore());
  }

  @override
  void dispose() {
    _cancel = true;
    _email.dispose();
    _password.dispose();
    _listName.dispose();
    super.dispose();
  }

  Future<void> _refreshCredentialStatus() async {
    bool hasPica = _hasPicaSession;
    bool hasEh = _hasEhSession;
    try {
      final token = await _credentials.readPicaToken();
      hasPica = token != null && token.isNotEmpty;
    } catch (_) {
      // Keep previous value if secure storage fails transiently.
    }
    try {
      final cookie = await _credentials.readEhCookie();
      hasEh = cookie != null && cookie.isNotEmpty;
    } catch (_) {
      // Keep previous value if secure storage fails transiently.
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _hasPicaSession = hasPica;
      _hasEhSession = hasEh;
      if (!hasPica) {
        _showPicaLoginForm = false;
      }
      if (!hasEh) {
        _showEhLoginActions = false;
      }
    });
  }

  Future<void> _restore() async {
    try {
      final saved = await _store.load();
      await _refreshCredentialStatus();
      if (!mounted || saved == null) {
        return;
      }
      final normalized = applyDefaultReviewSelections(saved);
      final upgraded = !identical(normalized, saved);
      setState(() {
        _checkpoint = normalized;
        _source = normalized.source == 'eh' ? 'eh' : 'pica';
        if (normalized.listName.isNotEmpty) {
          _listName.text = normalized.listName;
        }
        if (normalized.paused && normalized.pauseReason.isNotEmpty) {
          _error = normalized.pauseReason;
        }
      });
      if (upgraded) {
        unawaited(_store.save(normalized).catchError((_) {}));
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = '读取导入进度失败，请稍后重试');
      }
    } finally {
      if (mounted) {
        setState(() => _restoring = false);
      }
    }
  }

  ImportCheckpoint _blank(String source) {
    final name = _listName.text.trim();
    return ImportCheckpoint(
      source: source,
      listName: name.isEmpty ? '外部收藏' : name,
      nextPage: source == 'eh' ? 0 : 1,
    );
  }

  Future<void> _wait(Duration delay) {
    final custom = widget.wait;
    if (custom != null) {
      return custom(delay);
    }
    return Future<void>.delayed(delay);
  }

  Future<void> _ensureFold() async {
    if (_fold != null || widget.fold != null) {
      _fold ??= widget.fold;
      return;
    }
    try {
      final converter = await loadZhConverter(ConvertDirection.t2s);
      _fold = converter.convert;
    } catch (_) {
      _fold = (text) => text;
    }
  }

  Future<List<({int id, String title})>> _search(String query) async {
    final rich = await _searchRich(query);
    return <({int id, String title})>[
      for (final hit in rich) (id: hit.id, title: hit.title),
    ];
  }

  Future<List<({int id, String title, String cover})>> _searchRich(
    String query,
  ) async {
    final injectedRich = widget.richSearch;
    if (injectedRich != null) {
      return injectedRich(query);
    }
    final injected = widget.search;
    if (injected != null) {
      final hits = await injected(query);
      return <({int id, String title, String cover})>[
        for (final hit in hits) (id: hit.id, title: hit.title, cover: ''),
      ];
    }
    final result = await searchComicPage(
      host: host,
      query: query,
      pageNumber: 1,
    );
    return <({int id, String title, String cover})>[
      for (final comic in result.page.comics)
        (id: comic.id, title: comic.title, cover: comic.cover),
    ];
  }

  Future<bool> _confirmOverwriteOtherSource(String targetSource) async {
    final other = _checkpoint;
    if (other == null || other.source == targetSource) {
      return true;
    }
    final hasProgress =
        other.items.isNotEmpty &&
        (!other.pullComplete ||
            other.paused ||
            other.items.any((item) => item.phase != ImportItemPhase.saved));
    if (!hasProgress) {
      return true;
    }
    final otherLabel = other.source == 'eh' ? 'E-Hentai' : '哔咔';
    final targetLabel = targetSource == 'eh' ? 'E-Hentai' : '哔咔';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('覆盖未完成进度？'),
        content: Text(
          '当前保存了「$otherLabel」的未完成导入进度（${other.items.length} 条）。切换到「$targetLabel」并拉取会覆盖它。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('覆盖并继续'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _saveCheckpointSafe(
    ImportCheckpoint checkpoint, {
    int? epoch,
  }) async {
    if (epoch != null && epoch != _clearEpoch) {
      return;
    }
    try {
      await _store.save(checkpoint);
    } catch (_) {
      if (mounted && (epoch == null || epoch == _clearEpoch)) {
        setState(() => _error = '保存导入进度失败，请稍后重试');
      }
      rethrow;
    }
  }

  Future<void> _clearRecords() async {
    if (_restoring || _checkpoint == null) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除导入记录？'),
        content: const Text(
          '这会取消正在进行的任务（如有），并彻底清除本机保存的导入进度和结果列表，不会影响已保存的登录凭据或我的清单。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认清除'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) {
      return;
    }
    _cancel = true;
    _clearEpoch++;
    try {
      await _store.clear();
      if (!mounted) {
        return;
      }
      setState(() {
        _checkpoint = null;
        _error = null;
        _phaseFilter = _ImportPhaseFilter.all;
        _activeAction = _ImportAction.none;
        _matchCompleted = 0;
        _matchTotal = 0;
        _matchCurrentTitle = '';
        _pullCurrentPage = null;
        _retryingIndex = null;
        _retryingQuery = '';
        _lastRetriedIndex = null;
        _lastSaveSummary = null;
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已清除导入记录')));
    } catch (_) {
      if (mounted) {
        setState(() => _error = '清除导入记录失败，请稍后重试');
      }
    }
  }

  Future<void> _forgetCurrentCredentials() async {
    if (_busy || _restoring) {
      return;
    }
    final source = _source;
    final label = source == 'eh' ? 'E-Hentai' : '哔咔';
    final hasSameSourceProgress =
        _checkpoint != null && _checkpoint!.source == source;
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('忘记 $label 登录信息'),
        content: const Text(
          '这只会删除本应用保存的当前来源凭据，不会清除 WNACG、其他来源或全局内置浏览器登录状态，也不等同于网站注销。'
          '如果准备切换外部账号，建议同时重新开始以避免混入旧条目。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          if (hasSameSourceProgress)
            TextButton(
              onPressed: () => Navigator.pop(context, 'clear_all'),
              child: const Text('忘记并清空进度'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'forget_only'),
            child: const Text('仅忘记凭据'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) {
      return;
    }
    setState(() {
      _activeAction = _ImportAction.forget;
      _error = null;
    });
    try {
      if (source == 'pica') {
        await _credentials.writePicaToken('');
      } else {
        await _credentials.clearEhCredentials();
      }
      await _refreshCredentialStatus();
      if (action == 'clear_all' && _checkpoint?.source == source) {
        await _store.clear();
        if (mounted) {
          setState(() {
            _checkpoint = null;
            _lastRetriedIndex = null;
          });
        }
      }
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('已忘记本机保存的 $label 登录信息')));
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = '清除登录信息失败，请稍后重试');
      }
    } finally {
      if (mounted) {
        setState(() => _activeAction = _ImportAction.none);
      }
    }
  }

  Future<void> _pull() async {
    if (_busy || _restoring) {
      return;
    }
    final source = _source;
    final proceed = await _confirmOverwriteOtherSource(source);
    if (!mounted || !proceed) {
      return;
    }
    setState(() {
      _activeAction = _ImportAction.pull;
      _error = null;
      _cancel = false;
    });
    try {
      if (source == 'pica') {
        await _pullPica(source);
      } else {
        await _pullEh(source);
      }
    } on PicaException catch (error) {
      await _pause(
        error.message,
        source: source,
        clearPica: error.statusCode == 401,
      );
    } on EhFavoritesException catch (error) {
      await _pause(
        error.message,
        source: source,
        clearEh: error.authExpired || error.statusCode == 401,
      );
    } catch (_) {
      if (mounted && _error == null) {
        setState(() => _error = '拉取失败，请稍后重试');
      }
    } finally {
      if (mounted) {
        setState(() {
          _activeAction = _ImportAction.none;
          _pullCurrentPage = null;
        });
      }
    }
  }

  Future<void> _pause(
    String reason, {
    required String source,
    bool clearPica = false,
    bool clearEh = false,
  }) async {
    String? storageError;
    if (clearPica) {
      try {
        await _credentials.writePicaToken('');
      } catch (_) {
        storageError = '清理哔咔凭据失败，请手动忘记登录信息';
      }
    }
    if (clearEh) {
      try {
        await _credentials.clearEhCredentials();
      } catch (_) {
        storageError = '清理 E-Hentai 凭据失败，请手动忘记登录信息';
      }
    }
    if (clearPica || clearEh) {
      await _refreshCredentialStatus();
    }
    final epoch = _clearEpoch;
    final current = _checkpoint;
    if (current != null && current.source == source) {
      final paused = current.copyWith(paused: true, pauseReason: reason);
      try {
        await _saveCheckpointSafe(paused, epoch: epoch);
        if (mounted && epoch == _clearEpoch) {
          setState(() => _checkpoint = paused);
        }
      } catch (_) {
        storageError = '保存暂停进度失败，请稍后重试';
      }
    }
    if (mounted && epoch == _clearEpoch) {
      setState(() => _error = storageError ?? reason);
    }
  }

  Future<void> _pullLoop({
    required ImportCheckpoint initial,
    required Future<
      ({
        List<({String externalId, String title, String? author})> items,
        int returnedPage,
        bool lastPage,
      })
    >
    Function(int requestedPage)
    fetchPage,
    required bool validateReturnedPage,
  }) async {
    var checkpoint = initial;
    final epoch = _clearEpoch;
    var pagesFetched = 0;
    Set<String>? previousPageIds;
    while (!checkpoint.pullComplete) {
      if (_cancel || !mounted || epoch != _clearEpoch) {
        if (epoch == _clearEpoch) {
          await _pause('已暂停', source: checkpoint.source);
        }
        return;
      }
      if (pagesFetched >= _maxPullPagesPerRun) {
        await _pause('已达到单轮安全页数上限，请稍后继续', source: checkpoint.source);
        return;
      }
      final requestedPage = checkpoint.nextPage;
      final displayPage = checkpoint.source == 'eh'
          ? requestedPage + 1
          : requestedPage;
      if (mounted && _pullCurrentPage != displayPage) {
        setState(() => _pullCurrentPage = displayPage);
      }
      final page = await fetchPage(requestedPage);
      if (_cancel || !mounted || epoch != _clearEpoch) {
        if (epoch == _clearEpoch) {
          await _pause('已暂停', source: checkpoint.source);
        }
        return;
      }
      if (validateReturnedPage && page.returnedPage != requestedPage) {
        await _pause('服务端返回页码与请求不符，已暂停', source: checkpoint.source);
        return;
      }
      if (page.items.isEmpty && !page.lastPage) {
        await _pause('拉取到异常空页，已暂停', source: checkpoint.source);
        return;
      }
      final currentPageIds = <String>{
        for (final item in page.items)
          if (item.externalId.trim().isNotEmpty) item.externalId.trim(),
      };
      if (previousPageIds != null &&
          currentPageIds.isNotEmpty &&
          currentPageIds.length == previousPageIds.length &&
          currentPageIds.containsAll(previousPageIds)) {
        await _pause('连续拉取到重复整页，已暂停', source: checkpoint.source);
        return;
      }
      previousPageIds = currentPageIds;
      checkpoint = mergePulledPage(
        checkpoint: checkpoint,
        pageItems: page.items,
        page: requestedPage,
        lastPage: page.lastPage,
      );
      await _saveCheckpointSafe(checkpoint, epoch: epoch);
      if (epoch != _clearEpoch) {
        return;
      }
      pagesFetched++;
      if (mounted) {
        setState(() => _checkpoint = checkpoint);
      }
      if (!checkpoint.pullComplete) {
        if (_cancel || !mounted || epoch != _clearEpoch) {
          if (epoch == _clearEpoch) {
            await _pause('已暂停', source: checkpoint.source);
          }
          return;
        }
        await _wait(favoriteImportGap);
        if (_cancel || !mounted || epoch != _clearEpoch) {
          if (epoch == _clearEpoch) {
            await _pause('已暂停', source: checkpoint.source);
          }
          return;
        }
      }
    }
  }

  Future<void> _pullPica(String source) async {
    final client = widget.picaClient ?? PicaClient();
    final switchingAccount =
        _showPicaLoginForm && _email.text.trim().isNotEmpty;
    var token = switchingAccount ? null : await _credentials.readPicaToken();
    if (!mounted || _cancel) {
      return;
    }
    if (token == null || token.isEmpty) {
      token = await client.signIn(email: _email.text, password: _password.text);
      if (!mounted || _cancel) {
        return;
      }
      try {
        await _credentials.writePicaToken(token);
      } catch (_) {
        if (mounted) {
          setState(() => _error = '保存哔咔登录信息失败，请重试');
        }
        return;
      }
      if (!mounted || _cancel) {
        return;
      }
      _password.clear();
      if (mounted) {
        setState(() {
          _hasPicaSession = true;
          _showPicaLoginForm = false;
        });
      }
    }
    var checkpoint = _checkpoint?.source == 'pica'
        ? _checkpoint!
        : _blank(source);
    if (checkpoint.pullComplete || checkpoint.nextPage < 1) {
      checkpoint = checkpoint.copyWith(nextPage: 1, pullComplete: false);
    }
    await _pullLoop(
      initial: checkpoint,
      validateReturnedPage: true,
      fetchPage: (requestedPage) async {
        final page = await client.favorites(token: token!, page: requestedPage);
        return (
          items: <({String externalId, String title, String? author})>[
            for (final comic in page.comics)
              (externalId: comic.id, title: comic.title, author: comic.author),
          ],
          returnedPage: page.page,
          lastPage: page.page >= page.pages,
        );
      },
    );
  }

  Future<void> _openEhWebViewLogin() async {
    if (_busy || _restoring) {
      return;
    }
    final loggedIn = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(builder: (_) => const EhCookieLoginScreen()),
    );
    if (!mounted || loggedIn == null || loggedIn.isEmpty) {
      return;
    }
    try {
      await _credentials.writeEhCookie(loggedIn);
      await _refreshCredentialStatus();
      if (mounted) {
        setState(() {
          _error = null;
          _showEhLoginActions = false;
        });
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已保存 E-Hentai 登录 Cookie')));
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = '保存 E-Hentai 登录信息失败，请重试');
      }
    }
  }

  Future<void> _openEhManualCookieImport() async {
    if (_busy || _restoring) {
      return;
    }
    final existing = await _credentials.readEhCredentials();
    if (!mounted) {
      return;
    }
    final credentials = await showEhManualCookieDialog(
      context,
      initial: existing,
    );
    if (!mounted || credentials == null) {
      return;
    }
    try {
      await _credentials.writeEhCredentials(credentials);
      await _refreshCredentialStatus();
      if (mounted) {
        setState(() {
          _error = null;
          _showEhLoginActions = false;
        });
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已保存 E-Hentai 登录 Cookie')));
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = '保存 E-Hentai 登录信息失败，请重试');
      }
    }
  }

  Future<void> _pullEh(String source) async {
    var cookie = await _credentials.readEhCookie();
    if (!mounted || _cancel) {
      return;
    }
    if (cookie == null || cookie.isEmpty) {
      final loggedIn = await Navigator.of(context).push<String>(
        MaterialPageRoute<String>(builder: (_) => const EhCookieLoginScreen()),
      );
      if (!mounted || _cancel || loggedIn == null || loggedIn.isEmpty) {
        return;
      }
      cookie = loggedIn;
      try {
        await _credentials.writeEhCookie(cookie);
      } catch (_) {
        if (mounted) {
          setState(() => _error = '保存 E-Hentai 登录信息失败，请重试');
        }
        return;
      }
      if (!mounted || _cancel) {
        return;
      }
      if (mounted) {
        setState(() {
          _hasEhSession = true;
          _showEhLoginActions = false;
        });
      }
    }
    final client = widget.ehClient ?? EhFavoritesClient();
    final resuming = _checkpoint?.source == 'eh';
    var checkpoint = resuming ? _checkpoint! : _blank(source);
    if (!resuming || checkpoint.pullComplete || checkpoint.nextPage < 0) {
      checkpoint = checkpoint.copyWith(nextPage: 0, pullComplete: false);
    }
    await _pullLoop(
      initial: checkpoint,
      validateReturnedPage: false,
      fetchPage: (requestedPage) async {
        final page = await client.fetch(cookie: cookie!, page: requestedPage);
        return (
          items: <({String externalId, String title, String? author})>[
            for (final gallery in page.galleries)
              (
                externalId: gallery.externalId,
                title: gallery.title,
                author: null,
              ),
          ],
          returnedPage: page.page,
          lastPage: requestedPage + 1 >= page.pages,
        );
      },
    );
  }

  Future<void> _match() async {
    final current = _activeCheckpoint;
    if (_busy || _restoring || current == null) {
      return;
    }
    final pendingItems = current.items
        .where((item) => item.phase == ImportItemPhase.pending)
        .toList(growable: false);
    setState(() {
      _activeAction = _ImportAction.match;
      _error = null;
      _cancel = false;
      _lastRetriedIndex = null;
      _matchCompleted = 0;
      _matchTotal = pendingItems.length;
      _matchCurrentTitle = pendingItems.isEmpty ? '' : pendingItems.first.title;
    });
    final epoch = _clearEpoch;
    try {
      await _ensureFold();
      var lastProgressCompleted = 0;
      var savedAtCompleted = 0;
      final run = await matchPending(
        checkpoint: current.copyWith(paused: false, pauseReason: ''),
        search: _search,
        richSearch: _searchRich,
        wait: _wait,
        fold: _fold,
        cancelled: () => _cancel || !mounted || epoch != _clearEpoch,
        onProgress: (progress) async {
          if (epoch != _clearEpoch) {
            return;
          }
          lastProgressCompleted = progress.completed;
          if (mounted) {
            setState(() {
              _checkpoint = progress.checkpoint;
              _matchCompleted = progress.completed;
              _matchTotal = progress.total;
              _matchCurrentTitle = progress.currentTitle;
            });
          }
          if (progress.completed - savedAtCompleted >=
              _matchCheckpointSaveInterval) {
            savedAtCompleted = progress.completed;
            await _saveCheckpointSafe(progress.checkpoint, epoch: epoch);
          }
        },
      );
      if (epoch != _clearEpoch) {
        return;
      }
      final needsFinalSave =
          run.paused ||
          current.paused ||
          lastProgressCompleted != savedAtCompleted ||
          savedAtCompleted == 0;
      if (needsFinalSave) {
        await _saveCheckpointSafe(run.checkpoint, epoch: epoch);
      }
      if (mounted && epoch == _clearEpoch) {
        setState(() {
          _checkpoint = run.checkpoint;
          _error = run.paused ? run.checkpoint.pauseReason : null;
        });
      }
    } catch (_) {
      if (mounted && epoch == _clearEpoch && _error == null) {
        setState(() => _error = '匹配失败，请稍后重试');
      }
    } finally {
      if (mounted && epoch == _clearEpoch) {
        setState(() {
          _activeAction = _ImportAction.none;
          _matchCompleted = 0;
          _matchTotal = 0;
          _matchCurrentTitle = '';
        });
      }
    }
  }

  Future<void> _saveList() async {
    final current = _activeCheckpoint;
    if (_busy || _restoring || current == null) {
      return;
    }
    setState(() {
      _activeAction = _ImportAction.save;
      _error = null;
    });
    try {
      final name = _listName.text.trim().isEmpty
          ? current.listName
          : _listName.text.trim();
      final lists = await _lists.load();
      final existing = <int>{};
      final existingWorks = <ReadingListWorkEntry>[];
      for (final list in lists) {
        if (list.name != name) {
          continue;
        }
        for (final work in list.items) {
          if (existing.add(work.id)) {
            existingWorks.add(work);
          }
        }
      }
      final plan = planListSave(current.items, existing);
      final entries = <ReadingListWorkEntry>[
        for (final item in plan.toSave)
          if (item.wnacgId != null)
            ReadingListWorkEntry(
              id: item.wnacgId!,
              title: _savedTitle(item),
              cover: _savedCover(item),
              sourceHost: _currentHost(),
              batchLabel: current.source == 'eh' ? 'E-Hentai' : '哔咔',
            ),
      ];
      if (entries.isNotEmpty) {
        await _lists.saveEntries(
          entries,
          name: name,
          sourceKind: 'favorite_import',
          batchLabel: current.source == 'eh' ? 'E-Hentai' : '哔咔',
        );
      }
      final combinedWorks = <ReadingListWorkEntry>[...existingWorks];
      final seenWorkIds = <int>{for (final w in existingWorks) w.id};
      for (final entry in entries) {
        if (seenWorkIds.add(entry.id)) {
          combinedWorks.add(entry);
        }
      }
      final saved = markSaved(
        plan.items,
        entries.map((entry) => entry.id).toSet(),
      );
      final next = current.copyWith(
        items: saved,
        listName: name,
        paused: false,
      );
      await _saveCheckpointSafe(next);
      if (mounted) {
        setState(() {
          _checkpoint = next;
          _lastSaveSummary = (
            source: current.source,
            listName: name,
            addedCount: entries.length,
            works: List<ReadingListWorkEntry>.unmodifiable(combinedWorks),
          );
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已写入「$name」：新增 ${entries.length} 部'),
            action: SnackBarAction(
              label: combinedWorks.isNotEmpty ? '导入云端收藏' : '查看清单',
              onPressed: () {
                if (combinedWorks.isNotEmpty) {
                  unawaited(_openCloudFavoriteImport(name, combinedWorks));
                } else {
                  unawaited(_openSavedReadingList(name));
                }
              },
            ),
          ),
        );
      }
    } on FormatException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (_) {
      if (mounted && _error == null) {
        setState(() => _error = '保存到清单失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() => _activeAction = _ImportAction.none);
      }
    }
  }

  String _savedTitle(ImportItem item) {
    for (final candidate in item.candidates) {
      if (candidate.id == item.wnacgId && candidate.title.trim().isNotEmpty) {
        return candidate.title.trim();
      }
    }
    return item.title;
  }

  String _savedCover(ImportItem item) {
    for (final candidate in item.candidates) {
      if (candidate.id == item.wnacgId && candidate.cover.trim().isNotEmpty) {
        return candidate.cover.trim();
      }
    }
    return '';
  }

  String _currentHost() {
    try {
      return host;
    } catch (_) {
      return '';
    }
  }

  void _choose(int index, int id) {
    final current = _activeCheckpoint;
    if (_busy ||
        _restoring ||
        current == null ||
        index < 0 ||
        index >= current.items.length) {
      return;
    }
    final items = List<ImportItem>.of(current.items);
    items[index] = chooseCandidate(items[index], id);
    final next = current.copyWith(items: items);
    setState(() => _checkpoint = next);
    unawaited(
      _store.save(next).catchError((_) {
        if (mounted) {
          setState(() => _error = '保存选择失败，请稍后重试');
        }
      }),
    );
  }

  void _clearChoice(int index) {
    final current = _activeCheckpoint;
    if (_busy ||
        _restoring ||
        current == null ||
        index < 0 ||
        index >= current.items.length) {
      return;
    }
    final items = List<ImportItem>.of(current.items);
    items[index] = clearCandidateChoice(items[index]);
    final next = current.copyWith(items: items);
    setState(() => _checkpoint = next);
    unawaited(
      _store.save(next).catchError((_) {
        if (mounted) {
          setState(() => _error = '保存选择失败，请稍后重试');
        }
      }),
    );
  }

  void _selectFirstForAllReview() {
    final current = _activeCheckpoint;
    if (_busy || _restoring || current == null) {
      return;
    }
    final next = selectFirstForAllReview(current);
    if (identical(next, current)) {
      return;
    }
    setState(() => _checkpoint = next);
    unawaited(
      _store.save(next).catchError((_) {
        if (mounted) {
          setState(() => _error = '保存选择失败，请稍后重试');
        }
      }),
    );
  }

  void _clearAllReviewSelections() {
    final current = _activeCheckpoint;
    if (_busy || _restoring || current == null) {
      return;
    }
    final next = clearAllReviewSelections(current);
    if (identical(next, current)) {
      return;
    }
    setState(() => _checkpoint = next);
    unawaited(
      _store.save(next).catchError((_) {
        if (mounted) {
          setState(() => _error = '保存选择失败，请稍后重试');
        }
      }),
    );
  }

  Future<void> _openSavedReadingList(String listName) async {
    if (!mounted) {
      return;
    }
    final custom = widget.onOpenReadingList;
    if (custom != null) {
      await custom(context, listName);
      return;
    }
    await openReadingLists(context);
  }

  Future<void> _openCloudFavoriteImport(
    String listName,
    List<ReadingListWorkEntry> works,
  ) async {
    if (!mounted || works.isEmpty) {
      return;
    }
    final custom = widget.onImportCloudFavorites;
    if (custom != null) {
      await custom(context, listName, works);
      return;
    }
    await openReadingListFavoriteImport(
      context,
      works: works,
      listName: listName,
    );
  }

  String _retryOutcomeNotice(SingleMatchResult result) {
    if (result.paused) {
      return result.pauseReason.isNotEmpty ? result.pauseReason : '已暂停，稍后可继续匹配';
    }
    final title = result.item.title;
    return switch (result.item.phase) {
      ImportItemPhase.high => '已匹配「$title」：已自动匹配，保存时自动收入',
      ImportItemPhase.review =>
        '已匹配「$title」：待确认（${result.item.candidates.length} 个候选）',
      ImportItemPhase.miss => '「$title」仍未命中，可再次改词重试',
      ImportItemPhase.failed => '「$title」重新匹配失败，请稍后重试',
      _ => '已更新「$title」匹配状态',
    };
  }

  Future<void> _retry(int index) async {
    final current = _activeCheckpoint;
    if (_busy ||
        _restoring ||
        current == null ||
        index < 0 ||
        index >= current.items.length) {
      return;
    }
    final item = current.items[index];
    final edited = await showDialog<String>(
      context: context,
      builder: (_) => _RetryQueryDialog(initialQuery: item.query),
    );
    if (!mounted || edited == null || edited.isEmpty) {
      return;
    }
    final latest = _activeCheckpoint;
    if (latest == null ||
        latest.source != current.source ||
        index < 0 ||
        index >= latest.items.length) {
      return;
    }
    final pendingItem = retryWithQuery(latest.items[index], edited);
    final pendingItems = List<ImportItem>.of(latest.items);
    pendingItems[index] = pendingItem;
    final pendingCheckpoint = latest.copyWith(
      items: pendingItems,
      paused: false,
      pauseReason: '',
    );
    setState(() {
      _activeAction = _ImportAction.retry;
      _retryingIndex = index;
      _retryingQuery = edited;
      _lastRetriedIndex = index;
      _error = null;
      _cancel = false;
      _checkpoint = pendingCheckpoint;
    });
    final epoch = _clearEpoch;
    try {
      await _saveCheckpointSafe(pendingCheckpoint, epoch: epoch);
      await _ensureFold();
      final lastRetryAt = _lastSingleRetryAt;
      if (lastRetryAt != null) {
        final elapsed = DateTime.now().difference(lastRetryAt);
        if (elapsed < favoriteImportGap) {
          await _wait(favoriteImportGap - elapsed);
        }
      }
      if (!mounted || _cancel || epoch != _clearEpoch) {
        return;
      }
      final single = await matchSingleItem(
        item: pendingItem,
        search: _search,
        richSearch: _searchRich,
        wait: _wait,
        fold: _fold,
        gap: favoriteImportGap,
        cancelled: () => _cancel || !mounted || epoch != _clearEpoch,
      );
      if (single.searched) {
        _lastSingleRetryAt = DateTime.now();
      }
      if (!mounted || epoch != _clearEpoch) {
        return;
      }
      final updatedItems = List<ImportItem>.of(pendingCheckpoint.items);
      if (!single.paused) {
        updatedItems[index] = single.item;
      }
      final updatedCheckpoint = pendingCheckpoint.copyWith(
        items: updatedItems,
        paused: single.paused,
        pauseReason: single.paused ? single.pauseReason : '',
      );
      await _saveCheckpointSafe(updatedCheckpoint, epoch: epoch);
      if (mounted && epoch == _clearEpoch) {
        setState(() {
          _checkpoint = updatedCheckpoint;
          _error = single.paused ? single.pauseReason : null;
        });
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_retryOutcomeNotice(single))));
      }
    } catch (_) {
      if (mounted && epoch == _clearEpoch && _error == null) {
        setState(() => _error = '重新匹配失败，请稍后重试');
      }
    } finally {
      if (mounted && epoch == _clearEpoch) {
        setState(() {
          _activeAction = _ImportAction.none;
          _retryingIndex = null;
          _retryingQuery = '';
        });
      }
    }
  }

  bool _matchesFilter(ImportItem item, _ImportPhaseFilter filter) {
    return switch (filter) {
      _ImportPhaseFilter.all => true,
      _ImportPhaseFilter.pending => item.phase == ImportItemPhase.pending,
      _ImportPhaseFilter.review => item.phase == ImportItemPhase.review,
      _ImportPhaseFilter.problem =>
        item.phase == ImportItemPhase.miss ||
            item.phase == ImportItemPhase.failed,
      _ImportPhaseFilter.ready =>
        item.phase == ImportItemPhase.high ||
            item.phase == ImportItemPhase.saved ||
            item.phase == ImportItemPhase.skipped,
    };
  }

  Widget _actionButtonChild({
    required bool active,
    required String activeLabel,
    required String idleLabel,
  }) {
    if (!active) {
      return Text(idleLabel);
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        const SizedBox(width: 8),
        Text(activeLabel),
      ],
    );
  }

  Widget _buildSavedSessionCard(
    BuildContext context, {
    required bool disabled,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isEh = _source == 'eh';
    final statusText = isEh
        ? '已保存 E-Hentai 登录态 · 拉取时将自动复用'
        : '已保存哔咔登录态 · 拉取时将自动复用';
    final switching = isEh ? _showEhLoginActions : _showPicaLoginForm;
    return Card(
      key: favoriteImportSavedSessionCardKey,
      elevation: 0,
      margin: EdgeInsets.zero,
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.check_circle_outline,
                  size: 18,
                  color: colors.onSurface,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    statusText,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurface,
                    ),
                  ),
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: disabled
                      ? null
                      : () => setState(() {
                          if (isEh) {
                            _showEhLoginActions = !_showEhLoginActions;
                          } else {
                            _showPicaLoginForm = !_showPicaLoginForm;
                          }
                        }),
                  child: Text(switching ? '收起登录' : '切换账号'),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: disabled ? null : _forgetCurrentCredentials,
                  child: const Text('清除凭据'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPostSaveBanner(
    BuildContext context, {
    required String listName,
    required int addedCount,
    required List<ReadingListWorkEntry> works,
    required bool disabled,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      key: favoriteImportPostSaveBannerKey,
      elevation: 0,
      margin: EdgeInsets.zero,
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '已写入「$listName」：新增 $addedCount 部',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: disabled
                      ? null
                      : () => _openSavedReadingList(listName),
                  child: const Text('查看清单'),
                ),
                FilledButton(
                  onPressed: disabled || works.isEmpty
                      ? null
                      : () => _openCloudFavoriteImport(listName, works),
                  child: const Text('一键导入云端收藏'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPhaseFilterRow(
    List<ImportItem> items,
    _ImportPhaseFilter activeFilter,
  ) {
    final totalCount = items.length;
    var pendingCount = 0;
    var reviewCount = 0;
    var problemCount = 0;
    var readyCount = 0;
    for (final item in items) {
      switch (item.phase) {
        case ImportItemPhase.pending:
          pendingCount++;
        case ImportItemPhase.review:
          reviewCount++;
        case ImportItemPhase.miss:
        case ImportItemPhase.failed:
          problemCount++;
        case ImportItemPhase.high:
        case ImportItemPhase.saved:
        case ImportItemPhase.skipped:
          readyCount++;
      }
    }
    final chips = <({_ImportPhaseFilter filter, String label})>[
      (filter: _ImportPhaseFilter.all, label: '全部 $totalCount'),
      if (pendingCount > 0)
        (filter: _ImportPhaseFilter.pending, label: '待匹配 $pendingCount'),
      (filter: _ImportPhaseFilter.review, label: '待确认 $reviewCount'),
      (filter: _ImportPhaseFilter.problem, label: '未命中/失败 $problemCount'),
      (filter: _ImportPhaseFilter.ready, label: '已就绪 $readyCount'),
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          for (var i = 0; i < chips.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            FilterChip(
              selected: activeFilter == chips[i].filter,
              label: Text(chips[i].label),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onSelected: (_) {
                setState(() {
                  _phaseFilter = chips[i].filter;
                  _lastRetriedIndex = null;
                });
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildReviewBatchActions(
    List<ImportItem> items, {
    required bool disabled,
  }) {
    var reviewWithCandidates = 0;
    var selectedReview = 0;
    for (final item in items) {
      if (item.phase == ImportItemPhase.review && item.candidates.isNotEmpty) {
        reviewWithCandidates++;
        if (item.wnacgId != null) {
          selectedReview++;
        }
      }
    }
    if (reviewWithCandidates == 0) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
      child: Wrap(
        spacing: 8,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '待确认已选 $selectedReview / $reviewWithCandidates',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          TextButton(
            key: favoriteImportSelectAllReviewFirstKey,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: disabled ? null : _selectFirstForAllReview,
            child: const Text('全部选首项'),
          ),
          if (selectedReview > 0)
            TextButton(
              key: favoriteImportClearAllReviewKey,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: disabled ? null : _clearAllReviewSelections,
              child: const Text('取消全选'),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final checkpoint = _activeCheckpoint;
    final items = checkpoint?.items ?? const <ImportItem>[];
    final disabled = _busy || _restoring;
    final colors = Theme.of(context).colorScheme;
    final hasPending = items.any(
      (item) => item.phase == ImportItemPhase.pending,
    );
    final activeFilter =
        _phaseFilter == _ImportPhaseFilter.pending && !hasPending
        ? _ImportPhaseFilter.all
        : _phaseFilter;
    final filteredEntries = <({int index, ImportItem item})>[
      for (var i = 0; i < items.length; i++)
        if (_matchesFilter(items[i], activeFilter) ||
            i == _retryingIndex ||
            i == _lastRetriedIndex)
          (index: i, item: items[i]),
    ];
    final hasSavedSession = _source == 'eh' ? _hasEhSession : _hasPicaSession;
    final postSave = _lastSaveSummary?.source == _source
        ? _lastSaveSummary
        : null;
    return Scaffold(
      key: favoriteImportScreenKey,
      appBar: AppBar(
        title: const Text('导入外部收藏'),
        actions: [
          if (!_restoring && _checkpoint != null)
            TextButton(
              key: favoriteImportClearRecordsKey,
              onPressed: _clearRecords,
              child: const Text('清除记录'),
            ),
        ],
      ),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SegmentedButton<String>(
                    segments: const <ButtonSegment<String>>[
                      ButtonSegment(value: 'pica', label: Text('哔咔')),
                      ButtonSegment(value: 'eh', label: Text('E-Hentai')),
                    ],
                    selected: <String>{_source},
                    onSelectionChanged: disabled
                        ? null
                        : (value) => setState(() {
                            _source = value.first;
                            _phaseFilter = _ImportPhaseFilter.all;
                            _error = null;
                            _showPicaLoginForm = false;
                            _showEhLoginActions = false;
                            _lastRetriedIndex = null;
                          }),
                  ),
                  if (hasSavedSession) ...[
                    const SizedBox(height: 8),
                    _buildSavedSessionCard(context, disabled: disabled),
                  ],
                  const SizedBox(height: 8),
                  TextField(
                    controller: _listName,
                    decoration: const InputDecoration(
                      labelText: '保存到清单',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  if (_source == 'pica' &&
                      (!_hasPicaSession || _showPicaLoginForm)) ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: '哔咔账号（邮箱）',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _password,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: '密码（只用于登录，不保存）',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ] else if (_source == 'eh' &&
                      (!_hasEhSession || _showEhLoginActions)) ...[
                    const SizedBox(height: 8),
                    const Text(
                      '可直接在手机内置网页登录，若遇到 Cloudflare 验证卡住，可改用粘贴 / 手动填写 Cookie。',
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          key: ehOpenWebViewLoginKey,
                          onPressed: disabled ? null : _openEhWebViewLogin,
                          icon: const Icon(Icons.login, size: 18),
                          label: const Text('网页登录'),
                        ),
                        OutlinedButton.icon(
                          key: ehOpenManualCookieKey,
                          onPressed: disabled
                              ? null
                              : _openEhManualCookieImport,
                          icon: const Icon(Icons.paste, size: 18),
                          label: const Text('粘贴 / 手动填写 Cookie'),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: disabled ? null : _pull,
                    child: _actionButtonChild(
                      active: _activeAction == _ImportAction.pull,
                      activeLabel: '拉取中…',
                      idleLabel: '拉取收藏',
                    ),
                  ),
                  const SizedBox(height: 6),
                  OutlinedButton(
                    style: _activeAction == _ImportAction.match
                        ? OutlinedButton.styleFrom(
                            disabledForegroundColor: colors.primary,
                            side: BorderSide(color: colors.primary),
                          )
                        : null,
                    onPressed: disabled || items.isEmpty ? null : _match,
                    child: _actionButtonChild(
                      active: _activeAction == _ImportAction.match,
                      activeLabel: '匹配中…',
                      idleLabel: '匹配 WNACG',
                    ),
                  ),
                  const SizedBox(height: 6),
                  FilledButton.tonal(
                    onPressed: disabled || items.isEmpty ? null : _saveList,
                    child: _actionButtonChild(
                      active: _activeAction == _ImportAction.save,
                      activeLabel: '保存中…',
                      idleLabel: '保存到我的清单',
                    ),
                  ),
                  if (postSave != null) ...[
                    const SizedBox(height: 8),
                    _buildPostSaveBanner(
                      context,
                      listName: postSave.listName,
                      addedCount: postSave.addedCount,
                      works: postSave.works,
                      disabled: disabled,
                    ),
                  ],
                  if (_activeAction == _ImportAction.pull) ...[
                    const SizedBox(height: 8),
                    StreamingProgressCard(
                      title: '正在拉取收藏 · 已获取 ${items.length} 条',
                      progress: null,
                      pausing: _cancel,
                      onPause: () => setState(() => _cancel = true),
                      statusLine: _pullCurrentPage != null
                          ? '正在获取第 $_pullCurrentPage 页 · 已自动保存进度'
                          : '已自动保存进度',
                    ),
                  ],
                  if (_activeAction == _ImportAction.match) ...[
                    const SizedBox(height: 8),
                    StreamingProgressCard(
                      title: '正在匹配 $_matchCompleted / $_matchTotal',
                      progress: _matchTotal > 0
                          ? _matchCompleted / _matchTotal
                          : null,
                      pausing: _cancel,
                      onPause: () => setState(() => _cancel = true),
                      statusLine: _matchCurrentTitle.isNotEmpty
                          ? '当前：$_matchCurrentTitle · 已自动保存进度'
                          : '已自动保存进度',
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 8),
                    Text(_error!, style: TextStyle(color: colors.error)),
                  ],
                  if (checkpoint != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      '已拉取 ${items.length} 条'
                      '${checkpoint.pullComplete ? '，拉取完成' : ''}'
                      '${checkpoint.paused ? '，已暂停' : ''}',
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (items.isNotEmpty)
            SliverPadding(
              padding: const EdgeInsets.only(top: 8),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildPhaseFilterRow(items, activeFilter),
                    _buildReviewBatchActions(items, disabled: disabled),
                  ],
                ),
              ),
            ),
          if (filteredEntries.isNotEmpty)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              sliver: SliverList.builder(
                itemCount: filteredEntries.length,
                itemBuilder: (context, listIndex) {
                  final entry = filteredEntries[listIndex];
                  return _itemTile(entry.item, entry.index);
                },
              ),
            )
          else if (items.isNotEmpty)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              sliver: SliverToBoxAdapter(
                child: Text(
                  '当前筛选下没有条目',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            )
          else
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
  }

  Widget _itemTile(ImportItem item, int index) {
    final isRetrying =
        _activeAction == _ImportAction.retry && _retryingIndex == index;
    final theme = Theme.of(context);
    return Card(
      key: ValueKey('import_item_${index}_${item.externalId}'),
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 4),
            if (isRetrying)
              Row(
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '正在按「$_retryingQuery」重新匹配…',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              )
            else
              Text(_phaseLabel(item), style: theme.textTheme.bodySmall),
            if (!isRetrying && item.phase == ImportItemPhase.review)
              for (final candidate in item.candidates)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    candidate.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: item.wnacgId == candidate.id
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.check_circle,
                              color: Theme.of(context).colorScheme.primary,
                              size: 20,
                            ),
                            TextButton(
                              onPressed: _busy || _restoring
                                  ? null
                                  : () => _clearChoice(index),
                              child: const Text('取消选中'),
                            ),
                          ],
                        )
                      : TextButton(
                          onPressed: _busy || _restoring
                              ? null
                              : () => _choose(index, candidate.id),
                          child: const Text('选择'),
                        ),
                ),
            if (!isRetrying &&
                (item.phase == ImportItemPhase.miss ||
                    item.phase == ImportItemPhase.failed))
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: _busy || _restoring ? null : () => _retry(index),
                  child: const Text('改词重试'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _phaseLabel(ImportItem item) {
    final queryHint = item.query.trim().isNotEmpty
        ? ' · 搜索词：${item.query.trim()}'
        : '';
    return switch (item.phase) {
      ImportItemPhase.pending => '待匹配',
      ImportItemPhase.high => '已自动匹配，保存时自动收入',
      ImportItemPhase.review => _reviewPhaseLabel(item),
      ImportItemPhase.miss => '未命中$queryHint',
      ImportItemPhase.saved => '已在清单',
      ImportItemPhase.skipped => '清单里已有，已跳过',
      ImportItemPhase.failed => '匹配失败$queryHint',
    };
  }

  String _reviewPhaseLabel(ImportItem item) {
    final selectedId = item.wnacgId;
    if (selectedId == null) {
      return '待确认 · 未选中（保存时跳过）';
    }
    final selectedIndex = item.candidates.indexWhere((c) => c.id == selectedId);
    if (selectedIndex >= 0) {
      return '待确认 · 已选第 ${selectedIndex + 1} 项，保存时收入（可切换或取消）';
    }
    return '待确认 · 已选择，保存时收入';
  }
}

class _RetryQueryDialog extends StatefulWidget {
  const _RetryQueryDialog({required this.initialQuery});

  final String initialQuery;

  @override
  State<_RetryQueryDialog> createState() => _RetryQueryDialogState();
}

class _RetryQueryDialogState extends State<_RetryQueryDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialQuery,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('修改搜索词'),
      content: TextField(
        controller: _controller,
        decoration: const InputDecoration(labelText: '搜索词'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: const Text('重试'),
        ),
      ],
    );
  }
}
