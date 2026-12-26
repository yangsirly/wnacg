import 'package:flutter/material.dart';
import 'package:wnacg/basic/methods.dart';

const readerTrimProperty = 'readerAutoMarginTrim';
const readerPagedTrimProperty = 'readerAutoMarginTrimPaged';

class _ReaderTrimFlag {
  _ReaderTrimFlag(this.propertyKey);

  final String propertyKey;
  final ValueNotifier<bool> notifier = ValueNotifier<bool>(false);
  Future<bool>? _loadFuture;
  int _revision = 0;

  Future<bool> load() => _loadFuture ??= _loadFromStorage();

  Future<bool> reload() {
    _loadFuture = null;
    return load();
  }

  Future<bool> _loadFromStorage() async {
    final revision = _revision;
    try {
      final enabled = await methods.loadProperty(k: propertyKey) == 'true';
      if (revision == _revision) {
        notifier.value = enabled;
      }
    } catch (_) {
      if (revision == _revision) {
        notifier.value = false;
      }
    }
    return notifier.value;
  }

  Future<void> setEnabled(bool enabled) async {
    final previous = notifier.value;
    final revision = ++_revision;
    notifier.value = enabled;
    _loadFuture = Future<bool>.value(enabled);
    try {
      await methods.saveProperty(k: propertyKey, v: enabled ? 'true' : 'false');
    } catch (_) {
      if (revision == _revision) {
        ++_revision;
        notifier.value = previous;
        _loadFuture = Future<bool>.value(previous);
      }
      rethrow;
    }
  }

  void resetForTest() {
    _loadFuture = null;
    _revision = 0;
    notifier.value = false;
  }
}

final _ReaderTrimFlag _readerTrimFlag = _ReaderTrimFlag(readerTrimProperty);
final _ReaderTrimFlag _readerPagedTrimFlag = _ReaderTrimFlag(
  readerPagedTrimProperty,
);

/// Shared reader preference for continuous/webtoon mode, loaded once by the reader entry point.
final ValueNotifier<bool> readerTrimEnabled = _readerTrimFlag.notifier;

/// Shared reader preference for paged gallery modes (single-page & two-page).
final ValueNotifier<bool> readerPagedTrimEnabled =
    _readerPagedTrimFlag.notifier;

Future<bool> loadReaderTrimEnabled() => _readerTrimFlag.load();

/// Reloads the webtoon reader auto-margin-trim preference from storage (e.g. after backup restore).
Future<bool> reloadReaderTrimEnabled() => _readerTrimFlag.reload();

Future<bool> loadReaderPagedTrimEnabled() => _readerPagedTrimFlag.load();

/// Reloads the paged reader auto-margin-trim preference from storage.
Future<bool> reloadReaderPagedTrimEnabled() => _readerPagedTrimFlag.reload();

Future<void> loadAllReaderTrimSettings() async {
  await loadReaderTrimEnabled();
  await loadReaderPagedTrimEnabled();
}

Future<void> reloadAllReaderTrimSettings() async {
  await reloadReaderTrimEnabled();
  await reloadReaderPagedTrimEnabled();
}

Future<void> setReaderTrimEnabled(bool enabled) =>
    _readerTrimFlag.setEnabled(enabled);

Future<void> setReaderPagedTrimEnabled(bool enabled) =>
    _readerPagedTrimFlag.setEnabled(enabled);

void resetReaderTrimConfigForTest() {
  _readerTrimFlag.resetForTest();
  _readerPagedTrimFlag.resetForTest();
}

class _ReaderTrimSettingTile extends StatefulWidget {
  const _ReaderTrimSettingTile({
    required this.tileKey,
    required this.title,
    required this.subtitle,
    required this.loadEnabled,
    required this.setEnabled,
  });

  final Key tileKey;
  final String title;
  final String subtitle;
  final Future<bool> Function() loadEnabled;
  final Future<void> Function(bool enabled) setEnabled;

  @override
  State<_ReaderTrimSettingTile> createState() => _ReaderTrimSettingTileState();
}

class _ReaderTrimSettingTileState extends State<_ReaderTrimSettingTile> {
  bool _enabled = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final value = await widget.loadEnabled();
      if (mounted) {
        setState(() {
          _enabled = value;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _setEnabled(bool value) async {
    setState(() => _enabled = value);
    try {
      await widget.setEnabled(value);
    } catch (_) {
      if (mounted) {
        setState(() => _enabled = !value);
      }
    }
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
    key: widget.tileKey,
    title: Text(widget.title),
    subtitle: Text(widget.subtitle),
    value: _enabled,
    onChanged: _loading ? null : _setEnabled,
  );
}

/// Reader-only preference for continuous/webtoon mode. Detection is opt-in and
/// remains disabled unless explicitly enabled; the owning reader must apply a
/// validated crop itself.
class ReaderTrimSetting extends StatelessWidget {
  const ReaderTrimSetting({super.key});

  @override
  Widget build(BuildContext context) => const _ReaderTrimSettingTile(
    tileKey: ValueKey<String>('reader_setting_trim_webtoon'),
    title: '长图模式自动裁切四边白边/黑边',
    subtitle: '自动识别并无损裁切长图模式下的亮色或暗色四边扫描留白，支持离线章节且不修改原图',
    loadEnabled: loadReaderTrimEnabled,
    setEnabled: setReaderTrimEnabled,
  );
}

/// Reader-only preference for paged gallery modes (single-page and two-page).
class ReaderPagedTrimSetting extends StatelessWidget {
  const ReaderPagedTrimSetting({super.key});

  @override
  Widget build(BuildContext context) => const _ReaderTrimSettingTile(
    tileKey: ValueKey<String>('reader_setting_trim_paged'),
    title: '翻页模式自动裁切四边白边/黑边',
    subtitle: '自动识别并无损裁切单页与双页模式下的亮色或暗色四边扫描留白，支持离线章节且不修改原图',
    loadEnabled: loadReaderPagedTrimEnabled,
    setEnabled: setReaderPagedTrimEnabled,
  );
}
