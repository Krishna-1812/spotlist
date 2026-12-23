import 'dart:convert';

import 'package:flutter/material.dart';

/// Spotlist's own map: OpenStreetMap data drawn by the phone in our colours, day and night, with place names in
/// English everywhere. Flat fills only, and quiet enough that the stamps on top carry the colour.
///
/// The data comes from OpenFreeMap (free, no key). Layer names follow the OpenMapTiles schema.
const mapAttribution = '© OpenStreetMap contributors';

/// The colours of the map. [land] is also what shows before the first frame, so nothing flashes.
class MapInk {
  final Color land,
      town,
      water,
      park,
      wood,
      sand,
      building,
      road,
      roadEdge,
      mainRoad,
      mainRoadEdge,
      rail,
      border,
      cityText,
      townText,
      roadText,
      waterText,
      parkText;
  const MapInk({
    required this.land,
    required this.town,
    required this.water,
    required this.park,
    required this.wood,
    required this.sand,
    required this.building,
    required this.road,
    required this.roadEdge,
    required this.mainRoad,
    required this.mainRoadEdge,
    required this.rail,
    required this.border,
    required this.cityText,
    required this.townText,
    required this.roadText,
    required this.waterText,
    required this.parkText,
  });
}

const dayInk = MapInk(
  land: Color(0xFFF3F5EE),
  town: Color(0xFFEEF1E8),
  water: Color(0xFFBFDFE3),
  park: Color(0xFFD6E9CF),
  wood: Color(0xFFDDEBD5),
  sand: Color(0xFFF4ECD6),
  building: Color(0xFFE5E8DD),
  road: Color(0xFFFFFFFF),
  roadEdge: Color(0xFFDDE2D5),
  mainRoad: Color(0xFFFCF1D6),
  mainRoadEdge: Color(0xFFE6D8B2),
  rail: Color(0xFFD3D8CC),
  border: Color(0xFFC3CBC0),
  cityText: Color(0xFF27332E),
  townText: Color(0xFF5A6962),
  roadText: Color(0xFF7D8982),
  waterText: Color(0xFF4F8591),
  parkText: Color(0xFF55805B),
);

const nightInk = MapInk(
  land: Color(0xFF1A1D23),
  town: Color(0xFF1D2027),
  water: Color(0xFF10212D),
  park: Color(0xFF1B2A25),
  wood: Color(0xFF1B2723),
  sand: Color(0xFF24231F),
  building: Color(0xFF23262E),
  road: Color(0xFF2D313A),
  roadEdge: Color(0xFF16181D),
  mainRoad: Color(0xFF3B3F49),
  mainRoadEdge: Color(0xFF16181D),
  rail: Color(0xFF2B2F37),
  border: Color(0xFF3F454F),
  cityText: Color(0xFFE7EAEC),
  townText: Color(0xFFA3ABB3),
  roadText: Color(0xFF858D97),
  waterText: Color(0xFF6D9BAE),
  parkText: Color(0xFF7DA68A),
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

const _regular = ['Noto Sans Regular'];
const _bold = ['Noto Sans Bold'];
const _italic = ['Noto Sans Italic'];

List<Object> _is(String key, List<Object> values) => [
  'match',
  ['get', key],
  values,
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
    'fill-opacity': ?opacity,
  },
};

Map<String, Object> _line(
  String id,
  String source,
  Color c,
  Object width, {
  Object? filter,
  double? from,
  List<num>? dash,
  Object? opacity,
}) => {
  'id': id,
  'type': 'line',
  'source': 'osm',
  'source-layer': source,
  'minzoom': ?from,
  'filter': ?filter,
  'layout': {'line-cap': dash == null ? 'round' : 'butt', 'line-join': 'round'},
  'paint': {
    'line-color': _hex(c),
    'line-width': width,
    'line-dasharray': ?dash,
    'line-opacity': ?opacity,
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
  List<String> font = _regular,
  bool along = false,
  bool caps = false,
  double spacing = 0,
  Object? sortKey,
}) => {
  'id': id,
  'type': 'symbol',
  'source': 'osm',
  'source-layer': source,
  'minzoom': ?from,
  'maxzoom': ?to,
  'filter': ?filter,
  'layout': {
    'text-field': _name,
    'text-font': font,
    'text-size': size,
    'text-max-width': 8,
    'text-padding': along ? 12 : 6,
    if (along) 'symbol-placement': 'line',
    if (along) 'text-rotation-alignment': 'map',
    if (caps) 'text-transform': 'uppercase',
    if (spacing > 0) 'text-letter-spacing': spacing,
    'symbol-sort-key': ?sortKey,
  },
  'paint': {
    'text-color': _hex(c),
    'text-halo-color': _hex(halo),
    'text-halo-width': 1.4,
  },
};

/// The whole map as a MapLibre style. [labels] off gives the bare shapes, for small decorative maps.
String mapStyle({required bool dark, bool labels = true}) {
  final k = dark ? nightInk : dayInk;
  const main = ['primary', 'trunk'];
  const mid = ['secondary', 'tertiary'];
  const small = ['minor', 'service'];
  final area = [
    'match',
    ['geometry-type'],
    ['Polygon', 'MultiPolygon'],
    true,
    false,
  ];
  const lineOnly = [
    'match',
    ['geometry-type'],
    ['LineString', 'MultiLineString'],
    true,
    false,
  ];
  List<Object> roads(List<Object> kinds) => [
    'all',
    lineOnly,
    _is('class', kinds),
  ];

  final layers = <Map<String, Object>>[
    {
      'id': 'land',
      'type': 'background',
      'paint': {'background-color': _hex(k.land)},
    },
    _fill(
      'town',
      'landuse',
      k.town,
      filter: _is('class', ['residential', 'suburb', 'neighbourhood']),
    ),
    _fill(
      'wood',
      'landcover',
      k.wood,
      filter: _is('class', ['wood', 'grass', 'farmland', 'wetland']),
      opacity: _zoom({6: 0.4, 12: 1}),
    ),
    _fill('sand', 'landcover', k.sand, filter: _is('class', ['sand'])),
    _fill(
      'park',
      'park',
      k.park,
      filter: area,
      opacity: _zoom({5: 0.35, 11: 0.9}),
    ),
    _fill(
      'green',
      'landuse',
      k.park,
      filter: _is('class', ['cemetery', 'pitch', 'zoo', 'stadium']),
    ),
    _fill(
      'park-small',
      'landcover',
      k.park,
      filter: _is('subclass', ['park', 'garden', 'golf_course']),
    ),
    _line(
      'river',
      'waterway',
      k.water,
      _zoom({8: 0.6, 14: 2.4, 18: 8}, base: 1.3),
      from: 8,
    ),
    _fill(
      'water',
      'water',
      k.water,
      filter: [
        '!=',
        ['get', 'brunnel'],
        'tunnel',
      ],
    ),
    _fill(
      'building',
      'building',
      k.building,
      from: 14,
      opacity: _zoom({14: 0, 15: 1}),
    ),
    _line(
      'runway',
      'aeroway',
      k.road,
      _zoom({11: 1.5, 16: 18}, base: 1.4),
      from: 11,
      filter: lineOnly,
    ),
    _line(
      'path',
      'transportation',
      k.roadEdge,
      _zoom({14: 0.8, 18: 2.4}),
      from: 14,
      filter: roads(['path', 'track']),
      dash: [2, 1.6],
    ),
    // edges first, then the roads on top, so crossings join up cleanly
    _line(
      'small-edge',
      'transportation',
      k.roadEdge,
      _zoom({12: 0.5, 14: 3, 18: 18}, base: 1.4),
      from: 12,
      filter: roads(small),
    ),
    _line(
      'mid-edge',
      'transportation',
      k.roadEdge,
      _zoom({9: 0.6, 13: 4, 18: 26}, base: 1.35),
      from: 9,
      filter: roads(mid),
    ),
    _line(
      'main-edge',
      'transportation',
      k.mainRoadEdge,
      _zoom({7: 0.6, 12: 4, 18: 30}, base: 1.35),
      from: 7,
      filter: roads(main),
    ),
    _line(
      'motorway-edge',
      'transportation',
      k.mainRoadEdge,
      _zoom({5: 0.8, 12: 5.4, 18: 34}, base: 1.35),
      from: 5,
      filter: roads(['motorway']),
    ),
    _line(
      'small',
      'transportation',
      k.road,
      _zoom({12.5: 0.4, 14: 2, 18: 15.5}, base: 1.4),
      from: 12.5,
      filter: roads(small),
    ),
    _line(
      'mid',
      'transportation',
      k.road,
      _zoom({9: 0.3, 13: 3, 18: 23}, base: 1.35),
      from: 9.5,
      filter: roads(mid),
    ),
    _line(
      'main',
      'transportation',
      k.mainRoad,
      _zoom({7: 0.3, 12: 2.8, 18: 27}, base: 1.35),
      from: 7,
      filter: roads(main),
    ),
    _line(
      'motorway',
      'transportation',
      k.mainRoad,
      _zoom({5: 0.4, 12: 4, 18: 31}, base: 1.35),
      from: 5,
      filter: roads(['motorway']),
    ),
    _line(
      'rail',
      'transportation',
      k.rail,
      _zoom({11: 0.6, 16: 2}),
      from: 11,
      filter: roads(['rail', 'transit']),
    ),
    _line(
      'state-border',
      'boundary',
      k.border,
      _zoom({5: 0.4, 10: 1}),
      from: 5,
      filter: [
        'all',
        [
          '==',
          ['get', 'admin_level'],
          4,
        ],
        [
          '!=',
          ['get', 'maritime'],
          1,
        ],
      ],
      dash: [2, 3],
      opacity: 0.55,
    ),
    _line(
      'border',
      'boundary',
      k.border,
      _zoom({2: 0.7, 8: 1.8}),
      filter: [
        'all',
        [
          '==',
          ['get', 'admin_level'],
          2,
        ],
        [
          '!=',
          ['get', 'maritime'],
          1,
        ],
        [
          '!=',
          ['get', 'disputed'],
          1,
        ],
        [
          '!',
          ['has', 'claimed_by'],
        ],
      ],
    ),
    _line(
      'border-disputed',
      'boundary',
      k.border,
      _zoom({2: 0.7, 8: 1.6}),
      filter: [
        'all',
        [
          '!=',
          ['get', 'maritime'],
          1,
        ],
        [
          '==',
          ['get', 'disputed'],
          1,
        ],
      ],
      dash: [2, 2],
      opacity: 0.8,
    ),
    if (labels) ...[
      _label(
        'water-name',
        'water_name',
        k.waterText,
        k.water,
        _zoom({2: 10.5, 10: 13}),
        font: _italic,
        spacing: 0.05,
      ),
      _label(
        'street-name',
        'transportation_name',
        k.roadText,
        k.land,
        _zoom({14: 10, 18: 13}),
        from: 14,
        along: true,
        filter: _is('class', ['minor', 'service', 'secondary', 'tertiary']),
      ),
      _label(
        'main-street-name',
        'transportation_name',
        k.roadText,
        k.land,
        _zoom({12: 9.5, 18: 14}),
        from: 12.5,
        along: true,
        filter: _is('class', ['primary', 'trunk', 'motorway']),
      ),
      _label(
        'park-name',
        'poi',
        k.parkText,
        k.land,
        11.5,
        from: 14,
        font: _italic,
        filter: [
          'all',
          _is('class', ['park', 'garden', 'zoo', 'golf']),
          [
            '<=',
            ['get', 'rank'],
            20,
          ],
        ],
      ),
      _label(
        'neighbourhood',
        'place',
        k.townText,
        k.land,
        _zoom({11: 9.5, 15: 12.5}),
        from: 11,
        to: 16,
        caps: true,
        spacing: 0.08,
        filter: _is('class', ['suburb', 'neighbourhood', 'quarter']),
        sortKey: ['get', 'rank'],
      ),
      _label(
        'village',
        'place',
        k.townText,
        k.land,
        _zoom({9: 10, 14: 14}),
        from: 9.5,
        filter: _is('class', ['village', 'hamlet', 'island']),
        sortKey: ['get', 'rank'],
      ),
      _label(
        'town-name',
        'place',
        k.townText,
        k.land,
        _zoom({6: 10, 13: 16}),
        from: 7,
        filter: _is('class', ['town']),
        sortKey: ['get', 'rank'],
      ),
      _label(
        'state',
        'place',
        k.townText,
        k.land,
        _zoom({5: 9, 8: 12.5}),
        from: 5,
        to: 8,
        caps: true,
        spacing: 0.12,
        filter: _is('class', ['state', 'province']),
        sortKey: ['get', 'rank'],
      ),
      _label(
        'city',
        'place',
        k.cityText,
        k.land,
        _zoom({3: 11, 7: 14, 12: 21}),
        from: 3,
        to: 15,
        font: _bold,
        filter: _is('class', ['city']),
        sortKey: ['get', 'rank'],
      ),
      _label(
        'country',
        'place',
        k.cityText,
        k.land,
        _zoom({1: 9.5, 4: 13, 7: 19}),
        to: 8,
        font: _bold,
        caps: true,
        spacing: 0.1,
        filter: _is('class', ['country']),
        sortKey: ['get', 'rank'],
      ),
    ],
  ];

  return jsonEncode({
    'version': 8,
    'name': dark ? 'Spotlist night' : 'Spotlist day',
    'glyphs': 'https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf',
    'sources': {
      'osm': {
        'type': 'vector',
        'url': 'https://tiles.openfreemap.org/planet',
        'attribution': mapAttribution,
      },
    },
    'layers': layers,
  });
}
