import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Pictures for stamps: the cover of the post a place came from. Each is fetched once and kept in the phone's cache
/// folder, so the map and the album fill in at once next time, with or without a signal.
class KeptPhoto extends ImageProvider<KeptPhoto> {
  /// A path on Spotlist's server ("/m/ab12.jpg") or a whole address.
  final String path;
  const KeptPhoto(this.path);

  /// Set when the app starts (state.dart): where the server is.
  static String base = '';

  static final _http = http.Client();
  static Future<Directory?>? _folder;
  static Future<Directory?> _dir() => _folder ??= () async {
    try {
      final d = await getApplicationCacheDirectory();
      return await Directory('${d.path}/photos').create(recursive: true);
    } catch (_) {
      return null;
    }
  }();

  String get address => path.startsWith('http') ? path : '$base$path';

  @override
  Future<KeptPhoto> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(KeptPhoto key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load(decode));

  Future<ImageInfo> _load(ImageDecoderCallback decode) async {
    final bytes = await _bytes();
    final codec = await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    final frame = await codec.getNextFrame();
    return ImageInfo(image: frame.image, debugLabel: path);
  }

  Future<Uint8List> _bytes() async {
    final d = await _dir();
    final name = path.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_');
    final file = d == null
        ? null
        : File(
            '${d.path}/${name.length > 90 ? name.substring(name.length - 90) : name}',
          );
    if (file != null && await file.exists()) {
      final kept = await file.readAsBytes();
      if (kept.isNotEmpty) return kept;
    }
    final res = await _http
        .get(Uri.parse(address))
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200 || res.bodyBytes.isEmpty) {
      throw HttpException('photo ${res.statusCode}');
    }
    if (file != null) {
      try {
        await file.writeAsBytes(res.bodyBytes);
      } catch (_) {}
    }
    return res.bodyBytes;
  }

  /// Signing out leaves nothing behind.
  static Future<void> forgetAll() async {
    PaintingBinding.instance.imageCache.clear();
    try {
      final d = await _dir();
      _folder = null;
      if (d != null && await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
  }

  @override
  bool operator ==(Object other) => other is KeptPhoto && other.path == path;
  @override
  int get hashCode => path.hashCode;
}
