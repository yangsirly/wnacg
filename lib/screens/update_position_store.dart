import 'dart:convert';

import 'package:wnacg/basic/methods.dart';

/// A stable work identity, not a pixel offset: Updates can change order.
class UpdatePosition {
  final int page;
  final int comicId;
  final String title;

  const UpdatePosition({
    required this.page,
    required this.comicId,
    required this.title,
  });
}

/// Uses the existing property store. One small value per explicitly opted-in
/// Updates scope; no startup scan, timers, history lookup or network requests.
class UpdatePositionStore {
  UpdatePositionStore({
    Future<String> Function(String key)? read,
    Future<void> Function(String key, String value)? write,
  }) : _read = read ?? ((key) => methods.loadProperty(k: key)),
       _write = write ?? ((key, value) async {
         await methods.saveProperty(k: key, v: value);
       });

  final Future<String> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;
  Future<void> _writes = Future<void>.value();
  final Map<String, String> _saved = {};

  String _key(String scope) => 'updates_position52:${Uri.encodeComponent(scope)}';

  Future<UpdatePosition?> load(String scope) async {
    try {
      final raw = await _read(_key(scope));
      final value = jsonDecode(raw);
      if (value is! Map || value['v'] != 1) return null;
      final page = value['page'];
      final id = value['id'];
      final title = value['title'];
      if (page is! int || page < 1 || id is! int || id < 1 || title is! String) {
        return null;
      }
      _saved.putIfAbsent(scope, () => raw);
      return UpdatePosition(page: page, comicId: id, title: title);
    } catch (_) {
      return null;
    }
  }

  Future<void> save(String scope, UpdatePosition position) {
    if (position.page < 1 || position.comicId < 1) return Future<void>.value();
    final raw = jsonEncode({
      'v': 1,
      'page': position.page,
      'id': position.comicId,
      'title': position.title,
    });
    final write = _writes.then((_) async {
      if (_saved[scope] == raw) return;
      try {
        await _write(_key(scope), raw);
        _saved[scope] = raw;
      } catch (_) {
        // Best effort. A failed write must not poison later saves.
      }
    });
    _writes = write;
    return write;
  }
}
