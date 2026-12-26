import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/favorite_membership.dart' as fm;
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/screens/comic_info_screen.dart'
    show buildCanonicalWnacgComicUrl;
import 'package:wnacg/screens/components/favorite_folder_picker.dart';
import 'package:wnacg/screens/components/images.dart';

const Key comicQuickActionSheetKey = Key('COMIC_QUICK_ACTION_SHEET');
const Key comicQuickActionFavoriteKey = Key('COMIC_QUICK_ACTION_FAVORITE');
const Key comicQuickActionLaterKey = Key('COMIC_QUICK_ACTION_LATER');
const Key comicQuickActionDownloadKey = Key('COMIC_QUICK_ACTION_DOWNLOAD');
const Key comicQuickActionCopyKey = Key('COMIC_QUICK_ACTION_COPY');
const Key comicQuickActionSelectKey = Key('COMIC_QUICK_ACTION_SELECT');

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

  for (final comic in comics) {
    if (!stillCurrent()) {
      cancelledBySession = true;
      break;
    }
    try {
      await account.favoriteComic(
        host: origin,
        comicId: comic.id,
        partitionId: target.id,
        expectedSession: sessionToken,
      );
      if (!stillCurrent()) {
        cancelledBySession = true;
        break;
      }
      fm.favorites.added(sessionToken, comic.id);
      succeeded.add(comic);
    } on account.AccountSessionChangedException {
      cancelledBySession = true;
      break;
    } catch (error) {
      if (!stillCurrent()) {
        cancelledBySession = true;
        break;
      }
      if (_isNoLoginFavoriteError(error)) {
        cancelledBySession = true;
        if (context.mounted) {
          await _promptLoginForQuickFavorite(context);
        }
        break;
      }
      failed.add(comic);
    }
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
}) {
  final parentContext = context;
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
      );
    },
  );
}

class ComicQuickActionSheet extends StatelessWidget {
  final ComicSimple comic;
  final VoidCallback onFavorite;
  final VoidCallback onToggleLater;
  final VoidCallback onDownload;
  final VoidCallback onCopy;
  final VoidCallback? onEnterMultiSelect;

  const ComicQuickActionSheet({
    super.key,
    required this.comic,
    required this.onFavorite,
    required this.onToggleLater,
    required this.onDownload,
    required this.onCopy,
    this.onEnterMultiSelect,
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
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}
