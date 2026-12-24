import 'package:flutter/material.dart';
import 'package:wnacg/basic/methods.dart';

const readerTrimProperty = 'readerAutoMarginTrim';
const readerPagedTrimProperty = 'readerAutoMarginTrimPaged';

/// Shared reader preference for continuous/webtoon mode, loaded once by the reader entry point.
final ValueNotifier<bool> readerTrimEnabled = ValueNotifier<bool>(false);
Future<bool>? _readerTrimLoad;
int _readerTrimRevision = 0;

/// Shared reader preference for paged gallery modes (single-page & two-page).
final ValueNotifier<bool> readerPagedTrimEnabled = ValueNotifier<bool>(false);
Future<bool>? _readerPagedTrimLoad;
int _readerPagedTrimRevision = 0;

Future<bool> loadReaderTrimEnabled() => _readerTrimLoad ??= _loadReaderTrim();

/// Reloads the webtoon reader auto-margin-trim preference from storage (e.g. after backup restore).
Future<bool> reloadReaderTrimEnabled() {
  _readerTrimLoad = null;
  return loadReaderTrimEnabled();
}

Future<bool> loadReaderPagedTrimEnabled() =>
    _readerPagedTrimLoad ??= _loadReaderPagedTrim();

/// Reloads the paged reader auto-margin-trim preference from storage.
Future<bool> reloadReaderPagedTrimEnabled() {
  _readerPagedTrimLoad = null;
  return loadReaderPagedTrimEnabled();
}

Future<void> loadAllReaderTrimSettings() async {
  await loadReaderTrimEnabled();
  await loadReaderPagedTrimEnabled();
}

Future<void> reloadAllReaderTrimSettings() async {
  await reloadReaderTrimEnabled();
  await reloadReaderPagedTrimEnabled();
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

Future<bool> _loadReaderPagedTrim() async {
  final revision = _readerPagedTrimRevision;
  try {
    final enabled =
        await methods.loadProperty(k: readerPagedTrimProperty) == 'true';
    if (revision == _readerPagedTrimRevision) {
      readerPagedTrimEnabled.value = enabled;
    }
  } catch (_) {
    if (revision == _readerPagedTrimRevision) {
      readerPagedTrimEnabled.value = false;
    }
  }
  return readerPagedTrimEnabled.value;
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

Future<void> setReaderPagedTrimEnabled(bool enabled) async {
  final previous = readerPagedTrimEnabled.value;
  final revision = ++_readerPagedTrimRevision;
  readerPagedTrimEnabled.value = enabled;
  _readerPagedTrimLoad = Future<bool>.value(enabled);
  try {
    await methods.saveProperty(
      k: readerPagedTrimProperty,
      v: enabled ? 'true' : 'false',
    );
  } catch (_) {
    if (revision == _readerPagedTrimRevision) {
      ++_readerPagedTrimRevision;
      readerPagedTrimEnabled.value = previous;
      _readerPagedTrimLoad = Future<bool>.value(previous);
    }
    rethrow;
  }
}

void resetReaderTrimConfigForTest() {
  _readerTrimLoad = null;
  _readerPagedTrimLoad = null;
  _readerTrimRevision = 0;
  _readerPagedTrimRevision = 0;
  readerTrimEnabled.value = false;
  readerPagedTrimEnabled.value = false;
}

/// Reader-only preference for continuous/webtoon mode. Detection is opt-in and
/// remains disabled unless explicitly enabled; the owning reader must apply a
/// validated crop itself.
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
        key: const ValueKey<String>('reader_setting_trim_webtoon'),
        title: const Text('长图模式自动裁切四边白边/黑边'),
        subtitle: const Text(
          '自动识别并无损裁切长图模式下的亮色或暗色四边扫描留白，支持离线章节且不修改原图',
        ),
        value: _enabled,
        onChanged: _loading ? null : _setEnabled,
      );
}

/// Reader-only preference for paged gallery modes (single-page and two-page).
class ReaderPagedTrimSetting extends StatefulWidget {
  const ReaderPagedTrimSetting({super.key});

  @override
  State<ReaderPagedTrimSetting> createState() => _ReaderPagedTrimSettingState();
}

class _ReaderPagedTrimSettingState extends State<ReaderPagedTrimSetting> {
  bool _enabled = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final value = await loadReaderPagedTrimEnabled();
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
      await setReaderPagedTrimEnabled(value);
    } catch (_) {
      if (mounted) setState(() => _enabled = !value);
    }
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
        key: const ValueKey<String>('reader_setting_trim_paged'),
        title: const Text('翻页模式自动裁切四边白边/黑边'),
        subtitle: const Text(
          '自动识别并无损裁切单页与双页模式下的亮色或暗色四边扫描留白，支持离线章节且不修改原图',
        ),
        value: _enabled,
        onChanged: _loading ? null : _setEnabled,
      );
}
