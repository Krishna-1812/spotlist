import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// The address of the folder with the map's own letters and drawings (assets/map), or null while the map has to make
/// do with the standard ones. The map engine reads files, not the app's assets, so they are put in a folder once.
String? mapKit;

/// The kinds of letters, which are also the folders they are in. See tool/make_map_art.py.
const mapLetters = ['city', 'place', 'street', 'water'];

/// Puts the letters and drawings where the map engine can read them. Never throws: without them the map still draws.
Future<void> prepareMapKit() async {
  if (mapKit != null) return;
  try {
    final base = Directory(
      '${(await getApplicationSupportDirectory()).path}/map',
    );
    // changes whenever a letter or drawing does
    final stamp = await rootBundle.loadString('assets/map/stamp.txt');
    final home = Directory('${base.path}/${stamp.trim()}');
    final done = File('${home.path}/done');
    if (!await done.exists()) {
      if (await base.exists()) await base.delete(recursive: true);
      await _fill(home);
      await done.create();
    }
    mapKit = Uri.directory(home.path).toString();
  } catch (e) {
    debugPrint('map kit: $e');
  }
}

Future<void> _fill(Directory home) async {
  const from = 'assets/map/';
  final all = (await AssetManifest.loadFromAssetBundle(
    rootBundle,
  )).listAssets().where((a) => a.startsWith(from));
  final files = <String, Uint8List>{
    for (final a in all)
      a.substring(from.length): Uint8List.sublistView(await rootBundle.load(a)),
  };
  // a thousand small files: not on the thread that draws the app
  final path = home.path;
  await Isolate.run(() => writeMapKit(path, files));
}

/// Writes the [files] under [home], and an empty file of letters for every range our fonts don't cover. A name with
/// such a letter asks for that file, and one it can't find would hold back every name around it.
@visibleForTesting
void writeMapKit(String home, Map<String, Uint8List> files) {
  for (final MapEntry(key: name, value: bytes) in files.entries) {
    File('$home/$name')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
  }
  final none = File('$home/letters/none.pbf')
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(const [10, 0]); // one font, no letters
  for (final font in mapLetters) {
    Directory('$home/letters/$font').createSync();
    for (var r = 0; r < 0x10000; r += 256) {
      final name = '$r-${r + 255}.pbf';
      if (files.containsKey('letters/$font/$name')) continue;
      final path = '$home/letters/$font/$name';
      try {
        // relative: iOS moves the app's folder when it is updated
        Link(path).createSync('../none.pbf');
      } on FileSystemException {
        none.copySync(path);
      }
    }
  }
}
