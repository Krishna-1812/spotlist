import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;

import 'map_style.dart' show dayInk, mapAttribution, nightInk;

/// Another map provider's tiles, when the server names one (GET /api/config). Spotlist draws its own map
/// (map_style.dart) unless that happens, which today means the server has a Google Maps key.
class MapTiles {
  final String url, darkUrl, credit;

  /// The provider has colours made for the light and for the dark theme. Where it doesn't, Spotlist's own map shows.
  final bool light, dark;

  /// Google's tiles show the Google Maps logo, and Google is asked for the credit of the map in view ([viewport]
  /// for the light map, [viewportDark] for the dark one).
  final bool isGoogle;
  final String viewport, viewportDark;

  const MapTiles({
    required this.url,
    required this.darkUrl,
    required this.credit,
    this.light = false,
    this.dark = false,
    this.isGoogle = false,
    this.viewport = '',
    this.viewportDark = '',
  });

  /// Null when the server names nothing this app would show over its own map.
  static MapTiles? fromJson(Object? json) {
    bool usable(Object? u) =>
        u is String &&
        u.startsWith('https://') &&
        u.contains('{z}') &&
        u.contains('{x}') &&
        u.contains('{y}');
    // only ever Google's own address: the app sends the map's bounds there
    String google(Object? u) =>
        u is String && u.startsWith('https://tile.googleapis.com/') ? u : '';
    if (json is! Map || !usable(json['url'])) return null;
    final light = json['styled'] == true;
    final dark = json['styled_dark'] == true && usable(json['url_dark']);
    if (!light && !dark) return null;
    final isGoogle = json['provider'] == 'google';
    final credit = json['attribution'];
    return MapTiles(
      url: json['url'] as String,
      darkUrl: dark ? json['url_dark'] as String : '',
      credit: credit is String && credit.trim().isNotEmpty
          ? credit.trim()
          : mapAttribution,
      light: light,
      dark: dark,
      isGoogle: isGoogle,
      viewport: isGoogle ? google(json['viewport']) : '',
      viewportDark: isGoogle ? google(json['viewport_dark']) : '',
    );
  }

  Map<String, Object> toJson() => {
    'url': url,
    'url_dark': darkUrl,
    'attribution': credit,
    'styled': light,
    'styled_dark': dark,
    if (isGoogle) 'provider': 'google',
    'viewport': viewport,
    'viewport_dark': viewportDark,
  };

  @override
  bool operator ==(Object other) =>
      other is MapTiles && jsonEncode(other.toJson()) == jsonEncode(toJson());
  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

/// The tiles in use everywhere, or null for Spotlist's own map.
final mapTiles = ValueNotifier<MapTiles?>(null);

/// The provider's tiles for a theme, or null where Spotlist's own map shows.
MapTiles? tilesFor({required bool dark}) {
  final t = mapTiles.value;
  return t != null && (dark ? t.dark : t.light) ? t : null;
}

bool _isDark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;

/// The provider's map layer.
Widget providerTiles(BuildContext context, MapTiles t) {
  final dark = _isDark(context);
  final url = dark ? t.darkUrl : t.url;
  return TileLayer(
    key: ValueKey('tiles-$url'),
    urlTemplate: url,
    userAgentPackageName: 'app.spotlist.spotlist',
    // sharp tiles on sharp screens, where the provider has them ({r} in its URL)
    retinaMode: url.contains('{r}') && RetinaMode.isHighDensity(context),
  );
}

/// Google Maps' own logo, which Google's terms ask for on every map drawn from its tiles: unaltered, 16 to 19
/// points high, read out as "Google Maps", with 10 points clear around it.
class GoogleMapsLogo extends StatelessWidget {
  const GoogleMapsLogo({super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Google Maps',
    image: true,
    excludeSemantics: true,
    child: Image.asset(
      _isDark(context)
          ? 'assets/google/maps_logo_dark.png'
          : 'assets/google/maps_logo_light.png',
      height: 17,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
    ),
  );
}

/// The data credit for the map in view. Google's changes with what the map shows ("Map data ©2026 Google"), so it
/// is asked for once the map settles; Spotlist's own map and other providers have a fixed one.
class MapCreditFeed extends ValueNotifier<String> {
  MapCreditFeed() : super(mapAttribution) {
    mapTiles.addListener(_changed);
  }

  static final _known = <String, String>{}; // each view is asked about once
  Timer? _wait;
  MapCamera? _camera;
  bool _dark = false, _gone = false;

  /// The map moved, or opened. [dark] is the theme it's drawn in.
  void look(MapCamera camera, {required bool dark}) {
    _camera = camera;
    _dark = dark;
    _wait?.cancel();
    final tiles = tilesFor(dark: dark);
    final base = tiles == null
        ? ''
        : dark
        ? tiles.viewportDark
        : tiles.viewport;
    if (base.isEmpty) {
      value = tiles?.credit ?? mapAttribution;
      return;
    }
    final url = viewportUrl(base, camera);
    final known = _known[url];
    value = known ?? (value == mapAttribution ? tiles!.credit : value);
    if (known == null) {
      _wait = Timer(const Duration(milliseconds: 450), () => _ask(url));
    }
  }

  void _changed() {
    final c = _camera;
    if (c != null) look(c, dark: _dark);
  }

  /// Google's question for a view: its zoom and edges.
  static String viewportUrl(String base, MapCamera camera) {
    final b = camera.visibleBounds;
    final whole = (b.east - b.west).abs() >= 359;
    double lng(double v) => (v > 180 ? v - 360 : (v < -180 ? v + 360 : v))
        .clamp(-179.99, 179.99)
        .toDouble();
    String f(double v) => v.toStringAsFixed(2);
    return '$base&zoom=${camera.zoom.round().clamp(0, 22)}'
        '&north=${f(b.north.clamp(-89.99, 89.99).toDouble())}'
        '&south=${f(b.south.clamp(-89.99, 89.99).toDouble())}'
        '&east=${f(whole ? 179.99 : lng(b.east))}'
        '&west=${f(whole ? -179.99 : lng(b.west))}';
  }

  Future<void> _ask(String url) async {
    try {
      final r = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 8));
      if (r.statusCode != 200) return;
      final credit = (jsonDecode(r.body) as Map)['copyright'];
      if (credit is! String || credit.trim().isEmpty) return;
      if (_known.length > 200) _known.clear();
      _known[url] = credit.trim();
      final c = _camera;
      if (!_gone && c != null) look(c, dark: _dark);
    } catch (_) {
      // the last credit stays up
    }
  }

  @override
  void dispose() {
    _gone = true;
    _wait?.cancel();
    mapTiles.removeListener(_changed);
    super.dispose();
  }
}

/// The words of a credit, edged like the names on the map so they read over streets and water alike.
class _CreditWords extends StatelessWidget {
  final String text;
  final int maxLines;
  final double size;
  final FontWeight? weight;
  const _CreditWords(
    this.text, {
    this.maxLines = 1,
    required this.size,
    this.weight,
  });

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontSize: size, fontWeight: weight);
    Text words(TextStyle style) => Text(
      text,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      textScaler: TextScaler.noScaling,
      style: style,
    );
    return Stack(
      children: [
        ExcludeSemantics(
          child: words(
            style.copyWith(
              foreground: Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2.6
                ..strokeJoin = StrokeJoin.round
                ..color = _isDark(context) ? nightInk.halo : dayInk.halo,
            ),
          ),
        ),
        words(style.copyWith(color: Theme.of(context).hintColor)),
      ],
    );
  }
}

/// A credit line for a map whose credit sits outside it (the home map, above its sheet).
class MapCreditLine extends StatelessWidget {
  final MapCreditFeed feed;
  const MapCreditLine(this.feed, {super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([mapTiles, feed]),
    builder: (context, _) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (tilesFor(dark: _isDark(context))?.isGoogle ?? false) ...[
          const GoogleMapsLogo(),
          const SizedBox(width: 10),
        ],
        Flexible(
          child: _CreditWords(
            feed.value,
            maxLines: 2,
            size: 10,
            weight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );
}

/// The credits drawn inside a map: put it last in the map's children. [data] off leaves out Spotlist's own credit
/// on maps too small for it (a provider's always shows).
class MapCredits extends StatefulWidget {
  final bool data;
  const MapCredits({super.key, this.data = true});

  @override
  State<MapCredits> createState() => _MapCreditsState();
}

class _MapCreditsState extends State<MapCredits> {
  final _feed = MapCreditFeed();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // runs again whenever the map moves (the camera is inherited), or the theme changes
    _feed.look(MapCamera.of(context), dark: _isDark(context));
  }

  @override
  void dispose() {
    _feed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: SizedBox.expand(
      child: ListenableBuilder(
        listenable: Listenable.merge([mapTiles, _feed]),
        builder: (context, _) {
          final tiles = tilesFor(dark: _isDark(context));
          final google = tiles?.isGoogle ?? false;
          return Stack(
            children: [
              if (google)
                const Positioned(left: 10, bottom: 5, child: GoogleMapsLogo()),
              if (widget.data || tiles != null)
                Positioned(
                  left: google ? 96 : 6,
                  right: 6,
                  bottom: 6,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: _CreditWords(_feed.value, size: 9.5),
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );
}
