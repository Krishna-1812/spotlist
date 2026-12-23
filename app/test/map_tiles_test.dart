// Google's map and place details, which only show when the server has Google keys.
import 'dart:ui' show Size;

import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:spotlist/map_tiles.dart';
import 'package:spotlist/models.dart';

void main() {
  const tiles =
      'https://tile.googleapis.com/v1/2dtiles/{z}/{x}/{y}?session=s1&key=k';
  const viewport =
      'https://tile.googleapis.com/tile/v1/viewport?session=s1&key=k';
  final google = {
    'url': tiles,
    'url_dark': tiles.replaceFirst('s1', 's2'),
    'attribution': '© Google',
    'styled': true,
    'styled_dark': true,
    'provider': 'google',
    'viewport': viewport,
    'viewport_dark': viewport.replaceFirst('s1', 's2'),
  };
  tearDown(() => mapTiles.value = null);

  test("without a provider, it is Spotlist's own map", () {
    // what a server with no map key answers
    expect(
      MapTiles.fromJson({
        'url': 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
        'attribution': '© OpenStreetMap contributors',
        'styled': false,
        'styled_dark': false,
      }),
      isNull,
    );
    expect(MapTiles.fromJson(null), isNull);
    expect(MapTiles.fromJson({'url': 'http://x/{z}/{x}/{y}'}), isNull);
    expect(tilesFor(dark: false), isNull);
  });

  test("Google's tiles, kept between launches", () {
    final t = MapTiles.fromJson(google)!;
    expect(t.isGoogle, isTrue);
    expect(t.viewportDark, contains('session=s2'));
    expect(MapTiles.fromJson(t.toJson()), t);
    mapTiles.value = t;
    expect(tilesFor(dark: true), t);
  });

  test("the map's edges only ever go to Google itself", () {
    final t = MapTiles.fromJson({
      ...google,
      'viewport': 'https://elsewhere.example.com/viewport?x=1',
    })!;
    expect(t.viewport, isEmpty);
  });

  test('a provider with only a light map leaves the dark one to Spotlist', () {
    mapTiles.value = MapTiles.fromJson({...google, 'styled_dark': false});
    expect(tilesFor(dark: false), isNotNull);
    expect(tilesFor(dark: true), isNull);
  });

  test('the credit question names the view, and wraps past the date line', () {
    String ask(LatLng at, double zoom) => MapCreditFeed.viewportUrl(
      viewport,
      MapCamera(
        crs: const Epsg3857(),
        center: at,
        zoom: zoom,
        rotation: 0,
        nonRotatedSize: const Size(400, 800),
      ),
    );
    final blr = Uri.parse(ask(const LatLng(12.97, 77.59), 14)).queryParameters;
    expect(blr['zoom'], '14');
    expect(double.parse(blr['north']!), greaterThan(12.97));
    expect(double.parse(blr['west']!), lessThan(77.59));
    for (final v in Uri.parse(
      ask(const LatLng(-17.7, 179.9), 6),
    ).queryParameters.entries) {
      if (v.key == 'east' || v.key == 'west') {
        expect(double.parse(v.value).abs(), lessThanOrEqualTo(180));
      }
    }
  });

  test('live details lay over what was saved, and only where given', () {
    final saved = Place.fromJson({
      'id': 1,
      'name': 'Toit',
      'type': 'bar',
      'provider': 'google',
      'phone': '080 1111 2222',
      'note': 'the stout',
      'liked': true,
    });
    expect(LiveDetails.fromJson(null).isEmpty, isTrue);
    expect(
      LiveDetails.fromJson({'website': 'javascript:alert(1)'}).isEmpty,
      isTrue,
    );
    final p = saved.copyWith(
      live: LiveDetails.fromJson({
        'rating': 4.5,
        'rating_count': 812,
        'website': 'https://toit.in',
        'opening_hours': ['Monday: 12:00 – 11:30 PM'],
      }),
    );
    expect((p.rating, p.ratingCount), (4.5, 812));
    expect(p.website, 'https://toit.in');
    expect(p.phone, '080 1111 2222'); // not in the answer: the saved one stays
    expect(p.openingHours, ['Monday: 12:00 – 11:30 PM']);
    expect((p.note, p.provider, p.liked), ('the stout', 'google', true));
  });
}
