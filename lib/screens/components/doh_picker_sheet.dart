import 'package:flutter/material.dart';
import 'package:wnacg/backend/doh.dart' show DohProvider;
import 'package:wnacg/configs/doh.dart'
    show applyDohProvider, currentDohProvider;
import 'package:wnacg/screens/components/picker_option_tile.dart';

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
                PickerOptionTile(
                  inkWellKey: dohProviderRowKey(provider),
                  leadingIcon: provider == active
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  title: provider.label,
                  subtitle: provider.description,
                  isActive: provider == active,
                  onTap: _applying ? null : () => _selectProvider(provider),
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
