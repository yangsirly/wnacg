import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_styled_toast/flutter_styled_toast.dart';

import '../configs/themes.dart';

final RouteObserver<ModalRoute<void>> routeObserver =
    RouteObserver<ModalRoute<void>>();

class Entity<T> {
  final String title;
  final T value;

  Entity(this.title, this.value);
}

class _PickerOption<R> {
  final String label;
  final R result;
  final bool selected;

  const _PickerOption({
    required this.label,
    required this.result,
    required this.selected,
  });
}

Future<R?> _showPickerDialog<R>(
  BuildContext context, {
  required String title,
  required List<_PickerOption<R>> options,
  String? tips,
}) {
  return showDialog<R>(
    context: context,
    animationStyle: appShouldReduceMotion(context)
        ? AnimationStyle.noAnimation
        : null,
    builder: (BuildContext dialogContext) {
      final theme = Theme.of(dialogContext);
      final colorScheme = theme.colorScheme;
      final accentColor = appAccentColor(dialogContext);
      final selectedTileColor = colorScheme.onSurface.withValues(alpha: 0.06);
      return AlertDialog(
        title: Text(title),
        scrollable: true,
        contentPadding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            for (final option in options)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                selected: option.selected,
                selectedColor: colorScheme.onSurface,
                selectedTileColor: selectedTileColor,
                title: Text(
                  option.label,
                  style: option.selected
                      ? const TextStyle(fontWeight: FontWeight.w500)
                      : null,
                ),
                trailing: option.selected
                    ? Icon(Icons.check, size: 20, color: accentColor)
                    : null,
                onTap: () => Navigator.of(dialogContext).pop(option.result),
              ),
            if (tips != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
                child: Text(
                  tips,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
        ],
      );
    },
  );
}

/// 创建一个单选对话框, 用户取消选择返回null, 否则返回所选内容
Future<Entity<T>?> chooseEntity<T>(
  BuildContext context,
  String title,
  List<Entity<T>> items, {
  String? tips,
  T? currentValue,
}) async {
  return _showPickerDialog<Entity<T>>(
    context,
    title: title,
    tips: tips,
    options: items
        .map(
          (e) => _PickerOption<Entity<T>>(
            label: e.title,
            result: e,
            selected: currentValue != null && e.value == currentValue,
          ),
        )
        .toList(growable: false),
  );
}

Future<T?> chooseMapDialog<T>(
  BuildContext buildContext, {
  required String title,
  required Map<String, T> values,
  String? tips,
  T? currentValue,
}) async {
  return _showPickerDialog<T>(
    buildContext,
    title: title,
    tips: tips,
    options: values.entries
        .map(
          (e) => _PickerOption<T>(
            label: e.key,
            result: e.value,
            selected: currentValue != null && e.value == currentValue,
          ),
        )
        .toList(growable: false),
  );
}

/// 显示一个toast
void defaultToast(BuildContext context, String title, {duration = 2}) {
  final reduceMotion = appShouldReduceMotion(context);
  showToast(
    title,
    context: context,
    position: StyledToastPosition.bottom,
    animation: reduceMotion
        ? StyledToastAnimation.none
        : StyledToastAnimation.fade,
    reverseAnimation: reduceMotion
        ? StyledToastAnimation.none
        : StyledToastAnimation.fade,
    duration: Duration(seconds: duration),
    animDuration: reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 180),
    curve: Curves.easeOut,
    reverseCurve: Curves.easeIn,
  );
}

Future<T?> chooseListDialog<T>(
  BuildContext context, {
  required List<T> values,
  required String title,
  String? tips,
  T? currentValue,
}) async {
  return _showPickerDialog<T>(
    context,
    title: title,
    tips: tips,
    options: values
        .map(
          (e) => _PickerOption<T>(
            label: '$e',
            result: e,
            selected: currentValue != null && e == currentValue,
          ),
        )
        .toList(growable: false),
  );
}

Future<String?> displayTextInputDialog(
  BuildContext context, {
  String? title,
  String src = "",
  String? hint,
  String? desc,
  bool isPasswd = false,
}) {
  var value = src;
  return showDialog<String>(
    context: context,
    builder: (context) {
      return AlertDialog(
        title: title == null ? null : Text(title),
        content: SingleChildScrollView(
          child: ListBody(
            children: [
              TextFormField(
                initialValue: src,
                onChanged: (next) => value = next,
                decoration: InputDecoration(hintText: hint),
                obscureText: isPasswd,
                obscuringCharacter: '\u2022',
              ),
              ...(desc == null
                  ? []
                  : [
                      Container(
                        padding: const EdgeInsets.only(top: 20, bottom: 10),
                        child: Text(
                          desc,
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context).textTheme.bodyLarge?.color
                                ?.withValues(alpha: 0.5),
                          ),
                        ),
                      ),
                    ]),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () {
              Navigator.of(context).pop();
            },
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(context).pop(value);
            },
            child: const Text('确定'),
          ),
        ],
      );
    },
  );
}

String colorToHex(Color color) {
  final value = (color.toARGB32() & 0xFFFFFF)
      .toRadixString(16)
      .padLeft(6, '0')
      .toUpperCase();
  return '#$value';
}

final RegExp _sixDigitHexPattern = RegExp(r'^#?[0-9a-fA-F]{6}$');

Color? _parseOpaqueColorHex(String raw) {
  final trimmed = raw.trim();
  if (!_sixDigitHexPattern.hasMatch(trimmed)) {
    return null;
  }
  final hex = trimmed.startsWith('#') ? trimmed.substring(1) : trimmed;
  final rgb = int.tryParse(hex, radix: 16);
  if (rgb == null) {
    return null;
  }
  return Color(0xFF000000 | rgb);
}

Color? parseColorHex(String raw) {
  var hex = raw.trim();
  if (hex.startsWith('#')) {
    hex = hex.substring(1);
  }
  if (hex.length == 6) {
    hex = 'FF$hex';
  }
  if (hex.length != 8) {
    return null;
  }
  final value = int.tryParse(hex, radix: 16);
  if (value == null) {
    return null;
  }
  return Color(value);
}

Future<Color?> showColorPickerDialog(
  BuildContext context, {
  required Color initial,
  required String title,
}) {
  return showDialog<Color>(
    context: context,
    builder: (_) => _ColorPickerDialog(initial: initial, title: title),
  );
}

class _ColorPickerDialog extends StatefulWidget {
  final Color initial;
  final String title;

  const _ColorPickerDialog({required this.initial, required this.title});

  @override
  State<_ColorPickerDialog> createState() => _ColorPickerDialogState();
}

/// Chromatic accent swatches verified to maintain at least 3.0:1 contrast on
/// light (#FFFFFF), classic dark (#303030), and AMOLED dark (#000000) surfaces.
final List<Color> accentColorPickerPresets = List<Color>.unmodifiable(<Color>[
  Colors.pink.shade400,
  Colors.pink.shade500,
  Colors.red.shade400,
  Colors.deepOrange.shade500,
  Colors.orange.shade800,
  Colors.lightGreen.shade700,
  Colors.green.shade600,
  Colors.teal.shade500,
  Colors.cyan.shade700,
  Colors.blue.shade600,
  Colors.indigo.shade300,
  Colors.purple.shade300,
  Colors.deepPurple.shade300,
  Colors.brown.shade300,
]);

double _colorContrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = la > lb ? la : lb;
  final darker = la > lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}

bool _isLowContrastAccent(
  Color seed, {
  required ColorScheme seeded,
  required Color surface,
}) {
  return _colorContrastRatio(seeded.primary, surface) < 3.0 ||
      _colorContrastRatio(seeded.primary, seeded.onPrimary) < 4.5 ||
      _colorContrastRatio(seeded.primaryContainer, seeded.onPrimaryContainer) <
          4.5 ||
      _colorContrastRatio(seed, surface) < 3.0;
}

class _ColorPickerDialogState extends State<_ColorPickerDialog> {
  late Color _current;
  Color? _parsedInput;
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _current = widget.initial.withAlpha(0xFF);
    _parsedInput = _current;
    _controller = TextEditingController(text: colorToHex(_current));
  }

  @override
  void dispose() {
    // The route may still build during its exit animation after pop resolves.
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final seeded = ColorScheme.fromSeed(
      seedColor: _current,
      brightness: theme.brightness,
    );
    final isValid = _parsedInput != null;
    final lowContrast = _isLowContrastAccent(
      _current,
      seeded: seeded,
      surface: colorScheme.surface,
    );
    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colorScheme.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: colorScheme.onSurface.withValues(alpha: 0.24),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      key: const ValueKey<String>(
                        'color_picker_preview_appbar',
                      ),
                      color: seeded.primary,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Text(
                        '书架',
                        style: TextStyle(
                          color: seeded.onPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            key: const ValueKey<String>(
                              'color_picker_preview_button',
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: seeded.primary,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Text(
                              '阅读',
                              style: TextStyle(
                                color: seeded.onPrimary,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          Container(
                            key: const ValueKey<String>(
                              'color_picker_preview_chip_primary',
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: seeded.primaryContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              '全彩',
                              style: TextStyle(
                                color: seeded.onPrimaryContainer,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          Container(
                            key: const ValueKey<String>(
                              'color_picker_preview_chip_secondary',
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: seeded.secondaryContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              '汉化',
                              style: TextStyle(
                                color: seeded.onSecondaryContainer,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              decoration: InputDecoration(
                labelText: '颜色值',
                hintText: '#RRGGBB',
                errorText: isValid ? null : '请输入 6 位十六进制颜色值，如 #1976D2',
                errorMaxLines: 2,
                helperText: isValid && lowContrast
                    ? '该颜色在当前主题背景上对比度较低，建议选择中等亮度颜色'
                    : null,
                helperMaxLines: 2,
              ),
              onChanged: (value) {
                final parsed = _parseOpaqueColorHex(value);
                setState(() {
                  _parsedInput = parsed;
                  if (parsed != null) {
                    _current = parsed;
                  }
                });
              },
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: accentColorPickerPresets.map((color) {
                final opaque = color.withAlpha(0xFF);
                final selected = opaque.toARGB32() == _current.toARGB32();
                return InkWell(
                  onTap: () {
                    setState(() {
                      _current = opaque;
                      _parsedInput = opaque;
                      _controller.text = colorToHex(opaque);
                    });
                  },
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: opaque,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: selected
                            ? colorScheme.primary
                            : colorScheme.onSurface.withValues(alpha: 0.45),
                        width: selected ? 2.5 : 1,
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: isValid
              ? () => Navigator.of(context).pop(_parsedInput)
              : null,
          child: const Text('确定'),
        ),
      ],
    );
  }
}

Future<bool> confirmDialog(
  BuildContext context,
  String title,
  String content, {
  bool isDestructive = false,
}) async {
  return await showDialog<bool>(
        context: context,
        builder: (context) {
          final colorScheme = Theme.of(context).colorScheme;
          return AlertDialog(
            title: Text(title),
            content: SingleChildScrollView(
              child: ListBody(children: <Widget>[Text(content)]),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () {
                  Navigator.of(context).pop(false);
                },
                child: const Text('取消'),
              ),
              FilledButton(
                style: isDestructive
                    ? FilledButton.styleFrom(
                        backgroundColor: colorScheme.error,
                        foregroundColor: colorScheme.onError,
                      )
                    : null,
                onPressed: () {
                  Navigator.of(context).pop(true);
                },
                child: const Text('确定'),
              ),
            ],
          );
        },
      ) ??
      false;
}

/// 复制内容到剪切板
void copyToClipBoard(BuildContext context, String string) {
  if (string.isNotEmpty) {
    Clipboard.setData(ClipboardData(text: string));
  }
  defaultToast(context, "已复制到剪切板");
}

/// 直接复制内容到剪切板并提示
void confirmCopy(BuildContext context, String content) {
  copyToClipBoard(context, content);
}
