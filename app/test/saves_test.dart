// The Saves tab in another order, and the draw for "Pick for me".
import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:spotlist/map_pins.dart';
import 'package:spotlist/models.dart';
import 'package:spotlist/saves.dart';
import 'package:spotlist/widgets.dart';

Place _p(int id, String name, {double? lat, bool visited = false}) => Place(
  id: id,
  name: name,
  type: 'cafe',
  lat: lat,
  lng: lat == null ? null : 77.6,
  visited: visited,
);

List<int> _ids(List<Place> ps) => [for (final p in ps) p.id];

void main() {
  final places = [
    _p(1, 'The Zed', lat: 13.4),
    _p(2, 'écru', lat: 12.901, visited: true),
    _p(3, 'Apple', lat: 12.95),
    _p(4, 'Eden'),
    _p(5, 'apple', lat: 12.9),
  ];

  test('nearest first, with how far each one is', () {
    final got = sortSaves(places, SaveSort.nearest, from: (12.9, 77.6));
    expect(_ids(got), [5, 2, 3, 1, 4]);
    expect(got.first.distanceM, 0);
    expect(got[1].distanceM, closeTo(111, 2));
    expect(got.last.distanceM, isNull);
    expect(_ids(sortSaves(places, SaveSort.nearest)), [1, 2, 3, 4, 5]);
  });

  test('A to Z the way people look things up', () {
    expect(_ids(sortSaves(places, SaveSort.name)), [3, 5, 2, 4, 1]);
  });

  test('best rated first, the unrated after them as they were', () {
    final got = sortSaves(places, SaveSort.rating, scores: {2: 7.5, 4: 9.1});
    expect(_ids(got), [4, 2, 1, 3, 5]);
  });

  test('the usual order is left alone', () {
    expect(sortSaves(places, SaveSort.newest), same(places));
  });

  group('the draw', () {
    test('never offers a place they have been to', () {
      for (var i = 0; i < 20; i++) {
        final got = _ids(drawOrder(places, math.Random(i)));
        expect(got.toSet(), {1, 3, 4, 5});
        expect(got, hasLength(4));
      }
    });

    test('starts with what is within reach', () {
      for (var i = 0; i < 20; i++) {
        final got = _ids(drawOrder(places, math.Random(i), from: (12.9, 77.6)));
        expect(got.take(2).toSet(), {3, 5});
      }
    });

    test('is not always the same', () {
      expect({
        for (var i = 0; i < 20; i++) drawOrder(places, math.Random(i)).first.id,
      }, hasLength(greaterThan(2)));
    });
  });

  group('names on the map', () {
    const size = Size(100, 28);
    test('fit under stamps that stand apart', () {
      expect(
        roomForNames(const [Offset(100, 100), Offset(400, 100)], [size, size]),
        {0, 1},
      );
    });
    test('never cover another stamp or another name', () {
      // the second stamp stands right where the first name would go
      expect(
        roomForNames(const [Offset(100, 100), Offset(130, 150)], [size, size]),
        {1},
      );
      // side by side, there is room for one name only
      expect(
        roomForNames(const [Offset(100, 100), Offset(160, 100)], [size, size]),
        {0},
      );
    });
    test('a pile has no name, and is wider', () {
      expect(
        roomForNames(const [Offset(100, 100), Offset(180, 150)], [size, null]),
        isEmpty,
      );
      expect(roomForNames(const [Offset(100, 100)], [null]), isEmpty);
    });
    test('of two thousand places are worked out at once', () {
      final r = math.Random(1);
      final tips = [
        for (var i = 0; i < 2000; i++)
          Offset(r.nextDouble() * 1e5, r.nextDouble() * 1e5),
      ];
      final w = Stopwatch()..start();
      final got = roomForNames(tips, List.filled(2000, size));
      expect(w.elapsedMilliseconds, lessThan(300));
      expect(got.length, greaterThan(1800));
    });
  });

  test('directions to a place of your own go to the pin, not to its name', () {
    const at = LatLng(12.9, 77.6);
    Place p(String provider, String city) => Place(
      id: 1,
      name: "Nani's house",
      type: 'other',
      city: city,
      provider: provider,
      lat: at.latitude,
      lng: at.longitude,
    );
    expect(mapsLinkFor(p('own', 'Pune')), endsWith('query=12.9%2C77.6'));
    expect(mapsLinkFor(p('osm', 'Pune')), contains('Nani'));
    expect(mapsLinkFor(p('osm', '')), endsWith('query=12.9%2C77.6'));
  });
}
