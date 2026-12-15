import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../haptics.dart';
import '../models.dart';
import '../theme.dart';
import '../ui.dart';

/// The home map's moving parts: pins that pile up when they would overlap, the camera's flight between places,
/// and naming the part of the world the map is showing.

// ------------------------------------------------------------------ piles
/// One pin on the map: a single save, or a pile of saves that sit too close together at this zoom.
class PinGroup {
  final List<Place> places;
  final LatLng at;
  PinGroup(this.places)
    : at = LatLng(
        places.fold<double>(0, (a, p) => a + p.lat!) / places.length,
        places.fold<double>(0, (a, p) => a + p.lng!) / places.length,
      );

  bool get single => places.length == 1;

  /// The colours of the kinds of place in the pile, the most common first.
  List<Color> get colors {
    final n = <String, int>{};
    for (final p in places) {
      n[p.type] = (n[p.type] ?? 0) + 1;
    }
    final kinds = n.keys.toList()..sort((a, b) => n[b]! - n[a]!);
    return [for (final k in kinds) typeColor(k)];
  }
}

/// Groups pins that would overlap at [zoom]. Greedy and in a fixed order, so the same view always piles up the
/// same way and nothing jiggles between frames. Close in, only pins on the very same spot still share a pile.
List<PinGroup> groupPins(List<Place> pins, MapCamera cam, double zoom) {
  final radius = zoom >= 16.5 ? 12.0 : 46.0;
  final centres = <Offset>[];
  final groups = <List<Place>>[];
  for (final p in pins) {
    final xy = cam.projectAtZoom(LatLng(p.lat!, p.lng!), zoom);
    var i = 0;
    while (i < centres.length && (centres[i] - xy).distance >= radius) {
      i++;
    }
    if (i < centres.length) {
      groups[i].add(p);
    } else {
      centres.add(xy);
      groups.add([p]);
    }
  }
  return [for (final g in groups) PinGroup(g)];
}

/// The saves on the map. Listens to the camera itself, so piles form and split as you zoom without the rest of
/// the screen rebuilding; the grouping is only worked out again when the zoom crosses a half step.
class PinLayer extends StatefulWidget {
  final List<Place> pins;
  final int? selectedId;
  final Set<int> fresh;
  final LatLng? me;
  final ValueChanged<Place> onPin;
  final ValueChanged<PinGroup> onPile;
  const PinLayer({
    super.key,
    required this.pins,
    required this.selectedId,
    required this.fresh,
    required this.me,
    required this.onPin,
    required this.onPile,
  });

  @override
  State<PinLayer> createState() => _PinLayerState();
}

class _PinLayerState extends State<PinLayer> {
  List<PinGroup> _groups = const [];
  int _sig = 0;

  @override
  Widget build(BuildContext context) {
    final cam = MapCamera.of(context);
    final step = (cam.zoom * 2).floorToDouble() / 2;
    final loose = [
      for (final p in widget.pins)
        if (p.id != widget.selectedId) p,
    ];
    final sig = Object.hash(
      step,
      Object.hashAll([
        for (final p in loose)
          Object.hash(p.id, p.lat, p.lng, p.type, p.liked, p.visited),
      ]),
    );
    if (sig != _sig) {
      _sig = sig;
      _groups = groupPins(loose, cam, step);
    }
    final selected = widget.pins
        .where((p) => p.id == widget.selectedId)
        .firstOrNull;
    return MarkerLayer(
      markers: [
        if (widget.me case final me?)
          Marker(point: me, width: 52, height: 52, child: const MeDot()),
        for (final (i, g) in _groups.indexed)
          if (g.single)
            _pin(g.places.first, i)
          else
            Marker(
              key: ValueKey('pile-${g.places.first.id}-${g.places.length}'),
              point: g.at,
              width: StampPile.box,
              height: StampPile.box,
              alignment: Alignment.topCenter,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Semantics(
                  container: true,
                  button: true,
                  label: '${g.places.length} places here',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      Haptics.pop();
                      widget.onPile(g);
                    },
                    child: StampPile(
                      count: g.places.length,
                      colors: g.colors,
                      index: i,
                    ),
                  ),
                ),
              ),
            ),
        // the chosen pin draws last, on top of its neighbours
        if (selected != null) _pin(selected, 0),
      ],
    );
  }

  Marker _pin(Place p, int i) => Marker(
    key: ValueKey('pin-${p.id}'),
    point: LatLng(p.lat!, p.lng!),
    width: SpotPin.width,
    height: SpotPin.height,
    alignment: Alignment.topCenter,
    child: Align(
      alignment: Alignment.bottomCenter,
      child: Semantics(
        container: true,
        button: true,
        selected: p.id == widget.selectedId,
        label: p.name,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            Haptics.pop();
            widget.onPin(p);
          },
          // a full 48 to touch, the tip where it was: the pin sits at the bottom of the bigger box
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: SpotPin(
              place: p,
              selected: p.id == widget.selectedId,
              index: i,
              fresh: widget.fresh.contains(p.id),
            ),
          ),
        ),
      ),
    ),
  );
}

// ------------------------------------------------------------------ flight
/// The camera's path from one view to another (van Wijk and Nuij's smooth zoom): for a long trip it rises,
/// crosses and settles, the way you'd look up from one city and find the next; a short hop is just a glide.
/// Positions are world pixels at zoom 0, and a view is described by how wide it is in those pixels.
class FlightPath {
  final (Offset, double) Function(double t) at;

  /// How long the trip should take to feel even, in milliseconds.
  final double millis;
  const FlightPath._(this.at, this.millis);

  factory FlightPath(Offset c0, double w0, Offset c1, double w1) {
    const rho = math.sqrt2, rho2 = 2.0, rho4 = 4.0;
    double cosh(double x) => (math.exp(x) + math.exp(-x)) / 2;
    double sinh(double x) => (math.exp(x) - math.exp(-x)) / 2;
    double tanh(double x) {
      final e = math.exp(2 * x);
      return (e - 1) / (e + 1);
    }

    final d = c1 - c0;
    final d2 = d.dx * d.dx + d.dy * d.dy;
    if (d2 < 1e-12) {
      final s = math.log(w1 / w0) / rho;
      return FlightPath._(
        (t) => (c0 + d * t, w0 * math.exp(rho * t * s)),
        s.abs() * 1000,
      );
    }
    final d1 = math.sqrt(d2);
    final b0 = (w1 * w1 - w0 * w0 + rho4 * d2) / (2 * w0 * rho2 * d1);
    final b1 = (w1 * w1 - w0 * w0 - rho4 * d2) / (2 * w1 * rho2 * d1);
    final r0 = math.log(math.sqrt(b0 * b0 + 1) - b0);
    final r1 = math.log(math.sqrt(b1 * b1 + 1) - b1);
    final s = (r1 - r0) / rho;
    return FlightPath._((t) {
      final x = t * s;
      final u = w0 / (rho2 * d1) * (cosh(r0) * tanh(rho * x + r0) - sinh(r0));
      return (c0 + d * u, w0 * cosh(r0) / cosh(rho * x + r0));
    }, s * 1000);
  }
}

// ------------------------------------------------------------------ naming the view
/// Distance between two points in kilometres (haversine).
double kmBetween(LatLng a, LatLng b) {
  const r = 6371.0;
  final dLat = (b.latitude - a.latitude) * math.pi / 180;
  final dLng = (b.longitude - a.longitude) * math.pi / 180;
  final h =
      math.pow(math.sin(dLat / 2), 2) +
      math.cos(a.latitude * math.pi / 180) *
          math.cos(b.latitude * math.pi / 180) *
          math.pow(math.sin(dLng / 2), 2);
  return 2 * r * math.asin(math.min(1, math.sqrt(h)));
}

LatLng pointOf(Place p) => LatLng(p.lat!, p.lng!);

/// Where the map should open: the saves around you if there are any, else the city with the most saves (without
/// a stray pin far outside it, which would otherwise zoom the whole map out).
List<Place> homeArea(List<Place> places, {LatLng? me}) {
  final located = places.where((p) => p.hasLocation).toList();
  if (located.isEmpty) return const [];
  if (me != null) {
    final near = located.where((p) => kmBetween(me, pointOf(p)) < 25).toList();
    if (near.isNotEmpty) return near;
  }
  final byCity = <String, List<Place>>{};
  for (final p in located) {
    (byCity['${p.city}|${p.country}'] ??= []).add(p);
  }
  final top = byCity.values.reduce((a, b) => b.length > a.length ? b : a);
  double median(List<double> xs) => (xs..sort())[xs.length ~/ 2];
  final mid = LatLng(
    median([for (final p in top) p.lat!]),
    median([for (final p in top) p.lng!]),
  );
  final core = top.where((p) => kmBetween(mid, pointOf(p)) < 40).toList();
  return core.isEmpty ? top : core;
}

/// A name for a set of saves: their city if (nearly) all share one, else their country, else null.
String? areaName(List<Place> ps) {
  if (ps.isEmpty) return null;
  String? common(String Function(Place) key) {
    final n = <String, int>{};
    for (final p in ps) {
      final k = key(p);
      if (k.isNotEmpty) n[k] = (n[k] ?? 0) + 1;
    }
    if (n.isEmpty) return null;
    final top = n.entries.reduce((a, b) => b.value > a.value ? b : a);
    return top.value >= ps.length * 0.8 ? top.key : null;
  }

  return common((p) => p.city) ?? common((p) => p.country);
}
