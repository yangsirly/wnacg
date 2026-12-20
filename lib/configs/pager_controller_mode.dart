import 'package:event/event.dart';
import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';

const _propertyKey = "pager_controller_mode";
const Key settingsPagerControllerModeKey = ValueKey<String>(
  'settings_pager_controller_mode',
);
PagerControllerMode _value = PagerControllerMode.stream;
final currentPagerControllerModeEvent = Event();

PagerControllerMode get currentPagerControllerMode => _value;

enum PagerControllerMode {
  stream,
  pager,
}

Map<PagerControllerMode, String> _nameMap = {
  PagerControllerMode.stream: "流式",
  PagerControllerMode.pager: "分页器",
};

String get currentPagerControllerModeName => _nameMap[_value]!;

Future choosePagerControllerMode(BuildContext context) async {
  final target = await chooseMapDialog(context,
      title: "请选择分页模式",
      values: _nameMap.map((key, value) => MapEntry(value, key)));
  if (target != null && target != _value) {
    await methods.saveProperty(k: _propertyKey, v: "$target");
    _value = target;
    currentPagerControllerModeEvent.broadcast();
  }
}

PagerControllerMode _parse(String string) {
  for (var value in PagerControllerMode.values) {
    if ("$value" == string) {
      return value;
    }
  }
  return PagerControllerMode.stream;
}

Future initPagerControllerMode() async {
  _value = _parse(await methods.loadProperty(k: _propertyKey));
}

Widget pagerControllerModeSetting() {
  return const _PagerControllerModeSetting();
}

class _PagerControllerModeSetting extends StatefulWidget {
  const _PagerControllerModeSetting();

  @override
  State<_PagerControllerModeSetting> createState() =>
      _PagerControllerModeSettingState();
}

class _PagerControllerModeSettingState
    extends State<_PagerControllerModeSetting> {
  @override
  void initState() {
    super.initState();
    currentPagerControllerModeEvent.subscribe(_onChanged);
  }

  @override
  void dispose() {
    currentPagerControllerModeEvent.unsubscribe(_onChanged);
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
      key: settingsPagerControllerModeKey,
      title: const Text('翻页模式'),
      subtitle: Text(currentPagerControllerModeName),
      onTap: () async {
        await choosePagerControllerMode(context);
        if (mounted) {
          setState(() {});
        }
      },
    );
  }
}
