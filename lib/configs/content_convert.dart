// 内容繁简体转换 (仅影响显示)

import 'package:event/event.dart';
import 'package:flutter/material.dart';

import '../backend/convert.dart';
import '../basic/commons.dart';
import '../basic/methods.dart';

const String contentConvertPropertyKey = 'contentConvertMode';
const String contentConvertLoadFailedMessage = '繁简转换词典加载失败，已回退原文';
const String contentConvertSaveFailedMessage = '繁简转换设置保存失败，请重试';

enum ContentConvertMode {
  off,
  s2t,
  t2s,
}

final contentConvertEvent = Event<EventArgs>();

ContentConvertMode _mode = ContentConvertMode.off;
ZhConverter? _converter;
String? _loadError;
final Set<ConvertDirection> _unavailableDirections = <ConvertDirection>{};
DictAssetLoader? _assetLoaderOverride;
int _loadSeq = 0;

ContentConvertMode get currentContentConvertMode => _mode;

String? get contentConvertLoadError => _loadError;

String contentConvertModeName(ContentConvertMode mode) {
  switch (mode) {
    case ContentConvertMode.off:
      return '关闭（原文）';
    case ContentConvertMode.s2t:
      return '简转繁';
    case ContentConvertMode.t2s:
      return '繁转简';
  }
}

ContentConvertMode _parseMode(String raw) {
  switch (raw.trim()) {
    case 's2t':
      return ContentConvertMode.s2t;
    case 't2s':
      return ContentConvertMode.t2s;
    case 'off':
    default:
      return ContentConvertMode.off;
  }
}

ConvertDirection? _directionForMode(ContentConvertMode mode) {
  switch (mode) {
    case ContentConvertMode.off:
      return null;
    case ContentConvertMode.s2t:
      return ConvertDirection.s2t;
    case ContentConvertMode.t2s:
      return ConvertDirection.t2s;
  }
}

Future<void> initContentConvert() async {
  String saved = '';
  try {
    saved = await methods.loadProperty(k: contentConvertPropertyKey);
  } catch (error) {
    debugPrint('Content convert preference load failed: $error');
  }
  final target = _parseMode(saved);
  await setContentConvertMode(target, persist: false);
}

Future<({bool ok, String? errorMessage})> _persistContentConvertMode(
  ContentConvertMode mode,
  int seq,
) async {
  try {
    await methods.saveProperty(
      k: contentConvertPropertyKey,
      v: mode.name,
    );
    return (ok: seq == _loadSeq, errorMessage: null);
  } catch (error) {
    if (seq != _loadSeq) {
      return (ok: false, errorMessage: null);
    }
    debugPrint('Content convert preference save failed ($mode): $error');
    return (ok: false, errorMessage: contentConvertSaveFailedMessage);
  }
}

Future<({bool ok, String? errorMessage})> _applyContentConvertMode(
  ContentConvertMode mode, {
  bool persist = true,
  DictAssetLoader? assetLoader,
}) async {
  final seq = ++_loadSeq;
  final direction = _directionForMode(mode);

  if (direction == null) {
    if (persist) {
      final result = await _persistContentConvertMode(
        ContentConvertMode.off,
        seq,
      );
      if (!result.ok) {
        return result;
      }
    }
    if (seq != _loadSeq) {
      return (ok: false, errorMessage: null);
    }
    _mode = ContentConvertMode.off;
    _converter = null;
    _loadError = null;
    contentConvertEvent.broadcast();
    return (ok: true, errorMessage: null);
  }

  if (_mode == mode &&
      _converter != null &&
      _loadError == null &&
      assetLoader == null) {
    if (persist) {
      final result = await _persistContentConvertMode(mode, seq);
      if (!result.ok) {
        return result;
      }
    }
    if (seq != _loadSeq) {
      return (ok: false, errorMessage: null);
    }
    return (ok: true, errorMessage: null);
  }

  final ZhConverter converter;
  try {
    converter = await loadZhConverter(
      direction,
      assetLoader: assetLoader ?? _assetLoaderOverride,
    );
  } catch (error) {
    if (seq != _loadSeq) {
      return (ok: false, errorMessage: null);
    }
    debugPrint('Content convert dictionary load failed ($mode): $error');
    _mode = ContentConvertMode.off;
    _converter = null;
    _loadError = contentConvertLoadFailedMessage;
    _unavailableDirections.add(direction);
    contentConvertEvent.broadcast();
    return (ok: false, errorMessage: contentConvertLoadFailedMessage);
  }

  if (seq != _loadSeq) {
    return (ok: false, errorMessage: null);
  }

  if (persist) {
    final result = await _persistContentConvertMode(mode, seq);
    if (!result.ok) {
      return result;
    }
  }

  if (seq != _loadSeq) {
    return (ok: false, errorMessage: null);
  }
  _mode = mode;
  _converter = converter;
  _loadError = null;
  _unavailableDirections.remove(direction);
  contentConvertEvent.broadcast();
  return (ok: true, errorMessage: null);
}

/// 切换繁简转换模式；按需载入所选方向词典，失败时回退原文并记录提示。
Future<bool> setContentConvertMode(
  ContentConvertMode mode, {
  bool persist = true,
  DictAssetLoader? assetLoader,
}) async {
  final result = await _applyContentConvertMode(
    mode,
    persist: persist,
    assetLoader: assetLoader,
  );
  return result.ok;
}

/// 测试辅助：重置内存状态并可选注入词典加载器。
void resetContentConvertForTest({DictAssetLoader? assetLoader}) {
  _loadSeq++;
  _mode = ContentConvertMode.off;
  _converter = null;
  _loadError = null;
  _unavailableDirections.clear();
  _assetLoaderOverride = assetLoader;
}

/// 仅用于展示, 不要用于复制/编辑/保存/上传
String ccConvert(String raw) {
  final converter = _converter;
  if (raw.isEmpty || _mode == ContentConvertMode.off || converter == null) {
    return raw;
  }
  return converter.convert(raw);
}

/// 设置变更时重建, 用于 Text.rich 等需要自行调用 ccConvert 的场景
class CcBuilder extends StatefulWidget {
  final Widget Function(BuildContext context) builder;

  const CcBuilder(this.builder, {super.key});

  @override
  State<StatefulWidget> createState() => CcBuilderState();
}

class CcBuilderState extends State<CcBuilder> {
  @override
  void initState() {
    contentConvertEvent.subscribe(_onChanged);
    super.initState();
  }

  @override
  void dispose() {
    contentConvertEvent.unsubscribe(_onChanged);
    super.dispose();
  }

  void _onChanged(_) {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// 与 Text 用法一致, 显示时按设置转换繁简体
class CcText extends StatelessWidget {
  final String data;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;
  final bool? softWrap;
  final StrutStyle? strutStyle;

  const CcText(
    this.data, {
    super.key,
    this.style,
    this.textAlign,
    this.maxLines,
    this.overflow,
    this.softWrap,
    this.strutStyle,
  });

  @override
  Widget build(BuildContext context) {
    return CcBuilder(
      (context) => Text(
        ccConvert(data),
        style: style,
        textAlign: textAlign,
        maxLines: maxLines,
        overflow: overflow,
        softWrap: softWrap,
        strutStyle: strutStyle,
      ),
    );
  }
}

/// 与 SelectableText 用法一致, 选择复制得到转换后的文本
class CcSelectableText extends StatelessWidget {
  final String data;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;

  const CcSelectableText(
    this.data, {
    super.key,
    this.style,
    this.textAlign,
    this.maxLines,
  });

  @override
  Widget build(BuildContext context) {
    return CcBuilder(
      (context) => SelectableText(
        ccConvert(data),
        style: style,
        textAlign: textAlign,
        maxLines: maxLines,
      ),
    );
  }
}

Future<void> chooseContentConvertMode(BuildContext context) async {
  final options = <String, ContentConvertMode>{
    contentConvertModeName(ContentConvertMode.off): ContentConvertMode.off,
  };
  if (!_unavailableDirections.contains(ConvertDirection.s2t)) {
    options[contentConvertModeName(ContentConvertMode.s2t)] =
        ContentConvertMode.s2t;
  }
  if (!_unavailableDirections.contains(ConvertDirection.t2s)) {
    options[contentConvertModeName(ContentConvertMode.t2s)] =
        ContentConvertMode.t2s;
  }

  final selected = await chooseMapDialog<ContentConvertMode>(
    context,
    title: '繁简转换',
    values: options,
  );
  if (selected == null) {
    return;
  }

  final result = await _applyContentConvertMode(selected);
  if (!result.ok && result.errorMessage != null && context.mounted) {
    defaultToast(context, result.errorMessage!);
  }
}

Widget contentConvertSetting() {
  return CcBuilder((context) {
    final subtitle = _loadError == null
        ? contentConvertModeName(_mode)
        : '${contentConvertModeName(_mode)}（$_loadError）';
    return ListTile(
      title: const Text('繁简转换'),
      subtitle: Text(subtitle),
      onTap: () => chooseContentConvertMode(context),
    );
  });
}
