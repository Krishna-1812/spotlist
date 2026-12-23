// Stamps on the map gather into piles that never cover each other, and come apart as you zoom in.
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:spotlist/map_pins.dart';
import 'package:spotlist/models.dart';

Offset _pixels(LatLng p, double zoom) {
  final size = 256 * math.pow(2, zoom).toDouble();
  final s = math.sin(p.latitude * math.pi / 180);
  return Offset(
    (p.longitude + 180) / 360 * size,
    (0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi)) * size,
  );
}

Place _p(int id, double? lat, double? lng) =>
    Place(id: id, name: 'P$id', type: 'cafe', lat: lat, lng: lng);

void main() {
  final tokyo = [
    _p(1, 35.6595, 139.7005), // Shibuya
    _p(2, 35.6612, 139.6980),
    _p(3, 35.7148, 139.7967), // Asakusa
  ];

  test('far out everything is one pile, close in each stands alone', () {
    expect(groupPins(tokyo, 5, _pixels).single.places.length, 3);
    expect(groupPins(tokyo, 13, _pixels).length, 2);
    expect(groupPins(tokyo, 17, _pixels).every((g) => g.single), isTrue);
  });

  test('no save is lost or counted twice at any zoom', () {
    final r = math.Random(4);
    final many = [
      for (var i = 0; i < 300; i++)
        _p(i, 12.8 + r.nextDouble() * 0.3, 77.4 + r.nextDouble() * 0.4),
    ];
    for (var z = 3.0; z <= 18; z += 0.5) {
      final ids = groupPins(
        many,
        z,
        _pixels,
      ).expand((g) => g.places.map((p) => p.id)).toList();
      expect(ids.length, 300, reason: 'zoom $z');
      expect(ids.toSet().length, 300, reason: 'zoom $z');
    }
  });

  test('the open one stands apart from its pile', () {
    final g = groupPins(tokyo, 5, _pixels, apart: 2);
    expect(g.length, 2);
    expect(g.last.places.single.id, 2);
    expect(g.first.places.map((p) => p.id), [1, 3]);
  });

  test('a save without a spot on the map is left out', () {
    expect(groupPins([_p(1, null, null)], 10, _pixels), isEmpty);
  });

  test('a pile keeps its name while the same saves are in it', () {
    expect(
      groupPins(tokyo, 5, _pixels).single.key,
      groupPins(tokyo, 5.4, _pixels).single.key,
    );
  });
}
