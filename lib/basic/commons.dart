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
  final value = color
      .toARGB32()
      .toRadixString(16)
      .padLeft(8, '0')
      .toUpperCase();
  return '#$value';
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

class _ColorPickerDialogState extends State<_ColorPickerDialog> {
  late Color _current;
  late final TextEditingController _controller;
  final _presets = <Color>[
    Colors.pink.shade200,
    Colors.pink.shade300,
    Colors.red.shade400,
    Colors.orange.shade400,
    Colors.amber.shade600,
    Colors.green.shade400,
    Colors.teal.shade400,
    Colors.blue.shade200,
    Colors.blue.shade400,
    Colors.indigo.shade400,
    Colors.purple.shade300,
    Colors.brown.shade400,
    Colors.grey.shade200,
    Colors.grey.shade500,
    Colors.grey.shade800,
    Colors.black,
    Colors.white,
    const Color(0xFF1E1E1E),
    const Color(0xFF20253B),
    const Color(0xFF191B26),
    const Color(0xFFFAFAFA),
    const Color(0xFF303030),
  ];

  @override
  void initState() {
    super.initState();
    _current = widget.initial;
    _controller = TextEditingController(text: colorToHex(widget.initial));
  }

  @override
  void dispose() {
    // The route may still build during its exit animation after pop resolves.
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: double.infinity,
              height: 48,
              decoration: BoxDecoration(
                color: _current,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.grey.shade400),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              decoration: const InputDecoration(
                labelText: '颜色值',
                hintText: '#AARRGGBB',
              ),
              onChanged: (value) {
                final parsed = parseColorHex(value);
                if (parsed != null) {
                  setState(() {
                    _current = parsed;
                  });
                }
              },
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _presets.map((color) {
                final selected = color.toARGB32() == _current.toARGB32();
                return InkWell(
                  onTap: () {
                    setState(() {
                      _current = color;
                      _controller.text = colorToHex(color);
                    });
                  },
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: selected
                            ? Theme.of(context).colorScheme.primary
                            : Colors.grey.shade500,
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
          onPressed: () {
            final parsed = parseColorHex(_controller.text) ?? _current;
            Navigator.of(context).pop(parsed);
          },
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
