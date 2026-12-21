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
  JmAlbumMetadata? _result;
  int _lookupGeneration = 0;

  @override
  void dispose() {
    _lookupGeneration++;
    _controller.dispose();
    super.dispose();
  }

  Future<void> _lookup() async {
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
      });
    } on JmBridgeChallengeException {
      if (!mounted || generation != _lookupGeneration) return;
      setState(() {
        _loading = false;
        _error = 'JM 页面返回了人机验证，已停止请求。请稍后再试或直接使用漫画标题搜索。';
      });
    } on JmBridgeException catch (error) {
      if (!mounted || generation != _lookupGeneration) return;
      setState(() {
        _loading = false;
        _error = error.message;
      });
    } catch (_) {
      if (!mounted || generation != _lookupGeneration) return;
      setState(() {
        _loading = false;
        _error = '查询失败，请检查网络或直接使用漫画标题搜索。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final result = _result;
    return AlertDialog(
      key: jmBridgeDialogKey,
      title: const Text('禁漫号元数据查找'),
      content: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '输入数字禁漫号（JM ID），仅无 Cookie 读取网页标题与作者；不下载图片、不使用账号凭据，也不会将 JM 号当作 WNACG 漫画 ID。',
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
                      Text(result.title, style: theme.textTheme.titleSmall),
                      if (result.author != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          '作者：${result.author}',
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                      if (result.sourceUri != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          '来源：${result.sourceUri!.host}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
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
        if (result == null)
          FilledButton(
            key: jmBridgeLookupButtonKey,
            onPressed: _loading ? null : _lookup,
            child: const Text('解析元数据'),
          )
        else
          FilledButton(
            key: jmBridgeSearchWnacgButtonKey,
            onPressed: () => Navigator.of(context).pop(result.searchKeyword),
            child: const Text('用标题搜索 WNACG'),
          ),
      ],
    );
  }
}
