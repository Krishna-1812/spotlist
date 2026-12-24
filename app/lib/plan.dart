import 'dart:math' as math;

import 'models.dart';

/// Working out a trip on the phone: which places go together on a day, in what order, and how far apart they are.
/// Straight lines on a map are all we have, so every distance here is an "about" and is shown as one.

/// Metres between two places as the crow flies, or null when either has no spot on the map.
double? metresApart(Place a, Place b) => a.hasLocation && b.hasLocation
    ? _metres((a.lat!, a.lng!), (b.lat!, b.lng!))
    : null;

double _metres((double, double) a, (double, double) b) {
  double r(double d) => d * math.pi / 180;
  final s = math.sin(r(b.$1 - a.$1) / 2), t = math.sin(r(b.$2 - a.$2) / 2);
  final h = s * s + math.cos(r(a.$1)) * math.cos(r(b.$1)) * t * t;
  return 12742000 * math.asin(math.min(1, math.sqrt(h)));
}

/// Streets bend: a walk is about a third longer than the line on the map.
const _bends = 1.3;
const _walkable =
    2000.0; // metres in a straight line; past this most people ride

bool isWalk(double metres) => metres <= _walkable;

/// "About 12 min on foot" or "About 6 km". How long a ride takes depends on the traffic, so we don't guess.
String legLabel(double metres) {
  if (metres < 60) return 'Next door';
  if (!isWalk(metres)) return 'About ${roughKm(metres * _bends)}';
  final min = metres * _bends / 80;
  final n = min < 10 ? math.max(1, min.round()) : (min / 5).round() * 5;
  return 'About $n min on foot';
}

String roughKm(double metres) {
  final km = metres / 1000;
  return km < 10
      ? '${km.toStringAsFixed(1).replaceAll('.0', '')} km'
      : '${km.round()} km';
}

/// How far a day goes, stop to stop.
double dayMetres(List<Place> stops) {
  var sum = 0.0;
  for (var i = 1; i < stops.length; i++) {
    sum += (metresApart(stops[i - 1], stops[i]) ?? 0) * _bends;
  }
  return sum;
}

/// The same places in an order without needless doubling back. Starts from where they are staying, when one of them
/// is a stay; places with no spot on the map go last.
List<Place> bestOrder(List<Place> places) {
  final on = places.where((p) => p.hasLocation).toList();
  final off = places.where((p) => !p.hasLocation).toList();
  if (on.length < 3) {
    if (on.length == 2 && on[1].type == 'accommodation') {
      return [on[1], on[0], ...off];
    }
    return [...on, ...off];
  }
  final n = on.length;
  final at = [for (final p in on) (p.lat!, p.lng!)];
  final d = [
    for (final a in at) [for (final b in at) _metres(a, b)],
  ];
  final stay = on.indexWhere((p) => p.type == 'accommodation');
  // where to begin: the stay, else try the places on the edge first (all of them when there are few)
  final starts = [for (var i = 0; i < n; i++) i];
  if (stay >= 0) {
    starts
      ..clear()
      ..add(stay);
  } else if (n > 40) {
    double out(int i) => d[i].fold(0, (a, b) => a + b);
    starts.sort((a, b) => out(b).compareTo(out(a)));
    starts.removeRange(12, n);
  }
  List<int>? best;
  var bestLength = double.infinity;
  for (final s in starts) {
    final path = _untangle(_nearestNext(d, s), d);
    var length = 0.0;
    for (var i = 1; i < n; i++) {
      length += d[path[i - 1]][path[i]];
    }
    if (length < bestLength - 0.5) {
      bestLength = length;
      best = path;
    }
  }
  return [for (final i in best!) on[i], ...off];
}

List<int> _nearestNext(List<List<double>> d, int start) {
  final left = {for (var i = 0; i < d.length; i++) i}..remove(start);
  final path = [start];
  while (left.isNotEmpty) {
    final here = path.last;
    final next = left.reduce((a, b) => d[here][b] < d[here][a] ? b : a);
    left.remove(next);
    path.add(next);
  }
  return path;
}

/// Turns stretches of the path round for as long as that makes it shorter. The first stop stays first.
List<int> _untangle(List<int> path, List<List<double>> d) {
  final n = path.length;
  for (var pass = 0; pass < 30; pass++) {
    var better = false;
    for (var i = 1; i < n - 1; i++) {
      for (var j = i + 1; j < n; j++) {
        final a = path[i - 1], b = path[i], c = path[j];
        final after = j + 1 < n ? path[j + 1] : null;
        final now = d[a][b] + (after == null ? 0 : d[c][after]);
        final then = d[a][c] + (after == null ? 0 : d[b][after]);
        if (then < now - 0.5) {
          path.setRange(i, j + 1, path.sublist(i, j + 1).reversed.toList());
          better = true;
        }
      }
    }
    if (!better) break;
  }
  return path;
}

/// Shares [places] out over [days]: neighbours on the same day, days of about the same size, each day in a sensible
/// order. One good route through everything, cut where the gaps are.
List<List<Place>> spreadOverDays(List<Place> places, int days) {
  final out = List.generate(days, (_) => <Place>[]);
  final on = places.where((p) => p.hasLocation).toList();
  if (on.isEmpty) return out;
  final route = bestOrder(on);
  final n = route.length, parts = math.min(days, n);
  final gaps = [
    for (var i = 1; i < n; i++) metresApart(route[i - 1], route[i])!,
  ];
  // how much an uneven day costs, in metres of travel: a usual hop here, so a dense town and a road trip both work
  final sorted = [...gaps]..sort();
  final fair = gaps.isEmpty ? 1.0 : math.max(300, sorted[sorted.length ~/ 2]);
  final ideal = n / parts;
  final along = [0.0];
  for (final g in gaps) {
    along.add(along.last + g);
  }
  // best[k][j]: the cheapest way to make k days out of the first j places
  final best = List.generate(
    parts + 1,
    (_) => List.filled(n + 1, double.infinity),
  );
  final cut = List.generate(parts + 1, (_) => List.filled(n + 1, 0));
  best[0][0] = 0;
  for (var k = 1; k <= parts; k++) {
    for (var j = k; j <= n; j++) {
      for (var i = k - 1; i < j; i++) {
        if (best[k - 1][i].isInfinite) continue;
        final size = j - i - ideal;
        final cost =
            best[k - 1][i] + along[j - 1] - along[i] + fair * size * size;
        if (cost < best[k][j]) {
          best[k][j] = cost;
          cut[k][j] = i;
        }
      }
    }
  }
  for (var k = parts, j = n; k > 0; k--) {
    final i = cut[k][j];
    out[k - 1] = bestOrder(route.sublist(i, j));
    j = i;
  }
  return out;
}

/// A first guess at how long a trip is: about five places a day.
int daysFor(int places) => (places / 5).ceil().clamp(1, 7);

/// Where [p] fits into a day with the least going out of the way: its spot in the order, and how much further it makes
/// the day (metres in a straight line).
(int, double) slotFor(List<Place> day, Place p) {
  if (!p.hasLocation || day.isEmpty) return (day.length, 0);
  double d(Place a, Place b) => metresApart(a, b) ?? 0;
  var best = day.length, least = d(day.last, p);
  // before everything else, unless the day starts from where they're staying
  if (day.first.type != 'accommodation' && d(p, day.first) < least) {
    best = 0;
    least = d(p, day.first);
  }
  for (var i = 1; i < day.length; i++) {
    final detour = d(day[i - 1], p) + d(p, day[i]) - d(day[i - 1], day[i]);
    if (detour < least) {
      best = i;
      least = detour;
    }
  }
  return (best, least);
}

/// Puts [more] onto the days they suit: next to what is close by, or on a free day when nothing is.
List<List<Place>> fitIn(List<List<Place>> days, List<Place> more) {
  final out = [
    for (final d in days) [...d],
  ];
  for (final p in more) {
    if (!p.hasLocation) continue;
    var day = -1, at = 0;
    var least = double.infinity;
    for (final (i, d) in out.indexed) {
      final (slot, far) = d.isEmpty ? (0, 5000.0) : slotFor(d, p);
      // a full day counts as further away, so one day doesn't take everything
      final cost = far + 150 * d.length;
      if (cost < least) {
        least = cost;
        day = i;
        at = slot;
      }
    }
    if (day >= 0) out[day].insert(at, p);
  }
  return out;
}

// ------------------------------------------------------------------ dates
/// Days counted on the calendar, not by the clock, so a clock change never makes a day too many or too few.
int daysBetween(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// "Sun 12 Jan"
String shortDay(DateTime d) =>
    '${_weekdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';

DateTime dayOf(DateTime start, int day) =>
    DateTime(start.year, start.month, start.day + day - 1);

/// "12 to 15 Jan", "30 Jan to 2 Feb", "12 Jan"
String tripDates(TripPlan t) {
  final a = t.start;
  if (a == null) return '';
  final b = dayOf(a, t.days);
  String md(DateTime d) => '${d.day} ${_months[d.month - 1]}';
  if (t.days == 1) return md(a);
  return a.month == b.month && a.year == b.year
      ? '${a.day} to ${md(b)}'
      : '${md(a)} to ${md(b)}';
}

/// Which day of the trip [now] is: 0 before it starts (or without dates), past [TripPlan.days] once it is over.
int tripDay(TripPlan t, DateTime now) =>
    t.start == null ? 0 : math.max(0, daysBetween(t.start!, now) + 1);

/// "Tomorrow", "In 12 days", "Day 2 of 4". Null without dates, and once it is over.
String? countdown(TripPlan t, DateTime now) {
  if (t.start == null) return null;
  final away = daysBetween(now, t.start!);
  if (away > 1)
    return away < 60 ? 'In $away days' : 'In ${(away / 30.4).round()} months';
  if (away == 1) return 'Tomorrow';
  final day = 1 - away;
  if (day > t.days) return null;
  return t.days == 1 ? 'Today' : 'Day $day of ${t.days}';
}

/// The trip to put in front of someone: the one they're on, else the next one starting within [within] days.
Collection? nextTrip(List<Collection> lists, DateTime now, {int within = 30}) {
  Collection? best;
  var bestAway = within + 1;
  for (final c in lists) {
    final t = c.plan;
    if (t?.start == null || countdown(t!, now) == null) continue;
    final away = math.max(0, daysBetween(now, t.start!));
    if (away < bestAway) {
      bestAway = away;
      best = c;
    }
  }
  return best;
}

// ------------------------------------------------------------------ handing a day to a maps app
/// Google and Apple take eleven stops at most: where it starts, nine on the way and where it ends.
const stopsPerRoute = 11;

/// A long day in pieces a maps app will take, each starting where the last ended.
List<List<Place>> routeParts(List<Place> stops) {
  final on = stops.where((p) => p.hasLocation).toList();
  if (on.length <= stopsPerRoute) return [on];
  return [
    for (var i = 0; i < on.length - 1; i += stopsPerRoute - 1)
      on.sublist(i, math.min(on.length, i + stopsPerRoute)),
  ];
}

bool _onFoot(List<Place> s) {
  for (var i = 1; i < s.length; i++) {
    if (!isWalk(metresApart(s[i - 1], s[i]) ?? 0)) return false;
  }
  return true;
}

/// Six decimals is a hand's width.
String _at(Place p) =>
    '${p.lat!.toStringAsFixed(6)},${p.lng!.toStringAsFixed(6)}';

/// The stops in order, as a route in Google Maps. Exact spots, not names: a name could land somewhere else.
/// (developers.google.com/maps/documentation/urls/get-started)
String googleRoute(List<Place> stops) =>
    Uri.https('www.google.com', '/maps/dir/', {
      'api': '1',
      'origin': _at(stops.first),
      'destination': _at(stops.last),
      if (stops.length > 2)
        'waypoints': stops.sublist(1, stops.length - 1).map(_at).join('|'),
      'travelmode': _onFoot(stops) ? 'walking' : 'driving',
    }).toString();

/// The same in Apple Maps, on iOS 18.4 and later.
/// (developer.apple.com/documentation/mapkit/unified-map-urls)
String appleRoute(List<Place> stops) => Uri(
  scheme: 'https',
  host: 'maps.apple.com',
  path: '/directions',
  queryParameters: {
    'source': _at(stops.first),
    if (stops.length > 2)
      'waypoint': stops.sublist(1, stops.length - 1).map(_at).toList(),
    'destination': _at(stops.last),
    'mode': _onFoot(stops) ? 'walking' : 'driving',
  },
).toString();

/// Whether this iPhone's Apple Maps understands [appleRoute]. [version] is Platform.operatingSystemVersion,
/// "Version 18.4 (Build 22E240)".
bool appleTakesRoutes(String version) {
  final m = RegExp(r'(\d+)\.(\d+)').firstMatch(version);
  if (m == null) return false;
  final major = int.parse(m[1]!), minor = int.parse(m[2]!);
  return major > 18 || major == 18 && minor >= 4;
}
