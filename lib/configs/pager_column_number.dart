import 'package:event/event.dart';
import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';
import 'pager_view_mode.dart';

const _propertyName = "pager_column_number";
const Key settingsPagerColumnNumberKey = ValueKey<String>(
  'settings_pager_column_number',
);
const _columnChoices = <int>[1, 2, 3];
int _pagerColumnNumber = _columnChoices.last;

int get pagerColumnNumber => _pagerColumnNumber;
final pageColumnEvent = Event();

Future initPagerColumnCount() async {
  final saved = await methods.loadProperty(k: _propertyName);
  _pagerColumnNumber = normalizePagerColumnNumber(saved);
}

int normalizePagerColumnNumber(String value) =>
    (int.tryParse(value.trim()) ?? _columnChoices.last)
        .clamp(_columnChoices.first, _columnChoices.last)
        .toInt();

Future choosePagerColumnCount(BuildContext context) async {
  final choose = await chooseListDialog(
    context,
    title: "分页每行漫画数",
    values: _columnChoices,
  );
  if (choose != null) {
    await methods.saveProperty(k: _propertyName, v: choose.toString());
    _pagerColumnNumber = choose;
    pageColumnEvent.broadcast();
  }
}

Widget pagerColumnNumberSetting() {
  return const _PagerColumnNumberSetting();
}

class _PagerColumnNumberSetting extends StatefulWidget {
  const _PagerColumnNumberSetting();

  @override
  State<_PagerColumnNumberSetting> createState() =>
      _PagerColumnNumberSettingState();
}

class _PagerColumnNumberSettingState extends State<_PagerColumnNumberSetting> {
  @override
  void initState() {
    super.initState();
    pageColumnEvent.subscribe(_onChanged);
    currentPagerViewModeEvent.subscribe(_onChanged);
  }

  @override
  void dispose() {
    pageColumnEvent.unsubscribe(_onChanged);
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
    final isDetailMode = currentPagerViewMode == PagerViewMode.info;
    return ListTile(
      key: settingsPagerColumnNumberKey,
      enabled: !isDetailMode,
      title: const Text('每行列数'),
      subtitle: Text(
        isDetailMode ? '详情模式固定单列（网格模式可选 1-3 列）' : '$pagerColumnNumber 列',
      ),
      onTap: isDetailMode
          ? null
          : () async {
              await choosePagerColumnCount(context);
              if (mounted) {
                setState(() {});
              }
            },
    );
  }
}
