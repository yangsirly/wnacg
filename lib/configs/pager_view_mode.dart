import 'package:event/event.dart';
import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';

const _propertyKey = "pager_view_mode";
const Key settingsPagerViewModeKey = ValueKey<String>(
  'settings_pager_view_mode',
);
PagerViewMode _value = PagerViewMode.info;
final Event currentPagerViewModeEvent = Event();

PagerViewMode get currentPagerViewMode => _value;

enum PagerViewMode {
  cover,
  info,
  titleInCover,
  titleAndCover,
}

Map<PagerViewMode, String> _nameMap = {
  PagerViewMode.cover: "封面",
  PagerViewMode.info: "详情",
  PagerViewMode.titleInCover: "标题叠在封面上",
  PagerViewMode.titleAndCover: "标题在封面下方",
};

String get currentPagerViewModeName => _nameMap[_value]!;

Future choosePagerViewMode(BuildContext context) async {
  final target = await chooseMapDialog(context,
      title: "请选择展现形式",
      values: _nameMap.map((key, value) => MapEntry(value, key)));
  if (target != null && target != _value) {
    await methods.saveProperty(k: _propertyKey, v: "$target");
    _value = target;
    currentPagerViewModeEvent.broadcast();
  }
}

PagerViewMode _parse(String string) {
  for (var value in PagerViewMode.values) {
    if ("$value" == string) {
      return value;
    }
  }
  return PagerViewMode.info;
}

Future initPagerViewMode() async {
  _value = _parse(await methods.loadProperty(k: _propertyKey));
}

Widget pagerViewModeSetting() {
  return const _PagerViewModeSetting();
}

class _PagerViewModeSetting extends StatefulWidget {
  const _PagerViewModeSetting();

  @override
  State<_PagerViewModeSetting> createState() => _PagerViewModeSettingState();
}

class _PagerViewModeSettingState extends State<_PagerViewModeSetting> {
  @override
  void initState() {
    super.initState();
    currentPagerViewModeEvent.subscribe(_onChanged);
  }

  @override
  void dispose() {
    currentPagerViewModeEvent.unsubscribe(_onChanged);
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
      key: settingsPagerViewModeKey,
      title: const Text('视图模式'),
      subtitle: Text(currentPagerViewModeName),
      onTap: () async {
        await choosePagerViewMode(context);
        if (mounted) {
          setState(() {});
        }
      },
    );
  }
}
