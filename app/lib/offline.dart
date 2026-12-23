import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';

/// The last good answer to each thing Spotlist reads, kept on this phone, so the app opens at once and still
/// works with no signal. One small file per request, for one account at a time; signing out deletes them all.
class OfflineCopy {
  Directory? _dir;
  final Map<String, String> _memory = {};

  /// Tests have no app folder: keep everything in memory.
  @visibleForTesting
  OfflineCopy.inMemory();
  OfflineCopy();

  Future<void> open() async {
    try {
      final base = await getApplicationSupportDirectory();
      _dir = await Directory('${base.path}/offline').create(recursive: true);
    } catch (_) {
      _dir = null; // no copy is fine: the app just needs a connection
    }
  }

  /// Only plain reads that a person would want offline. Searches, chats and progress screens are left out.
  static bool keeps(String path) =>
      const {
        '/api/me',
        '/api/places',
        '/api/places/cities',
        '/api/collections',
        '/api/links',
        '/api/friends',
        '/api/feed',
        '/api/polls',
      }.contains(path) ||
      RegExp(r'^/api/(places|collections)/\d+$').hasMatch(path);

  String _name(String path) =>
      '${path.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')}.json';

  Future<String?> read(String path) async {
    final m = _memory[path];
    if (m != null) return m;
    final d = _dir;
    if (d == null) return null;
    try {
      final f = File('${d.path}/${_name(path)}');
      return await f.exists() ? await f.readAsString() : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> write(String path, String body) async {
    final d = _dir;
    if (d == null) {
      _memory[path] = body;
      return;
    }
    try {
      // written beside, then swapped in, so a killed app never leaves half a file
      final f = File('${d.path}/${_name(path)}.new');
      await f.writeAsString(body, flush: true);
      await f.rename('${d.path}/${_name(path)}');
    } catch (_) {}
  }

  Future<void> forget(String path) async {
    _memory.remove(path);
    try {
      final f = File('${_dir?.path}/${_name(path)}');
      if (_dir != null && await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> clear() async {
    _memory.clear();
    final d = _dir;
    if (d == null) return;
    try {
      if (await d.exists()) await d.delete(recursive: true);
      await d.create(recursive: true);
    } catch (_) {}
  }
}
