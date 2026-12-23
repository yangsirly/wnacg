import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/backend/mirror_discovery.dart'
    show mirrorDiscoveryService;
import 'package:wnacg/backend/mirror_probe.dart'
    show MirrorProbeResult, mirrorProbeService;
import 'package:wnacg/basic/commons.dart'
    show defaultToast, displayTextInputDialog;
import 'package:wnacg/configs/host.dart'
    show
        applyHostSelection,
        host,
        normalizeValidHttpsHost,
        presetHostMap;

const Key mirrorPickerSheetKey = Key('MIRROR_PICKER_SHEET');
const Key mirrorSheetProbeButtonKey = Key('MIRROR_SHEET_PROBE_BUTTON');
const Key mirrorSheetRefreshButtonKey = Key('MIRROR_SHEET_REFRESH_BUTTON');
const Key mirrorSheetCustomHostButtonKey = Key(
  'MIRROR_SHEET_CUSTOM_HOST_BUTTON',
);
const Key mirrorSheetSelectFastestButtonKey = Key(
  'MIRROR_SHEET_SELECT_FASTEST_BUTTON',
);
const Key mirrorSheetStatusKey = Key('MIRROR_SHEET_STATUS');

Key mirrorRowKey(String origin) => Key('MIRROR_ROW_$origin');

enum MirrorCandidateSource { preset, discovered, custom }

class MirrorCandidate {
  const MirrorCandidate({
    required this.label,
    required this.origin,
    required this.source,
  });

  final String label;
  final String origin;
  final MirrorCandidateSource source;

  String get displayHost => Uri.tryParse(origin)?.host ?? origin;
}

/// Builds the ordered list of mirror candidates for the unified picker sheet:
/// 1. Preset mirrors from [presets]
/// 2. Valid cached/discovered mirrors not already present
/// 3. The active custom host if valid and not already listed
List<MirrorCandidate> buildMirrorCandidates({
  Map<String, String> presets = presetHostMap,
  Iterable<String> discoveredMirrors = const <String>[],
  String? activeHost,
}) {
  final seen = <String>{};
  final candidates = <MirrorCandidate>[];

  for (final entry in presets.entries) {
    final normalized = normalizeValidHttpsHost(entry.key);
    if (normalized != null && seen.add(normalized)) {
      candidates.add(
        MirrorCandidate(
          label: entry.value,
          origin: normalized,
          source: MirrorCandidateSource.preset,
        ),
      );
    }
  }

  for (final raw in discoveredMirrors) {
    final normalized = normalizeValidHttpsHost(raw);
    if (normalized == null || !seen.add(normalized)) {
      continue;
    }
    final parsed = Uri.tryParse(normalized);
    final label = parsed != null && parsed.host.isNotEmpty
        ? '发现 (${parsed.host})'
        : normalized;
    candidates.add(
      MirrorCandidate(
        label: label,
        origin: normalized,
        source: MirrorCandidateSource.discovered,
      ),
    );
  }

  if (activeHost != null) {
    final normalizedActive = normalizeValidHttpsHost(activeHost);
    if (normalizedActive != null && seen.add(normalizedActive)) {
      final parsed = Uri.tryParse(normalizedActive);
      final label = parsed != null && parsed.host.isNotEmpty
          ? '自定义 (${parsed.host})'
          : '自定义';
      candidates.add(
        MirrorCandidate(
          label: label,
          origin: normalizedActive,
          source: MirrorCandidateSource.custom,
        ),
      );
    }
  }

  return candidates;
}

/// Opens the unified single-level mirror picker sheet.
///
/// Loads cached mirrors from local storage without making any automatic network
/// requests. Speed testing, release-page mirror discovery, and manual custom
/// host input are all explicit on-demand actions inside the sheet.
///
/// Returns `true` if a different valid host was persisted and activated.
Future<bool> showMirrorPickerSheet(BuildContext context) async {
  final previousHost = host;
  List<String> cachedMirrors = const <String>[];
  try {
    cachedMirrors = await mirrorDiscoveryService.loadCachedMirrors();
  } catch (_) {
    // Ignore cache read failures; presets and manual input remain available.
  }
  if (!context.mounted) {
    return false;
  }
  final selected = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (BuildContext sheetContext) {
      return _MirrorPickerSheet(initialDiscoveredMirrors: cachedMirrors);
    },
  );
  return selected == true && host != previousHost;
}

class _MirrorPickerSheet extends StatefulWidget {
  const _MirrorPickerSheet({required this.initialDiscoveredMirrors});

  final List<String> initialDiscoveredMirrors;

  @override
  State<_MirrorPickerSheet> createState() => _MirrorPickerSheetState();
}

class _MirrorPickerSheetState extends State<_MirrorPickerSheet> {
  late List<String> _discoveredMirrors;
  late List<MirrorCandidate> _candidates;
  final Map<String, MirrorProbeResult> _probeResults =
      <String, MirrorProbeResult>{};
  final Set<String> _probingOrigins = <String>{};

  bool _probing = false;
  bool _refreshing = false;
  bool _applying = false;
  String? _statusMessage;
  bool _statusIsError = false;
  int _probeSeq = 0;

  @override
  void initState() {
    super.initState();
    _discoveredMirrors = List<String>.from(widget.initialDiscoveredMirrors);
    _candidates = buildMirrorCandidates(
      discoveredMirrors: _discoveredMirrors,
      activeHost: host,
    );
  }

  MirrorCandidate? _fastestReachableCandidate() {
    MirrorCandidate? bestCandidate;
    int? bestLatency;
    for (final candidate in _candidates) {
      final result = _probeResults[candidate.origin];
      if (result == null || !result.reachable) {
        continue;
      }
      final latency = result.latencyMs ?? 1 << 30;
      if (bestCandidate == null || latency < bestLatency!) {
        bestCandidate = candidate;
        bestLatency = latency;
      }
    }
    return bestCandidate;
  }

  Future<void> _runProbe() async {
    if (_probing || _applying) {
      return;
    }
    final seq = ++_probeSeq;
    final origins = _candidates.map((c) => c.origin).toList(growable: false);
    setState(() {
      _probing = true;
      _probingOrigins
        ..clear()
        ..addAll(origins);
    });
    try {
      await mirrorProbeService.probeAll(
        origins,
        onResult: (MirrorProbeResult result) {
          if (!mounted || seq != _probeSeq) {
            return;
          }
          setState(() {
            _probeResults[result.origin] = result;
            _probingOrigins.remove(result.origin);
          });
        },
      );
    } finally {
      if (mounted && seq == _probeSeq) {
        setState(() {
          _probing = false;
          _probingOrigins.clear();
        });
      }
    }
  }

  Future<void> _refreshMirrors() async {
    if (_refreshing || _applying) {
      return;
    }
    setState(() {
      _refreshing = true;
      _statusMessage = null;
      _statusIsError = false;
    });
    try {
      final result = await mirrorDiscoveryService.discoverMirrors(
        forceRefresh: true,
      );
      if (!mounted) {
        return;
      }
      final String status;
      final bool isError;
      if (result.hasError) {
        isError = true;
        status = result.mirrors.isNotEmpty
            ? '刷新失败，已保留当前线路与缓存'
            : '刷新失败，暂无可用缓存';
      } else if (result.mirrors.isEmpty) {
        isError = false;
        status = '未发现新的可用线路';
      } else {
        isError = false;
        status = '已更新 ${result.mirrors.length} 条发现线路';
      }
      setState(() {
        _discoveredMirrors = List<String>.from(result.mirrors);
        _candidates = buildMirrorCandidates(
          discoveredMirrors: _discoveredMirrors,
          activeHost: host,
        );
        _statusMessage = status;
        _statusIsError = isError;
      });
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _statusMessage = _discoveredMirrors.isNotEmpty
            ? '刷新失败，已保留当前线路与缓存'
            : '刷新失败，暂无可用缓存';
        _statusIsError = true;
      });
    } finally {
      if (mounted) {
        setState(() {
          _refreshing = false;
        });
      }
    }
  }

  Future<void> _selectCandidate(MirrorCandidate candidate) async {
    if (_applying) {
      return;
    }
    setState(() {
      _applying = true;
    });
    final ok = await applyHostSelection(
      candidate.origin,
      isCustom: candidate.source != MirrorCandidateSource.preset,
    );
    if (!mounted) {
      return;
    }
    if (!ok) {
      setState(() {
        _applying = false;
      });
      defaultToast(context, '请填写有效的公开 HTTPS 域名（仅支持默认 443 端口）');
      return;
    }
    Navigator.of(context).pop(true);
  }

  Future<void> _inputCustomHost() async {
    if (_applying) {
      return;
    }
    final input = await displayTextInputDialog(
      context,
      title: '手动输入分流',
      src: host,
      hint: 'https://www.example.com',
    );
    if (!mounted || input == null) {
      return;
    }
    final normalized = normalizeValidHttpsHost(input);
    if (normalized == null) {
      defaultToast(context, '请填写有效的公开 HTTPS 域名（仅支持默认 443 端口）');
      return;
    }
    setState(() {
      _applying = true;
    });
    final ok = await applyHostSelection(normalized, isCustom: true);
    if (!mounted) {
      return;
    }
    if (!ok) {
      setState(() {
        _applying = false;
      });
      defaultToast(context, '请填写有效的公开 HTTPS 域名（仅支持默认 443 端口）');
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final fastest = _fastestReachableCandidate();
    final fastestResult = fastest != null ? _probeResults[fastest.origin] : null;
    final maxSheetHeight = MediaQuery.sizeOf(context).height * 0.82;

    return ConstrainedBox(
      key: mirrorPickerSheetKey,
      constraints: BoxConstraints(maxHeight: maxSheetHeight),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '选择分流',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '当前：${Uri.tryParse(host)?.host ?? host}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  key: mirrorSheetProbeButtonKey,
                  onPressed: (_probing || _applying) ? null : _runProbe,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 44),
                  ),
                  icon: _probing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.speed_rounded, size: 18),
                  label: Text(_probing ? '测速中' : '测速'),
                ),
                OutlinedButton.icon(
                  key: mirrorSheetRefreshButtonKey,
                  onPressed: (_refreshing || _applying)
                      ? null
                      : _refreshMirrors,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 44),
                  ),
                  icon: _refreshing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(_refreshing ? '刷新中' : '刷新线路'),
                ),
                OutlinedButton.icon(
                  key: mirrorSheetCustomHostButtonKey,
                  onPressed: _applying ? null : _inputCustomHost,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 44),
                  ),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('手动输入'),
                ),
              ],
            ),
            if (fastest != null && fastestResult != null) ...[
              const SizedBox(height: 10),
              FilledButton.icon(
                key: mirrorSheetSelectFastestButtonKey,
                onPressed: _applying ? null : () => _selectCandidate(fastest),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(double.infinity, 48),
                ),
                icon: const Icon(Icons.bolt_rounded, size: 18),
                label: Text(
                  fastestResult.latencyMs != null
                      ? '选用最快线路（${fastest.label} · ${fastestResult.latencyMs} ms）'
                      : '选用最快线路（${fastest.label}）',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            if (_statusMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                _statusMessage!,
                key: mirrorSheetStatusKey,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: _statusIsError
                      ? colorScheme.error
                      : colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 12),
            const Divider(height: 1),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount: _candidates.length,
                separatorBuilder: (_, _) => const SizedBox(height: 6),
                itemBuilder: (BuildContext context, int index) {
                  final candidate = _candidates[index];
                  final isActive = candidate.origin == host;
                  final isProbingRow = _probingOrigins.contains(
                    candidate.origin,
                  );
                  final probeResult = _probeResults[candidate.origin];
                  return _MirrorCandidateTile(
                    candidate: candidate,
                    isActive: isActive,
                    isProbing: isProbingRow,
                    probeResult: probeResult,
                    onTap: _applying
                        ? null
                        : () => unawaited(_selectCandidate(candidate)),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MirrorCandidateTile extends StatelessWidget {
  const _MirrorCandidateTile({
    required this.candidate,
    required this.isActive,
    required this.isProbing,
    required this.probeResult,
    required this.onTap,
  });

  final MirrorCandidate candidate;
  final bool isActive;
  final bool isProbing;
  final MirrorProbeResult? probeResult;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final tileBackground = isActive
        ? colorScheme.primaryContainer.withValues(alpha: 0.35)
        : colorScheme.surfaceContainerLow;
    final borderColor = isActive
        ? colorScheme.primary
        : colorScheme.outlineVariant;

    return Material(
      color: tileBackground,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: borderColor, width: isActive ? 1.5 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: mirrorRowKey(candidate.origin),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Icon(
                  isActive
                      ? Icons.check_circle_rounded
                      : Icons.public_rounded,
                  color: isActive
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                  size: 22,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            candidate.label,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: isActive
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                          if (isActive)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: colorScheme.primary,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                '当前',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onPrimary,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        candidate.displayHost,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (isProbing || probeResult != null) ...[
                        const SizedBox(height: 4),
                        _buildProbeStatus(theme, colorScheme),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProbeStatus(ThemeData theme, ColorScheme colorScheme) {
    if (isProbing) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(strokeWidth: 1.8),
          ),
          const SizedBox(width: 6),
          Text(
            '测速中...',
            style: theme.textTheme.labelMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }
    final result = probeResult!;
    final isDark = theme.brightness == Brightness.dark;
    final statusColor = result.reachable
        ? (isDark ? Colors.green.shade300 : Colors.green.shade800)
        : colorScheme.error;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          result.reachable
              ? Icons.check_circle_outline_rounded
              : Icons.error_outline_rounded,
          size: 14,
          color: statusColor,
        ),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            result.statusLabel,
            style: theme.textTheme.labelMedium?.copyWith(
              color: statusColor,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}
