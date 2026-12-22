import 'package:flutter/material.dart';
import 'package:wnacg/backend/jm_bridge.dart';

const Key jmBridgeDialogKey = Key('JM_BRIDGE_DIALOG');
const Key jmBridgeIdInputKey = Key('JM_BRIDGE_ID_INPUT');
const Key jmBridgeLookupButtonKey = Key('JM_BRIDGE_LOOKUP_BUTTON');
const Key jmBridgeResultCardKey = Key('JM_BRIDGE_RESULT_CARD');
const Key jmBridgeSearchWnacgButtonKey = Key('JM_BRIDGE_SEARCH_WNACG_BUTTON');
const Key jmBridgeErrorTextKey = Key('JM_BRIDGE_ERROR_TEXT');

typedef JmMetadataFetcher = Future<JmAlbumMetadata> Function(String rawId);

/// Shows a lightweight dialog that accepts a numeric JM ID, performs a
/// cookie-less metadata lookup, and returns the parsed title to search WNACG.
Future<String?> showJmBridgeDialog({
  required BuildContext context,
  String initialId = '',
  JmMetadataFetcher? fetchMetadata,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => JmBridgeDialog(
      initialId: initialId,
      fetchMetadata: fetchMetadata ?? fetchJmAlbumMetadata,
    ),
  );
}

class JmBridgeDialog extends StatefulWidget {
  final String initialId;
  final JmMetadataFetcher fetchMetadata;

  const JmBridgeDialog({
    this.initialId = '',
    this.fetchMetadata = fetchJmAlbumMetadata,
    super.key,
  });

  @override
  State<JmBridgeDialog> createState() => _JmBridgeDialogState();
}

class _JmBridgeDialogState extends State<JmBridgeDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialId,
  );
  bool _loading = false;
  String? _error;
  bool _retryable = true;
  JmAlbumMetadata? _result;
  late final TextEditingController _titleController = TextEditingController();
  String? _titleError;
  int _lookupGeneration = 0;

  @override
  void dispose() {
    _lookupGeneration++;
    _controller.dispose();
    _titleController.dispose();
    super.dispose();
  }

  void _submitTitle() {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      setState(() => _titleError = '请输入搜索标题。');
      return;
    }
    Navigator.of(context).pop(title);
  }

  Future<void> _lookup() async {
    if (_loading) return;
    final normalized = parseJmId(_controller.text);
    if (normalized == null) {
      setState(() {
        _error = '请输入有效的数字禁漫号（例如 123456 或 JM123456）。';
        _result = null;
      });
      return;
    }
    final generation = ++_lookupGeneration;
    setState(() {
      _loading = true;
      _error = null;
      _result = null;
    });
    try {
      final metadata = await widget.fetchMetadata(normalized);
      if (!mounted || generation != _lookupGeneration) return;
      setState(() {
        _loading = false;
        _result = metadata;
        _titleController.text = metadata.title;
      });
    } catch (error) {
      if (!mounted || generation != _lookupGeneration) return;
      final failure = jmBridgeFailure(error);
      setState(() {
        _loading = false;
        _error = failure.label;
        _retryable = failure.canRetry;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final result = _result;
    return AlertDialog(
      key: jmBridgeDialogKey,
      title: const Text('禁漫号转搜 WNACG'),
      content: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '查找漫画标题与作者，再用标题搜索 WNACG。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: jmBridgeIdInputKey,
                controller: _controller,
                enabled: !_loading,
                decoration: const InputDecoration(
                  labelText: '禁漫号（JM ID）',
                  hintText: '例如：123456 或 JM123456',
                  border: OutlineInputBorder(),
                ),
                textInputAction: TextInputAction.search,
                onChanged: (_) => setState(() {
                  _lookupGeneration++;
                  _result = null;
                  _error = null;
                  _titleError = null;
                }),
                onSubmitted: (_) => _lookup(),
              ),
              if (_loading) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  key: jmBridgeErrorTextKey,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
              if (result == null && _error != null) ...[
                const SizedBox(height: 12),
                TextField(
                  key: const Key('JM_BRIDGE_MANUAL_TITLE_INPUT'),
                  controller: _titleController,
                  decoration: InputDecoration(
                    labelText: 'WNACG 搜索标题（可手动输入）',
                    border: const OutlineInputBorder(),
                    errorText: _titleError,
                  ),
                  textInputAction: TextInputAction.search,
                  onChanged: (_) => setState(() => _titleError = null),
                  onSubmitted: (_) => _submitTitle(),
                ),
              ],
              if (result != null) ...[
                const SizedBox(height: 12),
                Container(
                  key: jmBridgeResultCardKey,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'JM ${result.jmId}',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      if (result.author != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          '作者：${result.author}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                      const SizedBox(height: 8),
                      TextField(
                        key: const Key('JM_BRIDGE_TITLE_INPUT'),
                        controller: _titleController,
                        decoration: InputDecoration(
                          labelText: 'WNACG 搜索标题',
                          border: const OutlineInputBorder(),
                          errorText: _titleError,
                        ),
                        textInputAction: TextInputAction.search,
                        onChanged: (_) => setState(() => _titleError = null),
                        onSubmitted: (_) => _submitTitle(),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        if (result == null && (_error == null || _retryable))
          FilledButton(
            key: jmBridgeLookupButtonKey,
            onPressed: _loading ? null : _lookup,
            child: const Text('查找标题'),
          ),
        if (result == null && _error != null)
          FilledButton(
            key: jmBridgeSearchWnacgButtonKey,
            onPressed: _titleController.text.trim().isEmpty ? null : _submitTitle,
            child: const Text('用标题搜索 WNACG'),
          ),
        if (result != null)
          FilledButton(
            key: jmBridgeSearchWnacgButtonKey,
            onPressed: _titleController.text.trim().isEmpty ? null : _submitTitle,
            child: const Text('用标题搜索 WNACG'),
          ),
      ],
    );
  }
}
