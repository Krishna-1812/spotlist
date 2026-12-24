import 'dart:convert';

import 'package:flutter/material.dart';

import 'map_kit.dart';
import 'map_sights.dart';

/// Spotlist's own map: OpenStreetMap data drawn by the phone like a printed holiday map, in our colours, our letters
/// and with little drawings (trees, waves, stations), day and night. Place names are in English everywhere. Flat fills
/// only, and quiet enough that the stamps on top carry the colour.
///
/// The data comes from OpenFreeMap (free, no key). Layer names follow the OpenMapTiles schema. The letters and
/// drawings are made by tool/make_map_art.py and handed over by map_kit.dart.
const mapAttribution = '© OpenStreetMap contributors';

/// The colours of the map. [land] is also what shows before the first frame, so nothing flashes.
class MapInk {
  final Color
  land,
  farLand, // seen from far out, where there are no fields and streets to colour it
  town,
  works, // industry, shops, car parks
  campus, // schools and hospitals
  field,
  grass,
  park,
  parkEdge,
  wood,
  sand,
  ice,
  water,
  shore, // the line where land meets water
  ripple, // the fainter lines beside it, as on old engraved maps
  building,
  buildingEdge,
  buildingShade, // the flat side it throws
  road,
  roadEdge,
  mainRoad,
  mainRoadEdge,
  motorway,
  motorwayEdge,
  path,
  rail,
  metro,
  border,
  cityText,
  townText,
  roadText,
  waterText,
  parkText,
  sightText,
  halo,
  grid; // the lines of latitude and longitude, far out
  const MapInk({
    required this.land,
    required this.farLand,
    required this.town,
    required this.works,
    required this.campus,
    required this.field,
    required this.grass,
    required this.park,
    required this.parkEdge,
    required this.wood,
    required this.sand,
    required this.ice,
    required this.water,
    required this.shore,
    required this.ripple,
    required this.building,
    required this.buildingEdge,
    required this.buildingShade,
    required this.road,
    required this.roadEdge,
    required this.mainRoad,
    required this.mainRoadEdge,
    required this.motorway,
    required this.motorwayEdge,
    required this.path,
    required this.rail,
    required this.metro,
    required this.border,
    required this.cityText,
    required this.townText,
    required this.roadText,
    required this.waterText,
    required this.parkText,
    required this.sightText,
    required this.halo,
    required this.grid,
  });
}

const dayInk = MapInk(
  land: Color(0xFFF3F6F0),
  farLand: Color(0xFFE2EEDB),
  town: Color(0xFFE9EDEA),
  works: Color(0xFFE3E6EA),
  campus: Color(0xFFF0E9E4),
  field: Color(0xFFEDF3DE),
  grass: Color(0xFFDCEFD0),
  park: Color(0xFFBEE5C3),
  parkEdge: Color(0xFF96CFA3),
  wood: Color(0xFFB3DCB8),
  sand: Color(0xFFFBEBC0),
  ice: Color(0xFFF6FBFD),
  water: Color(0xFF9BD9E1),
  shore: Color(0xFF62B3C2),
  ripple: Color(0xFF74C1CE),
  building: Color(0xFFDFE1EB),
  buildingEdge: Color(0xFFCED1E0),
  buildingShade: Color(0xFFBDC1D6),
  road: Color(0xFFFFFFFF),
  roadEdge: Color(0xFFD2D8DC),
  mainRoad: Color(0xFFFFE5AE),
  mainRoadEdge: Color(0xFFEBC173),
  motorway: Color(0xFFFFD09B),
  motorwayEdge: Color(0xFFEBAC6E),
  path: Color(0xFFAEBBAE),
  rail: Color(0xFFA6ABBA),
  metro: Color(0xFFB7A5E0),
  border: Color(0xFF8A7EB2),
  cityText: Color(0xFF22242E),
  townText: Color(0xFF5F6672),
  roadText: Color(0xFF6F7683),
  waterText: Color(0xFF1E7686),
  parkText: Color(0xFF2F7D4B),
  sightText: Color(0xFF555D70),
  halo: Color(0xFFFAFCF9),
  grid: Color(0xFF7FC8D4),
);

const nightInk = MapInk(
  land: Color(0xFF151922),
  farLand: Color(0xFF1B2530),
  town: Color(0xFF191E28),
  works: Color(0xFF1C212D),
  campus: Color(0xFF221F2B),
  field: Color(0xFF1A2228),
  grass: Color(0xFF182A29),
  park: Color(0xFF1A3A33),
  parkEdge: Color(0xFF28564A),
  wood: Color(0xFF183530),
  sand: Color(0xFF35322A),
  ice: Color(0xFF2B3646),
  water: Color(0xFF0E3245),
  shore: Color(0xFF23607A),
  ripple: Color(0xFF092331),
  building: Color(0xFF272D3D),
  buildingEdge: Color(0xFF333A4D),
  buildingShade: Color(0xFF0D1017),
  road: Color(0xFF363E50),
  roadEdge: Color(0xFF0F131B),
  mainRoad: Color(0xFF6B5B40),
  mainRoadEdge: Color(0xFF0F131B),
  motorway: Color(0xFF9A7440),
  motorwayEdge: Color(0xFF0F131B),
  path: Color(0xFF3F485A),
  rail: Color(0xFF464F61),
  metro: Color(0xFF5E5287),
  border: Color(0xFF8479A8),
  cityText: Color(0xFFF4F0E7),
  townText: Color(0xFFAEB6C5),
  roadText: Color(0xFF98A2B4),
  waterText: Color(0xFF6FBACD),
  parkText: Color(0xFF86CBA0),
  sightText: Color(0xFFB3BDCD),
  halo: Color(0xFF10141C),
  grid: Color(0xFF1D5064),
);

String _hex(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

/// A value that changes with zoom: `_zoom({10: 1, 16: 8})`.
List<Object> _zoom(Map<num, Object> stops, {double base = 1}) => [
  'interpolate',
  base == 1 ? ['linear'] : ['exponential', base],
  ['zoom'],
  for (final e in stops.entries) ...[e.key, e.value],
];

// English where the map has it, else the name in Latin letters, else whatever is on the sign.
const _name = [
  'coalesce',
  ['get', 'name:en'],
  ['get', 'name:latin'],
  ['get', 'name'],
];

/// Our own letters (assets/map/letters), and the standard ones that stand in for them.
enum _Type {
  city('city', 'Noto Sans Bold'),
  place('place', 'Noto Sans Regular'),
  street('street', 'Noto Sans Regular'),
  water('water', 'Noto Sans Italic');

  final String ours, standard;
  const _Type(this.ours, this.standard);
  List<String> get font => [mapKit == null ? standard : ours];
}

List<Object> _by(num x, num y) => [
  'literal',
  [x, y],
];

List<Object> _get(String key) => ['get', key];

List<Object> _is(String key, List<Object> values) => [
  'match',
  ['get', key],
  values,
  true,
  false,
];

List<Object> _all(List<Object> tests) => ['all', ...tests];

const _areas = [
  'match',
  ['geometry-type'],
  ['Polygon', 'MultiPolygon'],
  true,
  false,
];
const _lines = [
  'match',
  ['geometry-type'],
  ['LineString', 'MultiLineString'],
  true,
  false,
];

Map<String, Object> _fill(
  String id,
  String source,
  Color c, {
  Object? filter,
  double? from,
  Object? opacity,
  Object? shift,
  Color? edge,
}) => {
  'id': id,
  'type': 'fill',
  'source': 'osm',
  'source-layer': source,
  'minzoom': ?from,
  'filter': ?filter,
  'paint': {
    'fill-color': _hex(c),
    'fill-antialias': true,
    'fill-outline-color': ?(edge == null ? null : _hex(edge)),
    'fill-opacity': ?opacity,
    'fill-translate': ?shift,
  },
};

/// The same little drawing over and over: trees in a wood, waves on the sea.
Map<String, Object> _pattern(
  String id,
  String source,
  String drawing, {
  Object? filter,
  required double from,
  Object? opacity,
}) => {
  'id': id,
  'type': 'fill',
  'source': 'osm',
  'source-layer': source,
  'minzoom': from,
  'filter': ?filter,
  'paint': {
    'fill-pattern': drawing,
    'fill-opacity': opacity ?? _zoom({from: 0, from + 0.7: 1}),
  },
};

Map<String, Object> _line(
  String id,
  String source,
  Color c,
  Object width, {
  Object? filter,
  double? from,
  double? to,
  List<num>? dash,
  Object? opacity,
  Object? inward,
  bool butt = false,
}) => {
  'id': id,
  'type': 'line',
  'source': 'osm',
  'source-layer': source,
  'minzoom': ?from,
  'maxzoom': ?to,
  'filter': ?filter,
  'layout': {
    'line-cap': dash == null && !butt ? 'round' : 'butt',
    'line-join': 'round',
  },
  'paint': {
    'line-color': _hex(c),
    'line-width': width,
    'line-dasharray': ?dash,
    'line-opacity': ?opacity,
    'line-offset': ?inward,
  },
};

Map<String, Object> _label(
  String id,
  String source,
  Color c,
  Color halo,
  Object size, {
  Object? filter,
  double? from,
  double? to,
  _Type type = _Type.place,
  Object text = _name,
  bool along = false,
  bool caps = false,
  double spacing = 0,
  double wide = 8,
  double tight = 1.15,
  double room = 6,
  Object? sortKey,
  Object? icon,
  Object? iconSize,
  bool beside = false, // next to its drawing, on whichever side has room
  bool iconAlone = false, // the drawing may stay when the words don't fit
  Object? opacity,
}) => {
  'id': id,
  'type': 'symbol',
  'source': 'osm',
  'source-layer': source,
  'minzoom': ?from,
  'maxzoom': ?to,
  'filter': ?filter,
  'layout': {
    'text-field': text,
    'text-font': type.font,
    'text-size': size,
    'text-max-width': wide,
    'text-line-height': tight,
    'text-padding': along ? 14 : room,
    if (along) 'symbol-placement': 'line',
    if (along) 'symbol-spacing': 320,
    if (along) 'text-rotation-alignment': 'map',
    if (caps) 'text-transform': 'uppercase',
    if (spacing > 0) 'text-letter-spacing': spacing,
    'symbol-sort-key': ?sortKey,
    if (icon != null && mapKit != null) ...{
      'icon-image': icon,
      'icon-size': ?iconSize,
      'icon-padding': 3,
      if (iconAlone) 'text-optional': true,
      if (beside) ...{
        'text-variable-anchor': ['left', 'right', 'top'],
        'text-radial-offset': 0.42,
        'text-justify': 'auto',
      } else ...{
        'text-anchor': 'top',
        'text-offset': [0, 0.85],
      },
    },
  },
  'paint': {
    'text-color': _hex(c),
    'text-halo-color': _hex(halo),
    'text-halo-width': 1.5,
    'text-opacity': ?opacity,
  },
};

/// The lines of latitude and longitude, every 15 degrees, for the map seen from far out.
Map<String, Object> _grid() => {
  'type': 'geojson',
  'data': {
    'type': 'Feature',
    'properties': <String, Object>{},
    'geometry': {
      'type': 'MultiLineString',
      'coordinates': [
        for (var x = -180; x <= 180; x += 15)
          [
            [x, -85],
            [x, 85],
          ],
        for (var y = -75; y <= 75; y += 15)
          [
            for (var x = -180; x <= 180; x += 60) [x, y],
          ],
      ],
    },
  },
};

/// Drawings at fixed spots on the globe. The order is who stays when there is no room for all.
Map<String, Object> _spots(String kind, List<(String, double, double)> all) => {
  'type': 'geojson',
  'data': {
    'type': 'FeatureCollection',
    'features': [
      for (final (i, (name, lat, lng)) in all.indexed)
        {
          'type': 'Feature',
          'properties': {'icon': '$kind-$name', 'order': i},
          'geometry': {
            'type': 'Point',
            'coordinates': [lng, lat],
          },
        },
    ],
  },
};

Map<String, Object> _drawings(
  String id, {
  required double from,
  required double to,
  required Object size,
  required Object opacity,
  bool standing = false, // above its spot, not on it
}) => {
  'id': id,
  'type': 'symbol',
  'source': id,
  'minzoom': from,
  'maxzoom': to,
  'layout': {
    'icon-image': _get('icon'),
    'icon-size': size,
    'icon-padding': 1,
    'symbol-sort-key': _get('order'),
    if (standing) 'icon-anchor': 'bottom',
    if (standing)
      'icon-offset': _zoom({2: _by(0, -18), 5: _by(0, -12.5), 9: _by(0, -12)}),
  },
  'paint': {'icon-opacity': opacity},
};

/// The whole map as a MapLibre style. [labels] off gives the bare shapes, for small decorative maps.
String mapStyle({required bool dark, bool labels = true}) {
  final k = dark ? nightInk : dayInk;
  final kit = mapKit;
  final drawn = kit != null;
  const main = ['primary', 'trunk'];
  const mid = ['secondary', 'tertiary'];
  const small = ['minor'];
  const tiny = ['service', 'busway', 'raceway'];
  List<Object> notIn(String how) => ['!=', _get('brunnel'), how];
  List<Object> roads(List<Object> kinds) =>
      _all([_lines, _is('class', kinds), notIn('tunnel')]);
  final openWater = notIn('tunnel');
  List<Object> border(int level, {bool? disputed}) => _all([
    ['==', _get('admin_level'), level],
    ['!=', _get('maritime'), 1],
    if (disputed != null) [disputed ? '==' : '!=', _get('disputed'), 1],
    if (disputed == false)
      [
        '!',
        ['has', 'claimed_by'],
      ],
  ]);

  final layers = <Map<String, Object>>[
    {
      'id': 'land',
      'type': 'background',
      'paint': {
        'background-color': _zoom({4: _hex(k.farLand), 9: _hex(k.land)}),
      },
    },
    // ------------------------------------------------------------ the ground
    _fill(
      'town',
      'landuse',
      k.town,
      filter: _is('class', ['residential', 'suburb', 'neighbourhood']),
    ),
    _fill('field', 'landcover', k.field, filter: _is('class', ['farmland'])),
    _fill(
      'grass',
      'landcover',
      k.grass,
      filter: _is('class', ['grass', 'wetland']),
      opacity: _zoom({6: 0.4, 12: 1}),
    ),
    _fill(
      'works',
      'landuse',
      k.works,
      from: 10,
      filter: _is('class', [
        'industrial',
        'commercial',
        'retail',
        'railway',
        'garages',
      ]),
    ),
    _fill(
      'campus',
      'landuse',
      k.campus,
      from: 11,
      filter: _is('class', [
        'school',
        'university',
        'college',
        'hospital',
        'kindergarten',
        'library',
      ]),
    ),
    _fill(
      'wood',
      'landcover',
      k.wood,
      filter: _is('class', ['wood']),
      opacity: _zoom({4: 0.35, 8: 0.7, 12: 1}),
    ),
    _fill('ice', 'landcover', k.ice, filter: _is('class', ['ice'])),
    _fill('sand', 'landcover', k.sand, filter: _is('class', ['sand'])),
    if (drawn)
      _pattern(
        'sand-grains',
        'landcover',
        'sand',
        from: 13,
        filter: _is('class', ['sand']),
      ),
    _fill(
      'reserve',
      'park',
      k.park,
      filter: _areas,
      opacity: _zoom({4: 0.3, 9: 0.55, 13: 0.75}),
    ),
    _fill(
      'green',
      'landuse',
      k.park,
      filter: _is('class', ['cemetery', 'zoo', 'theme_park']),
    ),
    _line(
      'park-edge',
      'landcover',
      k.parkEdge,
      _zoom({12: 1.2, 17: 3}),
      from: 12,
      filter: _is('subclass', ['park', 'garden', 'golf_course']),
    ),
    _fill(
      'park',
      'landcover',
      k.park,
      filter: _is('subclass', [
        'park',
        'garden',
        'golf_course',
        'village_green',
      ]),
    ),
    _fill(
      'pitch',
      'landuse',
      k.parkEdge,
      from: 13,
      filter: _is('class', ['pitch', 'stadium', 'track', 'playground']),
      opacity: 0.55,
    ),
    if (drawn) ...[
      _pattern(
        'trees',
        'landcover',
        'woods',
        from: 10,
        filter: _is('class', ['wood']),
      ),
      _pattern(
        'park-trees',
        'landcover',
        'lawn',
        from: 12,
        filter: _is('subclass', ['park', 'garden', 'golf_course']),
      ),
    ],
    // ------------------------------------------------------------ water, with lines along the shore
    _line(
      'river',
      'waterway',
      k.water,
      _zoom({8: 0.7, 14: 2.8, 18: 10}, base: 1.3),
      from: 8,
      filter: openWater,
    ),
    // The land lies on the water like cut paper: a thin edge, and a flat shade along the shores that face the light.
    // (Lines on top of the water would also run along the edges of the map's square tiles.)
    _line(
      'shore',
      'water',
      k.shore,
      _zoom({3: 0.8, 10: 1.4, 16: 2.6}),
      filter: openWater,
    ),
    _fill('water-shade', 'water', k.ripple, filter: openWater),
    _fill(
      'water',
      'water',
      k.water,
      filter: openWater,
      shift: _zoom({
        5: _by(0, 0),
        9: _by(0.5, 0.7),
        13: _by(1.3, 1.8),
        17: _by(2.6, 3.6),
      }),
    ),
    if (drawn)
      _pattern(
        'waves',
        'water',
        'sea',
        from: 9,
        filter: _is('class', ['ocean', 'lake']),
      ),
    {
      'id': 'grid',
      'type': 'line',
      'source': 'grid',
      'maxzoom': 6,
      'paint': {
        'line-color': _hex(k.grid),
        'line-width': 0.6,
        'line-opacity': _zoom({3.5: 0.4, 6: 0}),
      },
    },
    _line(
      'ferry',
      'transportation',
      k.shore,
      _zoom({8: 0.7, 14: 1.6}),
      from: 8,
      filter: roads(['ferry']),
      dash: [1.5, 3.5],
      opacity: 0.7,
    ),
    // ------------------------------------------------------------ buildings, each with a flat side
    _fill(
      'building-side',
      'building',
      k.buildingShade,
      from: 14,
      opacity: _zoom({14: 0, 15: 1}),
      shift: _zoom({14: _by(0.4, 0.5), 16: _by(1.6, 2.1), 18: _by(3.6, 4.8)}),
    ),
    _fill(
      'building',
      'building',
      k.building,
      from: 13.5,
      opacity: _zoom({13.5: 0, 14.5: 1}),
      edge: k.buildingEdge,
    ),
    // ------------------------------------------------------------ ways: edges first, so crossings join up cleanly
    _fill('apron', 'aeroway', k.works, from: 11, filter: _areas),
    _line(
      'runway-edge',
      'aeroway',
      k.roadEdge,
      _zoom({11: 2.4, 16: 22}, base: 1.4),
      from: 11,
      filter: _lines,
      butt: true,
    ),
    _line(
      'runway',
      'aeroway',
      k.road,
      _zoom({11: 1.5, 16: 18}, base: 1.4),
      from: 11,
      filter: _lines,
      butt: true,
    ),
    _line(
      'tunnel',
      'transportation',
      k.roadEdge,
      _zoom({12: 1, 14: 2.6, 18: 16}, base: 1.35),
      from: 12,
      filter: _all([
        _lines,
        _is('class', ['motorway', ...main, ...mid]),
        ['==', _get('brunnel'), 'tunnel'],
      ]),
      dash: [0.6, 0.5],
    ),
    _line(
      'path',
      'transportation',
      k.path,
      _zoom({14: 0.8, 18: 2.6}),
      from: 14,
      filter: roads(['path', 'track']),
      dash: [2, 1.4],
    ),
    _line(
      'tiny-edge',
      'transportation',
      k.roadEdge,
      _zoom({14: 1.4, 18: 11}, base: 1.4),
      from: 14,
      filter: roads(tiny),
    ),
    _line(
      'small-edge',
      'transportation',
      k.roadEdge,
      _zoom({13: 1.6, 14: 3.4, 18: 20}, base: 1.4),
      from: 13,
      filter: roads(small),
    ),
    _line(
      'mid-edge',
      'transportation',
      k.roadEdge,
      _zoom({9: 0.6, 12: 2.6, 14: 6, 18: 28}, base: 1.35),
      from: 9,
      filter: roads(mid),
    ),
    _line(
      'main-edge',
      'transportation',
      k.mainRoadEdge,
      _zoom({7: 0.6, 12: 4.2, 18: 32}, base: 1.35),
      from: 7,
      filter: roads(main),
      opacity: _zoom({6: 0.45, 9: 1}),
    ),
    _line(
      'motorway-edge',
      'transportation',
      k.motorwayEdge,
      _zoom({5: 0.8, 12: 5.4, 18: 36}, base: 1.35),
      from: 5,
      filter: roads(['motorway']),
      opacity: _zoom({6: 0.45, 9: 1}),
    ),
    _line(
      'tiny',
      'transportation',
      k.road,
      _zoom({14: 0.8, 18: 9}, base: 1.4),
      from: 14,
      filter: roads(tiny),
    ),
    _line(
      'small',
      'transportation',
      k.road,
      _zoom({11.5: 0.5, 13: 1.2, 14: 2.3, 18: 17.5}, base: 1.4),
      from: 11.5,
      filter: roads(small),
    ),
    _line(
      'mid',
      'transportation',
      k.road,
      _zoom({9: 0.3, 12: 1.7, 14: 4.6, 18: 25}, base: 1.35),
      from: 9.5,
      filter: roads(mid),
    ),
    _line(
      'main',
      'transportation',
      k.mainRoad,
      _zoom({7: 0.3, 12: 2.9, 18: 28.5}, base: 1.35),
      from: 7,
      filter: roads(main),
      opacity: _zoom({6: 0.45, 9: 1}),
    ),
    _line(
      'motorway',
      'transportation',
      k.motorway,
      _zoom({5: 0.4, 12: 3.8, 18: 32}, base: 1.35),
      from: 5,
      filter: roads(['motorway']),
      opacity: _zoom({6: 0.45, 9: 1}),
    ),
    // a railway the way maps have always drawn it: a line with sleepers
    _line(
      'rail',
      'transportation',
      k.rail,
      _zoom({10: 0.6, 16: 1.6}),
      from: 10,
      filter: roads(['rail']),
      butt: true,
    ),
    _line(
      'rail-sleepers',
      'transportation',
      k.rail,
      _zoom({12: 3, 16: 6.5}),
      from: 12,
      filter: roads(['rail']),
      dash: [0.24, 1.7],
    ),
    _line(
      'metro',
      'transportation',
      k.metro,
      _zoom({11: 0.9, 16: 2.8}),
      from: 11,
      filter: _all([
        _lines,
        _is('class', ['transit']),
      ]),
    ),
    // ------------------------------------------------------------ borders
    _line(
      'state-border',
      'boundary',
      k.border,
      _zoom({4: 0.5, 10: 1.1}),
      from: 4,
      filter: border(4),
      dash: [1.2, 2.6],
      opacity: 0.55,
    ),
    _line(
      'border-band',
      'boundary',
      k.border,
      _zoom({2: 2.4, 8: 7}),
      filter: border(2, disputed: false),
      opacity: 0.16,
    ),
    _line(
      'border',
      'boundary',
      k.border,
      _zoom({2: 0.7, 8: 1.5}),
      filter: border(2, disputed: false),
    ),
    _line(
      'border-disputed',
      'boundary',
      k.border,
      _zoom({2: 0.7, 8: 1.5}),
      filter: _all([
        ['!=', _get('maritime'), 1],
        ['==', _get('disputed'), 1],
      ]),
      dash: [2, 2],
      opacity: 0.8,
    ),
    // ------------------------------------------------------------ names and little signs
    if (labels) ...[
      if (drawn) ...[
        _drawings(
          'at-sea',
          from: 1.5,
          to: 6.5,
          size: _zoom({2: 0.7, 6: 1.35}),
          opacity: _zoom({5.5: 1, 6.5: 0}),
        ),
        _drawings(
          'landmarks',
          from: 1.6,
          to: 10.5,
          size: _zoom({2: 0.6, 5: 0.95, 9: 1.4}),
          opacity: _zoom({1.6: 0, 2: 1, 9.8: 1, 10.5: 0}),
          standing: true,
        ),
      ],
      _label(
        'water-name',
        'water_name',
        k.waterText,
        k.water,
        _zoom({2: 11, 10: 14.5}),
        type: _Type.water,
        spacing: 0.08,
        wide: 7,
      ),
      _label(
        'river-name',
        'waterway',
        k.waterText,
        k.halo,
        _zoom({12: 10.5, 17: 13}),
        type: _Type.water,
        from: 12,
        filter: _all([
          _is('class', ['river', 'canal']),
          // 'K100' is a drain on an engineer's plan, not the name of a river
          [
            '<',
            [
              'to-number',
              [
                'slice',
                [
                  'to-string',
                  ['get', 'name'],
                ],
                1,
              ],
              -1,
            ],
            0,
          ],
        ]),
        along: true,
        spacing: 0.08,
      ),
      _label(
        'street-name',
        'transportation_name',
        k.roadText,
        k.halo,
        _zoom({14: 10, 18: 13.5}),
        type: _Type.street,
        from: 14,
        along: true,
        filter: _is('class', ['minor', 'service', 'secondary', 'tertiary']),
      ),
      _label(
        'main-street-name',
        'transportation_name',
        k.roadText,
        k.halo,
        _zoom({12: 9.5, 18: 14}),
        type: _Type.street,
        from: 12.5,
        along: true,
        filter: _is('class', ['primary', 'trunk', 'motorway']),
      ),
      _label(
        'sight',
        'poi',
        k.sightText,
        k.halo,
        11,
        from: 14,
        icon: [
          'match',
          ['get', 'class'],
          ['castle', 'monument'],
          'fort',
          ['museum', 'art_gallery', 'theatre', 'library', 'town_hall'],
          'columns',
          'star',
        ],
        iconAlone: true,
        sortKey: _get('rank'),
        filter: _all([
          _is('class', [
            'castle',
            'monument',
            'museum',
            'art_gallery',
            'theatre',
            'attraction',
            'zoo',
          ]),
          [
            '<=',
            ['get', 'rank'],
            [
              'step',
              ['zoom'],
              6,
              15,
              14,
              16,
              40,
              17,
              400,
            ],
          ],
        ]),
      ),
      _label(
        'park-name',
        'poi',
        k.parkText,
        k.halo,
        11.5,
        from: 13.5,
        icon: 'garden',
        iconAlone: true,
        sortKey: _get('rank'),
        filter: _all([
          _is('class', ['park', 'garden', 'golf']),
          [
            '<=',
            ['get', 'rank'],
            20,
          ],
        ]),
      ),
      _label(
        'station',
        'poi',
        k.sightText,
        k.halo,
        10.5,
        from: 12.5,
        icon: [
          'match',
          ['get', 'class'],
          ['ferry_terminal'],
          'boat',
          'train',
        ],
        iconAlone: true,
        sortKey: _get('rank'),
        filter: [
          'any',
          _is('class', ['ferry_terminal']),
          _all([
            _is('class', ['railway']),
            _is('subclass', ['station', 'subway', 'halt']),
          ]),
        ],
      ),
      _label(
        'airport',
        'aerodrome_label',
        k.sightText,
        k.halo,
        _zoom({9: 10.5, 14: 13}),
        from: 9,
        icon: 'plane',
        iconAlone: true,
        filter: _is('class', ['international', 'public', 'regional']),
      ),
      _label(
        'peak',
        'mountain_peak',
        k.townText,
        k.halo,
        10.5,
        from: 9.5,
        icon: 'peak',
        iconAlone: true,
        sortKey: _get('rank'),
        filter: _is('class', ['peak', 'volcano']),
        text: [
          'format',
          _name,
          <String, Object>{},
          '\n',
          <String, Object>{},
          [
            'concat',
            ['to-string', _get('ele')],
            ' m',
          ],
          {'font-scale': 0.85},
        ],
      ),
      _label(
        'neighbourhood',
        'place',
        k.townText,
        k.halo,
        _zoom({11: 9.5, 15: 12.5}),
        from: 11,
        to: 16,
        caps: true,
        spacing: 0.1,
        filter: _is('class', ['suburb', 'neighbourhood', 'quarter']),
        sortKey: _get('rank'),
      ),
      _label(
        'village',
        'place',
        k.townText,
        k.halo,
        _zoom({9: 10.5, 14: 14.5}),
        from: 9.5,
        filter: _is('class', ['village', 'hamlet', 'island']),
        sortKey: _get('rank'),
      ),
      _label(
        'town-name',
        'place',
        k.cityText,
        k.halo,
        _zoom({6: 10.5, 13: 17}),
        type: _Type.city,
        from: 7,
        filter: _is('class', ['town']),
        sortKey: _get('rank'),
      ),
      _label(
        'state',
        'place',
        k.townText,
        k.halo,
        _zoom({4: 8.5, 8: 12.5}),
        from: 4.5,
        to: 8,
        caps: true,
        spacing: 0.16,
        opacity: 0.85,
        filter: _is('class', ['state', 'province']),
        sortKey: _get('rank'),
      ),
      // far out a city is a dot with its name beside it; from up close, a name across it
      _label(
        'city-far',
        'place',
        k.cityText,
        k.halo,
        _zoom({3: 11, 8: 16}),
        type: _Type.city,
        from: 3,
        to: 9,
        icon: [
          'match',
          ['to-number', _get('capital'), 0],
          [2],
          'capital-dot',
          'town-dot',
        ],
        iconSize: _zoom({3: 0.75, 8: 1}),
        beside: true,
        room: 1.5, // the landmark stands right above
        filter: _is('class', ['city']),
        sortKey: _get('rank'),
      ),
      _label(
        'city',
        'place',
        k.cityText,
        k.halo,
        _zoom({9: 18, 13: 23}),
        type: _Type.city,
        from: 9,
        to: 12.5,
        room: 1.5,
        filter: _is('class', ['city']),
        sortKey: _get('rank'),
      ),
      _label(
        'country',
        'place',
        k.cityText,
        k.halo,
        _zoom({1: 10, 4: 14, 7: 21}),
        type: _Type.city,
        to: 8,
        caps: true,
        spacing: 0.14,
        wide: 6.5,
        filter: _is('class', ['country']),
        sortKey: _get('rank'),
      ),
    ],
  ];

  return jsonEncode({
    'version': 8,
    'name': dark ? 'Spotlist night' : 'Spotlist day',
    'glyphs': drawn
        ? '${kit}letters/{fontstack}/{range}.pbf'
        : 'https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf',
    if (drawn) 'sprite': '$kit${dark ? 'night' : 'day'}',
    'sources': {
      'osm': {
        'type': 'vector',
        'url': 'https://tiles.openfreemap.org/planet',
        'attribution': mapAttribution,
      },
      'grid': _grid(),
      if (drawn && labels) ...{
        'at-sea': _spots('sea', mapAtSea),
        'landmarks': _spots('at', mapLandmarks),
      },
    },
    'layers': layers,
  });
}
