import 'package:event/event.dart';
import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';

const String numericSearchSourcePropertyKey = 'numeric_search_source';
const Key settingsNumericSearchSourceKey = ValueKey<String>(
  'settings_numeric_search_source',
);

enum NumericSearchSource {
  wnacgOnly,
  jmOnly,
  both,
}

const Map<NumericSearchSource, String> _nameMap = {
  NumericSearchSource.wnacgOnly: '仅 WNACG',
  NumericSearchSource.jmOnly: 'JM 标题转搜 WNACG',
  NumericSearchSource.both: '两者（数字也查 JM，自动转搜标题）',
};

NumericSearchSource _value = NumericSearchSource.both;
final Event numericSearchSourceEvent = Event();

NumericSearchSource get numericSearchSource => _value;

String get numericSearchSourceName => _nameMap[_value]!;

Map<NumericSearchSource, String> get numericSearchSourceLabels => _nameMap;

Future<void> setNumericSearchSource(NumericSearchSource target) async {
  await methods.saveProperty(
    k: numericSearchSourcePropertyKey,
    v: '$target',
  );
  if (_value != target) {
    _value = target;
    numericSearchSourceEvent.broadcast();
  }
}

Future<void> chooseNumericSearchSource(BuildContext context) async {
  final target = await chooseMapDialog<NumericSearchSource>(
    context,
    title: '请选择纯数字搜索来源',
    values: _nameMap.map((key, value) => MapEntry(value, key)),
  );
  if (target != null && target != _value) {
    await setNumericSearchSource(target);
  }
}

NumericSearchSource parseNumericSearchSource(String raw) {
  final trimmed = raw.trim();
  for (final value in NumericSearchSource.values) {
    if ('$value' == trimmed || value.name == trimmed) {
      return value;
    }
  }
  return NumericSearchSource.both;
}

Future<void> initNumericSearchSource() async {
  _value = parseNumericSearchSource(
    await methods.loadProperty(k: numericSearchSourcePropertyKey),
  );
}

Widget numericSearchSourceSetting() {
  return const _NumericSearchSourceSetting();
}

class _NumericSearchSourceSetting extends StatefulWidget {
  const _NumericSearchSourceSetting();

  @override
  State<_NumericSearchSourceSetting> createState() =>
      _NumericSearchSourceSettingState();
}

class _NumericSearchSourceSettingState
    extends State<_NumericSearchSourceSetting> {
  @override
  void initState() {
    super.initState();
    numericSearchSourceEvent.subscribe(_onChanged);
  }

  @override
  void dispose() {
    numericSearchSourceEvent.unsubscribe(_onChanged);
    super.dispose();
  }

  void _onChanged(Object? _) {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: settingsNumericSearchSourceKey,
      title: const Text('纯数字搜索来源'),
      subtitle: Text(numericSearchSourceName),
      onTap: () async {
        await chooseNumericSearchSource(context);
        if (mounted) {
          setState(() {});
        }
      },
    );
  }
}
