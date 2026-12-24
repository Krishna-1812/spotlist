import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spotlist/map_kit.dart';
import 'package:spotlist/map_sights.dart';
import 'package:spotlist/map_style.dart';

Map<String, dynamic> style({required bool dark, bool labels = true}) =>
    jsonDecode(mapStyle(dark: dark, labels: labels)) as Map<String, dynamic>;

Map<String, dynamic> drawings(String name) =>
    jsonDecode(File('assets/map/$name@2x.json').readAsStringSync())
        as Map<String, dynamic>;

/// Every drawing a layer can ask for: plain names, and the answers of a 'match'.
Iterable<String> named(Object? icon) sync* {
  if (icon is String) yield icon;
  if (icon is List && icon.first == 'match') {
    for (var i = 3; i < icon.length; i += 2) {
      yield icon[i] as String;
    }
    yield icon.last as String;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => mapKit = null);

  for (final kit in [null, 'file:///map/']) {
    test('the map style holds together (${kit ?? 'standard letters'})', () {
      mapKit = kit;
      for (final dark in [false, true]) {
        for (final labels in [false, true]) {
          final s = style(dark: dark, labels: labels);
          final layers = (s['layers'] as List).cast<Map<String, dynamic>>();
          final ids = [for (final l in layers) l['id']];
          expect(ids.toSet().length, ids.length, reason: 'a layer id twice');
          for (final l in layers.skip(1)) {
            expect(s['sources'], contains(l['source']), reason: '${l['id']}');
          }
          expect(
            layers.any((l) => l['type'] == 'symbol'),
            labels,
            reason: 'names only when asked for',
          );
          // flat colours only
          expect(jsonEncode(s), isNot(contains('gradient')));
          expect(jsonEncode(s), isNot(contains('blur')));
          // without our folder there are no drawings to ask for
          if (kit == null) {
            expect(s, isNot(contains('sprite')));
            expect(jsonEncode(s), isNot(contains('icon-image')));
            expect(jsonEncode(s), isNot(contains('fill-pattern')));
          }
        }
      }
    });
  }

  test('every drawing the map asks for exists, by day and by night', () {
    mapKit = 'file:///map/';
    for (final dark in [false, true]) {
      final have = drawings(dark ? 'night' : 'day');
      final s = style(dark: dark);
      expect(s['sprite'], endsWith(dark ? 'night' : 'day'));
      final asked = <String>{
        for (final l in (s['layers'] as List).cast<Map<String, dynamic>>()) ...{
          ...named((l['layout'] as Map?)?['icon-image']),
          ...named((l['paint'] as Map?)?['fill-pattern']),
        },
        for (final (name, _, _) in mapLandmarks) 'at-$name',
        for (final (name, _, _) in mapAtSea) 'sea-$name',
      };
      expect(asked.length, greaterThan(50));
      expect(have.keys, containsAll(asked));
    }
  });

  test('landmarks and sea creatures are on the globe', () {
    for (final (name, lat, lng) in [...mapLandmarks, ...mapAtSea]) {
      expect(lat.abs(), lessThan(80), reason: name);
      expect(lng.abs(), lessThanOrEqualTo(180), reason: name);
    }
  });

  test('the letters are in the app, for every font the map uses', () async {
    mapKit = 'file:///map/';
    final fonts = <String>{
      for (final l
          in (style(dark: false)['layers'] as List)
              .cast<Map<String, dynamic>>())
        if (l['layout'] case {'text-font': final List f}) ...f.cast<String>(),
    };
    expect(fonts, mapLetters.toSet());
    final bundled = (await AssetManifest.loadFromAssetBundle(
      rootBundle,
    )).listAssets();
    for (final f in fonts) {
      for (final r in [
        '0-255',
        '256-511',
        '768-1023',
        '7680-7935',
        '8192-8447',
      ]) {
        expect(bundled, contains('assets/map/letters/$f/$r.pbf'));
      }
    }
    for (final n in ['day', 'night']) {
      expect(bundled, contains('assets/map/$n@2x.png'));
      expect(bundled, contains('assets/map/$n@2x.json'));
    }
  });

  test(
    'a letter we do not have finds an empty file, also after the app has moved',
    () {
      final dir = Directory.systemTemp.createTempSync('mapkit');
      addTearDown(() => dir.deleteSync(recursive: true));
      writeMapKit('${dir.path}/old', {
        'letters/city/0-255.pbf': Uint8List.fromList([1, 2, 3]),
        'day@2x.png': Uint8List.fromList([4]),
      });
      Directory('${dir.path}/old').renameSync('${dir.path}/new');
      List<int> read(String f) => File('${dir.path}/new/$f').readAsBytesSync();
      expect(read('day@2x.png'), [4]);
      expect(read('letters/city/0-255.pbf'), [1, 2, 3]);
      expect(read('letters/city/1024-1279.pbf'), [10, 0]);
      expect(read('letters/water/65280-65535.pbf'), [10, 0]);
      expect(
        Directory('${dir.path}/new/letters/street').listSync().length,
        256,
      );
    },
  );
}
