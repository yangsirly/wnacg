import 'dart:async';

import 'package:event/event.dart';
import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';

/// Parses [raw] into a value from [values] by trimming whitespace and matching
/// either `'$value'` or `value.name`. Returns `null` when no value matches.
T? tryParseEnumValue<T extends Enum>(String raw, List<T> values) {
  final trimmed = raw.trim();
  for (final value in values) {
    if ('$value' == trimmed || value.name == trimmed) {
      return value;
    }
  }
  return null;
}

/// Parses [raw] into a value from [values], returning [fallback] when unmatched.
T parseEnumValue<T extends Enum>(String raw, List<T> values, T fallback) {
  return tryParseEnumValue(raw, values) ?? fallback;
}

/// Shows a [chooseMapDialog] for [values], persists the selection via
/// [methods.saveProperty], runs [onSelected], and broadcasts [event].
///
/// When [onlySaveOnChange] is `true` and the selected value equals
/// [currentValue], no property write, callback, or broadcast is performed.
Future<T?> chooseAndSaveEnumConfig<T extends Enum>(
  BuildContext context, {
  required String title,
  required String propertyKey,
  required Iterable<T> values,
  required String Function(T value) labelBuilder,
  T? currentValue,
  bool onlySaveOnChange = false,
  String Function(T value)? serialize,
  FutureOr<void> Function(T value)? onSelected,
  Event? event,
}) async {
  final options = <String, T>{
    for (final value in values) labelBuilder(value): value,
  };
  final selected = await chooseMapDialog<T>(
    context,
    title: title,
    values: options,
    currentValue: currentValue,
  );
  if (selected == null) {
    return null;
  }
  if (onlySaveOnChange && selected == currentValue) {
    return null;
  }
  await methods.saveProperty(
    k: propertyKey,
    v: serialize != null ? serialize(selected) : '$selected',
  );
  if (onSelected != null) {
    await onSelected(selected);
  }
  event?.broadcast();
  return selected;
}

/// A reactive [ListTile] that rebuilds whenever any of [events] broadcasts.
class EventSettingListTile extends StatefulWidget {
  final List<Event> events;
  final Key? tileKey;
  final String title;
  final String Function() subtitleBuilder;
  final bool Function()? enabledBuilder;
  final FutureOr<void> Function(BuildContext context)? onTap;

  const EventSettingListTile({
    super.key,
    required this.events,
    this.tileKey,
    required this.title,
    required this.subtitleBuilder,
    this.enabledBuilder,
    this.onTap,
  });

  @override
  State<EventSettingListTile> createState() => _EventSettingListTileState();
}

class _EventSettingListTileState extends State<EventSettingListTile> {
  @override
  void initState() {
    super.initState();
    for (final event in widget.events) {
      event.subscribe(_onChanged);
    }
  }

  @override
  void didUpdateWidget(covariant EventSettingListTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_sameEvents(oldWidget.events, widget.events)) {
      for (final event in oldWidget.events) {
        event.unsubscribe(_onChanged);
      }
      for (final event in widget.events) {
        event.subscribe(_onChanged);
      }
    }
  }

  @override
  void dispose() {
    for (final event in widget.events) {
      event.unsubscribe(_onChanged);
    }
    super.dispose();
  }

  bool _sameEvents(List<Event> a, List<Event> b) {
    if (identical(a, b)) {
      return true;
    }
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) {
        return false;
      }
    }
    return true;
  }

  void _onChanged(Object? _) {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabledBuilder?.call() ?? true;
    final onTap = widget.onTap;
    return ListTile(
      key: widget.tileKey,
      enabled: enabled,
      title: Text(widget.title),
      subtitle: Text(widget.subtitleBuilder()),
      onTap: !enabled || onTap == null
          ? null
          : () async {
              await onTap(context);
              if (mounted) {
                setState(() {});
              }
            },
    );
  }
}
