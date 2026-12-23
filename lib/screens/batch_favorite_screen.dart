import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/favorite_import/batch_favorite.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/lab/share/reading_list_entry.dart';

const Key batchFavoriteScreenKey = Key('BATCH_FAVORITE_SCREEN');
const Key batchFavoriteCreateFolderButtonKey = Key(
  'BATCH_FAVORITE_CREATE_FOLDER_BUTTON',
);
const Key batchFavoriteNewFolderNameFieldKey = Key(
  'BATCH_FAVORITE_NEW_FOLDER_NAME_FIELD',
);
const Key batchFavoriteNewFolderConfirmKey = Key(
  'BATCH_FAVORITE_NEW_FOLDER_CONFIRM',
);
const Key batchFavoriteTargetDialogKey = Key('BATCH_FAVORITE_TARGET_DIALOG');

/// Finds the newly created partition by comparing against [previousIds] and
/// matching [createdName]. Falls back to the last exact name match.
FavoritesPartitionDto? findCreatedPartition({
  required List<FavoritesPartitionDto> partitions,
  required Set<int> previousIds,
  required String createdName,
}) {
  final target = createdName.trim();
  if (target.isEmpty) {
    return null;
  }
  final valid = partitions.where((p) => p.id > 0).toList(growable: false);
  for (final p in valid) {
    if (!previousIds.contains(p.id) && p.name.trim() == target) {
      return p;
    }
  }
  for (final p in valid) {
    if (!previousIds.contains(p.id)) {
      return p;
    }
  }
  for (final p in valid.reversed) {
    if (p.name.trim() == target) {
      return p;
    }
  }
  return null;
}

/// Opens the target folder chooser (existing folder or create new folder),
/// then launches [BatchFavoriteScreen] and starts importing immediately.
Future<void> openReadingListFavoriteImport(
  BuildContext context, {
  required List<ReadingListWorkEntry> works,
  String listName = '',
  Future<List<FavoritesPartitionDto>> Function()? loadPartitions,
  Future<void> Function(String name)? createPartition,
  Future<Set<int>> Function(int partitionId)? loadExistingIds,
  Future<void> Function(int comicId, int partitionId)? favorite,
  Future<void> Function(Duration delay)? wait,
  bool Function()? isLoggedIn,
  Future<void> Function(BuildContext context)? openLogin,
}) async {
  if (works.isEmpty) {
    return;
  }
  final loggedIn =
      isLoggedIn?.call() ??
      (loadPartitions != null || loginState == LoginState.success);
  if (!loggedIn) {
    final goLogin = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('请先登录 WNACG 账号'),
        content: const Text('一键导入收藏需要写入你的 WNACG 账号收藏夹，请先登录后再试。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('去登录'),
          ),
        ],
      ),
    );
    if (goLogin != true || !context.mounted) {
      return;
    }
    await (openLogin ?? loginDialog)(context);
    if (!context.mounted) {
      return;
    }
    final afterLogin =
        isLoggedIn?.call() ??
        (loadPartitions != null || loginState == LoginState.success);
    if (!afterLogin) {
      return;
    }
  }

  final picked = await showDialog<({int partitionId, String partitionName})>(
    context: context,
    builder: (dialogContext) => _BatchFavoriteTargetDialog(
      listName: listName,
      workCount: works.map((w) => w.id).where((id) => id > 0).toSet().length,
      loadPartitions: loadPartitions,
      createPartition: createPartition,
    ),
  );
  if (picked == null || !context.mounted) {
    return;
  }

  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => BatchFavoriteScreen(
        works: works,
        listName: listName,
        initialPartitionId: picked.partitionId,
        autoStart: true,
        loadPartitions: loadPartitions,
        createPartition: createPartition,
        loadExistingIds: loadExistingIds,
        favorite: favorite,
        wait: wait,
      ),
    ),
  );
}

/// Adds works from a saved reading list into one WNACG favorite folder.
class BatchFavoriteScreen extends StatefulWidget {
  const BatchFavoriteScreen({
    super.key,
    required this.works,
    this.listName = '',
    this.initialPartitionId,
    this.autoStart = false,
    this.loadPartitions,
    this.createPartition,
    this.loadExistingIds,
    this.favorite,
    this.wait,
  });

  final List<ReadingListWorkEntry> works;
  final String listName;
  final int? initialPartitionId;
  final bool autoStart;
  final Future<List<FavoritesPartitionDto>> Function()? loadPartitions;
  final Future<void> Function(String name)? createPartition;
  final Future<Set<int>> Function(int partitionId)? loadExistingIds;
  final Future<void> Function(int comicId, int partitionId)? favorite;
  final Future<void> Function(Duration delay)? wait;

  @override
  State<BatchFavoriteScreen> createState() => _BatchFavoriteScreenState();
}

class _BatchRunBinding {
  const _BatchRunBinding({
    required this.host,
    required this.sessionVersion,
    required this.partitionId,
    required this.generation,
  });

  final String host;
  final int sessionVersion;
  final int partitionId;
  final int generation;
}

class _BatchFavoriteScreenState extends State<BatchFavoriteScreen> {
  List<FavoritesPartitionDto> _partitions = const <FavoritesPartitionDto>[];
  int? _partitionId;
  var _loading = true;
  var _running = false;
  var _creatingFolder = false;
  var _autoStarted = false;
  var _cancel = false;
  var _runGeneration = 0;
  String? _error;
  BatchFavoriteResult? _result;
  List<int> _ids = const <int>[];
  Map<int, String> _titlesById = const <int, String>{};
  int _progressCompleted = 0;
  int _progressTotal = 0;
  int? _activeComicId;

  @override
  void initState() {
    super.initState();
    final seen = <int>{};
    final ids = <int>[];
    final titles = <int, String>{};
    for (final work in widget.works) {
      if (work.id <= 0) {
        continue;
      }
      final title = work.title.trim();
      if (title.isNotEmpty && !titles.containsKey(work.id)) {
        titles[work.id] = title;
      }
      if (seen.add(work.id)) {
        ids.add(work.id);
      }
    }
    _ids = ids;
    _titlesById = titles;
    unawaited(_load());
  }

  @override
  void dispose() {
    _cancel = true;
    _runGeneration++;
    super.dispose();
  }

  String _safeHost() {
    try {
      return host;
    } catch (_) {
      return '';
    }
  }

  bool _isBindingValid(_BatchRunBinding binding) {
    return mounted &&
        !_cancel &&
        _runGeneration == binding.generation &&
        _partitionId == binding.partitionId &&
        _safeHost() == binding.host &&
        loginSessionVersion == binding.sessionVersion;
  }

  void _resetRunState() {
    _runGeneration++;
    _result = null;
    _error = null;
    _cancel = false;
    _progressCompleted = 0;
    _progressTotal = 0;
    _activeComicId = null;
  }

  String _titleFor(int comicId) {
    final title = _titlesById[comicId];
    if (title != null && title.isNotEmpty) {
      return title;
    }
    return '#$comicId';
  }

  Future<void> _load() async {
    _resetRunState();
    setState(() {
      _loading = true;
    });
    final loadGen = _runGeneration;
    try {
      if (widget.loadPartitions == null && loginState != LoginState.success) {
        if (!mounted || loadGen != _runGeneration) {
          return;
        }
        setState(() {
          _loading = false;
          _error = '请先登录 WNACG 账号';
        });
        return;
      }
      final partitions = await (widget.loadPartitions ?? _defaultPartitions)();
      if (!mounted || loadGen != _runGeneration) {
        return;
      }
      final valid = partitions.where((p) => p.id > 0).toList(growable: false);
      int? selectedId;
      final preferred = widget.initialPartitionId;
      if (preferred != null && valid.any((p) => p.id == preferred)) {
        selectedId = preferred;
      } else if (valid.isNotEmpty) {
        selectedId = valid.first.id;
      }
      setState(() {
        _partitions = valid;
        _partitionId = selectedId;
        _result = null;
        _error = valid.isEmpty ? '没有可用的收藏夹分组，可点击「新建收藏夹」创建' : null;
        _loading = false;
      });
      if (widget.autoStart &&
          !_autoStarted &&
          selectedId != null &&
          !_running) {
        _autoStarted = true;
        unawaited(_run());
      }
    } catch (_) {
      if (mounted && loadGen == _runGeneration) {
        setState(() {
          _loading = false;
          _error = '读取收藏夹分组失败';
        });
      }
    }
  }

  Future<List<FavoritesPartitionDto>> _defaultPartitions() async {
    final result = await account.favoriteFoldersForSelection(host: host);
    return result.partitionList;
  }

  Future<void> _defaultCreatePartition(String name) async {
    await account.createFavoritesPartition(host: host, name: name);
  }

  Future<void> _promptCreateFolder() async {
    if (_running || _creatingFolder) {
      return;
    }
    if (widget.createPartition == null &&
        widget.loadPartitions == null &&
        loginState != LoginState.success) {
      setState(() => _error = '请先登录 WNACG 账号');
      return;
    }
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _NewFavoriteFolderDialog(
        initialName: widget.listName.trim(),
        confirmLabel: '新建并选择',
      ),
    );
    if (!mounted || name == null || name.isEmpty) {
      return;
    }
    final previousIds = <int>{for (final p in _partitions) p.id};
    setState(() {
      _creatingFolder = true;
      _error = null;
    });
    try {
      await (widget.createPartition ?? _defaultCreatePartition)(name);
      final refreshed = await (widget.loadPartitions ?? _defaultPartitions)();
      if (!mounted) {
        return;
      }
      final valid = refreshed.where((p) => p.id > 0).toList(growable: false);
      final created = findCreatedPartition(
        partitions: valid,
        previousIds: previousIds,
        createdName: name,
      );
      setState(() {
        _resetRunState();
        _partitions = valid;
        _partitionId = created?.id ?? (valid.isEmpty ? null : valid.first.id);
        _error = created == null ? '已提交新建「$name」，但未在列表中确认该收藏夹，请刷新核对' : null;
      });
      if (created != null && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('已新建收藏夹「${created.name}」')));
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = '新建收藏夹失败，请稍后重试');
      }
    } finally {
      if (mounted) {
        setState(() => _creatingFolder = false);
      }
    }
  }

  Future<Set<int>> _defaultExisting(
    int partitionId, {
    required bool Function() cancelled,
  }) {
    final read = account.favoritePageReader(
      host: host,
      partitionId: partitionId,
      verifySelectedFolder: true,
    );
    return collectFavoriteIds((page) async {
      final result = await read(page);
      return (
        ids: <int>[for (final comic in result.comics) comic.id],
        maxPage: result.maxPage,
      );
    }, cancelled: cancelled);
  }

  Future<void> _run({
    int startIndex = 0,
    List<BatchWriteStep> priorSteps = const <BatchWriteStep>[],
  }) async {
    final partitionId = _partitionId;
    if (_running || partitionId == null || partitionId <= 0) {
      return;
    }
    final isFreshRun = startIndex == 0 && priorSteps.isEmpty;
    final cleanPriorSteps = priorSteps
        .where((s) => s.kind != BatchWriteKind.paused)
        .toList(growable: false);
    final binding = _BatchRunBinding(
      host: _safeHost(),
      sessionVersion: loginSessionVersion,
      partitionId: partitionId,
      generation: ++_runGeneration,
    );
    setState(() {
      _running = true;
      _error = null;
      _cancel = false;
      _progressCompleted = startIndex;
      _progressTotal = 0;
      _activeComicId = null;
      if (isFreshRun) {
        _result = null;
      }
    });
    try {
      final known = await (widget.loadExistingIds != null
          ? widget.loadExistingIds!(partitionId)
          : _defaultExisting(
              partitionId,
              cancelled: () => !_isBindingValid(binding),
            ));
      if (!mounted || _runGeneration != binding.generation) {
        return;
      }
      if (_safeHost() != binding.host ||
          loginSessionVersion != binding.sessionVersion ||
          _partitionId != binding.partitionId) {
        setState(() {
          _result = null;
          _error = '账号或站点已变化，已停止写入，请重新选择分组';
        });
        return;
      }
      if (_cancel) {
        if (!isFreshRun) {
          setState(() {
            _result = BatchFavoriteResult(
              steps: cleanPriorSteps,
              nextIndex: startIndex,
              paused: true,
              pauseReason: '已暂停',
            );
            _error = '已暂停';
          });
        } else {
          setState(() => _error = '已暂停');
        }
        return;
      }
      final mergedKnown = <int>{
        ...known,
        for (final step in cleanPriorSteps)
          if (step.kind == BatchWriteKind.added ||
              step.kind == BatchWriteKind.alreadyExists)
            step.comicId,
      };
      final liveSteps = List<BatchWriteStep>.of(cleanPriorSteps);
      setState(() {
        _progressCompleted = startIndex;
        _progressTotal = _ids.length;
        _activeComicId = startIndex < _ids.length ? _ids[startIndex] : null;
        _result = BatchFavoriteResult(
          steps: List<BatchWriteStep>.unmodifiable(liveSteps),
          nextIndex: startIndex,
          paused: false,
        );
      });
      var invalidated = false;
      final result = await runBatchFavorite(
        comicIds: _ids,
        existingIds: mergedKnown,
        startIndex: startIndex,
        cancelled: () {
          if (_safeHost() != binding.host ||
              loginSessionVersion != binding.sessionVersion ||
              _partitionId != binding.partitionId) {
            invalidated = true;
            return true;
          }
          return _cancel || !mounted || _runGeneration != binding.generation;
        },
        wait: widget.wait ?? (delay) => Future<void>.delayed(delay),
        onProgress: (progress) {
          if (!mounted ||
              invalidated ||
              _runGeneration != binding.generation ||
              _safeHost() != binding.host ||
              loginSessionVersion != binding.sessionVersion ||
              _partitionId != binding.partitionId) {
            return;
          }
          liveSteps.add(progress.step);
          setState(() {
            _progressCompleted = progress.completed;
            _progressTotal = progress.total;
            _activeComicId = progress.comicId;
            _result = BatchFavoriteResult(
              steps: List<BatchWriteStep>.unmodifiable(liveSteps),
              nextIndex: progress.completed,
              paused: false,
            );
          });
        },
        favorite: (id) {
          if (_safeHost() != binding.host ||
              loginSessionVersion != binding.sessionVersion ||
              _partitionId != binding.partitionId) {
            invalidated = true;
            throw const FavoriteIdsIncompleteException(
              '账号或站点已变化，已停止写入，请重新选择分组',
            );
          }
          final custom = widget.favorite;
          if (custom != null) {
            return custom(id, partitionId);
          }
          return account.favoriteComic(
            host: host,
            comicId: id,
            partitionId: partitionId,
          );
        },
      );
      if (!mounted || _runGeneration != binding.generation) {
        return;
      }
      if (invalidated) {
        setState(() {
          _result = null;
          _error = '账号或站点已变化，已停止写入，请重新选择分组';
        });
        return;
      }
      final merged = BatchFavoriteResult(
        steps: <BatchWriteStep>[...cleanPriorSteps, ...result.steps],
        nextIndex: result.nextIndex,
        paused: result.paused,
        pauseReason: result.pauseReason,
      );
      setState(() {
        _result = merged;
        _error = merged.paused ? merged.pauseReason : null;
      });
    } on FavoriteIdsIncompleteException catch (error) {
      if (mounted && _runGeneration == binding.generation) {
        setState(() {
          _error = error.message;
          if (!isFreshRun) {
            _result = BatchFavoriteResult(
              steps: cleanPriorSteps,
              nextIndex: startIndex,
              paused: true,
              pauseReason: error.message,
            );
          }
        });
      }
    } catch (_) {
      if (mounted && _runGeneration == binding.generation) {
        setState(() => _error = '批量添加中断，请稍后继续');
      }
    } finally {
      if (mounted && _runGeneration == binding.generation) {
        setState(() {
          _running = false;
          _activeComicId = null;
        });
      }
    }
  }

  Widget _buildProgressCard(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hasTotal = _progressTotal > 0;
    final headerText = hasTotal
        ? '正在写入 $_progressCompleted / $_progressTotal'
        : '正在读取收藏夹已有列表…';
    final progressValue = hasTotal ? _progressCompleted / _progressTotal : null;
    final activeId = _activeComicId;
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(headerText, style: theme.textTheme.titleSmall),
                ),
                TextButton(
                  onPressed: _cancel
                      ? null
                      : () => setState(() => _cancel = true),
                  child: Text(_cancel ? '正在暂停…' : '暂停'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: progressValue,
                minHeight: 6,
              ),
            ),
            if (activeId != null) ...[
              const SizedBox(height: 8),
              Text(
                '当前：${_titleFor(activeId)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final steps = result?.steps ?? const <BatchWriteStep>[];
    return Scaffold(
      key: batchFavoriteScreenKey,
      appBar: AppBar(title: const Text('批量添加到收藏夹')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('共 ${_ids.length} 部，将按顺序写入所选分组。已在分组里的会跳过。'),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: _partitions.isNotEmpty
                                  ? DropdownButton<int>(
                                      isExpanded: true,
                                      value: _partitionId,
                                      items: [
                                        for (final partition in _partitions)
                                          DropdownMenuItem(
                                            value: partition.id,
                                            child: Text(
                                              partition.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                      ],
                                      onChanged: _running || _creatingFolder
                                          ? null
                                          : (value) {
                                              if (value == _partitionId) {
                                                return;
                                              }
                                              setState(() {
                                                _resetRunState();
                                                _partitionId = value;
                                              });
                                            },
                                    )
                                  : const Text('暂无收藏夹分组'),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton.icon(
                              key: batchFavoriteCreateFolderButtonKey,
                              onPressed: _running || _creatingFolder
                                  ? null
                                  : _promptCreateFolder,
                              icon: const Icon(
                                Icons.create_new_folder_outlined,
                                size: 18,
                              ),
                              label: Text(_creatingFolder ? '创建中…' : '新建收藏夹'),
                            ),
                          ],
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 12),
                          Text(_error!),
                          if (_error == '请先登录 WNACG 账号')
                            TextButton(
                              onPressed: () async {
                                await loginDialog(context);
                                if (!mounted) {
                                  return;
                                }
                                await _load();
                              },
                              child: const Text('登录'),
                            ),
                        ],
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _running || _partitionId == null
                              ? null
                              : () => _run(),
                          child: Text(_running ? '写入中…' : '开始添加'),
                        ),
                        if (_running) ...[
                          const SizedBox(height: 12),
                          _buildProgressCard(context),
                        ],
                        if (result != null && result.paused)
                          OutlinedButton(
                            onPressed: _running
                                ? null
                                : () => _run(
                                    startIndex: result.nextIndex,
                                    priorSteps: result.steps,
                                  ),
                            child: const Text('继续'),
                          ),
                        if (result != null) ...[
                          const SizedBox(height: 16),
                          Text(
                            '成功 ${result.added}，已存在跳过 ${result.skippedExisting + result.alreadyExists}，失败 ${result.failed}',
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (steps.isNotEmpty)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                    sliver: SliverList.builder(
                      itemCount: steps.length,
                      itemBuilder: (context, index) {
                        final step = steps[index];
                        final title = _titlesById[step.comicId];
                        final hasTitle = title != null && title.isNotEmpty;
                        return ListTile(
                          key: ValueKey('batch_step_${index}_${step.comicId}'),
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            hasTitle ? title : '#${step.comicId}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            hasTitle
                                ? '#${step.comicId} · ${_kindLabel(step)}'
                                : _kindLabel(step),
                          ),
                        );
                      },
                    ),
                  )
                else
                  const SliverToBoxAdapter(child: SizedBox(height: 24)),
              ],
            ),
    );
  }

  String _kindLabel(BatchWriteStep step) {
    return switch (step.kind) {
      BatchWriteKind.added => '已添加',
      BatchWriteKind.alreadyExists => '站点返回已收藏，已跳过',
      BatchWriteKind.skippedExisting => '分组里已有，已跳过',
      BatchWriteKind.failed => step.message.isEmpty ? '失败' : step.message,
      BatchWriteKind.paused => step.message,
    };
  }
}

class _NewFavoriteFolderDialog extends StatefulWidget {
  const _NewFavoriteFolderDialog({
    required this.initialName,
    this.confirmLabel = '新建',
  });

  final String initialName;
  final String confirmLabel;

  @override
  State<_NewFavoriteFolderDialog> createState() =>
      _NewFavoriteFolderDialogState();
}

class _NewFavoriteFolderDialogState extends State<_NewFavoriteFolderDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialName,
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _error = '收藏夹名称不能为空');
      return;
    }
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新建收藏夹'),
      content: TextField(
        key: batchFavoriteNewFolderNameFieldKey,
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(
          labelText: '收藏夹名称',
          hintText: '输入收藏夹名称',
          errorText: _error,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
        onChanged: (_) {
          if (_error != null) {
            setState(() => _error = null);
          }
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: batchFavoriteNewFolderConfirmKey,
          onPressed: _submit,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

class _BatchFavoriteTargetDialog extends StatefulWidget {
  const _BatchFavoriteTargetDialog({
    required this.listName,
    required this.workCount,
    this.loadPartitions,
    this.createPartition,
  });

  final String listName;
  final int workCount;
  final Future<List<FavoritesPartitionDto>> Function()? loadPartitions;
  final Future<void> Function(String name)? createPartition;

  @override
  State<_BatchFavoriteTargetDialog> createState() =>
      _BatchFavoriteTargetDialogState();
}

class _BatchFavoriteTargetDialogState
    extends State<_BatchFavoriteTargetDialog> {
  List<FavoritesPartitionDto> _partitions = const <FavoritesPartitionDto>[];
  int? _selectedId;
  var _loading = true;
  var _creating = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<List<FavoritesPartitionDto>> _fetchPartitions() async {
    final loader = widget.loadPartitions;
    if (loader != null) {
      return loader();
    }
    final result = await account.favoriteFoldersForSelection(host: host);
    return result.partitionList;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final loaded = await _fetchPartitions();
      if (!mounted) {
        return;
      }
      final valid = loaded.where((p) => p.id > 0).toList(growable: false);
      setState(() {
        _partitions = valid;
        _selectedId = valid.isEmpty ? null : valid.first.id;
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '读取收藏夹分组失败，请重试';
        });
      }
    }
  }

  Future<void> _createAndImport() async {
    if (_creating) {
      return;
    }
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _NewFavoriteFolderDialog(
        initialName: widget.listName.trim(),
        confirmLabel: '新建并导入',
      ),
    );
    if (!mounted || name == null || name.isEmpty) {
      return;
    }
    final previousIds = <int>{for (final p in _partitions) p.id};
    setState(() {
      _creating = true;
      _error = null;
    });
    try {
      final creator = widget.createPartition;
      if (creator != null) {
        await creator(name);
      } else {
        await account.createFavoritesPartition(host: host, name: name);
      }
      final refreshed = await _fetchPartitions();
      if (!mounted) {
        return;
      }
      final valid = refreshed.where((p) => p.id > 0).toList(growable: false);
      final created = findCreatedPartition(
        partitions: valid,
        previousIds: previousIds,
        createdName: name,
      );
      if (created != null) {
        Navigator.of(
          context,
        ).pop((partitionId: created.id, partitionName: created.name));
        return;
      }
      setState(() {
        _partitions = valid;
        _selectedId = valid.isEmpty ? null : valid.first.id;
        _creating = false;
        _error = '已提交新建「$name」，但未在列表中确认该收藏夹，请刷新后选择';
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _creating = false;
          _error = '新建收藏夹失败，请稍后重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final selected = _partitions.where((p) => p.id == _selectedId).firstOrNull;
    return AlertDialog(
      key: batchFavoriteTargetDialogKey,
      title: const Text('一键导入收藏'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: 260,
          maxWidth: 360,
          maxHeight: 360,
        ),
        child: _loading
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 12),
                    Text('正在读取收藏夹…'),
                  ],
                ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '将共 ${widget.workCount} 部作品导入到所选收藏夹（已存在的会自动跳过）。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (_error != null) ...[
                    Text(
                      _error!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.error,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (_partitions.isNotEmpty)
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final partition in _partitions)
                              ListTile(
                                dense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                leading: Icon(
                                  partition.id == _selectedId
                                      ? Icons.radio_button_checked
                                      : Icons.radio_button_unchecked,
                                  color: partition.id == _selectedId
                                      ? colors.primary
                                      : colors.onSurfaceVariant,
                                  size: 20,
                                ),
                                title: Text(
                                  partition.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onTap: _creating
                                    ? null
                                    : () => setState(
                                        () => _selectedId = partition.id,
                                      ),
                              ),
                          ],
                        ),
                      ),
                    )
                  else
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text('暂无可用收藏夹，可点击下方「新建收藏夹」。'),
                    ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: batchFavoriteCreateFolderButtonKey,
                    onPressed: _creating ? null : _createAndImport,
                    icon: const Icon(
                      Icons.create_new_folder_outlined,
                      size: 18,
                    ),
                    label: Text(_creating ? '创建中…' : '新建收藏夹'),
                  ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: _creating ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _loading || _creating || selected == null
              ? null
              : () => Navigator.of(
                  context,
                ).pop((partitionId: selected.id, partitionName: selected.name)),
          child: const Text('开始导入'),
        ),
      ],
    );
  }
}
