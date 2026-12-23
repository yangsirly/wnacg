import 'package:flutter/material.dart';
import 'package:wnacg/basic/methods.dart';

const readerTrimProperty = 'readerAutoMarginTrim';

/// Shared reader preference, loaded once by the reader entry point.
final ValueNotifier<bool> readerTrimEnabled = ValueNotifier<bool>(false);
Future<bool>? _readerTrimLoad;
int _readerTrimRevision = 0;

Future<bool> loadReaderTrimEnabled() => _readerTrimLoad ??= _loadReaderTrim();

/// Reloads the reader auto-margin-trim preference from storage (e.g. after backup restore).
Future<bool> reloadReaderTrimEnabled() {
  _readerTrimLoad = null;
  return loadReaderTrimEnabled();
}

Future<bool> _loadReaderTrim() async {
  final revision = _readerTrimRevision;
  try {
    final enabled = await methods.loadProperty(k: readerTrimProperty) == 'true';
    if (revision == _readerTrimRevision) {
      readerTrimEnabled.value = enabled;
    }
  } catch (_) {
    if (revision == _readerTrimRevision) {
      readerTrimEnabled.value = false;
    }
  }
  return readerTrimEnabled.value;
}

Future<void> setReaderTrimEnabled(bool enabled) async {
  final previous = readerTrimEnabled.value;
  final revision = ++_readerTrimRevision;
  readerTrimEnabled.value = enabled;
  _readerTrimLoad = Future<bool>.value(enabled);
  try {
    await methods.saveProperty(k: readerTrimProperty, v: enabled ? 'true' : 'false');
  } catch (_) {
    if (revision == _readerTrimRevision) {
      ++_readerTrimRevision;
      readerTrimEnabled.value = previous;
      _readerTrimLoad = Future<bool>.value(previous);
    }
    rethrow;
  }
}

/// Reader-only preference. Detection is opt-in and remains disabled unless
/// explicitly enabled; the owning reader must apply a validated crop itself.
class ReaderTrimSetting extends StatefulWidget {
  const ReaderTrimSetting({super.key});

  @override
  State<ReaderTrimSetting> createState() => _ReaderTrimSettingState();
}

class _ReaderTrimSettingState extends State<ReaderTrimSetting> {
  bool _enabled = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final value = await loadReaderTrimEnabled();
      if (mounted) {
        setState(() {
          _enabled = value;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _setEnabled(bool value) async {
    setState(() => _enabled = value);
    try {
      await setReaderTrimEnabled(value);
    } catch (_) {
      if (mounted) setState(() => _enabled = !value);
    }
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
        title: const Text('自动裁切漫画页亮色或暗色边缘'),
        subtitle: const Text(
          '仅安全识别成对且近似对称的亮色或暗色纵向页面边缘；不修改原图或下载文件',
        ),
        value: _enabled,
        onChanged: _loading ? null : _setEnabled,
      );
}
