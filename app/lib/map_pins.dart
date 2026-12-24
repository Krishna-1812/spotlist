import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;

import 'models.dart';
import 'theme.dart';
import 'ui.dart';

/// Saves that sit too close together at this zoom, shown as one little pile of stamps with a count.
class PinGroup {
  final List<Place> places;
  final LatLng at;
  PinGroup(this.places, this.at);
  bool get single => places.length == 1;
  late final String key = single
      ? 'pin-${places.first.id}'
      : 'pile-${places.map((p) => p.id).join('-')}';
}

/// Gathers [places] into piles so that stamps never cover each other at [zoom]. [apart] always stands alone
/// (the one that is open). [pixels] says where a point falls on screen at a zoom.
List<PinGroup> groupPins(
  List<Place> places,
  double zoom,
  Offset Function(LatLng, double) pixels, {
  int? apart,
  double reach = 44,
}) {
  final centres = <Offset>[];
  final piles = <List<Place>>[];
  final alone = <PinGroup>[];
  // newest saves lead their pile, so its face is the last thing you added there
  for (final p in places) {
    if (!p.hasLocation) continue;
    final at = LatLng(p.lat!, p.lng!);
    if (p.id == apart) {
      alone.add(PinGroup([p], at));
      continue;
    }
    final px = pixels(at, zoom);
    var best = -1;
    var bestD = reach;
    for (var i = 0; i < centres.length; i++) {
      final d = (centres[i] - px).distance;
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    if (best < 0) {
      centres.add(px);
      piles.add([p]);
    } else {
      final pile = piles[best]..add(p);
      centres[best] += (px - centres[best]) / pile.length.toDouble();
    }
  }
  return [
    for (final pile in piles)
      PinGroup(
        pile,
        LatLng(
          pile.fold(0.0, (a, p) => a + p.lat!) / pile.length,
          pile.fold(0.0, (a, p) => a + p.lng!) / pile.length,
        ),
      ),
    ...alone,
  ];
}

/// From this zoom (a few streets across) the stamps wear their names, where there is room.
const namesFrom = 14.0;

/// Whose names fit on the map: every name sits under its stamp and may cover neither another stamp nor another name.
/// [tips] is where each stamp points, in pixels; [names] the size of each name (null: nothing to write there).
Set<int> roomForNames(List<Offset> tips, List<Size?> names) {
  final taken = <(int, int), List<Rect>>{};
  Iterable<(int, int)> cells(Rect r) sync* {
    for (var x = r.left ~/ 128; x <= r.right ~/ 128; x++) {
      for (var y = r.top ~/ 128; y <= r.bottom ~/ 128; y++) {
        yield (x, y);
      }
    }
  }

  void take(Rect r) {
    for (final c in cells(r)) {
      (taken[c] ??= []).add(r);
    }
  }

  for (final (i, t) in tips.indexed) {
    // a pile is wider than a stamp
    final w = names[i] == null ? 84.0 : 46.0;
    take(Rect.fromLTWH(t.dx - w / 2, t.dy - 54, w, 53));
  }
  final out = <int>{};
  for (final (i, t) in tips.indexed) {
    final size = names[i];
    if (size == null) continue;
    final r = Rect.fromLTWH(
      t.dx - size.width / 2,
      t.dy + 1,
      size.width,
      size.height,
    );
    // a little air to the sides; its own stamp ends just above it
    final room = Rect.fromLTRB(r.left - 4, r.top, r.right + 4, r.bottom);
    if (cells(room).any((c) => taken[c]?.any(room.overlaps) ?? false)) continue;
    out.add(i);
    take(r);
  }
  return out;
}

/// Every save on the map. Zooming in, piles come apart and each stamp slides out to its own spot.
class SpotMarkers extends StatefulWidget {
  final List<Place> places;
  final int? selectedId;
  final Set<int> fresh; // just saved
  final ValueChanged<Place> onPlace;
  final ValueChanged<List<Place>> onPile;
  final bool names; // write them under the stamps once zoomed in
  const SpotMarkers({
    super.key,
    required this.places,
    this.names = false,
    this.selectedId,
    this.fresh = const {},
    required this.onPlace,
    required this.onPile,
  });

  @override
  State<SpotMarkers> createState() => _SpotMarkersState();
}

class _SpotMarkersState extends State<SpotMarkers> {
  List<PinGroup> _groups = const [];
  Map<int, LatLng> _cameFrom = const {}; // where each place was drawn before
  Set<String> _known = const {};
  double? _step;
  int? _stamp;
  Set<int> _named = const {}; // which groups wear their name

  int _signature() => Object.hash(
    widget.selectedId,
    Object.hashAll([
      for (final p in widget.places)
        Object.hash(
          p.id,
          p.lat,
          p.lng,
          p.liked,
          p.visited,
          p.photo,
          p.type,
          p.name,
        ),
    ]),
  );

  @override
  void didUpdateWidget(SpotMarkers old) {
    super.didUpdateWidget(old);
    if (_signature() != _stamp) _step = null;
  }

  void _regroup(MapCamera camera, double step) {
    _step = step;
    _stamp = _signature();
    _cameFrom = {
      for (final g in _groups)
        for (final p in g.places) p.id: g.at,
    };
    _known = {for (final g in _groups) g.key};
    _groups = groupPins(
      widget.places,
      step,
      camera.projectAtZoom,
      apart: widget.selectedId,
    );
    _named = !widget.names || step < namesFrom
        ? const {}
        : roomForNames(
            [for (final g in _groups) camera.projectAtZoom(g.at, step)],
            [
              for (final g in _groups)
                // the open one already wears its name on top
                g.single && g.places.first.id != widget.selectedId
                    ? _PinName.sizeOf(g.places.first.name)
                    : null,
            ],
          );
  }

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.of(context);
    // regroup at half steps of zoom, not on every frame of a pinch
    final step = (camera.zoom * 2).floor() / 2;
    if (step != _step) _regroup(camera, step);
    final first = _known.isEmpty;
    final pins = MarkerLayer(
      markers: [
        for (final (i, g) in _groups.indexed)
          Marker(
            key: ValueKey(g.key),
            point: g.at,
            width: SpotPin.width,
            height: SpotPin.height,
            alignment: Alignment.topCenter,
            child: _Glide(
              from: _known.contains(g.key)
                  ? null
                  : switch (_cameFrom[g.places.first.id]) {
                      final was? =>
                        camera.latLngToScreenOffset(was) -
                            camera.latLngToScreenOffset(g.at),
                      _ => null,
                    },
              child: Align(
                alignment: Alignment.bottomCenter,
                child: g.single
                    ? _pin(g.places.first, i, first)
                    : _pile(g, i, first),
              ),
            ),
          ),
      ],
    );
    if (_named.isEmpty) return pins;
    return Stack(
      children: [
        MarkerLayer(
          markers: [
            for (final i in _named)
              Marker(
                key: ValueKey('name-${_groups[i].key}'),
                point: _groups[i].at,
                width: _PinName.widest,
                height: 40,
                alignment: Alignment.bottomCenter,
                child: _PinName(_groups[i].places.first.name),
              ),
          ],
        ),
        pins,
      ],
    );
  }

  Widget _pin(Place p, int i, bool first) {
    final fresh = widget.fresh.contains(p.id);
    return Semantics(
      button: true,
      label: [p.name, p.line, if (p.visited) 'been'].join(', '),
      onTap: () => widget.onPlace(p),
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => widget.onPlace(p),
        child: SpotPin(
          place: p,
          selected: p.id == widget.selectedId,
          index: i,
          fresh: fresh,
          drop: first || fresh || !_cameFrom.containsKey(p.id),
        ),
      ),
    );
  }

  Widget _pile(PinGroup g, int i, bool first) => Semantics(
    button: true,
    label: '${g.places.length} places here',
    onTap: () => widget.onPile(g.places),
    excludeSemantics: true,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => widget.onPile(g.places),
      child: PinPile(places: g.places, index: i, drop: first),
    ),
  );
}

/// A place's name under its stamp, edged in the colour of the land so it reads over streets. The stamp itself says
/// the name to a screen reader.
class _PinName extends StatelessWidget {
  final String name;
  const _PinName(this.name);
  static const widest = 116.0;
  static const _style = TextStyle(
    fontFamily: bodyFont,
    fontSize: 11.5,
    height: 1.15,
    fontWeight: FontWeight.w800,
    letterSpacing: -0.1,
  );

  static final _sizes = <String, Size>{};
  static Size sizeOf(String name) => _sizes.putIfAbsent(name, () {
    final p = TextPainter(
      text: TextSpan(text: name, style: _style),
      textDirection: TextDirection.ltr,
      maxLines: 2,
      ellipsis: '…',
    )..layout(maxWidth: widest);
    final size = p.size;
    p.dispose();
    return size;
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget words(TextStyle style) => Text(
      name,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
      // a map label keeps its size, or its neighbours would run into it; the place's page has it larger
      textScaler: TextScaler.noScaling,
      style: style,
    );
    return IgnorePointer(
      child: ExcludeSemantics(
        child: Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Stack(
              children: [
                words(
                  _style.copyWith(
                    foreground: Paint()
                      ..style = PaintingStyle.stroke
                      ..strokeWidth = 3
                      ..strokeJoin = StrokeJoin.round
                      ..color = dark ? midnight : Colors.white,
                  ),
                ),
                words(_style.copyWith(color: dark ? Colors.white : ink)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Starts [from] pixels away and slides home: a stamp leaving its pile.
class _Glide extends StatefulWidget {
  final Offset? from;
  final Widget child;
  const _Glide({required this.from, required this.child});
  @override
  State<_Glide> createState() => _GlideState();
}

class _GlideState extends State<_Glide> with SingleTickerProviderStateMixin {
  late final Offset _from = widget.from ?? Offset.zero;
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
    // far-off starts (a big jump of the map) would fly across the screen: just appear
    value: _from == Offset.zero || _from.distance > 260 ? 1 : 0,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_c.value < 1 && !_c.isAnimating) {
      calm(context) ? _c.value = 1 : _c.forward();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (_, child) => _c.value == 1
        ? child!
        : Transform.translate(
            offset: _from * (1 - Curves.easeOutBack.transform(_c.value)),
            child: child,
          ),
    child: widget.child,
  );
}

/// A small pile of stamps, fanned like cards, with how many there are.
class PinPile extends StatelessWidget {
  final List<Place> places;
  final int index;
  final bool drop;
  const PinPile({
    super.key,
    required this.places,
    this.index = 0,
    this.drop = false,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    // picture stamps lead, they make the best face
    final faces = [
      ...places.where((p) => p.photo.isNotEmpty),
      ...places.where((p) => p.photo.isEmpty),
    ].take(3).toList();
    final n = places.length;
    final size = n > 20
        ? 52.0
        : n > 5
        ? 48.0
        : 44.0;
    Widget stamp(Place p, double turn, Offset shift) => Transform.translate(
      offset: shift,
      child: Transform.rotate(
        angle: turn * math.pi / 180,
        child: SizedBox.square(
          dimension: size,
          child: CustomPaint(
            painter: MapStampPainter(dark: dark),
            child: Padding(
              padding: EdgeInsets.all(size * 0.13),
              child: PlaceFace(p, emoji: size * 0.4),
            ),
          ),
        ),
      ),
    );
    final delay = index.clamp(0, 12) * 40;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: calm(context) ? 1 : (drop ? 0 : 0.7), end: 1),
      duration: Duration(milliseconds: 460 + (drop ? delay : 0)),
      curve: Interval(
        drop ? delay / (460 + delay) : 0,
        1,
        curve: Curves.easeOutBack,
      ),
      // the fan opens as the pile lands
      builder: (_, t, _) => Transform.scale(
        scale: t.clamp(0.0, 1.2),
        child: SizedBox(
          width: size + 34,
          height: size + 16,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              if (faces.length > 2)
                stamp(faces[2], 13 * t, Offset(9 * t, -1 * t)),
              if (faces.length > 1)
                stamp(faces[1], -11 * t, Offset(-8 * t, -1 * t)),
              stamp(faces[0], 2, const Offset(0, 1)),
              Positioned(
                right: 4,
                top: 0,
                child: Container(
                  constraints: const BoxConstraints(
                    minWidth: 24,
                    minHeight: 24,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: ink,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: Colors.white, width: 2),
                  ),
                  child: Text(
                    n > 99 ? '99+' : '$n',
                    textScaler: TextScaler.noScaling,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      height: 1.1,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Moves a map the way the eye would like to go: out a little, across, and in again. Any touch stops it.
class MapFlight {
  final MapController map;
  final AnimationController _c;
  VoidCallback? _tick;
  MapFlight(this.map, TickerProvider vsync)
    : _c = AnimationController(vsync: vsync);

  void stop() {
    if (_tick != null) _c.removeListener(_tick!);
    _tick = null;
    _c.stop();
  }

  void dispose() {
    stop();
    _c.dispose();
  }

  void to(LatLng centre, double zoom, {bool jump = false}) {
    stop();
    final from = map.camera;
    if (jump) {
      map.move(centre, zoom);
      return;
    }
    // the smooth zoom-and-pan path of van Wijk and Nuij, in map units at zoom 0
    final a = from.projectAtZoom(from.center, 0);
    final b = from.projectAtZoom(centre, 0);
    final wide = from.nonRotatedSize.width;
    double span(double z) => wide / math.pow(2, z);
    final w0 = span(from.zoom), w1 = span(zoom), d = (b - a).distance;
    const rho = 1.35;
    double cosh(double x) => (math.exp(x) + math.exp(-x)) / 2;
    double sinh(double x) => (math.exp(x) - math.exp(-x)) / 2;
    late final double length; // how long the path is, in "screens"
    late final (double, double) Function(double) at; // -> (share of d, width)
    if (d < w0 * 1e-4) {
      final k = w1 < w0 ? -1.0 : 1.0;
      length = (math.log(w1 / w0)).abs() / rho;
      at = (s) => (s / math.max(length, 1e-9), w0 * math.exp(k * rho * s));
    } else {
      final r2 = rho * rho;
      double r(double w, double other, double sign) {
        final x =
            (w1 * w1 - w0 * w0 + sign * r2 * r2 * d * d) / (2 * w * r2 * d);
        return math.log(-x + math.sqrt(x * x + 1));
      }

      final r0 = r(w0, w1, 1), r1 = r(w1, w0, -1);
      length = (r1 - r0) / rho;
      at = (s) {
        final y = rho * s + r0;
        final u = w0 / r2 * (cosh(r0) * (sinh(y) / cosh(y)) - sinh(r0));
        return (u / d, w0 * cosh(r0) / cosh(y));
      };
    }
    if (length.abs() < 1e-3 || !length.isFinite) {
      map.move(centre, zoom);
      return;
    }
    _c.duration = Duration(
      milliseconds: (260 + 260 * length.abs()).clamp(320, 1300).round(),
    );
    _tick = () {
      if (_c.value >= 1) {
        map.move(centre, zoom);
        return;
      }
      final (u, w) = at(Curves.easeInOutCubic.transform(_c.value) * length);
      final p = a + (b - a) * u.clamp(0.0, 1.0);
      map.move(
        from.unprojectAtZoom(p, 0),
        (math.log(wide / w) / math.ln2).clamp(1.5, 19.0),
      );
    };
    _c.addListener(_tick!);
    _c.forward(from: 0);
  }
}
