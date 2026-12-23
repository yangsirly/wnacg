import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/favorite_import/batch_favorite.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/lab/share/reading_list_entry.dart';

const Key batchFavoriteScreenKey = Key('BATCH_FAVORITE_SCREEN');

/// Adds works from a saved reading list into one WNACG favorite folder.
class BatchFavoriteScreen extends StatefulWidget {
  const BatchFavoriteScreen({
    super.key,
    required this.works,
    this.loadPartitions,
    this.loadExistingIds,
    this.favorite,
    this.wait,
  });

  final List<ReadingListWorkEntry> works;
  final Future<List<FavoritesPartitionDto>> Function()? loadPartitions;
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
      setState(() {
        _partitions = partitions.where((p) => p.id > 0).toList(growable: false);
        _partitionId = _partitions.isEmpty ? null : _partitions.first.id;
        _result = null;
        _error = _partitions.isEmpty ? '没有可用的收藏夹分组，请先在收藏页新建一个' : null;
        _loading = false;
      });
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
                        if (_partitions.isNotEmpty)
                          DropdownButton<int>(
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
                            onChanged: _running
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
