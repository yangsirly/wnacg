import 'package:flutter/material.dart';
import 'package:wnacg/backend/doh.dart' show DohProvider;
import 'package:wnacg/configs/doh.dart'
    show applyDohProvider, currentDohProvider;

const Key dohPickerSheetKey = Key('DOH_PICKER_SHEET');
const Key dohPickerWebViewNoteKey = Key('DOH_PICKER_WEBVIEW_NOTE');

Key dohProviderRowKey(DohProvider provider) =>
    Key('DOH_PROVIDER_ROW_${provider.storageValue}');

/// Opens the single-level modal bottom sheet for choosing a preset DoH
/// provider or returning to default OS DNS.
///
/// Makes zero network requests while opening or displaying options. Returns
/// `true` if a different provider was persisted and activated.
Future<bool> showDohPickerSheet(BuildContext context) async {
  final previous = currentDohProvider;
  final selected = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (BuildContext sheetContext) {
      return const _DohPickerSheet();
    },
  );
  return selected == true && currentDohProvider != previous;
}

class _DohPickerSheet extends StatefulWidget {
  const _DohPickerSheet();

  @override
  State<_DohPickerSheet> createState() => _DohPickerSheetState();
}

class _DohPickerSheetState extends State<_DohPickerSheet> {
  bool _applying = false;

  Future<void> _selectProvider(DohProvider provider) async {
    if (_applying) {
      return;
    }
    setState(() {
      _applying = true;
    });
    try {
      final changed = await applyDohProvider(provider);
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(changed);
    } finally {
      if (mounted) {
        setState(() {
          _applying = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final active = currentDohProvider;

    return SafeArea(
      key: dohPickerSheetKey,
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '加密 DNS (DoH)',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '当运营商 DNS 污染导致无法加载列表或图片时，可启用加密 DNS 绕过基础解析干扰。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              for (final provider in DohProvider.values) ...[
                _DohProviderRow(
                  provider: provider,
                  isActive: provider == active,
                  enabled: !_applying,
                  onTap: () => _selectProvider(provider),
                ),
                const SizedBox(height: 8),
              ],
              const SizedBox(height: 4),
              Row(
                key: dohPickerWebViewNoteKey,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 16,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '仅应用于应用内网络请求（图源、封面、图片、账号接口）；系统内置登录 WebView 使用系统网络栈，不受此项影响。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DohProviderRow extends StatelessWidget {
  const _DohProviderRow({
    required this.provider,
    required this.isActive,
    required this.enabled,
    required this.onTap,
  });

  final DohProvider provider;
  final bool isActive;
  final bool enabled;
  final VoidCallback onTap;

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
        key: dohProviderRowKey(provider),
        onTap: enabled ? onTap : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Icon(
                  isActive
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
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
                            provider.label,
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
                        provider.description,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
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
}
