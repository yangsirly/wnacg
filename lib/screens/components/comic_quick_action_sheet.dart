import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/favorite_membership.dart' as fm;
import 'package:wnacg/basic/bounded_batch_runner.dart';
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/lab/discover/creator_watch.dart'
    show parseCreatorTitleCandidates, suggestArtistFromTitle;
import 'package:wnacg/lab/discover/creator_watch_screen.dart';
import 'package:wnacg/lab/discover/discover_filter.dart'
    show DiscoverFilterMetadataIndex, discoverFilterMetadata;
import 'package:wnacg/lab/discover/discover_store.dart'
    show normalizeDiscoverOrigin;
import 'package:wnacg/lab/recommend/comic_tag_cache.dart'
    show ComicTagCache, sharedComicTagCache;
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart'
    show
        TagRecommendController,
        addExcludedTagToRecommendWithUndo,
        labTagRecommendController;
import 'package:wnacg/lab/share/reading_list_picker_sheet.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/screens/comic_info_screen.dart'
    show buildCanonicalWnacgComicUrl;
import 'package:wnacg/screens/components/favorite_folder_picker.dart';
import 'package:wnacg/screens/components/images.dart';

const Key comicQuickActionSheetKey = Key('COMIC_QUICK_ACTION_SHEET');
const Key comicQuickActionFavoriteKey = Key('COMIC_QUICK_ACTION_FAVORITE');
const Key comicQuickActionLaterKey = Key('COMIC_QUICK_ACTION_LATER');
const Key comicQuickActionReadingListKey = Key(
  'COMIC_QUICK_ACTION_READING_LIST',
);
const Key comicQuickActionDownloadKey = Key('COMIC_QUICK_ACTION_DOWNLOAD');
const Key comicQuickActionCopyKey = Key('COMIC_QUICK_ACTION_COPY');
const Key comicQuickActionSelectKey = Key('COMIC_QUICK_ACTION_SELECT');
const Key comicQuickActionHideKey = Key('COMIC_QUICK_ACTION_HIDE');
const Key comicQuickActionWatchCreatorKey = Key(
  'COMIC_QUICK_ACTION_WATCH_CREATOR',
);
const Key comicQuickActionBlockTagKey = Key('COMIC_QUICK_ACTION_BLOCK_TAG');
const Key comicQuickActionBlockTagPickerKey = Key(
  'COMIC_QUICK_ACTION_BLOCK_TAG_PICKER',
);

class OfficialFavoriteBatchResult {
  final List<ComicSimple> succeeded;
  final List<ComicSimple> failed;
  final bool cancelled;
  final bool sessionChanged;

  const OfficialFavoriteBatchResult({
    this.succeeded = const <ComicSimple>[],
    this.failed = const <ComicSimple>[],
    this.cancelled = false,
    this.sessionChanged = false,
  });

  const OfficialFavoriteBatchResult.cancelled({this.sessionChanged = false})
    : succeeded = const <ComicSimple>[],
      failed = const <ComicSimple>[],
      cancelled = true;
}

enum _OfficialFavoriteItemStatus {
  succeeded,
  failed,
  cancelledBySession,
  noLogin,
}

bool _isNoLoginFavoriteError(Object error) {
  if (error is account.AccountException) {
    return error.kind == account.AccountErrorKind.noLogin;
  }
  return false;
}

Future<void> _promptLoginForQuickFavorite(BuildContext context) async {
  if (!context.mounted) return;
  final shouldLogin = await confirmDialog(
    context,
    '需要登录',
    '登录后才能收藏到官方收藏夹，是否立即登录？',
  );
  if (shouldLogin && context.mounted) {
    await loginDialog(context);
  }
}

/// Runs the explicit two-step official favorite flow for one or more [comics].
///
/// - Always checks login state and prompts clearly when logged out.
/// - Always opens [showFavoriteFolderPicker] with no folder pre-selected.
/// - Cancels cleanly if mirror host or account session changes before or during
///   the batch.
Future<OfficialFavoriteBatchResult> runOfficialFavoriteWithFolderPicker(
  BuildContext context, {
  required List<ComicSimple> comics,
  bool Function()? isStillActive,
}) async {
  if (comics.isEmpty || !context.mounted) {
    return const OfficialFavoriteBatchResult.cancelled();
  }
  if (loginState != LoginState.success) {
    await _promptLoginForQuickFavorite(context);
    return const OfficialFavoriteBatchResult.cancelled();
  }

  final origin = host_config.host;
  final sessionVersion = loginSessionVersion;
  final observedLoginToken = loginSessionToken;
  final sessionToken =
      observedLoginToken ?? account.currentSessionToken(host: origin);

  bool stillCurrent() =>
      context.mounted &&
      (isStillActive?.call() ?? true) &&
      host_config.host == origin &&
      loginState == LoginState.success &&
      loginSessionVersion == sessionVersion &&
      loginSessionToken == observedLoginToken &&
      account.isCurrentSession(sessionToken);

  final List<FavoritesPartitionDto> partitions;
  try {
    final result = await account.favoriteFoldersForSelection(
      host: origin,
      expectedSession: sessionToken,
    );
    if (!stillCurrent()) {
      if (context.mounted) {
        defaultToast(
          context,
          host_config.host != origin ? '分流已切换，已取消本次收藏' : '登录状态已变更，已取消本次收藏',
        );
      }
      return const OfficialFavoriteBatchResult.cancelled(sessionChanged: true);
    }
    partitions = result.partitionList;
  } on account.AccountSessionChangedException {
    if (context.mounted) {
      defaultToast(context, '登录状态已变更，已取消本次收藏');
    }
    return const OfficialFavoriteBatchResult.cancelled(sessionChanged: true);
  } catch (error) {
    if (!context.mounted) {
      return const OfficialFavoriteBatchResult.cancelled();
    }
    if (!stillCurrent()) {
      defaultToast(
        context,
        host_config.host != origin ? '分流已切换，已取消本次收藏' : '登录状态已变更，已取消本次收藏',
      );
      return const OfficialFavoriteBatchResult.cancelled(sessionChanged: true);
    }
    if (_isNoLoginFavoriteError(error)) {
      await _promptLoginForQuickFavorite(context);
      return const OfficialFavoriteBatchResult.cancelled();
    }
    defaultToast(context, '加载收藏夹失败，请稍后重试');
    return const OfficialFavoriteBatchResult.cancelled();
  }

  final validFolders = partitions
      .where(isValidFavoriteFolder)
      .toList(growable: false);
  if (validFolders.isEmpty) {
    if (context.mounted) {
      defaultToast(context, '暂无可用的目标收藏夹');
    }
    return const OfficialFavoriteBatchResult.cancelled();
  }

  if (!context.mounted || !stillCurrent()) {
    return const OfficialFavoriteBatchResult.cancelled(sessionChanged: true);
  }

  final isBatch = comics.length > 1;
  final alreadyFavorite =
      !isBatch && fm.favorites.contains(sessionToken, comics.first.id) == true;
  final target = await showFavoriteFolderPicker(
    context,
    folders: validFolders,
    alreadyFavorite: alreadyFavorite,
    title: isBatch ? '批量收藏到收藏夹' : '选择收藏夹',
    prompt: isBatch ? '请先手动选择目标收藏夹，将选中的 ${comics.length} 项加入该收藏夹。' : null,
    confirmPrefix: '确认收藏到',
    confirmEmptyLabel: '确认收藏',
  );
  if (target == null) {
    return const OfficialFavoriteBatchResult.cancelled();
  }
  if (!stillCurrent()) {
    if (context.mounted) {
      defaultToast(
        context,
        host_config.host != origin ? '分流已切换，已取消本次收藏' : '登录状态已变更，已取消本次收藏',
      );
    }
    return const OfficialFavoriteBatchResult.cancelled(sessionChanged: true);
  }
  if (!isValidFavoriteFolder(target)) {
    if (context.mounted) {
      defaultToast(context, '无法确认目标收藏夹');
    }
    return const OfficialFavoriteBatchResult.cancelled();
  }

  final succeeded = <ComicSimple>[];
  final failed = <ComicSimple>[];
  var cancelledBySession = false;
  var needsLoginPrompt = false;

  final outcomes =
      await runBoundedBatchMutations<ComicSimple, _OfficialFavoriteItemStatus>(
        comics,
        concurrency: defaultBatchMutationConcurrency,
        shouldContinue: () {
          if (cancelledBySession) {
            return false;
          }
          if (!stillCurrent()) {
            cancelledBySession = true;
            return false;
          }
          return true;
        },
        task: (comic) async {
          try {
            await account.favoriteComic(
              host: origin,
              comicId: comic.id,
              partitionId: target.id,
              expectedSession: sessionToken,
            );
            if (!stillCurrent()) {
              cancelledBySession = true;
              return _OfficialFavoriteItemStatus.cancelledBySession;
            }
            return _OfficialFavoriteItemStatus.succeeded;
          } on account.AccountSessionChangedException {
            cancelledBySession = true;
            return _OfficialFavoriteItemStatus.cancelledBySession;
          } catch (error) {
            if (!stillCurrent()) {
              cancelledBySession = true;
              return _OfficialFavoriteItemStatus.cancelledBySession;
            }
            if (_isNoLoginFavoriteError(error)) {
              cancelledBySession = true;
              needsLoginPrompt = true;
              return _OfficialFavoriteItemStatus.noLogin;
            }
            return _OfficialFavoriteItemStatus.failed;
          }
        },
      );

  for (var i = 0; i < comics.length; i++) {
    final status = outcomes[i];
    if (status == null) {
      continue;
    }
    final comic = comics[i];
    switch (status) {
      case _OfficialFavoriteItemStatus.succeeded:
        fm.favorites.added(sessionToken, comic.id);
        succeeded.add(comic);
      case _OfficialFavoriteItemStatus.failed:
        failed.add(comic);
      case _OfficialFavoriteItemStatus.cancelledBySession:
        cancelledBySession = true;
      case _OfficialFavoriteItemStatus.noLogin:
        cancelledBySession = true;
        needsLoginPrompt = true;
    }
  }

  if (needsLoginPrompt && context.mounted) {
    await _promptLoginForQuickFavorite(context);
  }

  if (context.mounted) {
    final folderName = ccConvert(target.name.trim());
    if (cancelledBySession) {
      if (succeeded.isNotEmpty) {
        defaultToast(context, '分流或登录状态已切换，已停止收藏（已成功 ${succeeded.length} 项）');
      } else {
        defaultToast(
          context,
          host_config.host != origin ? '分流已切换，已取消本次收藏' : '登录状态已变更，已取消本次收藏',
        );
      }
    } else if (!isBatch) {
      if (succeeded.isNotEmpty) {
        defaultToast(context, '已收藏到「$folderName」');
      } else {
        defaultToast(context, '收藏失败，请稍后重试');
      }
    } else {
      if (succeeded.isNotEmpty && failed.isEmpty) {
        defaultToast(context, '已收藏 ${succeeded.length} 项到「$folderName」');
      } else if (succeeded.isNotEmpty && failed.isNotEmpty) {
        defaultToast(
          context,
          '已收藏 ${succeeded.length} 项，${failed.length} 项失败已保留',
        );
      } else if (failed.isNotEmpty) {
        defaultToast(context, '批量收藏失败，请稍后重试');
      }
    }
  }

  return OfficialFavoriteBatchResult(
    succeeded: succeeded,
    failed: failed,
    cancelled: cancelledBySession,
    sessionChanged: cancelledBySession,
  );
}

Future<void> _defaultQuickDownload(
  BuildContext context,
  ComicSimple comic, {
  Future<void> Function(List<ComicSimple>)? enqueueDownload,
}) async {
  try {
    if (enqueueDownload != null) {
      await enqueueDownload(<ComicSimple>[comic]);
    } else {
      await methods.pushToDownloads(<ComicSimple>[comic]);
    }
    if (context.mounted) {
      defaultToast(context, '已经加入下载队列');
    }
  } catch (_) {
    if (context.mounted) {
      defaultToast(context, '加入下载队列失败，请稍后重试');
    }
  }
}

Future<void> _defaultCopyComicLinkOrId(
  BuildContext context,
  ComicSimple comic,
) async {
  final url = buildCanonicalWnacgComicUrl(
    comic.id,
    preferredHost: host_config.host,
  );
  final copyText = url ?? (comic.id > 0 ? '${comic.id}' : '');
  if (copyText.isEmpty) {
    if (context.mounted) {
      defaultToast(context, '无法复制链接');
    }
    return;
  }
  var copied = false;
  try {
    await Clipboard.setData(ClipboardData(text: copyText));
    copied = true;
  } on PlatformException {
    // Clipboard unavailable.
  } on MissingPluginException {
    // Platform does not support clipboard.
  }
  if (!context.mounted) return;
  if (copied) {
    defaultToast(context, url != null ? '已复制链接' : '已复制编号');
  } else {
    defaultToast(context, '无法复制链接');
  }
}

/// Resolves locally cached tags for [comicId] from [ComicTagCache] and
/// [DiscoverFilterMetadataIndex] synchronously with zero network requests.
List<String> resolveLocalQuickActionTagsSync({
  required int comicId,
  String? origin,
  ComicTagCache? tagCache,
  DiscoverFilterMetadataIndex? metadataIndex,
}) {
  if (comicId <= 0) {
    return const <String>[];
  }
  final activeOrigin = origin ?? host_config.host;
  final seen = <String>{};
  final tags = <String>[];
  void addAll(Iterable<String>? rawTags) {
    if (rawTags == null) return;
    for (final raw in rawTags) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      if (seen.add(trimmed.toLowerCase())) {
        tags.add(trimmed);
      }
    }
  }

  final cache = tagCache ?? sharedComicTagCache;
  addAll(cache.lookup(activeOrigin, comicId));
  final normalizedOrigin = normalizeDiscoverOrigin(activeOrigin);
  final index = metadataIndex ?? discoverFilterMetadata;
  addAll(index.forOriginAndId(normalizedOrigin, comicId)?.tags);
  return List<String>.unmodifiable(tags);
}

Future<void> _defaultHideComicWithUndo(
  BuildContext context,
  ComicSimple comic, {
  DiscoveryStateStore? discoveryStateStore,
  TagRecommendController? recommendController,
}) async {
  if (comic.id <= 0) {
    return;
  }
  final store = discoveryStateStore ?? DiscoveryStateStore();
  final controller = recommendController ?? labTagRecommendController;
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await store.dismiss(<int>[comic.id]);
  } catch (_) {
    if (context.mounted) {
      defaultToast(context, '隐藏作品失败，请稍后重试');
    }
    return;
  }
  if (!context.mounted) {
    return;
  }
  final label = controller.isEnabled ? '已隐藏该作品' : '已隐藏该作品（开启阅读偏好后自动过滤）';
  if (messenger == null || !messenger.mounted) {
    defaultToast(context, label);
    return;
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(label),
        duration: const Duration(seconds: 3),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () {
            unawaited(
              store
                  .undismiss(<int>[comic.id])
                  .then((_) {
                    if (messenger.mounted) {
                      messenger
                        ..hideCurrentSnackBar()
                        ..showSnackBar(
                          const SnackBar(
                            content: Text('已恢复显示该作品'),
                            duration: Duration(seconds: 2),
                          ),
                        );
                    }
                  })
                  .catchError((Object _) {}),
            );
          },
        ),
      ),
    );
}

void _defaultWatchCreatorFromQuickAction(
  BuildContext context,
  ComicSimple comic,
) {
  final candidates = parseCreatorTitleCandidates(comic.title);
  if (candidates.isEmpty || !context.mounted) {
    return;
  }
  final suggested =
      suggestArtistFromTitle(comic.title) ?? candidates.first.value;
  unawaited(
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => CreatorWatchScreen(
          suggestedName: suggested,
          titleCandidates: candidates,
        ),
      ),
    ),
  );
}

Future<void> _defaultBlockTagFromQuickAction(
  BuildContext context, {
  required List<String> localTags,
  TagRecommendController? recommendController,
}) async {
  if (localTags.isEmpty || !context.mounted) {
    return;
  }
  final chosenTag = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (BuildContext pickerContext) {
      final theme = Theme.of(pickerContext);
      return SafeArea(
        top: false,
        child: Padding(
          key: comicQuickActionBlockTagPickerKey,
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '选择要屏蔽的标签',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '仅使用本地已缓存标签，不发起网络请求。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final tag in localTags)
                        ActionChip(
                          label: CcText(tag),
                          onPressed: () => Navigator.of(pickerContext).pop(tag),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
  if (chosenTag == null || chosenTag.trim().isEmpty || !context.mounted) {
    return;
  }
  final controller = recommendController ?? labTagRecommendController;
  await controller.ensureOptInLoaded();
  if (!context.mounted) {
    return;
  }
  if (!controller.isEnabled) {
    final confirmed = await confirmDialog(
      context,
      '开启本地阅读偏好？',
      '屏蔽标签「$chosenTag」需要先开启本地阅读偏好。阅读偏好仅在本地计算与保存，不上传任何数据，可随时关闭。',
    );
    if (!confirmed || !context.mounted) {
      return;
    }
    try {
      await controller.setEnabled(true);
    } catch (_) {
      if (context.mounted) {
        defaultToast(context, '开启阅读偏好失败，请稍后重试');
      }
      return;
    }
    if (!context.mounted) {
      return;
    }
  }
  await addExcludedTagToRecommendWithUndo(
    context,
    tag: chosenTag,
    controller: controller,
  );
}

/// Opens the unified long-press quick-action bottom sheet for [comic].
///
/// Pass [onEnterMultiSelect] on discovery feeds (`BrowserScreen`,
/// `SearchScreen`, `RankScreen`) to show the `进入多选` row; omit it on
/// `HomeScreen`.
Future<void> showComicQuickActionSheet(
  BuildContext context, {
  required ComicSimple comic,
  VoidCallback? onEnterMultiSelect,
  Future<void> Function(List<ComicSimple>)? enqueueDownload,
  DiscoveryStateStore? discoveryStateStore,
  TagRecommendController? recommendController,
  ComicTagCache? tagCache,
  DiscoverFilterMetadataIndex? metadataIndex,
  ReadingListStore? readingListStore,
}) {
  final parentContext = context;
  final activeOrigin = host_config.host;
  final localTags = resolveLocalQuickActionTagsSync(
    comicId: comic.id,
    origin: activeOrigin,
    tagCache: tagCache,
    metadataIndex: metadataIndex,
  );
  final hasCreatorCandidates = parseCreatorTitleCandidates(
    comic.title,
  ).isNotEmpty;

  return showModalBottomSheet<void>(
    context: parentContext,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) {
      return ComicQuickActionSheet(
        comic: comic,
        onFavorite: () {
          Navigator.of(sheetContext).pop();
          unawaited(
            runOfficialFavoriteWithFolderPicker(
              parentContext,
              comics: <ComicSimple>[comic],
            ),
          );
        },
        onToggleLater: () {
          Navigator.of(sheetContext).pop();
          unawaited(toggleLaterWithFeedback(parentContext, comic));
        },
        onAddToReadingList: comic.id > 0
            ? () {
                Navigator.of(sheetContext).pop();
                unawaited(
                  showReadingListPickerSheet(
                    parentContext,
                    comic: comic,
                    tags: localTags,
                    sourceHost: activeOrigin,
                    store: readingListStore,
                  ),
                );
              }
            : null,
        onDownload: () {
          Navigator.of(sheetContext).pop();
          unawaited(
            _defaultQuickDownload(
              parentContext,
              comic,
              enqueueDownload: enqueueDownload,
            ),
          );
        },
        onCopy: () {
          Navigator.of(sheetContext).pop();
          unawaited(_defaultCopyComicLinkOrId(parentContext, comic));
        },
        onEnterMultiSelect: onEnterMultiSelect == null
            ? null
            : () {
                Navigator.of(sheetContext).pop();
                onEnterMultiSelect();
              },
        onHideWork: comic.id > 0
            ? () {
                Navigator.of(sheetContext).pop();
                unawaited(
                  _defaultHideComicWithUndo(
                    parentContext,
                    comic,
                    discoveryStateStore: discoveryStateStore,
                    recommendController: recommendController,
                  ),
                );
              }
            : null,
        onWatchCreator: hasCreatorCandidates
            ? () {
                Navigator.of(sheetContext).pop();
                _defaultWatchCreatorFromQuickAction(parentContext, comic);
              }
            : null,
        onBlockTag: localTags.isNotEmpty
            ? () {
                Navigator.of(sheetContext).pop();
                unawaited(
                  _defaultBlockTagFromQuickAction(
                    parentContext,
                    localTags: localTags,
                    recommendController: recommendController,
                  ),
                );
              }
            : null,
      );
    },
  );
}

class ComicQuickActionSheet extends StatelessWidget {
  final ComicSimple comic;
  final VoidCallback onFavorite;
  final VoidCallback onToggleLater;
  final VoidCallback? onAddToReadingList;
  final VoidCallback onDownload;
  final VoidCallback onCopy;
  final VoidCallback? onEnterMultiSelect;
  final VoidCallback? onHideWork;
  final VoidCallback? onWatchCreator;
  final VoidCallback? onBlockTag;

  const ComicQuickActionSheet({
    super.key,
    required this.comic,
    required this.onFavorite,
    required this.onToggleLater,
    this.onAddToReadingList,
    required this.onDownload,
    required this.onCopy,
    this.onEnterMultiSelect,
    this.onHideWork,
    this.onWatchCreator,
    this.onBlockTag,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isLater = labShelfLaterController.isLaterSync(comic.id);
    final subtitleParts = <String>[if (comic.id > 0) 'ID: ${comic.id}'];

    return SafeArea(
      top: false,
      child: Material(
        key: comicQuickActionSheetKey,
        type: MaterialType.transparency,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        width: 48,
                        height: 64,
                        child: ComicImage(
                          url: comic.cover,
                          width: 48,
                          height: 64,
                          ignoreFormat: true,
                          resizeToDisplay: true,
                          enableLongPressMenu: false,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CcText(
                            comic.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (subtitleParts.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              subtitleParts.join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              ListTile(
                key: comicQuickActionFavoriteKey,
                minTileHeight: 48,
                leading: const Icon(Icons.bookmark_add_outlined),
                title: const Text('收藏到收藏夹'),
                onTap: onFavorite,
              ),
              ListTile(
                key: comicQuickActionLaterKey,
                minTileHeight: 48,
                leading: Icon(
                  isLater ? Icons.watch_later : Icons.watch_later_outlined,
                ),
                title: Text(isLater ? '移出稍后再看' : '加入稍后再看'),
                onTap: onToggleLater,
              ),
              if (onAddToReadingList != null)
                ListTile(
                  key: comicQuickActionReadingListKey,
                  minTileHeight: 48,
                  leading: const Icon(Icons.playlist_add),
                  title: const Text('加入阅读清单'),
                  onTap: onAddToReadingList,
                ),
              ListTile(
                key: comicQuickActionDownloadKey,
                minTileHeight: 48,
                leading: const Icon(Icons.download_outlined),
                title: const Text('快速下载'),
                onTap: onDownload,
              ),
              ListTile(
                key: comicQuickActionCopyKey,
                minTileHeight: 48,
                leading: const Icon(Icons.link_rounded),
                title: const Text('复制链接或编号'),
                onTap: onCopy,
              ),
              if (onEnterMultiSelect != null)
                ListTile(
                  key: comicQuickActionSelectKey,
                  minTileHeight: 48,
                  leading: const Icon(Icons.checklist_rounded),
                  title: const Text('进入多选'),
                  onTap: onEnterMultiSelect,
                ),
              if (onHideWork != null ||
                  onWatchCreator != null ||
                  onBlockTag != null) ...[
                const Divider(height: 1),
                if (onHideWork != null)
                  ListTile(
                    key: comicQuickActionHideKey,
                    minTileHeight: 44,
                    dense: true,
                    leading: const Icon(Icons.visibility_off_outlined),
                    title: const Text('隐藏此作品'),
                    onTap: onHideWork,
                  ),
                if (onWatchCreator != null)
                  ListTile(
                    key: comicQuickActionWatchCreatorKey,
                    minTileHeight: 44,
                    dense: true,
                    leading: const Icon(Icons.person_add_alt_1_outlined),
                    title: const Text('关注画师'),
                    onTap: onWatchCreator,
                  ),
                if (onBlockTag != null)
                  ListTile(
                    key: comicQuickActionBlockTagKey,
                    minTileHeight: 44,
                    dense: true,
                    leading: const Icon(Icons.block_outlined),
                    title: const Text('屏蔽标签'),
                    onTap: onBlockTag,
                  ),
              ],
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}
